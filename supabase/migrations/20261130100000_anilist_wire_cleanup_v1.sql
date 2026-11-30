-- Wire-level AniList cleanup (2026-11-30).
-- Revokes SELECT on `updated_at_anilist` from anon/authenticated on `public.anime` and `public.manga`
-- and rebuilds the four Discover materialized views without `site_url` or `updated_at_anilist`.
-- Keeps `site_url` column-granted on base tables (`anime`, `manga`, `studios`) so existing TestFlight
-- builds (27-32) and server functions keep working without column-privilege failures; Build 33 stops
-- selecting `site_url` client-side. Keeps `anilist_id` and `updated_at_anilist` intact internally for
-- `service_role` importers and the Wikidata/ANN crosswalk.
begin;
set local search_path = public, extensions;
set local lock_timeout = '3s';
set local statement_timeout = '180s';

-- ---------------------------------------------------------------------------
-- 1. Rebuild the four Discover matviews without site_url or updated_at_anilist
-- ---------------------------------------------------------------------------
drop materialized view if exists public.mv_anime_trending;
drop materialized view if exists public.mv_anime_top_rated;
drop materialized view if exists public.mv_manga_trending;
drop materialized view if exists public.mv_manga_top_rated;

create materialized view public.mv_anime_trending as
select id,
    mal_id,
    kitsu_id,
    title_english,
    title_romaji,
    title_native,
    title_synonyms,
    cover_image_large,
    cover_image_medium,
    cover_image_color,
    banner_image,
    format,
    status,
    description,
    description_normalized,
    episodes,
    duration,
    total_duration,
    season,
    season_year,
    next_episode_number,
    next_airing_at,
    start_date_year,
    start_date_month,
    start_date_day,
    end_date_year,
    end_date_month,
    end_date_day,
    average_score,
    mean_score,
    popularity,
    trending,
    favourites,
    genres,
    source,
    country_of_origin,
    is_adult,
    age_rating,
    created_at,
    updated_at,
    last_synced_at
   from public.anime
  where ((trending is not null) and (trending > 0))
with data;

create materialized view public.mv_anime_top_rated as
select id,
    mal_id,
    kitsu_id,
    title_english,
    title_romaji,
    title_native,
    title_synonyms,
    cover_image_large,
    cover_image_medium,
    cover_image_color,
    banner_image,
    format,
    status,
    description,
    description_normalized,
    episodes,
    duration,
    total_duration,
    season,
    season_year,
    next_episode_number,
    next_airing_at,
    start_date_year,
    start_date_month,
    start_date_day,
    end_date_year,
    end_date_month,
    end_date_day,
    average_score,
    mean_score,
    popularity,
    trending,
    favourites,
    genres,
    source,
    country_of_origin,
    is_adult,
    age_rating,
    created_at,
    updated_at,
    last_synced_at
   from public.anime
  where ((average_score is not null) and (average_score >= 80))
with data;

create materialized view public.mv_manga_trending as
select id,
    mal_id,
    kitsu_id,
    title_english,
    title_romaji,
    title_native,
    title_synonyms,
    cover_image_large,
    cover_image_medium,
    cover_image_color,
    banner_image,
    format,
    status,
    description,
    description_normalized,
    chapters,
    volumes,
    next_chapter_number,
    next_chapter_at,
    start_date_year,
    start_date_month,
    start_date_day,
    end_date_year,
    end_date_month,
    end_date_day,
    average_score,
    mean_score,
    popularity,
    trending,
    favourites,
    genres,
    source,
    country_of_origin,
    is_adult,
    age_rating,
    created_at,
    updated_at,
    last_synced_at
   from public.manga
  where ((trending is not null) and (trending > 0))
with data;

