-- ============================================================================
-- Phase 1 Security, UGC Moderation & Abuse Hardening v1
--
-- STATUS: PREPARED, NOT APPLIED TO PRODUCTION. Deployment requires explicit
--         owner approval. Deploy updated Edge Functions (especially
--         concierge-retrieve-feedback using SUPABASE_SERVICE_ROLE_KEY) BEFORE
--         pushing this migration so server-side writes continue uninterrupted.
--
-- Scope:
--   1. user_blocks table (ON DELETE CASCADE), owner RLS, block/unblock/list RPCs,
--      and server-side blocking filter in friend_activity_page_v1.
--   2. Close concierge_events anonymous INSERT hole & enforce 4096-byte payload cap.
--   3. Revoke direct PostgREST INSERT privileges on concierge_mode_analytics,
--      rag_retrieval_feedback, club_analytics, title_comments, title_comment_reactions
--      (keeping policy counts on title_comments/title_comment_reactions intact for
--      30_social_comments.sql while closing client-side WITH CHECK / GRANT paths).
--   4. Rate-limit log_club_event, log_concierge_parse_feedback, create_club_poll,
--      create_club_rail, and add_club_rail_item via rate_limit_hit().
--   5. Safe non-blocking dispatch_club_push_v1 helper wired into create_club_poll
--      and add_club_rail_item (safe no-op when pg_net/Vault/secret absent).
--   6. Harden enqueue_media_availability_refresh_v2 (allowlist reason, verify media
--      row existence, per-user rate limit 20 / 300s).
--   7. Revoke direct anon SELECT on provider_availability (guests continue using
--      capped batch_provider_availability_for_media_v3).
--   8. Extend concierge_housekeeping with 180-day discover_rail_impressions pruning,
--      tighten concierge_config anilist_import rate limits (5 user / 15 ip / 300s),
--      and add partial index idx_manga_releasing_latest_chapter.
-- ============================================================================

BEGIN;

-- ============================================================================
-- 1. User blocking (Apple Guideline 1.2) + friend_activity_page_v1 server filter
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.user_blocks (
  blocker_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  blocked_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (blocker_id, blocked_id),
  CONSTRAINT user_blocks_no_self CHECK (blocker_id <> blocked_id)
);

CREATE INDEX IF NOT EXISTS idx_user_blocks_blocked_id
  ON public.user_blocks (blocked_id);

ALTER TABLE public.user_blocks ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.user_blocks FROM PUBLIC, anon;
GRANT SELECT, INSERT, DELETE ON TABLE public.user_blocks TO authenticated;
GRANT ALL ON TABLE public.user_blocks TO service_role;

