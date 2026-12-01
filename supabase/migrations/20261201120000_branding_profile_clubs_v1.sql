-- Prepared migration (Wave 2 Track 2 — Profile display name RPC, DB-synced club crests, club settings & member role RPCs)
-- NOT deployed; requires explicit owner approval before moving to supabase/migrations/.
--
-- Changes:
-- 1) Adds public.clubs.crest ('knot' | 'torii' | 'moon' | 'diamond' | 'flame' | 'lantern', default 'knot').
-- 2) Adds SECURITY DEFINER RPCs:
--    - public.update_my_profile_v1(p_display_name text)
--    - public.update_club_settings_v1(p_club_id uuid, p_name text, p_description text, p_sharing_level text, p_crest text, p_is_archived boolean)
--    - public.update_club_member_role_v1(p_club_id uuid, p_target_user_id uuid, p_role text)
-- 3) Projects clubs.crest in fetch_club_bundle, fetch_club_bundle_loading,
--    fetch_my_clubs_enriched, and fetch_my_clubs_loading while preserving all
--    latest privacy gates, limits, ordering, and SECURITY DEFINER grants.

begin;
set local lock_timeout = '3s';
set local statement_timeout = '120s';
set local search_path = public, extensions;

-- 1) Persistent club crest emblem
ALTER TABLE public.clubs
  ADD COLUMN IF NOT EXISTS crest text NOT NULL DEFAULT 'knot';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.clubs'::regclass
      AND conname = 'clubs_crest_check'
  ) THEN
    ALTER TABLE public.clubs
      ADD CONSTRAINT clubs_crest_check
      CHECK (crest IN ('knot', 'torii', 'moon', 'diamond', 'flame', 'lantern'));
  END IF;
END
$$;

