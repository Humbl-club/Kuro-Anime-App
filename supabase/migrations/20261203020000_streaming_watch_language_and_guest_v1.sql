-- ============================================================================
-- Streaming Watch Language Browse v2, RTL+ Service & Guest Watchboard Unlock
-- - Upserts active anime provider rtlplus (RTL+) in public.streaming_services
-- - Grants anon read EXECUTE on batch_provider_availability_for_media_v3
--   (Watchboard public availability lookup for signed-out guests)
-- - Creates additive public.browse_anime_page_v2 extending browse_anime_page
--   with optional p_watch_language / p_watch_country / p_watch_track filters
--   using indexed EXISTS over provider_availability + active streaming_services
-- ============================================================================

BEGIN;

INSERT INTO public.streaming_services (slug, display_name, media_types, site_patterns, priority, is_active)
VALUES ('rtlplus', 'RTL+', '{ANIME}', '{rtl+,rtlplus,plus.rtl.de}', 10, true)
ON CONFLICT (slug) DO UPDATE SET
  display_name = EXCLUDED.display_name,
  media_types = EXCLUDED.media_types,
  site_patterns = EXCLUDED.site_patterns,
  is_active = true;

GRANT EXECUTE ON FUNCTION public.batch_provider_availability_for_media_v3(text, text, text, text, boolean) TO anon;

