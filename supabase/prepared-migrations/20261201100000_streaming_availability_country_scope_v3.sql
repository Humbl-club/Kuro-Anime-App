-- ============================================================================
-- Streaming Availability Country Scope v3 (prepared; owner approval required)
-- - Composite country index on provider_availability
-- - user_streaming_preferences (per-user region override, RLS + auth.users cascade)
-- - save_user_streaming_region (owner-scoped RPC)
-- - provider_availability_country_queue (service-only, lease + SKIP LOCKED queue)
-- - batch_provider_availability_for_media_v3 (set-based, country-filtered, 100-item cap)
-- - get_media_availability_status_v2 (country-scoped freshness status)
-- - enqueue_media_availability_refresh_v2 (10-min + 7-day thundering-herd fence)
-- - claim_provider_availability_country_jobs / complete_provider_availability_country_job
-- - feature_flags row streaming_availability_country_v3 at 0%
-- ============================================================================

BEGIN;

-- 1) Composite covering index for country-scoped reads & queue freshness checks
CREATE INDEX IF NOT EXISTS idx_provider_availability_media_country_slug
  ON public.provider_availability (media_type, media_id, country_code, provider_slug);

-- 2) User streaming region preference (NULL override = automatic device locale)
CREATE TABLE IF NOT EXISTS public.user_streaming_preferences (
  user_id      uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  country_code text NULL CHECK (country_code IS NULL OR country_code ~ '^[A-Z]{2}$'),
  updated_at   timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.user_streaming_preferences ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.user_streaming_preferences FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.user_streaming_preferences TO authenticated, service_role;

DROP POLICY IF EXISTS "usp_select_own" ON public.user_streaming_preferences;
CREATE POLICY "usp_select_own" ON public.user_streaming_preferences
  FOR SELECT USING ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "usp_insert_own" ON public.user_streaming_preferences;
CREATE POLICY "usp_insert_own" ON public.user_streaming_preferences
  FOR INSERT WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "usp_update_own" ON public.user_streaming_preferences;
CREATE POLICY "usp_update_own" ON public.user_streaming_preferences
  FOR UPDATE
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "usp_delete_own" ON public.user_streaming_preferences;
CREATE POLICY "usp_delete_own" ON public.user_streaming_preferences
  FOR DELETE USING ((select auth.uid()) = user_id);

CREATE OR REPLACE FUNCTION public.save_user_streaming_region(
  p_country_code text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_code text := NULLIF(upper(trim(COALESCE(p_country_code, ''))), '');
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('error', 'unauthenticated');
  END IF;

  IF v_code IS NOT NULL AND v_code !~ '^[A-Z]{2}$' THEN
    RETURN jsonb_build_object('error', 'invalid_country_code');
  END IF;

  INSERT INTO public.user_streaming_preferences (user_id, country_code, updated_at)
  VALUES (v_uid, v_code, now())
  ON CONFLICT (user_id)
  DO UPDATE SET
    country_code = EXCLUDED.country_code,
    updated_at = now();

  RETURN jsonb_build_object(
    'success', true,
    'country_code', v_code
  );
END;
$$;

REVOKE ALL ON FUNCTION public.save_user_streaming_region(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_user_streaming_region(text) TO authenticated, service_role;

-- 3) Service-only country-scoped availability refresh queue (lease + SKIP LOCKED)
CREATE TABLE IF NOT EXISTS public.provider_availability_country_queue (
  id                bigserial PRIMARY KEY,
  media_type        text NOT NULL CHECK (media_type IN ('ANIME', 'MANGA')),
  media_id          int NOT NULL,
  country_code      text NOT NULL CHECK (country_code ~ '^[A-Z]{2}$'),
  source_name       text NOT NULL DEFAULT 'licensed_provider',
  status            text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'in_progress', 'ok', 'error', 'unresolved')),
  request_reason    text NOT NULL DEFAULT 'scheduled',
  last_requested_at timestamptz NOT NULL DEFAULT now(),
  last_refreshed_at timestamptz,
  next_refresh_at   timestamptz NOT NULL DEFAULT now(),
  retry_count       int NOT NULL DEFAULT 0,
  lease_owner       text,
  lease_expires_at  timestamptz,
  last_error        text,
  updated_at        timestamptz NOT NULL DEFAULT now(),
  UNIQUE (media_type, media_id, country_code, source_name)
);