create materialized view public.mv_manga_top_rated as
select id,
    mal_id,
    kitsu_id,
    title_english,
    title_romaji,
    title_native,
    title_synonyms,
    cover_image_large,
    cover_image_medium,
    cover_image_color,
    banner_image,
    format,
    status,
    description,
    description_normalized,
    chapters,
    volumes,
    next_chapter_number,
    next_chapter_at,
    start_date_year,
    start_date_month,
    start_date_day,
    end_date_year,
    end_date_month,
    end_date_day,
    average_score,
    mean_score,
    popularity,
    trending,
    favourites,
    genres,
    source,
    country_of_origin,
    is_adult,
    age_rating,
    created_at,
    updated_at,
    last_synced_at
   from public.manga
  where ((average_score is not null) and (average_score >= 80))
with data;

create unique index mv_anime_trending_id_uidx on public.mv_anime_trending (id);
create index idx_mv_anime_trending_trending on public.mv_anime_trending (trending desc);
create index idx_mv_anime_trending_cold_v1 on public.mv_anime_trending ((coalesce(trending,0)) desc,id desc) where coalesce(is_adult,false)=false and not ('Hentai'=any(coalesce(genres,'{}'::text[]))) and not ('Ecchi'=any(coalesce(genres,'{}'::text[]))) and coalesce(format,'') not in ('SPECIAL','MUSIC','TV_SHORT');
revoke all on public.mv_anime_trending from public, anon, authenticated;
grant select on public.mv_anime_trending to anon, authenticated, service_role;

create unique index mv_anime_top_rated_id_uidx on public.mv_anime_top_rated (id);
create index idx_mv_anime_top_rated_score on public.mv_anime_top_rated (average_score desc);
create index idx_mv_anime_score_cold_v1 on public.mv_anime_top_rated ((coalesce(average_score,0)) desc,id desc) where coalesce(is_adult,false)=false and not ('Hentai'=any(coalesce(genres,'{}'::text[]))) and not ('Ecchi'=any(coalesce(genres,'{}'::text[]))) and coalesce(format,'') not in ('SPECIAL','MUSIC','TV_SHORT');
revoke all on public.mv_anime_top_rated from public, anon, authenticated;
grant select on public.mv_anime_top_rated to anon, authenticated, service_role;

create unique index mv_manga_trending_id_uidx on public.mv_manga_trending (id);
create index idx_mv_manga_trending_trending on public.mv_manga_trending (trending desc);
create index idx_mv_manga_trending_cold_v1 on public.mv_manga_trending ((coalesce(trending,0)) desc,id desc) where coalesce(is_adult,false)=false and not ('Hentai'=any(coalesce(genres,'{}'::text[]))) and not ('Ecchi'=any(coalesce(genres,'{}'::text[])));
revoke all on public.mv_manga_trending from public, anon, authenticated;
grant select on public.mv_manga_trending to anon, authenticated, service_role;

create unique index mv_manga_top_rated_id_uidx on public.mv_manga_top_rated (id);
create index idx_mv_manga_top_rated_score on public.mv_manga_top_rated (average_score desc);
create index idx_mv_manga_score_cold_v1 on public.mv_manga_top_rated ((coalesce(average_score,0)) desc,id desc) where coalesce(is_adult,false)=false and not ('Hentai'=any(coalesce(genres,'{}'::text[]))) and not ('Ecchi'=any(coalesce(genres,'{}'::text[])));
revoke all on public.mv_manga_top_rated from public, anon, authenticated;
grant select on public.mv_manga_top_rated to anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Column-level SELECT on anime / manga excludes anilist_id and updated_at_anilist
-- ---------------------------------------------------------------------------
do $grants$
declare
  t text;
  v_cols text;
begin
  foreach t in array array['anime', 'manga'] loop
    if to_regclass('public.' || t) is null then
      continue;
    end if;
    select string_agg(format('%I', a.attname), ', ' order by a.attnum) into v_cols
    from pg_attribute a
    where a.attrelid = ('public.' || t)::regclass
      and a.attnum > 0
      and not a.attisdropped
      and a.attname not in ('anilist_id', 'updated_at_anilist');
    execute format('revoke select on table public.%I from public, anon, authenticated', t);
    execute format('grant select (%s) on table public.%I to anon, authenticated', v_cols, t);
  end loop;
end;
$grants$;

notify pgrst, 'reload schema';
commit;