CREATE OR REPLACE FUNCTION public.browse_anime_page_v2(
  p_genre text DEFAULT NULL::text,
  p_status text DEFAULT NULL::text,
  p_min_episodes integer DEFAULT NULL::integer,
  p_max_episodes integer DEFAULT NULL::integer,
  p_sort text DEFAULT 'popular'::text,
  p_cursor_int integer DEFAULT NULL::integer,
  p_cursor_ts timestamp with time zone DEFAULT NULL::timestamp with time zone,
  p_cursor_id integer DEFAULT NULL::integer,
  p_limit integer DEFAULT 60,
  p_min_year integer DEFAULT NULL::integer,
  p_max_year integer DEFAULT NULL::integer,
  p_format text DEFAULT NULL::text,
  p_watch_language text DEFAULT NULL::text,
  p_watch_country text DEFAULT NULL::text,
  p_watch_track text DEFAULT NULL::text
)
RETURNS TABLE(
  id integer,
  title_english text,
  title_romaji text,
  title_native text,
  cover_image_large text,
  cover_image_medium text,
  banner_image text,
  format text,
  status text,
  episode_count integer,
  season_year integer,
  start_date_year integer,
  average_score integer,
  popularity integer,
  trending integer,
  favourites integer,
  genres text[],
  created_at timestamp with time zone
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'extensions'
SET jit TO 'off'
AS $function$
DECLARE
  v_order text := CASE WHEN p_sort = 'newlyAdded' THEN 'b.created_at desc nulls last,b.id desc' ELSE 'b.sort_int desc,b.id desc' END;
  v_watch_lang text := NULLIF(lower(btrim(COALESCE(p_watch_language, ''))), '');
  v_watch_country text := NULLIF(upper(btrim(COALESCE(p_watch_country, ''))), '');
  v_watch_track text := NULLIF(lower(btrim(COALESCE(p_watch_track, ''))), '');
BEGIN
  IF v_watch_lang IS NOT NULL AND v_watch_lang !~ '^[a-z]{2}$' THEN
    RETURN;
  END IF;
  IF v_watch_country IS NOT NULL AND v_watch_country !~ '^[A-Z]{2}$' THEN
    RETURN;
  END IF;
  IF v_watch_track IS NOT NULL AND v_watch_track NOT IN ('any', 'dub', 'sub') THEN
    RETURN;
  END IF;

  RETURN QUERY EXECUTE replace($query$
  WITH base AS (
    SELECT
      a.id,
      a.title_english, a.title_romaji, a.title_native,
      a.cover_image_large, a.cover_image_medium, a.banner_image,
      a.format, a.status,
      a.episodes AS episode_count,
      a.season_year,
      a.start_date_year,
      a.average_score,
      a.popularity,
      a.trending,
      a.favourites,
      a.genres,
      a.created_at,
      CASE
        WHEN $5 = 'trending' THEN coalesce(a.trending, 0)
        WHEN $5 = 'topRated' THEN coalesce(a.average_score, 0)
        ELSE coalesce(a.popularity, 0)
      END AS sort_int
    FROM public.anime a
    WHERE (coalesce(a.is_adult, false) = false AND a.catalogue_visibility = 'visible')
      AND NOT ('Hentai' = ANY(coalesce(a.genres, '{}'::text[])))
      AND NOT ('Ecchi' = ANY(coalesce(a.genres, '{}'::text[])))
      AND (
        $1 IS NULL
        OR $1 = ''
        OR (
          CASE
            WHEN $1 LIKE 'tag:%' THEN EXISTS (
              SELECT 1
              FROM public.anime_tags at
              JOIN public.tags t ON t.id = at.tag_id
              WHERE at.anime_id = a.id
                AND lower(t.name) = lower(btrim(substr($1, 5)))
                AND coalesce(t.is_adult, false) = false
                AND t.retired_at IS NULL
                AND coalesce(t.is_general_spoiler, false) = false
                AND coalesce(t.is_media_spoiler, false) = false
            )
            ELSE a.genres @> ARRAY[$1]::text[]
          END
        )
      )
      AND ($2 IS NULL OR $2 = '' OR a.status = $2)
      AND ($3 IS NULL OR coalesce(a.episodes, 0) >= $3)
      AND ($4 IS NULL OR coalesce(a.episodes, 0) <= $4)
      AND (
        $10 IS NULL
        OR coalesce(a.season_year, a.start_date_year) >= $10
      )
      AND (
        $11 IS NULL
        OR coalesce(a.season_year, a.start_date_year) <= $11
      )
      AND (
        (
          $12 IS NULL
          OR $12 = ''
        )
        AND upper(coalesce(a.format, '')) NOT IN ('SPECIAL', 'MUSIC', 'TV_SHORT')
        OR upper(coalesce(a.format, '')) = upper($12)
      )
      AND (
        $13 IS NULL
        OR EXISTS (
          SELECT 1
          FROM public.provider_availability pa
          JOIN public.streaming_services ss
            ON ss.slug = pa.provider_slug
           AND ss.is_active = true
          WHERE pa.media_type = 'ANIME'
            AND pa.media_id = a.id
            AND pa.last_seen_at >= now() - interval '30 days'
            AND ($14 IS NULL OR pa.country_code = $14)
            AND (
              ($15 = 'dub' AND pa.audio_langs @> ARRAY[$13]::text[])
              OR ($15 = 'sub' AND pa.subtitle_langs @> ARRAY[$13]::text[])
              OR (($15 IS NULL OR $15 = 'any') AND (pa.audio_langs @> ARRAY[$13]::text[] OR pa.subtitle_langs @> ARRAY[$13]::text[]))
            )
        )
      )
  )
  SELECT
    b.id,
    b.title_english, b.title_romaji, b.title_native,
    b.cover_image_large, b.cover_image_medium, b.banner_image,
    b.format, b.status,
    b.episode_count,
    b.season_year,
    b.start_date_year,
    b.average_score,
    b.popularity,
    b.trending,
    b.favourites,
    b.genres,
    b.created_at
  FROM base b
  WHERE
    CASE
      WHEN $5 = 'newlyAdded' THEN
        (
          $7 IS NULL
          OR (b.created_at < $7)
          OR (b.created_at = $7 AND b.id < $8)
        )
      ELSE
        (
          $6 IS NULL
          OR (b.sort_int < $6)
          OR (b.sort_int = $6 AND b.id < $8)
        )
    END
  ORDER BY __KURO_ORDER__
  LIMIT greatest(1, least(coalesce($9, 60), 120));
  $query$, '__KURO_ORDER__', v_order)
  USING
    p_genre,
    p_status,
    p_min_episodes,
    p_max_episodes,
    coalesce(nullif(p_sort, ''), 'popular'),
    p_cursor_int,
    p_cursor_ts,
    p_cursor_id,
    p_limit,
    p_min_year,
    p_max_year,
    p_format,
    v_watch_lang,
    v_watch_country,
    v_watch_track;
END;
$function$;

REVOKE ALL ON FUNCTION public.browse_anime_page_v2(text, text, integer, integer, text, integer, timestamp with time zone, integer, integer, integer, integer, text, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.browse_anime_page_v2(text, text, integer, integer, text, integer, timestamp with time zone, integer, integer, integer, integer, text, text, text, text) TO anon, authenticated, service_role;

COMMIT;