CREATE INDEX IF NOT EXISTS idx_pa_country_queue_claim
  ON public.provider_availability_country_queue (status, next_refresh_at, last_requested_at DESC);

CREATE INDEX IF NOT EXISTS idx_pa_country_queue_lease
  ON public.provider_availability_country_queue (lease_expires_at)
  WHERE status = 'in_progress';

ALTER TABLE public.provider_availability_country_queue ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.provider_availability_country_queue FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.provider_availability_country_queue TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.provider_availability_country_queue_id_seq TO service_role;

-- 4) Set-based country-scoped batch provider read (100-item cap, single SQL pass)
CREATE OR REPLACE FUNCTION public.batch_provider_availability_for_media_v3(
  p_items text,
  p_country_code text DEFAULT NULL,
  p_audio_lang text DEFAULT NULL,
  p_sub_lang text DEFAULT NULL,
  p_include_unknown boolean DEFAULT true
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  req jsonb;
  result jsonb := '[]'::jsonb;
  v_country text := NULLIF(upper(trim(COALESCE(p_country_code, ''))), '');
  v_audio text := NULLIF(lower(trim(COALESCE(p_audio_lang, ''))), '');
  v_sub text := NULLIF(lower(trim(COALESCE(p_sub_lang, ''))), '');
BEGIN
  IF v_country IS NOT NULL AND v_country !~ '^[A-Z]{2}$' THEN
    RETURN jsonb_build_object('error', 'invalid_country_code');
  END IF;

  BEGIN
    req := p_items::jsonb;
  EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object('error', 'invalid_json');
  END;

  IF req IS NULL OR jsonb_typeof(req) <> 'array' THEN
    RETURN '[]'::jsonb;
  END IF;

  WITH raw_items AS (
    SELECT
      ordinality AS ord,
      upper(trim(COALESCE(elem->>'media_type', ''))) AS media_type,
      NULLIF(trim(COALESCE(elem->>'media_id', '')), '') AS raw_media_id
    FROM jsonb_array_elements(req) WITH ORDINALITY AS t(elem, ordinality)
    LIMIT 100
  ),
  valid_items AS (
    SELECT DISTINCT ON (media_type, raw_media_id::int)
      ord,
      media_type,
      raw_media_id::int AS media_id
    FROM raw_items
    WHERE media_type IN ('ANIME', 'MANGA')
      AND raw_media_id ~ '^[0-9]+$'
    ORDER BY media_type, raw_media_id::int, ord
  ),
  ordered_items AS (
    SELECT ord, media_type, media_id
    FROM valid_items
    ORDER BY ord
  ),
  filtered_rows AS (
    SELECT
      oi.media_type,
      oi.media_id,
      pa.provider_slug,
      ss.display_name,
      ss.priority,
      pa.country_code,
      pa.web_url,
      pa.deep_link_url,
      pa.audio_langs,
      pa.subtitle_langs,
      pa.last_seen_at
    FROM ordered_items oi
    JOIN public.provider_availability pa
      ON pa.media_type = oi.media_type
     AND pa.media_id = oi.media_id
     AND (v_country IS NULL OR pa.country_code = v_country)
    JOIN public.streaming_services ss
      ON ss.slug = pa.provider_slug
     AND ss.is_active = true
    WHERE (
      v_audio IS NULL
      OR pa.audio_langs @> ARRAY[v_audio]::text[]
      OR (p_include_unknown AND COALESCE(array_length(pa.audio_langs, 1), 0) = 0)
    )
    AND (
      v_sub IS NULL
      OR pa.subtitle_langs @> ARRAY[v_sub]::text[]
      OR (p_include_unknown AND COALESCE(array_length(pa.subtitle_langs, 1), 0) = 0)
    )
  ),
  provider_base AS (
    SELECT
      fr.media_type,
      fr.media_id,
      fr.provider_slug,
      MIN(fr.display_name) AS display_name,
      MIN(fr.priority) AS priority,
      MIN(COALESCE(fr.web_url, fr.deep_link_url)) AS url,
      bool_or(fr.last_seen_at < now() - interval '14 days') AS is_stale
    FROM filtered_rows fr
    GROUP BY fr.media_type, fr.media_id, fr.provider_slug
  ),
  audio_expanded AS (
    SELECT DISTINCT
      fr.media_type,
      fr.media_id,
      fr.provider_slug,
      fr.country_code,
      lang
    FROM filtered_rows fr
    CROSS JOIN LATERAL unnest(
      CASE
        WHEN COALESCE(array_length(fr.audio_langs, 1), 0) > 0 THEN fr.audio_langs
        ELSE ARRAY['unknown']::text[]
      END
    ) AS lang
    WHERE p_include_unknown OR lang <> 'unknown'
  ),
  sub_expanded AS (
    SELECT DISTINCT
      fr.media_type,
      fr.media_id,
      fr.provider_slug,
      fr.country_code,
      lang
    FROM filtered_rows fr
    CROSS JOIN LATERAL unnest(
      CASE
        WHEN COALESCE(array_length(fr.subtitle_langs, 1), 0) > 0 THEN fr.subtitle_langs
        ELSE ARRAY['unknown']::text[]
      END
    ) AS lang
    WHERE p_include_unknown OR lang <> 'unknown'
  ),
  audio_agg AS (
    SELECT
      media_type,
      media_id,
      provider_slug,
      jsonb_agg(lang ORDER BY lang) AS audio_languages,
      jsonb_object_agg(lang, countries) AS countries_by_audio_lang
    FROM (
      SELECT
        media_type,
        media_id,
        provider_slug,
        lang,
        jsonb_agg(country_code ORDER BY country_code) AS countries
      FROM audio_expanded
      GROUP BY media_type, media_id, provider_slug, lang
    ) a
    GROUP BY media_type, media_id, provider_slug
  ),
  sub_agg AS (
    SELECT
      media_type,
      media_id,
      provider_slug,
      jsonb_agg(lang ORDER BY lang) AS subtitle_languages,
      jsonb_object_agg(lang, countries) AS countries_by_sub_lang
    FROM (
      SELECT
        media_type,
        media_id,
        provider_slug,
        lang,
        jsonb_agg(country_code ORDER BY country_code) AS countries
      FROM sub_expanded
      GROUP BY media_type, media_id, provider_slug, lang
    ) s
    GROUP BY media_type, media_id, provider_slug
  ),
  all_langs_agg AS (
    SELECT
      media_type,
      media_id,
      provider_slug,
      jsonb_agg(lang ORDER BY lang) AS languages
    FROM (
      SELECT DISTINCT media_type, media_id, provider_slug, lang FROM audio_expanded
      UNION
      SELECT DISTINCT media_type, media_id, provider_slug, lang FROM sub_expanded
    ) u
    GROUP BY media_type, media_id, provider_slug
  ),
  providers_by_item AS (
    SELECT
      pb.media_type,
      pb.media_id,
      jsonb_agg(
        jsonb_build_object(
          'slug', pb.provider_slug,
          'display_name', pb.display_name,
          'url', pb.url,
          'languages', COALESCE(ala.languages, '[]'::jsonb),
          'audio_languages', COALESCE(aa.audio_languages, '[]'::jsonb),
          'subtitle_languages', COALESCE(sa.subtitle_languages, '[]'::jsonb),
          'countries_by_audio_lang', COALESCE(aa.countries_by_audio_lang, '{}'::jsonb),
          'countries_by_sub_lang', COALESCE(sa.countries_by_sub_lang, '{}'::jsonb),
          'is_stale', pb.is_stale
        )
        ORDER BY pb.priority, pb.display_name
      ) AS providers
    FROM provider_base pb
    LEFT JOIN all_langs_agg ala
      ON ala.media_type = pb.media_type AND ala.media_id = pb.media_id AND ala.provider_slug = pb.provider_slug
    LEFT JOIN audio_agg aa
      ON aa.media_type = pb.media_type AND aa.media_id = pb.media_id AND aa.provider_slug = pb.provider_slug
    LEFT JOIN sub_agg sa
      ON sa.media_type = pb.media_type AND sa.media_id = pb.media_id AND sa.provider_slug = pb.provider_slug
    GROUP BY pb.media_type, pb.media_id
  )
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'media_type', oi.media_type,
        'media_id', oi.media_id,
        'providers', COALESCE(pbi.providers, '[]'::jsonb)
      )
      ORDER BY oi.ord
    ),
    '[]'::jsonb
  )
  INTO result
  FROM ordered_items oi
  LEFT JOIN providers_by_item pbi
    ON pbi.media_type = oi.media_type
   AND pbi.media_id = oi.media_id;

  RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION public.batch_provider_availability_for_media_v3(text, text, text, text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.batch_provider_availability_for_media_v3(text, text, text, text, boolean) TO authenticated, service_role;

-- 5) Country-scoped freshness status RPC
CREATE OR REPLACE FUNCTION public.get_media_availability_status_v2(
  p_media_type text,
  p_media_id int,
  p_country_code text
)
RETURNS TABLE(
  has_rows boolean,
  status text,
  last_refreshed_at timestamptz,
  next_refresh_at timestamptz,
  stale_days int
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
  WITH norm AS (
    SELECT
      upper(trim(COALESCE(p_media_type, ''))) AS media_type,
      NULLIF(upper(trim(COALESCE(p_country_code, ''))), '') AS country_code
  ),
  row_stats AS (
    SELECT
      count(*)::int AS cnt,
      MAX(pa.last_seen_at) AS latest_seen_at
    FROM public.provider_availability pa
    CROSS JOIN norm n
    WHERE n.media_type IN ('ANIME', 'MANGA')
      AND n.country_code ~ '^[A-Z]{2}$'
      AND pa.media_type = n.media_type
      AND pa.media_id = p_media_id
      AND pa.country_code = n.country_code
  ),
  queue_row AS (
    SELECT
      q.status,
      q.last_refreshed_at,
      q.next_refresh_at
    FROM public.provider_availability_country_queue q
    CROSS JOIN norm n
    WHERE n.media_type IN ('ANIME', 'MANGA')
      AND n.country_code ~ '^[A-Z]{2}$'
      AND q.media_type = n.media_type
      AND q.media_id = p_media_id
      AND q.country_code = n.country_code
    ORDER BY q.updated_at DESC
    LIMIT 1
  )
  SELECT
    (rs.cnt > 0) AS has_rows,
    COALESCE(q.status, CASE WHEN rs.cnt > 0 THEN 'ok' ELSE 'pending' END) AS status,
    COALESCE(q.last_refreshed_at, rs.latest_seen_at) AS last_refreshed_at,
    q.next_refresh_at,
    CASE
      WHEN COALESCE(q.last_refreshed_at, rs.latest_seen_at) IS NULL THEN NULL
      ELSE GREATEST(0, floor(extract(epoch FROM (now() - COALESCE(q.last_refreshed_at, rs.latest_seen_at))) / 86400)::int)
    END AS stale_days
  FROM row_stats rs
  LEFT JOIN queue_row q ON true;
$$;

REVOKE ALL ON FUNCTION public.get_media_availability_status_v2(text, int, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_media_availability_status_v2(text, int, text) TO authenticated, service_role;

-- 6) Thundering-herd-fenced on-demand country refresh enqueue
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
AS $$
DECLARE
  v_uid uuid := auth.uid();
  mt text := upper(trim(COALESCE(p_media_type, '')));
  v_country text := NULLIF(upper(trim(COALESCE(p_country_code, ''))), '');
  v_reason text := COALESCE(NULLIF(trim(p_reason), ''), 'detail_open');
  v_has_fresh boolean := false;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('error', 'unauthenticated');
  END IF;

  IF mt NOT IN ('ANIME', 'MANGA') THEN
    RETURN jsonb_build_object('error', 'invalid_media_type');
  END IF;

  IF v_country IS NULL OR v_country !~ '^[A-Z]{2}$' THEN
    RETURN jsonb_build_object('error', 'invalid_country_code');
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
  WHERE provider_availability_country_queue.last_requested_at < now() - interval '10 minutes'
    AND provider_availability_country_queue.status <> 'in_progress';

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
$$;

REVOKE ALL ON FUNCTION public.enqueue_media_availability_refresh_v2(text, int, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.enqueue_media_availability_refresh_v2(text, int, text, text) TO authenticated, service_role;

-- 7) Exclusive lease claim & fenced completion for background worker (service_role only)
CREATE OR REPLACE FUNCTION public.claim_provider_availability_country_jobs(
  p_worker_id text,
  p_limit int DEFAULT 25,
  p_lease_seconds int DEFAULT 300
)
RETURNS TABLE(
  id bigint,
  media_type text,
  media_id int,
  country_code text,
  source_name text,
  request_reason text,
  retry_count int
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_worker text := NULLIF(trim(COALESCE(p_worker_id, '')), '');
  v_limit int := LEAST(GREATEST(COALESCE(p_limit, 25), 1), 100);
  v_lease_secs int := LEAST(GREATEST(COALESCE(p_lease_seconds, 300), 30), 1800);
BEGIN
  IF v_worker IS NULL THEN
    RETURN;
  END IF;

  RETURN QUERY
  WITH picked AS (
    SELECT q.id
    FROM public.provider_availability_country_queue q
    WHERE (
      q.status = 'pending' AND q.next_refresh_at <= now()
    ) OR (
      q.status = 'in_progress' AND q.lease_expires_at IS NOT NULL AND q.lease_expires_at < now()
    )
    ORDER BY
      CASE WHEN q.request_reason IN ('detail_open', 'user_tap') THEN 0 ELSE 1 END ASC,
      q.next_refresh_at ASC,
      q.last_requested_at DESC,
      q.id ASC
    FOR UPDATE SKIP LOCKED
    LIMIT v_limit
  ),
  claimed AS (
    UPDATE public.provider_availability_country_queue q
    SET
      status = 'in_progress',
      lease_owner = v_worker,
      lease_expires_at = now() + make_interval(secs => v_lease_secs),
      updated_at = now()
    FROM picked
    WHERE q.id = picked.id
    RETURNING
      q.id,
      q.media_type,
      q.media_id,
      q.country_code,
      q.source_name,
      q.request_reason,
      q.retry_count
  )
  SELECT
    c.id,
    c.media_type,
    c.media_id,
    c.country_code,
    c.source_name,
    c.request_reason,
    c.retry_count
  FROM claimed c;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_provider_availability_country_jobs(text, int, int) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_provider_availability_country_jobs(text, int, int) TO service_role;

CREATE OR REPLACE FUNCTION public.complete_provider_availability_country_job(
  p_media_type text,
  p_media_id int,
  p_country_code text,
  p_worker_id text,
  p_status text,
  p_next_refresh_days int DEFAULT 7,
  p_error text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  mt text := upper(trim(COALESCE(p_media_type, '')));
  v_country text := NULLIF(upper(trim(COALESCE(p_country_code, ''))), '');
  v_worker text := NULLIF(trim(COALESCE(p_worker_id, '')), '');
  v_status text := lower(trim(COALESCE(p_status, '')));
  v_days int := LEAST(GREATEST(COALESCE(p_next_refresh_days, 7), 1), 90);
BEGIN
  IF v_worker IS NULL THEN
    RETURN jsonb_build_object('error', 'missing_worker_id');
  END IF;

  IF v_status NOT IN ('ok', 'error', 'unresolved') THEN
    RETURN jsonb_build_object('error', 'invalid_status');
  END IF;

  UPDATE public.provider_availability_country_queue q
  SET
    status = v_status,
    last_refreshed_at = CASE WHEN v_status = 'error' THEN q.last_refreshed_at ELSE now() END,
    next_refresh_at = CASE
      WHEN v_status = 'error'
        THEN now() + make_interval(mins => LEAST(720, 5 * (2 ^ LEAST(q.retry_count, 7)))::int)
      ELSE now() + make_interval(days => v_days)
    END,
    retry_count = CASE WHEN v_status = 'error' THEN q.retry_count + 1 ELSE 0 END,
    lease_owner = NULL,
    lease_expires_at = NULL,
    last_error = CASE WHEN v_status = 'ok' THEN NULL ELSE p_error END,
    updated_at = now()
  WHERE q.media_type = mt
    AND q.media_id = p_media_id
    AND q.country_code = v_country
    AND q.source_name = 'licensed_provider'
    AND q.lease_owner = v_worker;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'reason', 'lease_mismatch_or_missing');
  END IF;

  RETURN jsonb_build_object('success', true, 'status', v_status);
END;
$$;

REVOKE ALL ON FUNCTION public.complete_provider_availability_country_job(text, int, text, text, text, int, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.complete_provider_availability_country_job(text, int, text, text, text, int, text) TO service_role;

-- 8) Seed country-scope rollout flag at 0%
INSERT INTO public.feature_flags (flag_name, enabled, rollout_percentage, target_markets, description)
VALUES ('streaming_availability_country_v3', true, 0, '{}', 'Country-scoped v3 provider availability RPCs, region preference, and queue')
ON CONFLICT (flag_name) DO NOTHING;

COMMIT;