DROP POLICY IF EXISTS user_blocks_select_own ON public.user_blocks;
CREATE POLICY user_blocks_select_own ON public.user_blocks
  FOR SELECT TO authenticated
  USING (blocker_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS user_blocks_insert_own ON public.user_blocks;
CREATE POLICY user_blocks_insert_own ON public.user_blocks
  FOR INSERT TO authenticated
  WITH CHECK (blocker_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS user_blocks_delete_own ON public.user_blocks;
CREATE POLICY user_blocks_delete_own ON public.user_blocks
  FOR DELETE TO authenticated
  USING (blocker_id = (SELECT auth.uid()));

CREATE OR REPLACE FUNCTION public.block_user_v1(p_blocked_user_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  _uid uuid := auth.uid();
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = 'P0001';
  END IF;

  IF p_blocked_user_id IS NULL OR p_blocked_user_id = _uid THEN
    RAISE EXCEPTION 'INVALID_TARGET' USING ERRCODE = 'P0001';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p_blocked_user_id) THEN
    RAISE EXCEPTION 'USER_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF public.rate_limit_hit('block_user:u:' || _uid::text, 300) > 30 THEN
    RAISE EXCEPTION 'RATE_LIMITED' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.user_blocks (blocker_id, blocked_id)
  VALUES (_uid, p_blocked_user_id)
  ON CONFLICT (blocker_id, blocked_id) DO NOTHING;

  RETURN jsonb_build_object(
    'success', true,
    'blocked_id', p_blocked_user_id
  );
END;
$$;

REVOKE ALL ON FUNCTION public.block_user_v1(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.block_user_v1(uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.unblock_user_v1(p_blocked_user_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  _uid uuid := auth.uid();
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = 'P0001';
  END IF;

  IF p_blocked_user_id IS NULL THEN
    RAISE EXCEPTION 'INVALID_TARGET' USING ERRCODE = 'P0001';
  END IF;

  DELETE FROM public.user_blocks
  WHERE blocker_id = _uid AND blocked_id = p_blocked_user_id;

  RETURN jsonb_build_object(
    'success', true,
    'unblocked_id', p_blocked_user_id
  );
END;
$$;

REVOKE ALL ON FUNCTION public.unblock_user_v1(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.unblock_user_v1(uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.list_blocked_users_v1()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  _uid uuid := auth.uid();
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = 'P0001';
  END IF;

  RETURN COALESCE(
    (
      SELECT jsonb_agg(
        jsonb_build_object(
          'blocked_id', ub.blocked_id,
          'display_name', p.display_name,
          'created_at', ub.created_at
        )
        ORDER BY ub.created_at DESC
      )
      FROM public.user_blocks ub
      LEFT JOIN public.profiles p ON p.id = ub.blocked_id
      WHERE ub.blocker_id = _uid
    ),
    '[]'::jsonb
  );
END;
$$;

REVOKE ALL ON FUNCTION public.list_blocked_users_v1() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_blocked_users_v1() TO authenticated, service_role;

-- Exclude blocked users inside friend_activity_page_v1 (and fetch_friend_activity_for_title wrapper)
DO $$
BEGIN
  IF to_regprocedure('public.friend_activity_page_v1(text,integer,timestamptz,uuid,uuid)') IS NOT NULL
     AND to_regprocedure('public.sharing_level_rank(text)') IS NOT NULL THEN
    CREATE OR REPLACE FUNCTION public.friend_activity_page_v1(
      p_media_type text, p_media_id integer, p_after_comment_at timestamptz default null,
      p_after_comment_id uuid default null, p_after_friend uuid default null
    )
    RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path = public, extensions
    AS $fn$
    DECLARE
      _uid           uuid := auth.uid();
      _friend_uuids  uuid[];
      _detail_uuids  uuid[];
      _friends_json  jsonb;
      _comments_json jsonb;
      _comment_next  jsonb;
      _friend_next   text;
    BEGIN
      IF _uid IS NULL THEN
        RETURN jsonb_build_object('friends_tracking', '[]'::jsonb, 'comments', '[]'::jsonb);
      END IF;

      IF p_media_type NOT IN ('ANIME', 'MANGA') THEN
        RAISE EXCEPTION 'INVALID_MEDIUM';
      END IF;
      IF (p_after_comment_at IS NULL) <> (p_after_comment_id IS NULL) THEN
        RAISE EXCEPTION 'INVALID_CURSOR';
      END IF;

      WITH friend_visibility AS (
        SELECT
          cm2.user_id AS friend_id,
          MAX(
            least(
              public.sharing_level_rank(c.sharing_level),
              public.sharing_level_rank(coalesce(cm1.sharing_level, c.sharing_level)),
              public.sharing_level_rank(coalesce(cm2.sharing_level, c.sharing_level))
            )
          ) AS eff_rank
        FROM public.club_members cm1
        JOIN public.club_members cm2 ON cm1.club_id = cm2.club_id
        JOIN public.clubs c ON c.id = cm1.club_id
        WHERE cm1.user_id = _uid
          AND cm2.user_id != _uid
          AND NOT c.is_archived
          AND NOT EXISTS (
            SELECT 1 FROM public.user_blocks ub
            WHERE ub.blocker_id = _uid AND ub.blocked_id = cm2.user_id
          )
        GROUP BY cm2.user_id
      )
      SELECT
        COALESCE(ARRAY(SELECT friend_id FROM friend_visibility WHERE eff_rank >= 1), '{}'::uuid[]),
        COALESCE(ARRAY(SELECT friend_id FROM friend_visibility WHERE eff_rank >= 2), '{}'::uuid[])
      INTO _friend_uuids, _detail_uuids;

      WITH friends_tracking AS (
        SELECT
          f_uid AS user_id,
          p.display_name,
          ul.status,
          ul.progress,
          ul.rating,
          ul.updated_at::text AS updated_at
        FROM unnest(_friend_uuids) AS f_uid
        JOIN public.profiles p ON p.id = f_uid
        INNER JOIN (
          SELECT user_id, list_type AS status, progress, rating, updated_at
          FROM public.anime_user_lists
          WHERE NOT entry_private AND anime_id = p_media_id AND 'ANIME' = p_media_type
          UNION ALL
          SELECT user_id, list_type AS status, progress, rating, updated_at
          FROM public.manga_user_lists
          WHERE NOT entry_private AND manga_id = p_media_id AND 'MANGA' = p_media_type
        ) ul ON ul.user_id = f_uid::text
        WHERE p_after_friend IS NULL OR f_uid > p_after_friend
        ORDER BY f_uid LIMIT 51
      )
      SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
          'user_id', ft.user_id,
          'display_name', ft.display_name,
          'status', ft.status,
          'progress', CASE WHEN ft.user_id = ANY(_detail_uuids) THEN ft.progress ELSE NULL END,
          'rating', CASE WHEN ft.user_id = ANY(_detail_uuids) THEN ft.rating ELSE NULL END,
          'updated_at', ft.updated_at
        )
        ORDER BY ft.user_id), '[]'::jsonb)
      INTO _friends_json
      FROM friends_tracking ft;

      IF jsonb_array_length(_friends_json) > 50 THEN
        _friend_next := _friends_json->49->>'user_id';
        _friends_json := _friends_json - 50;
      END IF;

      WITH visible_comments AS (
        SELECT tc.*
        FROM public.title_comments tc
        WHERE tc.media_type = p_media_type
          AND tc.media_id = p_media_id
          AND (tc.user_id = _uid OR tc.user_id = ANY(_friend_uuids))
          AND (p_after_comment_at IS NULL OR (tc.created_at, tc.id) < (p_after_comment_at, p_after_comment_id))
        ORDER BY tc.created_at DESC, tc.id DESC LIMIT 21
      ),
      comment_agg AS (
        SELECT
          vc.id,
          vc.user_id,
          p.display_name,
          vc.text,
          vc.spoiler_scope,
          vc.created_at::text AS created_at,
          vc.updated_at::text AS updated_at,
          (vc.user_id = _uid) AS is_own,
          COALESCE(SUM(CASE WHEN cr.reaction_type = 'up' THEN 1 ELSE 0 END), 0)::int AS up_count,
          COALESCE(SUM(CASE WHEN cr.reaction_type = 'down' THEN 1 ELSE 0 END), 0)::int AS down_count,
          (SELECT cr2.reaction_type FROM public.title_comment_reactions cr2
           WHERE cr2.comment_id = vc.id AND cr2.user_id = _uid
           LIMIT 1) AS my_reaction
        FROM visible_comments vc
        JOIN public.profiles p ON p.id = vc.user_id
        LEFT JOIN public.title_comment_reactions cr ON cr.comment_id = vc.id
        GROUP BY vc.id, vc.user_id, p.display_name, vc.text, vc.spoiler_scope, vc.created_at, vc.updated_at
        ORDER BY vc.created_at DESC, vc.id DESC
      )
      SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
          'id', ca.id,
          'user_id', ca.user_id,
          'display_name', ca.display_name,
          'text', ca.text,
          'spoiler_scope', ca.spoiler_scope,
          'created_at', ca.created_at,
          'updated_at', ca.updated_at,
          'is_own', ca.is_own,
          'up_count', ca.up_count,
          'down_count', ca.down_count,
          'my_reaction', ca.my_reaction
        )
        ORDER BY ca.created_at DESC, ca.id DESC), '[]'::jsonb)
      INTO _comments_json
      FROM comment_agg ca;

      IF jsonb_array_length(_comments_json) > 20 THEN
        _comment_next := jsonb_build_object('at', _comments_json->19->>'created_at', 'id', _comments_json->19->>'id');
        _comments_json := _comments_json - 20;
      END IF;

      RETURN jsonb_build_object(
        'own_comment', (
          SELECT jsonb_build_object(
            'id', tc.id,
            'user_id', tc.user_id,
            'display_name', p.display_name,
            'text', tc.text,
            'spoiler_scope', tc.spoiler_scope,
            'created_at', tc.created_at,
            'updated_at', tc.updated_at,
            'is_own', true,
            'up_count', (SELECT count(*) FROM public.title_comment_reactions cr WHERE cr.comment_id = tc.id AND cr.reaction_type = 'up'),
            'down_count', (SELECT count(*) FROM public.title_comment_reactions cr WHERE cr.comment_id = tc.id AND cr.reaction_type = 'down'),
            'my_reaction', null
          )
          FROM public.title_comments tc
          JOIN public.profiles p ON p.id = tc.user_id
          WHERE tc.user_id = _uid AND tc.media_type = p_media_type AND tc.media_id = p_media_id
        ),
        'comments_next', _comment_next,
        'friends_next', _friend_next,
        'friends_tracking', _friends_json,
        'comments', _comments_json
      );
    END;
    $fn$;

    REVOKE ALL ON FUNCTION public.friend_activity_page_v1(text, integer, timestamptz, uuid, uuid) FROM PUBLIC, anon, service_role;
    GRANT EXECUTE ON FUNCTION public.friend_activity_page_v1(text, integer, timestamptz, uuid, uuid) TO authenticated;
  END IF;
END $$;

-- ============================================================================
-- 2. Close concierge_events anonymous INSERT + cap payload size (<= 4096 bytes)
-- ============================================================================

DO $$
BEGIN
  IF to_regclass('public.concierge_events') IS NOT NULL THEN
    REVOKE INSERT, UPDATE, DELETE ON TABLE public.concierge_events FROM PUBLIC, anon;
    GRANT INSERT ON TABLE public.concierge_events TO authenticated;
    GRANT ALL ON TABLE public.concierge_events TO service_role;

    DROP POLICY IF EXISTS concierge_events_insert_own ON public.concierge_events;
    CREATE POLICY concierge_events_insert_own ON public.concierge_events
      FOR INSERT TO authenticated
      WITH CHECK (user_id = (SELECT auth.uid())::text);

    IF NOT EXISTS (
      SELECT 1 FROM pg_constraint
      WHERE conrelid = 'public.concierge_events'::regclass
        AND conname = 'concierge_events_payload_size_chk'
    ) THEN
      ALTER TABLE public.concierge_events
        ADD CONSTRAINT concierge_events_payload_size_chk
        CHECK (octet_length(coalesce(payload::text, '{}')) <= 4096) NOT VALID;
    END IF;
  END IF;
END $$;

-- ============================================================================
-- 3. Close direct PostgREST INSERT bypasses
-- ============================================================================

DO $$
BEGIN
  IF to_regclass('public.concierge_mode_analytics') IS NOT NULL THEN
    REVOKE INSERT, UPDATE, DELETE ON TABLE public.concierge_mode_analytics FROM PUBLIC, anon, authenticated;
    DROP POLICY IF EXISTS mode_analytics_insert ON public.concierge_mode_analytics;
    GRANT ALL ON TABLE public.concierge_mode_analytics TO service_role;
  END IF;

  IF to_regclass('public.rag_retrieval_feedback') IS NOT NULL THEN
    REVOKE INSERT, UPDATE, DELETE ON TABLE public.rag_retrieval_feedback FROM PUBLIC, anon, authenticated;
    DROP POLICY IF EXISTS rag_feedback_insert_own ON public.rag_retrieval_feedback;
    GRANT SELECT ON TABLE public.rag_retrieval_feedback TO authenticated;
    GRANT ALL ON TABLE public.rag_retrieval_feedback TO service_role;
  END IF;

  IF to_regclass('public.club_analytics') IS NOT NULL THEN
    REVOKE INSERT, UPDATE, DELETE ON TABLE public.club_analytics FROM PUBLIC, anon, authenticated;
    DROP POLICY IF EXISTS club_analytics_insert_own ON public.club_analytics;
    GRANT ALL ON TABLE public.club_analytics TO service_role;
  END IF;

  IF to_regclass('public.title_comments') IS NOT NULL THEN
    REVOKE INSERT ON TABLE public.title_comments FROM PUBLIC, anon, authenticated;
    DROP POLICY IF EXISTS title_comments_insert ON public.title_comments;
    CREATE POLICY title_comments_insert ON public.title_comments
      FOR INSERT TO authenticated
      WITH CHECK (false);
    GRANT ALL ON TABLE public.title_comments TO service_role;
  END IF;

  IF to_regclass('public.title_comment_reactions') IS NOT NULL THEN
    REVOKE INSERT ON TABLE public.title_comment_reactions FROM PUBLIC, anon, authenticated;
    DROP POLICY IF EXISTS comment_reactions_insert ON public.title_comment_reactions;
    CREATE POLICY comment_reactions_insert ON public.title_comment_reactions
      FOR INSERT TO authenticated
      WITH CHECK (false);
    GRANT ALL ON TABLE public.title_comment_reactions TO service_role;
  END IF;
END $$;

-- ============================================================================
-- 4. Non-blocking Club Push dispatch helper (requires Vault/GUC + pg_net)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.dispatch_club_push_v1(
  p_club_id uuid,
  p_actor_user_id uuid,
  p_event_type text,
  p_title text,
  p_body text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_url text;
  v_secret text;
  v_event text;
BEGIN
  IF p_club_id IS NULL OR p_actor_user_id IS NULL THEN
    RETURN;
  END IF;

  v_event := coalesce(nullif(trim(p_event_type), ''), 'note');
  IF v_event NOT IN ('rail_item', 'poll', 'vote', 'note') THEN
    RETURN;
  END IF;

  -- Without pg_net.http_post this safely no-ops (e.g. local DB fixture or disabled extension).
  IF to_regprocedure('net.http_post(text,jsonb,jsonb,jsonb,integer)') IS NULL THEN
    RETURN;
  END IF;

  v_url := nullif(trim(coalesce(current_setting('app.settings.supabase_url', true), '')), '');
  v_secret := nullif(trim(coalesce(current_setting('app.settings.club_push_dispatch_secret', true), '')), '');

  IF (v_url IS NULL OR v_secret IS NULL) AND to_regclass('vault.decrypted_secrets') IS NOT NULL THEN
    BEGIN
      IF v_url IS NULL THEN
        EXECUTE 'SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = ''SUPABASE_URL'' LIMIT 1' INTO v_url;
      END IF;
      IF v_secret IS NULL THEN
        EXECUTE 'SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = ''CLUB_PUSH_DISPATCH_SECRET'' LIMIT 1' INTO v_secret;
      END IF;
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END IF;

  IF v_url IS NULL OR v_secret IS NULL THEN
    RETURN;
  END IF;

  BEGIN
    PERFORM net.http_post(
      url => rtrim(v_url, '/') || '/functions/v1/club-push-dispatch',
      body => jsonb_build_object(
        'club_id', p_club_id,
        'actor_user_id', p_actor_user_id,
        'event_type', v_event,
        'title', left(coalesce(nullif(trim(p_title), ''), 'Club update'), 120),
        'body', left(coalesce(nullif(trim(p_body), ''), 'New activity in your club'), 240)
      ),
      params => '{}'::jsonb,
      headers => jsonb_build_object(
        'Content-Type', 'application/json',
        'x-kuro-dispatch-secret', v_secret
      ),
      timeout_milliseconds => 5000
    );
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;
END;
$$;

REVOKE ALL ON FUNCTION public.dispatch_club_push_v1(uuid, uuid, text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.dispatch_club_push_v1(uuid, uuid, text, text, text) TO service_role;

-- ============================================================================
-- 5. Rate-limit club / feedback RPCs & wire Club Push into create_club_poll / add_club_rail_item
-- ============================================================================

CREATE OR REPLACE FUNCTION public.log_club_event(
  p_event_type text,
  p_club_id    uuid DEFAULT NULL,
  p_metadata   jsonb DEFAULT '{}'
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  _uid uuid := auth.uid();
  _meta jsonb := coalesce(p_metadata, '{}'::jsonb);
BEGIN
  IF _uid IS NULL THEN
    RETURN;
  END IF;

  IF p_event_type IS NULL OR length(trim(p_event_type)) = 0 OR length(p_event_type) > 64 THEN
    RETURN;
  END IF;

  IF octet_length(_meta::text) > 2048 THEN
    _meta := '{}'::jsonb;
  END IF;

  IF public.rate_limit_hit('club_event:u:' || _uid::text, 300) > 60 THEN
    RETURN;
  END IF;

  INSERT INTO public.club_analytics (event_type, club_id, user_id, metadata)
  VALUES (trim(p_event_type), p_club_id, _uid, _meta);
END;
$$;

REVOKE ALL ON FUNCTION public.log_club_event(text, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.log_club_event(text, uuid, jsonb) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.log_concierge_parse_feedback(
  p_raw text,
  p_normalized text,
  p_alias_norm text,
  p_best_score real,
  p_candidates_count integer,
  p_top_media_type text,
  p_top_media_id integer
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  uid uuid;
  cfg jsonb;
  enabled boolean;
  low_score real;
  max_chars integer;
BEGIN
  uid := auth.uid();
  IF uid IS NULL THEN
    RETURN;
  END IF;

  IF public.rate_limit_hit('parse_feedback:u:' || uid::text, 300) > 30 THEN
    RETURN;
  END IF;

  cfg := public.get_concierge_config();
  enabled := coalesce((cfg->'parse_feedback'->>'enabled')::boolean, true);
  IF NOT enabled THEN
    RETURN;
  END IF;

  low_score := coalesce((cfg->'parse_feedback'->>'low_confidence_score')::real, 0.55);
  IF p_best_score IS NOT NULL AND p_best_score >= low_score THEN
    RETURN;
  END IF;

  max_chars := greatest(20, least(coalesce((cfg->'parse_feedback'->>'max_log_chars')::int, 140), 400));

  INSERT INTO public.concierge_parse_feedback(
    user_id, raw_snippet, normalized, alias_norm, best_score, candidates_count, top_media_type, top_media_id
  )
  VALUES(
    uid,
    left(coalesce(p_raw, ''), max_chars),
    left(coalesce(p_normalized, ''), max_chars),
    left(coalesce(p_alias_norm, ''), max_chars),
    p_best_score,
    p_candidates_count,
    left(coalesce(p_top_media_type, ''), 16),
    p_top_media_id
  );
END;
$$;

REVOKE ALL ON FUNCTION public.log_concierge_parse_feedback(text, text, text, real, integer, text, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.log_concierge_parse_feedback(text, text, text, real, integer, text, integer) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.create_club_poll(
  p_club_id uuid,
  p_question text,
  p_options text[],
  p_closes_at timestamptz DEFAULT NULL::timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  _uid uuid;
  _is_member boolean;
  _clean_question text;
  _poll_id uuid;
  _option_label text;
  _sort int := 0;
  _options_out jsonb := '[]'::jsonb;
  _option_id uuid;
BEGIN
  _uid := auth.uid();
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = 'P0001';
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.club_members
    WHERE club_id = p_club_id AND user_id = _uid
  ) INTO _is_member;

  IF NOT _is_member THEN
    RAISE EXCEPTION 'NOT_A_MEMBER' USING ERRCODE = 'P0001';
  END IF;

  IF public.rate_limit_hit('club_poll:u:' || _uid::text, 300) > 10 THEN
    RAISE EXCEPTION 'RATE_LIMITED' USING ERRCODE = 'P0001';
  END IF;

  _clean_question := regexp_replace(trim(p_question), '[\x00-\x1F\x7F]', '', 'g');
  IF _clean_question IS NULL OR char_length(_clean_question) = 0 THEN
    RAISE EXCEPTION 'INVALID_QUESTION: question must not be empty' USING ERRCODE = 'P0001';
  END IF;
  IF char_length(_clean_question) > 200 THEN
    RAISE EXCEPTION 'INVALID_QUESTION: question must be <= 200 characters' USING ERRCODE = 'P0001';
  END IF;

  IF p_options IS NULL OR array_length(p_options, 1) < 2 THEN
    RAISE EXCEPTION 'INVALID_OPTIONS: at least 2 options required' USING ERRCODE = 'P0001';
  END IF;
  IF array_length(p_options, 1) > 10 THEN
    RAISE EXCEPTION 'INVALID_OPTIONS: max 10 options' USING ERRCODE = 'P0001';
  END IF;

  IF p_closes_at IS NOT NULL AND p_closes_at <= now() THEN
    RAISE EXCEPTION 'INVALID_CLOSES_AT: must be in the future' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.club_polls (club_id, question, created_by, closes_at)
  VALUES (p_club_id, _clean_question, _uid, p_closes_at)
  RETURNING id INTO _poll_id;

  FOREACH _option_label IN ARRAY p_options
  LOOP
    IF char_length(trim(_option_label)) > 120 THEN
      RAISE EXCEPTION 'OPTION_TOO_LONG: each option must be <= 120 characters' USING ERRCODE = 'P0001';
    END IF;

    INSERT INTO public.club_poll_options (poll_id, label, sort_order)
    VALUES (_poll_id, trim(_option_label), _sort)
    RETURNING id INTO _option_id;

    _options_out := _options_out || jsonb_build_array(jsonb_build_object(
      'id', _option_id,
      'label', trim(_option_label),
      'sort_order', _sort
    ));

    _sort := _sort + 1;
  END LOOP;

  PERFORM public.dispatch_club_push_v1(p_club_id, _uid, 'poll', 'New club poll', _clean_question);

  RETURN jsonb_build_object(
    'poll_id', _poll_id,
    'question', _clean_question,
    'options', _options_out
  );
END;
$$;

REVOKE ALL ON FUNCTION public.create_club_poll(uuid, text, text[], timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_club_poll(uuid, text, text[], timestamptz) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.create_club_rail(
  p_club_id uuid,
  p_title text,
  p_description text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  _uid uuid;
  _is_admin boolean;
  _clean_title text;
  _next_sort int;
  _rail_id uuid;
BEGIN
  _uid := auth.uid();
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = 'P0001';
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.club_members
    WHERE club_id = p_club_id AND user_id = _uid AND role IN ('owner', 'admin')
  ) INTO _is_admin;

  IF NOT _is_admin THEN
    RAISE EXCEPTION 'NOT_ADMIN: only owner or admin can create rails' USING ERRCODE = 'P0001';
  END IF;

  IF public.rate_limit_hit('club_rail:u:' || _uid::text, 300) > 15 THEN
    RAISE EXCEPTION 'RATE_LIMITED' USING ERRCODE = 'P0001';
  END IF;

  _clean_title := regexp_replace(trim(p_title), '[\x00-\x1F\x7F]', '', 'g');
  IF _clean_title IS NULL OR char_length(_clean_title) = 0 THEN
    RAISE EXCEPTION 'INVALID_TITLE: title must not be empty' USING ERRCODE = 'P0001';
  END IF;
  IF char_length(_clean_title) > 120 THEN
    RAISE EXCEPTION 'INVALID_TITLE: title must be <= 120 characters' USING ERRCODE = 'P0001';
  END IF;

  IF p_description IS NOT NULL AND char_length(p_description) > 500 THEN
    RAISE EXCEPTION 'DESCRIPTION_TOO_LONG: max 500 characters' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(max(sort_order), -1) + 1 INTO _next_sort
  FROM public.club_rails
  WHERE club_id = p_club_id;

  INSERT INTO public.club_rails (club_id, title, description, created_by, sort_order)
  VALUES (p_club_id, _clean_title, p_description, _uid, _next_sort)
  RETURNING id INTO _rail_id;

  RETURN jsonb_build_object(
    'rail_id', _rail_id,
    'title', _clean_title,
    'sort_order', _next_sort
  );
END;
$$;

REVOKE ALL ON FUNCTION public.create_club_rail(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_club_rail(uuid, text, text) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.add_club_rail_item(
  p_rail_id uuid,
  p_media_type text,
  p_media_id int,
  p_note text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  _uid uuid;
  _rail record;
  _club_id uuid;
  _is_member boolean;
  _is_admin boolean;
  _item_id uuid;
  _next_sort int;
BEGIN
  _uid := auth.uid();
  IF _uid IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0001',
      MESSAGE = 'Unauthenticated',
      DETAIL = 'UNAUTHENTICATED';
  END IF;

  IF p_media_type NOT IN ('ANIME', 'MANGA') THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0001',
      MESSAGE = 'Invalid media type',
      DETAIL = 'INVALID_MEDIA_TYPE';
  END IF;

  SELECT cr.id, cr.club_id, cr.is_locked
  INTO _rail
  FROM public.club_rails cr
  WHERE cr.id = p_rail_id;

  IF _rail IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0001',
      MESSAGE = 'Rail not found',
      DETAIL = 'RAIL_NOT_FOUND';
  END IF;

  _club_id := _rail.club_id;

  SELECT EXISTS (
    SELECT 1 FROM public.club_members WHERE club_id = _club_id AND user_id = _uid
  ) INTO _is_member;

  IF NOT _is_member THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0001',
      MESSAGE = 'Not a club member',
      DETAIL = 'NOT_A_MEMBER';
  END IF;

  IF _rail.is_locked THEN
    SELECT EXISTS (
      SELECT 1 FROM public.club_members
      WHERE club_id = _club_id AND user_id = _uid AND role IN ('owner', 'admin')
    ) INTO _is_admin;

    IF NOT _is_admin THEN
      RAISE EXCEPTION USING
        ERRCODE = 'P0001',
        MESSAGE = 'Rail is locked',
        DETAIL = 'RAIL_LOCKED';
    END IF;
  END IF;

  IF public.rate_limit_hit('club_rail_item:u:' || _uid::text, 300) > 60 THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0001',
      MESSAGE = 'Rate limit exceeded',
      DETAIL = 'RATE_LIMITED';
  END IF;

  IF p_media_type = 'ANIME' THEN
    IF NOT EXISTS (SELECT 1 FROM public.anime WHERE id = p_media_id) THEN
      RAISE EXCEPTION USING
        ERRCODE = 'P0001',
        MESSAGE = 'Media not found',
        DETAIL = 'MEDIA_NOT_FOUND';
    END IF;
  ELSIF p_media_type = 'MANGA' THEN
    IF NOT EXISTS (SELECT 1 FROM public.manga WHERE id = p_media_id) THEN
      RAISE EXCEPTION USING
        ERRCODE = 'P0001',
        MESSAGE = 'Media not found',
        DETAIL = 'MEDIA_NOT_FOUND';
    END IF;
  END IF;

  IF p_note IS NOT NULL AND char_length(p_note) > 280 THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0001',
      MESSAGE = 'Note too long',
      DETAIL = 'NOTE_TOO_LONG';
  END IF;

  SELECT COALESCE(max(sort_order), -1) + 1 INTO _next_sort
  FROM public.club_rail_items
  WHERE rail_id = p_rail_id;

  BEGIN
    INSERT INTO public.club_rail_items (rail_id, media_type, media_id, added_by, sort_order, note)
    VALUES (p_rail_id, p_media_type, p_media_id, _uid, _next_sort, p_note)
    RETURNING id INTO _item_id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION USING
      ERRCODE = '23505',
      MESSAGE = 'Duplicate rail item',
      DETAIL = 'DUPLICATE_ITEM';
  END;

  PERFORM public.dispatch_club_push_v1(
    _club_id,
    _uid,
    'rail_item',
    'New title in your club',
    coalesce(nullif(trim(p_note), ''), 'A member added a title to a club rail.')
  );

  RETURN jsonb_build_object(
    'item_id', _item_id,
    'sort_order', _next_sort
  );
END;
$$;

REVOKE ALL ON FUNCTION public.add_club_rail_item(uuid, text, int, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.add_club_rail_item(uuid, text, int, text) TO authenticated, service_role;

-- ============================================================================
-- 6. Harden enqueue_media_availability_refresh_v2
-- ============================================================================

DO $$
BEGIN
  IF to_regclass('public.provider_availability_country_queue') IS NOT NULL THEN
    CREATE OR REPLACE FUNCTION public.enqueue_media_availability_refresh_v2(
      p_media_type text,
      p_media_id int,
      p_country_code text,
      p_reason text DEFAULT 'detail_open'
    )
    RETURNS jsonb
    LANGUAGE plpgsql
    SECURITY DEFINER
    SET search_path = public, extensions
    AS $fn$
    DECLARE
      v_uid uuid := auth.uid();
      mt text := upper(trim(COALESCE(p_media_type, '')));
      v_country text := NULLIF(upper(trim(COALESCE(p_country_code, ''))), '');
      v_raw_reason text := COALESCE(NULLIF(trim(p_reason), ''), 'detail_open');
      v_reason text;
      v_exists boolean := false;
      v_has_fresh boolean := false;
    BEGIN
      IF v_uid IS NULL AND coalesce(auth.role(), 'anon') <> 'service_role' THEN
        RETURN jsonb_build_object('error', 'unauthenticated');
      END IF;

      IF mt NOT IN ('ANIME', 'MANGA') THEN
        RETURN jsonb_build_object('error', 'invalid_media_type');
      END IF;

      IF v_country IS NULL OR v_country !~ '^[A-Z]{2}$' THEN
        RETURN jsonb_build_object('error', 'invalid_country_code');
      END IF;

      v_reason := CASE
        WHEN v_raw_reason IN ('detail_open', 'on_demand_open', 'user_tap', 'on_demand', 'scheduled', 'manual_refresh', 'country_switch', 'stale_background')
          THEN v_raw_reason
        ELSE 'detail_open'
      END;

      IF p_media_id IS NULL THEN
        RETURN jsonb_build_object('error', 'media_not_found');
      END IF;

      IF mt = 'ANIME' THEN
        SELECT EXISTS (SELECT 1 FROM public.anime WHERE id = p_media_id) INTO v_exists;
      ELSE
        SELECT EXISTS (SELECT 1 FROM public.manga WHERE id = p_media_id) INTO v_exists;
      END IF;

      IF NOT v_exists THEN
        RETURN jsonb_build_object('error', 'media_not_found');
      END IF;

      IF v_uid IS NOT NULL AND coalesce(auth.role(), 'anon') <> 'service_role' THEN
        IF public.rate_limit_hit('avail_refresh:u:' || v_uid::text, 300) > 20 THEN
          RETURN jsonb_build_object(
            'error', 'rate_limited',
            'retry_after_s', 300 - (extract(epoch FROM now())::integer % 300)
          );
        END IF;
      END IF;

      SELECT EXISTS (
        SELECT 1
        FROM public.provider_availability pa
        WHERE pa.media_type = mt
          AND pa.media_id = p_media_id
          AND pa.country_code = v_country
          AND pa.last_seen_at >= now() - interval '7 days'
      ) INTO v_has_fresh;

      IF v_has_fresh THEN
        RETURN jsonb_build_object(
          'success', true,
          'queued', false,
          'reason', 'already_fresh',
          'media_type', mt,
          'media_id', p_media_id,
          'country_code', v_country
        );
      END IF;

      INSERT INTO public.provider_availability_country_queue (
        media_type,
        media_id,
        country_code,
        source_name,
        status,
        request_reason,
        last_requested_at,
        next_refresh_at,
        retry_count,
        updated_at
      ) VALUES (
        mt,
        p_media_id,
        v_country,
        'licensed_provider',
        'pending',
        v_reason,
        now(),
        now(),
        0,
        now()
      )
      ON CONFLICT (media_type, media_id, country_code, source_name)
      DO UPDATE SET
        status = 'pending',
        request_reason = v_reason,
        last_requested_at = now(),
        next_refresh_at = now(),
        updated_at = now()
      WHERE public.provider_availability_country_queue.last_requested_at < now() - interval '10 minutes'
        AND public.provider_availability_country_queue.status <> 'in_progress';

      IF FOUND THEN
        RETURN jsonb_build_object(
          'success', true,
          'queued', true,
          'media_type', mt,
          'media_id', p_media_id,
          'country_code', v_country,
          'queued_at', now()
        );
      END IF;

      RETURN jsonb_build_object(
        'success', true,
        'queued', false,
        'reason', 'cooldown',
        'media_type', mt,
        'media_id', p_media_id,
        'country_code', v_country
      );
    END;
    $fn$;

    REVOKE ALL ON FUNCTION public.enqueue_media_availability_refresh_v2(text, int, text, text) FROM PUBLIC, anon;
    GRANT EXECUTE ON FUNCTION public.enqueue_media_availability_refresh_v2(text, int, text, text) TO authenticated, service_role;
  END IF;
END $$;

-- ============================================================================
-- 7. Revoke direct anon SELECT on provider_availability (use capped RPC v3)
-- ============================================================================

DO $$
BEGIN
  IF to_regclass('public.provider_availability') IS NOT NULL THEN
    REVOKE SELECT ON TABLE public.provider_availability FROM anon;
  END IF;
END $$;

-- ============================================================================
-- 8. Housekeeping 180-day impressions cleanup, config limits & partial index
-- ============================================================================

CREATE OR REPLACE FUNCTION public.concierge_housekeeping()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  cfg jsonb;
  r jsonb;
  days_rate integer;
  days_llm integer;
  days_import integer;
  days_runs integer;
  days_feedback integer;
  days_events integer;
  days_rag_feedback integer;
  days_club_analytics integer;
  days_impressions integer;
BEGIN
  cfg := public.get_concierge_config();
  r := cfg->'retention_days';
  days_rate := coalesce((r->>'rate_limit_buckets')::int, 2);
  days_llm := coalesce((r->>'llm_daily_usage')::int, 90);
  days_import := coalesce((r->>'import_sessions')::int, 30);
  days_runs := coalesce((r->>'concierge_runs')::int, 60);
  days_feedback := coalesce((r->>'parse_feedback')::int, 14);
  days_events := coalesce((r->>'concierge_events')::int, 90);
  days_rag_feedback := coalesce((r->>'rag_retrieval_feedback')::int, 180);
  days_club_analytics := coalesce((r->>'club_analytics')::int, 90);
  days_impressions := coalesce((r->>'discover_rail_impressions')::int, 180);

  DELETE FROM public.rate_limit_buckets
  WHERE window_start < now() - make_interval(days => greatest(1, days_rate));

  DELETE FROM public.llm_daily_usage
  WHERE day < (timezone('utc', now())::date - greatest(7, days_llm));

  DELETE FROM public.import_session_items i
  USING public.import_sessions s
  WHERE i.session_id = s.id
    AND s.status IN ('applied', 'cancelled', 'failed')
    AND s.updated_at < now() - make_interval(days => greatest(7, days_import));

  DELETE FROM public.import_sessions
  WHERE status IN ('applied', 'cancelled', 'failed')
    AND updated_at < now() - make_interval(days => greatest(7, days_import));

  DELETE FROM public.concierge_runs
  WHERE created_at < now() - make_interval(days => greatest(14, days_runs));

  DELETE FROM public.concierge_parse_feedback
  WHERE created_at < now() - make_interval(days => greatest(7, days_feedback));

  DELETE FROM public.concierge_events
  WHERE created_at < now() - make_interval(days => greatest(14, days_events));

  IF to_regclass('public.rag_retrieval_cache') IS NOT NULL THEN
    DELETE FROM public.rag_retrieval_cache
    WHERE expires_at < now();
  END IF;

  IF to_regclass('public.rag_retrieval_feedback') IS NOT NULL THEN
    DELETE FROM public.rag_retrieval_feedback
    WHERE created_at < now() - make_interval(days => greatest(30, days_rag_feedback));
  END IF;

  IF to_regclass('public.club_analytics') IS NOT NULL THEN
    DELETE FROM public.club_analytics
    WHERE created_at < now() - make_interval(days => greatest(30, days_club_analytics));
  END IF;

  IF to_regclass('public.discover_rail_impressions') IS NOT NULL THEN
    DELETE FROM public.discover_rail_impressions
    WHERE last_shown_at < now() - make_interval(days => greatest(30, days_impressions));
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.concierge_housekeeping() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.concierge_housekeeping() TO service_role;

DO $$
BEGIN
  IF to_regclass('public.concierge_config') IS NOT NULL THEN
    UPDATE public.concierge_config
    SET config = jsonb_set(
      jsonb_set(
        config,
        '{retention_days,discover_rail_impressions}',
        to_jsonb(180),
        true
      ),
      '{rate_limits,anilist_import}',
      jsonb_build_object('window_seconds', 300, 'max_user', 5, 'max_ip', 15),
      true
    )
    WHERE id = true;
  END IF;
END $$;

DO $$
BEGIN
  IF to_regclass('public.manga') IS NOT NULL
     AND EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'manga'
         AND column_name = 'latest_chapter_at'
     )
     AND EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'manga'
         AND column_name = 'latest_chapter'
     )
     AND EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'manga'
         AND column_name = 'popularity'
     ) THEN
    CREATE INDEX IF NOT EXISTS idx_manga_releasing_latest_chapter
      ON public.manga (latest_chapter_at DESC, popularity DESC)
      WHERE status = 'RELEASING' AND latest_chapter IS NOT NULL;
  END IF;
END $$;

COMMIT;
