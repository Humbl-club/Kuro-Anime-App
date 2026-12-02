-- ============================================================================
-- Streaming Availability Rollout (100%) + Set-Based Top-Anime Backfill RPC
-- - get_top_anime_availability_candidates(p_limit, p_stale_days):
--   service_role-only helper ordering non-adult popular anime with Wikidata
--   TMDB IDs (P4983/P4947) that do not yet have fresh movie_of_the_night
--   availability rows or recent (<14d) unresolved source_map entries.
-- - Promotes streaming_availability_v1 and streaming_availability_country_v3
--   feature flags to 100% global rollout.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.get_top_anime_availability_candidates(
  p_limit int DEFAULT 50,
  p_stale_days int DEFAULT 30
)
RETURNS TABLE(
  id int,
  title_english text,
  title_romaji text,
  title_native text,
  format text,
  season_year int,
  start_date_year int,
  wikidata_payload jsonb
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
  SELECT
    a.id,
    a.title_english,
    a.title_romaji,
    a.title_native,
    a.format,
    a.season_year,
    a.start_date_year,
    csr.payload AS wikidata_payload
  FROM public.anime a
  JOIN public.catalogue_id_links cil
    ON cil.kind = 'anime'
   AND cil.kuro_id = a.id
   AND cil.source = 'wikidata'
   AND cil.status = 'accepted'
  JOIN public.catalogue_source_records csr
    ON csr.source = 'wikidata'
   AND csr.medium = 'anime'
   AND csr.source_key = cil.source_key
  WHERE COALESCE(a.is_adult, false) = false
    AND (
      jsonb_typeof(csr.payload->'props'->'P4983') IN ('array', 'string')
      OR jsonb_typeof(csr.payload->'props'->'P4947') IN ('array', 'string')
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.provider_availability pa
      WHERE pa.media_type = 'ANIME'
        AND pa.media_id = a.id
        AND pa.source_name = 'movie_of_the_night'
        AND pa.last_seen_at >= now() - make_interval(days => GREATEST(COALESCE(p_stale_days, 30), 1))
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.provider_source_map psm
      WHERE psm.media_type = 'ANIME'
        AND psm.media_id = a.id
        AND psm.source_name = 'movie_of_the_night'
        AND (
          (psm.status = 'unresolved' AND psm.updated_at >= now() - interval '14 days')
          OR (psm.status = 'active' AND psm.last_verified_at >= now() - make_interval(days => GREATEST(COALESCE(p_stale_days, 30), 1)))
        )
    )
  ORDER BY a.popularity DESC NULLS LAST, a.favourites DESC NULLS LAST, a.id ASC
  LIMIT LEAST(GREATEST(COALESCE(p_limit, 50), 1), 100);
$$;

REVOKE ALL ON FUNCTION public.get_top_anime_availability_candidates(int, int) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_top_anime_availability_candidates(int, int) TO service_role;

UPDATE public.feature_flags
SET
  enabled = true,
  rollout_percentage = 100,
  target_markets = ARRAY['*']::text[]
WHERE flag_name IN (
  'streaming_availability_v1',
  'streaming_availability_country_v3'
);

COMMIT;