-- 2) Update caller's own profile display name
CREATE OR REPLACE FUNCTION public.update_my_profile_v1(p_display_name text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
  _uid uuid;
  _clean text;
BEGIN
  _uid := auth.uid();
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = 'P0001';
  END IF;

  PERFORM public._account_write_guard(_uid::text);

  _clean := NULLIF(
    trim(
      normalize(
        regexp_replace(COALESCE(p_display_name, ''), '[[:cntrl:]]', '', 'g'),
        NFC
      )
    ),
    ''
  );

  IF _clean IS NOT NULL AND char_length(_clean) > 40 THEN
    RAISE EXCEPTION 'INVALID_DISPLAY_NAME' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.profiles (id, display_name)
  VALUES (_uid, _clean)
  ON CONFLICT (id) DO UPDATE
    SET display_name = excluded.display_name,
        updated_at = now();

  RETURN jsonb_build_object('display_name', _clean);
END;
$function$;

REVOKE ALL ON FUNCTION public.update_my_profile_v1(text) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.update_my_profile_v1(text) TO authenticated;

-- 3) Update club settings (owner/admin; sharing_level & is_archived remain owner-only)
CREATE OR REPLACE FUNCTION public.update_club_settings_v1(
  p_club_id uuid,
  p_name text DEFAULT NULL,
  p_description text DEFAULT NULL,
  p_sharing_level text DEFAULT NULL,
  p_crest text DEFAULT NULL,
  p_is_archived boolean DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
  _uid uuid;
  _role text;
  _clean_name text;
  _clean_desc text;
  _updated record;
BEGIN
  _uid := auth.uid();
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = 'P0001';
  END IF;

  PERFORM public._account_write_guard(_uid::text);

  IF p_club_id IS NULL THEN
    RAISE EXCEPTION 'NOT_A_MEMBER' USING ERRCODE = 'P0001';
  END IF;

  -- Lock club row first (matches membership lifecycle lock ordering), then check role.
  PERFORM 1 FROM public.clubs WHERE id = p_club_id FOR UPDATE;

  SELECT cm.role
  INTO _role
  FROM public.club_members cm
  WHERE cm.club_id = p_club_id AND cm.user_id = _uid;

  IF _role IS NULL THEN
    RAISE EXCEPTION 'NOT_A_MEMBER' USING ERRCODE = 'P0001';
  END IF;

  IF _role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'FORBIDDEN' USING ERRCODE = 'P0001';
  END IF;

  IF (p_sharing_level IS NOT NULL OR p_is_archived IS NOT NULL) AND _role <> 'owner' THEN
    RAISE EXCEPTION 'OWNER_ONLY' USING ERRCODE = 'P0001';
  END IF;

  IF p_name IS NOT NULL THEN
    _clean_name := trim(normalize(regexp_replace(p_name, '[[:cntrl:]]', '', 'g'), NFC));
    IF char_length(_clean_name) < 1 OR char_length(_clean_name) > 80 THEN
      RAISE EXCEPTION 'INVALID_NAME' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  IF p_description IS NOT NULL THEN
    _clean_desc := trim(
      normalize(
        regexp_replace(
          replace(p_description, chr(13), ''),
          E'[\\x00-\\x09\\x0B\\x0C\\x0E-\\x1F\\x7F]',
          '',
          'g'
        ),
        NFC
      )
    );
    IF char_length(_clean_desc) > 500 THEN
      RAISE EXCEPTION 'DESCRIPTION_TOO_LONG' USING ERRCODE = 'P0001';
    END IF;
  END IF;

  IF p_sharing_level IS NOT NULL AND p_sharing_level NOT IN ('private', 'status', 'progress') THEN
    RAISE EXCEPTION 'INVALID_SHARING_LEVEL' USING ERRCODE = 'P0001';
  END IF;

  IF p_crest IS NOT NULL AND p_crest NOT IN ('knot', 'torii', 'moon', 'diamond', 'flame', 'lantern') THEN
    RAISE EXCEPTION 'INVALID_CREST' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.clubs c
  SET
    name = CASE WHEN p_name IS NOT NULL THEN _clean_name ELSE c.name END,
    description = CASE
      WHEN p_description IS NULL THEN c.description
      ELSE NULLIF(_clean_desc, '')
    END,
    sharing_level = CASE WHEN p_sharing_level IS NOT NULL THEN p_sharing_level ELSE c.sharing_level END,
    crest = CASE WHEN p_crest IS NOT NULL THEN p_crest ELSE c.crest END,
    is_archived = CASE WHEN p_is_archived IS NOT NULL THEN p_is_archived ELSE c.is_archived END,
    updated_at = now()
  WHERE c.id = p_club_id
  RETURNING c.id, c.name, c.description, c.sharing_level, c.crest, c.is_archived
  INTO _updated;

  IF _updated IS NULL THEN
    RAISE EXCEPTION 'CLUB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  RETURN jsonb_build_object(
    'id', _updated.id,
    'name', _updated.name,
    'description', _updated.description,
    'sharing_level', _updated.sharing_level,
    'crest', _updated.crest,
    'is_archived', _updated.is_archived
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.update_club_settings_v1(uuid, text, text, text, text, boolean) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.update_club_settings_v1(uuid, text, text, text, text, boolean) TO authenticated;

-- 4) Update a member's role or atomically transfer ownership (owner only)
CREATE OR REPLACE FUNCTION public.update_club_member_role_v1(
  p_club_id uuid,
  p_target_user_id uuid,
  p_role text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
  _uid uuid;
  _my_role text;
  _target_role text;
BEGIN
  _uid := auth.uid();
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = 'P0001';
  END IF;

  PERFORM public._account_write_guard(_uid::text);

  IF p_club_id IS NULL THEN
    RAISE EXCEPTION 'NOT_A_MEMBER' USING ERRCODE = 'P0001';
  END IF;

  PERFORM 1 FROM public.clubs WHERE id = p_club_id FOR UPDATE;

  SELECT cm.role
  INTO _my_role
  FROM public.club_members cm
  WHERE cm.club_id = p_club_id AND cm.user_id = _uid;

  IF _my_role IS NULL OR _my_role <> 'owner' THEN
    RAISE EXCEPTION 'OWNER_ONLY' USING ERRCODE = 'P0001';
  END IF;

  IF p_target_user_id IS NULL OR p_target_user_id = _uid THEN
    RAISE EXCEPTION 'INVALID_TARGET' USING ERRCODE = 'P0001';
  END IF;

  IF p_role IS NULL OR p_role NOT IN ('owner', 'admin', 'member') THEN
    RAISE EXCEPTION 'INVALID_ROLE' USING ERRCODE = 'P0001';
  END IF;

  SELECT cm.role
  INTO _target_role
  FROM public.club_members cm
  WHERE cm.club_id = p_club_id AND cm.user_id = p_target_user_id
  FOR UPDATE;

  IF _target_role IS NULL THEN
    RAISE EXCEPTION 'TARGET_NOT_A_MEMBER' USING ERRCODE = 'P0001';
  END IF;

  IF p_role = 'owner' THEN
    UPDATE public.club_members
    SET role = 'owner', updated_at = now()
    WHERE club_id = p_club_id AND user_id = p_target_user_id;

    UPDATE public.club_members
    SET role = 'admin', updated_at = now()
    WHERE club_id = p_club_id AND user_id = _uid;
  ELSE
    UPDATE public.club_members
    SET role = p_role, updated_at = now()
    WHERE club_id = p_club_id AND user_id = p_target_user_id;
  END IF;

  RETURN jsonb_build_object(
    'club_id', p_club_id,
    'user_id', p_target_user_id,
    'role', p_role
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.update_club_member_role_v1(uuid, uuid, text) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.update_club_member_role_v1(uuid, uuid, text) TO authenticated;

-- 5) Club bundle read RPCs: project clubs.crest while preserving latest privacy/spoiler logic & grants
CREATE OR REPLACE FUNCTION public.fetch_club_bundle(p_club_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
DECLARE
  _uid uuid;
  _club record;
  _my_membership record;
  _my_effective_level text;
  _club_sharing_rank int;
  _member_count int;
  _members jsonb;
  _rails jsonb;
  _polls jsonb;
BEGIN
  _uid := auth.uid();
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = 'P0001';
  END IF;

  IF NOT public.is_club_member(p_club_id) THEN
    RAISE EXCEPTION 'NOT_A_MEMBER' USING ERRCODE = 'P0001';
  END IF;

  SELECT cm.role, cm.sharing_level, cm.joined_at
  INTO _my_membership
  FROM public.club_members cm
  WHERE cm.club_id = p_club_id AND cm.user_id = _uid;

  IF _my_membership IS NULL THEN
    RAISE EXCEPTION 'NOT_A_MEMBER' USING ERRCODE = 'P0001';
  END IF;

  SELECT c.id, c.name, c.description, c.sharing_level, c.crest, c.max_members,
         c.is_archived, c.invite_code, c.created_at
  INTO _club
  FROM public.clubs c
  WHERE c.id = p_club_id;

  IF _club IS NULL THEN
    RAISE EXCEPTION 'CLUB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  _my_effective_level := CASE
    WHEN _my_membership.sharing_level IS NULL THEN _club.sharing_level
    WHEN public.sharing_level_rank(_my_membership.sharing_level) < public.sharing_level_rank(_club.sharing_level)
      THEN _my_membership.sharing_level
    ELSE _club.sharing_level
  END;

  _club_sharing_rank := least(public.sharing_level_rank(_club.sharing_level), public.sharing_level_rank(_my_effective_level));

  SELECT count(*) INTO _member_count FROM public.club_members WHERE club_id = p_club_id;

  IF _club_sharing_rank = 0 OR _member_count < 3 THEN
    SELECT jsonb_agg(jsonb_build_object(
      'user_id', member_rows.user_id,
      'role', member_rows.role,
      'sharing_level', member_rows.sharing_level,
      'joined_at', member_rows.joined_at,
      'display_name', member_rows.display_name
    ) ORDER BY member_rows.joined_at, member_rows.user_id)
    INTO _members
    FROM (
      SELECT
        cm.user_id,
        cm.role,
        COALESCE(cm.sharing_level, _club.sharing_level) AS sharing_level,
        cm.joined_at,
        nullif(trim(coalesce(p.display_name, '')), '') AS display_name
      FROM public.club_members cm
      LEFT JOIN public.profiles p ON p.id = cm.user_id
      WHERE cm.club_id = p_club_id AND cm.user_id = _uid
      ORDER BY cm.joined_at, cm.user_id
      LIMIT 50
    ) member_rows;
  ELSE
    SELECT jsonb_agg(jsonb_build_object(
      'user_id', member_rows.user_id,
      'role', member_rows.role,
      'sharing_level', member_rows.sharing_level,
      'joined_at', member_rows.joined_at,
      'display_name', member_rows.display_name
    ) ORDER BY member_rows.joined_at, member_rows.user_id)
    INTO _members
    FROM (
      SELECT
        cm.user_id,
        cm.role,
        COALESCE(cm.sharing_level, _club.sharing_level) AS sharing_level,
        cm.joined_at,
        nullif(trim(coalesce(p.display_name, '')), '') AS display_name
      FROM public.club_members cm
      LEFT JOIN public.profiles p ON p.id = cm.user_id
      WHERE cm.club_id = p_club_id
      ORDER BY cm.joined_at, cm.user_id
      LIMIT 50
    ) member_rows;
  END IF;

  _members := COALESCE(_members, '[]'::jsonb);

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'id', r.id,
      'title', r.title,
      'description', r.description,
      'is_locked', r.is_locked,
      'sort_order', r.sort_order,
      'created_by', r.created_by,
      'items', COALESCE(r.items, '[]'::jsonb)
    ) ORDER BY r.sort_order, r.id
  ), '[]'::jsonb)
  INTO _rails
  FROM (
    SELECT
      cr.id, cr.title, cr.description, cr.is_locked, cr.sort_order, cr.created_by,
      (
        SELECT jsonb_agg(
          jsonb_build_object(
            'id', enriched.item_id,
            'media_type', enriched.media_type,
            'media_id', enriched.media_id,
            'sort_order', enriched.sort_order,
            'note', enriched.note,
            'is_spoiler', enriched.is_spoiler,
            'spoiler_through_unit', enriched.spoiler_through_unit,
            'added_by', enriched.added_by,
            'title_display', enriched.title_display,
            'cover_image_medium', enriched.cover_image_medium,
            'average_score', enriched.average_score,
            'year', enriched.year,
            'format', enriched.format,
            'episode_count', enriched.episode_count,
            'chapter_count', enriched.chapter_count,
            'my_status', enriched.my_status,
            'my_progress', enriched.my_progress,
            'my_rating', enriched.my_rating,
            'member_status_counts', enriched.member_status_counts,
            'member_statuses', enriched.member_statuses,
            'reactions', enriched.reactions,
            'my_reactions', enriched.my_reactions
          ) ORDER BY enriched.sort_order, enriched.item_id
        )
        FROM (
          SELECT
            cri.id AS item_id,
            cri.media_type,
            cri.media_id,
            cri.sort_order,
            cri.note,
            cri.is_spoiler,
            cri.spoiler_through_unit,
            cri.added_by,
            COALESCE(
              CASE WHEN cri.media_type = 'ANIME' THEN COALESCE(a.title_english, a.title_romaji)
                   WHEN cri.media_type = 'MANGA' THEN COALESCE(m.title_english, m.title_romaji)
              END, 'Unknown'
            ) AS title_display,
            CASE WHEN cri.media_type = 'ANIME' THEN a.cover_image_medium
                 WHEN cri.media_type = 'MANGA' THEN m.cover_image_medium
            END AS cover_image_medium,
            CASE WHEN cri.media_type = 'ANIME' THEN a.average_score
                 WHEN cri.media_type = 'MANGA' THEN m.average_score
            END AS average_score,
            CASE WHEN cri.media_type = 'ANIME' THEN a.season_year
                 WHEN cri.media_type = 'MANGA' THEN m.start_date_year
            END AS year,
            CASE WHEN cri.media_type = 'ANIME' THEN a.format
                 WHEN cri.media_type = 'MANGA' THEN m.format
            END AS format,
            CASE WHEN cri.media_type = 'ANIME' THEN a.episodes ELSE NULL END AS episode_count,
            CASE WHEN cri.media_type = 'MANGA' THEN m.chapters ELSE NULL END AS chapter_count,
            COALESCE(my_aul.list_type, my_mul.list_type) AS my_status,
            COALESCE(my_aul.progress, my_mul.progress) AS my_progress,
            COALESCE(my_aul.rating, my_mul.rating) AS my_rating,
            CASE
              WHEN _member_count < 3 THEN NULL
              WHEN _club_sharing_rank = 0 THEN
                jsonb_build_object('_tracking_count', (
                  SELECT count(*)
                  FROM public.club_members cm2
                  WHERE cm2.club_id = p_club_id
                    AND cm2.user_id != _uid
                    AND (
                      CASE WHEN cri.media_type = 'ANIME' THEN
                        EXISTS (SELECT 1 FROM public.anime_user_lists aul2
                                WHERE NOT aul2.entry_private AND aul2.user_id = cm2.user_id::text AND aul2.anime_id = cri.media_id)
                      WHEN cri.media_type = 'MANGA' THEN
                        EXISTS (SELECT 1 FROM public.manga_user_lists mul2
                                WHERE NOT mul2.entry_private AND mul2.user_id = cm2.user_id::text AND mul2.manga_id = cri.media_id)
                      END
                    )
                ))
              ELSE
                (
                  SELECT COALESCE(jsonb_object_agg(sa.list_type, sa.cnt), '{}'::jsonb)
                  FROM (
                    SELECT ul.list_type, count(*) AS cnt
                    FROM public.club_members cm3
                    JOIN LATERAL (
                      SELECT CASE
                        WHEN cm3.sharing_level IS NULL THEN _club_sharing_rank
                        WHEN public.sharing_level_rank(cm3.sharing_level) < _club_sharing_rank
                          THEN public.sharing_level_rank(cm3.sharing_level)
                        ELSE _club_sharing_rank
                      END AS eff_rank
                    ) eff ON true
                    LEFT JOIN LATERAL (
                      SELECT aul3.list_type FROM public.anime_user_lists aul3
                      WHERE cri.media_type = 'ANIME' AND NOT aul3.entry_private AND aul3.user_id = cm3.user_id::text AND aul3.anime_id = cri.media_id
                      UNION ALL
                      SELECT mul3.list_type FROM public.manga_user_lists mul3
                      WHERE cri.media_type = 'MANGA' AND NOT mul3.entry_private AND mul3.user_id = cm3.user_id::text AND mul3.manga_id = cri.media_id
                    ) ul ON true
                    WHERE cm3.club_id = p_club_id AND eff.eff_rank >= 1 AND ul.list_type IS NOT NULL
                    GROUP BY ul.list_type
                  ) sa
                )
            END AS member_status_counts,
            CASE
              WHEN _member_count < 3 OR _club_sharing_rank = 0 THEN NULL
              ELSE (
                SELECT jsonb_agg(jsonb_build_object(
                  'user_id', ms.user_id,
                  'display_name', ms.display_name,
                  'status', ms.list_type,
                  'progress', CASE WHEN ms.eff_rank >= 2 THEN ms.progress ELSE NULL END,
                  'updated_at', ms.updated_at
                ) ORDER BY ms.updated_at DESC NULLS LAST, ms.user_id)
                FROM (
                  SELECT cm4.user_id, nullif(trim(coalesce(p4.display_name, '')), '') AS display_name,
                         ul4.list_type, ul4.progress, ul4.updated_at, eff4.eff_rank
                  FROM public.club_members cm4
                  LEFT JOIN public.profiles p4 ON p4.id = cm4.user_id
                  JOIN LATERAL (
                    SELECT CASE
                      WHEN cm4.sharing_level IS NULL THEN _club_sharing_rank
                      WHEN public.sharing_level_rank(cm4.sharing_level) < _club_sharing_rank
                        THEN public.sharing_level_rank(cm4.sharing_level)
                      ELSE _club_sharing_rank
                    END AS eff_rank
                  ) eff4 ON true
                  LEFT JOIN LATERAL (
                    SELECT aul4.list_type, aul4.progress, aul4.updated_at FROM public.anime_user_lists aul4
                    WHERE cri.media_type = 'ANIME' AND NOT aul4.entry_private AND aul4.user_id = cm4.user_id::text AND aul4.anime_id = cri.media_id
                    UNION ALL
                    SELECT mul4.list_type, mul4.progress, mul4.updated_at FROM public.manga_user_lists mul4
                    WHERE cri.media_type = 'MANGA' AND NOT mul4.entry_private AND mul4.user_id = cm4.user_id::text AND mul4.manga_id = cri.media_id
                  ) ul4 ON true
                  WHERE cm4.club_id = p_club_id AND eff4.eff_rank >= 1 AND ul4.list_type IS NOT NULL
                ) ms
              )
            END AS member_statuses,
            (
              SELECT COALESCE(jsonb_object_agg(rc.emoji, rc.cnt), '{}'::jsonb)
              FROM (
                SELECT r2.emoji, count(*) AS cnt
                FROM public.club_rail_item_reactions r2
                JOIN public.club_members rm ON rm.club_id = p_club_id AND rm.user_id = r2.user_id
                WHERE r2.rail_item_id = cri.id
                GROUP BY r2.emoji
              ) rc
            ) AS reactions,
            (
              SELECT COALESCE(jsonb_agg(r3.emoji), '[]'::jsonb)
              FROM public.club_rail_item_reactions r3
              WHERE r3.rail_item_id = cri.id AND r3.user_id = _uid
            ) AS my_reactions
          FROM public.club_rail_items cri
          LEFT JOIN public.anime a ON cri.media_type = 'ANIME' AND a.id = cri.media_id
          LEFT JOIN public.manga m ON cri.media_type = 'MANGA' AND m.id = cri.media_id
          LEFT JOIN public.anime_user_lists my_aul
            ON cri.media_type = 'ANIME' AND my_aul.user_id = _uid::text AND my_aul.anime_id = cri.media_id
          LEFT JOIN public.manga_user_lists my_mul
            ON cri.media_type = 'MANGA' AND my_mul.user_id = _uid::text AND my_mul.manga_id = cri.media_id
          WHERE cri.rail_id = cr.id
          ORDER BY cri.sort_order, cri.id
          LIMIT 50
        ) enriched
      ) AS items
    FROM public.club_rails cr
    WHERE cr.club_id = p_club_id
  ) r;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'id', p.id,
      'question', p.question,
      'is_closed', p.is_closed,
      'closes_at', p.closes_at,
      'created_by', p.created_by,
      'created_at', p.created_at,
      'options', COALESCE(p.options, '[]'::jsonb),
      'my_vote_option_id', p.my_vote_option_id
    ) ORDER BY p.is_closed ASC, p.created_at DESC, p.id DESC
  ), '[]'::jsonb)
  INTO _polls
  FROM (
    SELECT
      cp.id, cp.question, cp.is_closed, cp.closes_at, cp.created_by, cp.created_at,
      (
        SELECT jsonb_agg(
          jsonb_build_object(
            'id', option_rows.id,
            'label', option_rows.label,
            'media_type', option_rows.media_type,
            'media_id', option_rows.media_id,
            'sort_order', option_rows.sort_order,
            'vote_count', option_rows.vote_count
          ) ORDER BY option_rows.sort_order, option_rows.id
        )
        FROM (
          SELECT
            cpo.id,
            cpo.label,
            cpo.media_type,
            cpo.media_id,
            cpo.sort_order,
            COALESCE(vc.vote_count, 0)::int AS vote_count
          FROM public.club_poll_options cpo
          LEFT JOIN (
            SELECT cv.option_id, count(*) AS vote_count
            FROM public.club_votes cv
            JOIN public.club_members vm ON vm.club_id = p_club_id AND vm.user_id = cv.user_id
            WHERE cv.poll_id = cp.id
            GROUP BY cv.option_id
          ) vc ON vc.option_id = cpo.id
          WHERE cpo.poll_id = cp.id
        ) option_rows
      ) AS options,
      (
        SELECT cv2.option_id
        FROM public.club_votes cv2
        WHERE cv2.poll_id = cp.id AND cv2.user_id = _uid
        LIMIT 1
      ) AS my_vote_option_id
    FROM public.club_polls cp
    WHERE cp.club_id = p_club_id
    ORDER BY cp.is_closed ASC, cp.created_at DESC, cp.id DESC
    LIMIT 20
  ) p;

  RETURN jsonb_build_object(
    'club', jsonb_build_object(
      'id', _club.id,
      'name', _club.name,
      'description', _club.description,
      'sharing_level', _club.sharing_level,
      'crest', _club.crest,
      'max_members', _club.max_members,
      'is_archived', _club.is_archived,
      'invite_code', CASE WHEN _my_membership.role IN ('owner', 'admin') THEN _club.invite_code ELSE NULL END,
      'created_at', _club.created_at
    ),
    'members', _members,
    'my_role', _my_membership.role,
    'my_sharing_level', _my_effective_level,
    'rails', _rails,
    'polls', _polls,
    'member_count', _member_count
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.fetch_club_bundle(uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.fetch_club_bundle(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.fetch_club_bundle_loading(p_club_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $function$
declare
  _uid uuid;
  _club record;
  _my_membership record;
  _my_effective_level text;
  _club_sharing_rank int;
  _member_count int;
  _rail_count int;
  _poll_count int;
  _last_activity_at timestamptz;
  _activity_preview text;
  _bundle_state text;
  _bundle_visibility text;
begin
  _uid := auth.uid();
  if _uid is null then
    raise exception 'UNAUTHENTICATED' using errcode = 'P0001';
  end if;

  if not public.is_club_member(p_club_id) then
    raise exception 'NOT_A_MEMBER' using errcode = 'P0001';
  end if;

  select cm.role, cm.sharing_level, cm.joined_at
  into _my_membership
  from public.club_members cm
  where cm.club_id = p_club_id and cm.user_id = _uid;

  if _my_membership is null then
    raise exception 'NOT_A_MEMBER' using errcode = 'P0001';
  end if;

  select c.id, c.name, c.description, c.sharing_level, c.crest, c.max_members,
         c.is_archived, c.invite_code, c.created_at
  into _club
  from public.clubs c
  where c.id = p_club_id;

  if _club is null then
    raise exception 'CLUB_NOT_FOUND' using errcode = 'P0001';
  end if;

  _my_effective_level := case
    when _my_membership.sharing_level is null then _club.sharing_level
    when public.sharing_level_rank(_my_membership.sharing_level) < public.sharing_level_rank(_club.sharing_level)
      then _my_membership.sharing_level
    else _club.sharing_level
  end;

  _club_sharing_rank := public.sharing_level_rank(_club.sharing_level);
  select count(*) into _member_count from public.club_members where club_id = p_club_id;
  select count(*) into _rail_count from public.club_rails where club_id = p_club_id;
  select count(*) into _poll_count from public.club_polls where club_id = p_club_id;

  select greatest(
    (select max(cri.created_at) from public.club_rail_items cri
     join public.club_rails cr on cr.id = cri.rail_id
     where cr.club_id = p_club_id),
    (select max(cp.created_at) from public.club_polls cp where cp.club_id = p_club_id),
    (select max(cv.created_at) from public.club_votes cv
     join public.club_polls cp2 on cp2.id = cv.poll_id
     where cp2.club_id = p_club_id)
  )
  into _last_activity_at;

  select case
    when latest.source = 'item' then 'Added: ' || left(latest.label, 40)
    when latest.source = 'poll' then 'Poll: ' || left(latest.label, 40)
    when latest.source = 'vote' then 'Vote on: ' || left(latest.label, 40)
    else null
  end
  into _activity_preview
  from (
    select 'item' as source,
           coalesce(a.title_english, a.title_romaji, m.title_english, m.title_romaji, 'Unknown') as label,
           cri2.created_at as ts
    from public.club_rail_items cri2
    join public.club_rails cr2 on cr2.id = cri2.rail_id
    left join public.anime a on cri2.media_type = 'ANIME' and a.id = cri2.media_id
    left join public.manga m on cri2.media_type = 'MANGA' and m.id = cri2.media_id
    where cr2.club_id = p_club_id
    union all
    select 'poll' as source, cp3.question as label, cp3.created_at as ts
    from public.club_polls cp3
    where cp3.club_id = p_club_id
    union all
    select 'vote' as source, cp4.question as label, cv2.created_at as ts
    from public.club_votes cv2
    join public.club_polls cp4 on cp4.id = cv2.poll_id
    where cp4.club_id = p_club_id
    order by ts desc
    limit 1
  ) latest;

  _bundle_state := case
    when _club.is_archived then 'archived'
    when _last_activity_at is null then 'loading'
    when _rail_count = 0 and _poll_count = 0 then 'loading'
    else 'ready'
  end;
  _bundle_visibility := case when _club.is_archived then 'hidden' else 'visible' end;

  return jsonb_build_object(
    'club', jsonb_build_object(
      'id', _club.id,
      'name', _club.name,
      'description', _club.description,
      'sharing_level', _club.sharing_level,
      'crest', _club.crest,
      'max_members', _club.max_members,
      'is_archived', _club.is_archived,
      'invite_code', case when _my_membership.role in ('owner', 'admin') then _club.invite_code else null end,
      'created_at', _club.created_at
    ),
    'members', '[]'::jsonb,
    'my_role', _my_membership.role,
    'my_sharing_level', _my_effective_level,
    'rails', '[]'::jsonb,
    'polls', '[]'::jsonb,
    'member_count', _member_count,
    'rail_count', _rail_count,
    'poll_count', _poll_count,
    'last_activity_at', _last_activity_at,
    'activity_preview', _activity_preview,
    'loading_state', jsonb_build_object(
      'state', _bundle_state,
      'visibility', _bundle_visibility
    )
  );
end;
$function$;

REVOKE ALL ON FUNCTION public.fetch_club_bundle_loading(uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.fetch_club_bundle_loading(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.fetch_my_clubs_enriched()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  uid uuid;
  result jsonb;
BEGIN
  uid := auth.uid();
  IF uid IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED' USING ERRCODE = 'P0001';
  END IF;

  SELECT COALESCE(jsonb_agg(row_data ORDER BY row_data->>'last_activity_at' DESC NULLS LAST), '[]'::jsonb)
  INTO result
  FROM (
    SELECT jsonb_build_object(
      'id', c.id,
      'name', c.name,
      'sharing_level', c.sharing_level,
      'crest', c.crest,
      'is_archived', c.is_archived,
      'created_at', c.created_at,
      'member_count', (SELECT count(*) FROM public.club_members cm2 WHERE cm2.club_id = c.id),
      'last_activity_at', GREATEST(
        (SELECT MAX(cri.created_at) FROM public.club_rail_items cri
         JOIN public.club_rails cr ON cr.id = cri.rail_id
         WHERE cr.club_id = c.id),
        (SELECT MAX(cp.created_at) FROM public.club_polls cp WHERE cp.club_id = c.id),
        (SELECT MAX(cv.created_at) FROM public.club_votes cv
         JOIN public.club_polls cp2 ON cp2.id = cv.poll_id
         WHERE cp2.club_id = c.id)
      ),
      'activity_preview', (
        SELECT CASE
          WHEN latest.source = 'item' THEN 'Added: ' || left(latest.label, 40)
          WHEN latest.source = 'poll' THEN 'Poll: ' || left(latest.label, 40)
          WHEN latest.source = 'vote' THEN 'Vote on: ' || left(latest.label, 40)
          ELSE NULL
        END
        FROM (
          SELECT 'item' AS source,
                 COALESCE(a.title_english, a.title_romaji, m.title_english, m.title_romaji, 'Unknown') AS label,
                 cri2.created_at AS ts
          FROM public.club_rail_items cri2
          JOIN public.club_rails cr2 ON cr2.id = cri2.rail_id
          LEFT JOIN public.anime a ON cri2.media_type = 'ANIME' AND a.id = cri2.media_id
          LEFT JOIN public.manga m ON cri2.media_type = 'MANGA' AND m.id = cri2.media_id
          WHERE cr2.club_id = c.id
          UNION ALL
          SELECT 'poll' AS source, cp3.question AS label, cp3.created_at AS ts
          FROM public.club_polls cp3
          WHERE cp3.club_id = c.id
          UNION ALL
          SELECT 'vote' AS source, cp4.question AS label, cv2.created_at AS ts
          FROM public.club_votes cv2
          JOIN public.club_polls cp4 ON cp4.id = cv2.poll_id
          WHERE cp4.club_id = c.id
          ORDER BY ts DESC
          LIMIT 1
        ) latest
      ),
      'cover_images', (
        SELECT COALESCE(jsonb_agg(img_url), '[]'::jsonb)
        FROM (
          SELECT CASE
            WHEN cri3.media_type = 'ANIME' THEN COALESCE(a3.cover_image_large, a3.cover_image_medium)
            WHEN cri3.media_type = 'MANGA' THEN COALESCE(m3.cover_image_large, m3.cover_image_medium)
          END AS img_url
          FROM public.club_rail_items cri3
          JOIN public.club_rails cr3 ON cr3.id = cri3.rail_id
          LEFT JOIN public.anime a3 ON cri3.media_type = 'ANIME' AND a3.id = cri3.media_id
          LEFT JOIN public.manga m3 ON cri3.media_type = 'MANGA' AND m3.id = cri3.media_id
          WHERE cr3.club_id = c.id
            AND (a3.cover_image_large IS NOT NULL OR a3.cover_image_medium IS NOT NULL
              OR m3.cover_image_large IS NOT NULL OR m3.cover_image_medium IS NOT NULL)
          ORDER BY cri3.created_at DESC
          LIMIT 4
        ) imgs
      ),
      'member_names', (
        SELECT COALESCE(jsonb_agg(dn), '[]'::jsonb)
        FROM (
          SELECT COALESCE(NULLIF(TRIM(p.display_name), ''), 'Member') AS dn
          FROM public.club_members cm3
          LEFT JOIN public.profiles p ON p.id = cm3.user_id
          WHERE cm3.club_id = c.id
          ORDER BY cm3.joined_at ASC
          LIMIT 4
        ) names
      )
    ) AS row_data
    FROM public.clubs c
    JOIN public.club_members cm ON cm.club_id = c.id
    WHERE cm.user_id = uid AND c.is_archived = false
  ) enriched;

  RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION public.fetch_my_clubs_enriched() FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.fetch_my_clubs_enriched() TO authenticated;

CREATE OR REPLACE FUNCTION public.fetch_my_clubs_loading()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
declare
  uid uuid;
  result jsonb;
begin
  uid := auth.uid();
  if uid is null then
    raise exception 'UNAUTHENTICATED' using errcode = 'P0001';
  end if;

  select coalesce(jsonb_agg(row_data order by row_data->>'last_activity_at' desc nulls last), '[]'::jsonb)
  into result
  from (
    select jsonb_build_object(
      'id', c.id,
      'name', c.name,
      'sharing_level', c.sharing_level,
      'crest', c.crest,
      'is_archived', c.is_archived,
      'created_at', c.created_at,
      'member_count', (select count(*) from public.club_members cm2 where cm2.club_id = c.id),
      'rail_count', (select count(*) from public.club_rails cr2 where cr2.club_id = c.id),
      'poll_count', (select count(*) from public.club_polls cp2 where cp2.club_id = c.id),
      'last_activity_at', greatest(
        (select max(cri.created_at) from public.club_rail_items cri
         join public.club_rails cr on cr.id = cri.rail_id
         where cr.club_id = c.id),
        (select max(cp.created_at) from public.club_polls cp where cp.club_id = c.id),
        (select max(cv.created_at) from public.club_votes cv
         join public.club_polls cp2 on cp2.id = cv.poll_id
         where cp2.club_id = c.id)
      ),
      'activity_preview', (
        select case
          when latest.source = 'item' then 'Added: ' || left(latest.label, 40)
          when latest.source = 'poll' then 'Poll: ' || left(latest.label, 40)
          when latest.source = 'vote' then 'Vote on: ' || left(latest.label, 40)
          else null
        end
        from (
          select 'item' as source,
                 coalesce(a.title_english, a.title_romaji, m.title_english, m.title_romaji, 'Unknown') as label,
                 cri2.created_at as ts
          from public.club_rail_items cri2
          join public.club_rails cr2 on cr2.id = cri2.rail_id
          left join public.anime a on cri2.media_type = 'ANIME' and a.id = cri2.media_id
          left join public.manga m on cri2.media_type = 'MANGA' and m.id = cri2.media_id
          where cr2.club_id = c.id
          union all
          select 'poll' as source, cp3.question as label, cp3.created_at as ts
          from public.club_polls cp3
          where cp3.club_id = c.id
          union all
          select 'vote' as source, cp4.question as label, cv2.created_at as ts
          from public.club_votes cv2
          join public.club_polls cp4 on cp4.id = cv2.poll_id
          where cp4.club_id = c.id
          order by ts desc
          limit 1
        ) latest
      ),
      'cover_images', (
        select coalesce(jsonb_agg(img_url), '[]'::jsonb)
        from (
          select case
            when cri3.media_type = 'ANIME' then coalesce(a3.cover_image_large, a3.cover_image_medium)
            when cri3.media_type = 'MANGA' then coalesce(m3.cover_image_large, m3.cover_image_medium)
          end as img_url
          from public.club_rail_items cri3
          join public.club_rails cr3 on cr3.id = cri3.rail_id
          left join public.anime a3 on cri3.media_type = 'ANIME' and a3.id = cri3.media_id
          left join public.manga m3 on cri3.media_type = 'MANGA' and m3.id = cri3.media_id
          where cr3.club_id = c.id
            and (a3.cover_image_large is not null or a3.cover_image_medium is not null
              or m3.cover_image_large is not null or m3.cover_image_medium is not null)
          order by cri3.created_at desc
          limit 4
        ) imgs
      ),
      'member_names', (
        select coalesce(jsonb_agg(dn), '[]'::jsonb)
        from (
          select coalesce(nullif(trim(p.display_name), ''), 'Member') as dn
          from public.club_members cm3
          left join public.profiles p on p.id = cm3.user_id
          where cm3.club_id = c.id
          order by cm3.joined_at asc
          limit 4
        ) names
      ),
      'loading_state', jsonb_build_object(
        'state', case
          when c.is_archived then 'archived'
          when (
            select greatest(
              (select max(cri.created_at) from public.club_rail_items cri
               join public.club_rails cr on cr.id = cri.rail_id
               where cr.club_id = c.id),
              (select max(cp.created_at) from public.club_polls cp where cp.club_id = c.id),
              (select max(cv.created_at) from public.club_votes cv
               join public.club_polls cp2 on cp2.id = cv.poll_id
               where cp2.club_id = c.id)
            )
          ) is null then 'loading'
          else 'ready'
        end,
        'visibility', case when c.is_archived then 'hidden' else 'visible' end
      )
    ) as row_data
    from public.clubs c
    join public.club_members cm on cm.club_id = c.id
    where cm.user_id = uid and c.is_archived = false
  ) enriched;

  return result;
end;
$$;

REVOKE ALL ON FUNCTION public.fetch_my_clubs_loading() FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.fetch_my_clubs_loading() TO authenticated;

commit;
