-- Phase 2 Wave B5 (M1): Public Discover Snapshot builder, discover_mood_v1 realm visibility + JIT off,
-- and guarded `SET jit = off` on hot read RPCs.
-- STATUS: PREPARED, NOT APPLIED TO PRODUCTION. Deployment requires explicit owner authorization.
-- Applied migrations remain immutable. Safe and read-only (`build_discover_public_snapshot_v1` performs zero writes).

begin;
set local lock_timeout = '3s';
set local search_path = public, extensions;

create or replace function public.build_discover_public_snapshot_v1(
  p_limit integer default 30,
  p_hours integer default 24
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
set jit = off
as $function$
declare
  v_payload jsonb;
begin
  with params as (
    select
      greatest(1, least(coalesce(p_limit, 30), 60))::int as lim,
      greatest(1, least(coalesce(p_hours, 24), 168))::int as hrs,
      public.current_season_name(now()) as season,
      extract(year from now())::int as year,
      (date_trunc('day', now() at time zone 'Europe/Berlin') at time zone 'Europe/Berlin') as berlin_day_start,
      ((date_trunc('day', now() at time zone 'Europe/Berlin') + interval '1 day') at time zone 'Europe/Berlin') as berlin_day_end
  ),
  curated_gateway_anime as (
    select
      a.id,
      a.title_english, a.title_romaji, a.title_native,
      a.cover_image_large, a.cover_image_medium, a.banner_image,
      a.format, a.status,
      a.episodes as episode_count,
      a.season_year,
      a.start_date_year,
      a.average_score,
      a.popularity,
      a.trending,
      a.favourites,
      a.genres,
      i.rank as r
    from public.curated_rail_items i
    join public.anime a on a.anilist_id = i.anilist_id
    where i.rail_id = 'gateway_anime'
      and i.media_type = 'ANIME'
      and (coalesce(a.is_adult, false) = false and a.catalogue_visibility = 'visible')
      and not ('Hentai' = any(coalesce(a.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(a.genres, '{}'::text[])))
      and coalesce(a.format, '') not in ('SPECIAL', 'MUSIC', 'TV_SHORT')
    order by i.rank asc
    limit (select lim from params)
  ),
  anime_essentials_fallback as (
    select
      a.id,
      a.title_english, a.title_romaji, a.title_native,
      a.cover_image_large, a.cover_image_medium, a.banner_image,
      a.format, a.status,
      a.episodes as episode_count,
      a.season_year,
      a.start_date_year,
      a.average_score,
      a.popularity,
      a.trending,
      a.favourites,
      a.genres,
      999999 as r
    from public.anime a, params p
    where (coalesce(a.is_adult, false) = false and a.catalogue_visibility = 'visible')
      and not ('Hentai' = any(coalesce(a.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(a.genres, '{}'::text[])))
      and coalesce(a.format, '') not in ('SPECIAL', 'MUSIC', 'TV_SHORT')
      and coalesce(a.average_score, 0) >= 85
    order by coalesce(a.favourites, 0) desc, coalesce(a.average_score, 0) desc, coalesce(a.popularity, 0) desc, a.id desc
    limit (select lim from params)
  ),
  anime_essentials as (
    select
      x.id,
      x.title_english, x.title_romaji, x.title_native,
      x.cover_image_large, x.cover_image_medium, x.banner_image,
      x.format, x.status,
      x.episode_count,
      x.season_year,
      x.start_date_year,
      x.average_score,
      x.popularity,
      x.trending,
      x.favourites,
      x.genres
    from (
      select * from curated_gateway_anime
      union all
      select * from anime_essentials_fallback
      where not exists (select 1 from curated_gateway_anime)
    ) x
    order by x.r asc, x.id desc
    limit (select lim from params)
  ),
  curated_classics_anime as (
    select
      a.id,
      a.title_english, a.title_romaji, a.title_native,
      a.cover_image_large, a.cover_image_medium, a.banner_image,
      a.format, a.status,
      a.episodes as episode_count,
      a.season_year,
      a.start_date_year,
      a.average_score,
      a.popularity,
      a.trending,
      a.favourites,
      a.genres,
      i.rank as r
    from public.curated_rail_items i
    join public.anime a on a.anilist_id = i.anilist_id
    where i.rail_id = 'classics_anime'
      and i.media_type = 'ANIME'
      and (coalesce(a.is_adult, false) = false and a.catalogue_visibility = 'visible')
      and not ('Hentai' = any(coalesce(a.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(a.genres, '{}'::text[])))
      and coalesce(a.format, '') not in ('SPECIAL', 'MUSIC', 'TV_SHORT')
    order by i.rank asc
    limit (select lim from params)
  ),
  anime_classics_fallback as (
    select
      a.id,
      a.title_english, a.title_romaji, a.title_native,
      a.cover_image_large, a.cover_image_medium, a.banner_image,
      a.format, a.status,
      a.episodes as episode_count,
      a.season_year,
      a.start_date_year,
      a.average_score,
      a.popularity,
      a.trending,
      a.favourites,
      a.genres,
      999999 as r
    from public.anime a, params p
    where (coalesce(a.is_adult, false) = false and a.catalogue_visibility = 'visible')
      and not ('Hentai' = any(coalesce(a.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(a.genres, '{}'::text[])))
      and coalesce(a.format, '') not in ('SPECIAL', 'MUSIC', 'TV_SHORT')
      and coalesce(a.season_year, a.start_date_year, 9999) < 2015
      and coalesce(a.average_score, 0) >= 80
    order by coalesce(a.average_score, 0) desc, coalesce(a.popularity, 0) desc, a.id desc
    limit (select lim from params)
  ),
  anime_classics as (
    select
      x.id,
      x.title_english, x.title_romaji, x.title_native,
      x.cover_image_large, x.cover_image_medium, x.banner_image,
      x.format, x.status,
      x.episode_count,
      x.season_year,
      x.start_date_year,
      x.average_score,
      x.popularity,
      x.trending,
      x.favourites,
      x.genres
    from (
      select * from curated_classics_anime
      union all
      select * from anime_classics_fallback
      where not exists (select 1 from curated_classics_anime)
    ) x
    order by x.r asc, x.id desc
    limit (select lim from params)
  ),
  anime_trending as (
    select
      a.id,
      a.title_english, a.title_romaji, a.title_native,
      a.cover_image_large, a.cover_image_medium, a.banner_image,
      a.format, a.status,
      a.episodes as episode_count,
      a.season_year,
      a.start_date_year,
      a.average_score,
      a.popularity,
      a.trending,
      a.favourites,
      a.genres
    from public.mv_anime_trending a, params p
    where (coalesce(a.is_adult, false) = false and public.catalogue_anime_visible(a.id))
      and not ('Hentai' = any(coalesce(a.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(a.genres, '{}'::text[])))
      and coalesce(a.format, '') not in ('SPECIAL', 'MUSIC', 'TV_SHORT')
    order by coalesce(a.trending, 0) desc, a.id desc
    limit (select lim from params)
  ),
  anime_top_rated as (
    select
      a.id,
      a.title_english, a.title_romaji, a.title_native,
      a.cover_image_large, a.cover_image_medium, a.banner_image,
      a.format, a.status,
      a.episodes as episode_count,
      a.season_year,
      a.start_date_year,
      a.average_score,
      a.popularity,
      a.trending,
      a.favourites,
      a.genres
    from public.mv_anime_top_rated a, params p
    where (coalesce(a.is_adult, false) = false and public.catalogue_anime_visible(a.id))
      and not ('Hentai' = any(coalesce(a.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(a.genres, '{}'::text[])))
      and coalesce(a.format, '') not in ('SPECIAL', 'MUSIC', 'TV_SHORT')
      and coalesce(a.average_score, 0) >= 80
    order by coalesce(a.average_score, 0) desc, a.id desc
    limit (select lim from params)
  ),
  anime_newly_added as (
    select
      a.id,
      a.title_english, a.title_romaji, a.title_native,
      a.cover_image_large, a.cover_image_medium, a.banner_image,
      a.format, a.status,
      a.episodes as episode_count,
      a.season_year,
      a.start_date_year,
      a.average_score,
      a.popularity,
      a.trending,
      a.favourites,
      a.genres
    from public.anime a, params p
    where (coalesce(a.is_adult, false) = false and a.catalogue_visibility = 'visible')
      and not ('Hentai' = any(coalesce(a.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(a.genres, '{}'::text[])))
      and coalesce(a.format, '') not in ('SPECIAL', 'MUSIC', 'TV_SHORT')
    order by a.created_at desc nulls last, a.id desc
    limit (select lim from params)
  ),
  anime_airing_today as (
    select
      a.id,
      a.title_english, a.title_romaji, a.title_native,
      a.cover_image_large, a.cover_image_medium, a.banner_image,
      a.format, a.status,
      a.episodes as episode_count,
      a.season_year,
      a.start_date_year,
      a.average_score,
      a.popularity,
      a.trending,
      a.favourites,
      a.genres
    from public.anime a, params p
    where a.status = 'RELEASING'
      and a.next_airing_at is not null
      and a.next_airing_at >= p.berlin_day_start
      and a.next_airing_at < p.berlin_day_end
      and (coalesce(a.is_adult, false) = false and a.catalogue_visibility = 'visible')
      and not ('Hentai' = any(coalesce(a.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(a.genres, '{}'::text[])))
      and coalesce(a.format, '') not in ('SPECIAL', 'MUSIC', 'TV_SHORT')
    order by
      coalesce(a.popularity, 0) desc,
      coalesce(a.average_score, 0) desc,
      coalesce(a.favourites, 0) desc,
      a.next_airing_at asc,
      a.id desc
    limit (select lim from params)
  ),
  anime_current_season as (
    select
      a.id,
      a.title_english, a.title_romaji, a.title_native,
      a.cover_image_large, a.cover_image_medium, a.banner_image,
      a.format, a.status,
      a.episodes as episode_count,
      a.season_year,
      a.start_date_year,
      a.average_score,
      a.popularity,
      a.trending,
      a.favourites,
      a.genres
    from public.anime a, params p
    where a.season = (select season from params)
      and a.season_year = (select year from params)
      and (coalesce(a.is_adult, false) = false and a.catalogue_visibility = 'visible')
      and not ('Hentai' = any(coalesce(a.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(a.genres, '{}'::text[])))
      and coalesce(a.format, '') not in ('SPECIAL', 'MUSIC', 'TV_SHORT')
    order by coalesce(a.popularity, 0) desc, a.id desc
    limit (select lim from params)
  ),
  curated_gateway_manga as (
    select
      m.id,
      m.title_english, m.title_romaji, m.title_native,
      m.cover_image_large, m.cover_image_medium,
      m.format, m.status,
      m.chapters as chapter_count,
      m.start_date_year,
      m.average_score,
      m.popularity,
      m.trending,
      m.favourites,
      m.genres,
      i.rank as r
    from public.curated_rail_items i
    join public.manga m on m.anilist_id = i.anilist_id
    where i.rail_id = 'gateway_manga'
      and i.media_type = 'MANGA'
      and (coalesce(m.is_adult, false) = false and m.catalogue_visibility = 'visible')
      and not ('Hentai' = any(coalesce(m.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(m.genres, '{}'::text[])))
    order by i.rank asc
    limit (select lim from params)
  ),
  manga_essentials_fallback as (
    select
      m.id,
      m.title_english, m.title_romaji, m.title_native,
      m.cover_image_large, m.cover_image_medium,
      m.format, m.status,
      m.chapters as chapter_count,
      m.start_date_year,
      m.average_score,
      m.popularity,
      m.trending,
      m.favourites,
      m.genres,
      999999 as r
    from public.manga m, params p
    where (coalesce(m.is_adult, false) = false and m.catalogue_visibility = 'visible')
      and not ('Hentai' = any(coalesce(m.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(m.genres, '{}'::text[])))
      and coalesce(m.average_score, 0) >= 85
    order by coalesce(m.favourites, 0) desc, coalesce(m.average_score, 0) desc, coalesce(m.popularity, 0) desc, m.id desc
    limit (select lim from params)
  ),
  manga_essentials as (
    select
      x.id,
      x.title_english, x.title_romaji, x.title_native,
      x.cover_image_large, x.cover_image_medium,
      x.format, x.status,
      x.chapter_count,
      x.start_date_year,
      x.average_score,
      x.popularity,
      x.trending,
      x.favourites,
      x.genres
    from (
      select * from curated_gateway_manga
      union all
      select * from manga_essentials_fallback
      where not exists (select 1 from curated_gateway_manga)
    ) x
    order by x.r asc, x.id desc
    limit (select lim from params)
  ),
  curated_classics_manga as (
    select
      m.id,
      m.title_english, m.title_romaji, m.title_native,
      m.cover_image_large, m.cover_image_medium,
      m.format, m.status,
      m.chapters as chapter_count,
      m.start_date_year,
      m.average_score,
      m.popularity,
      m.trending,
      m.favourites,
      m.genres,
      i.rank as r
    from public.curated_rail_items i
    join public.manga m on m.anilist_id = i.anilist_id
    where i.rail_id = 'classics_manga'
      and i.media_type = 'MANGA'
      and (coalesce(m.is_adult, false) = false and m.catalogue_visibility = 'visible')
      and not ('Hentai' = any(coalesce(m.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(m.genres, '{}'::text[])))
    order by i.rank asc
    limit (select lim from params)
  ),
  manga_classics_fallback as (
    select
      m.id,
      m.title_english, m.title_romaji, m.title_native,
      m.cover_image_large, m.cover_image_medium,
      m.format, m.status,
      m.chapters as chapter_count,
      m.start_date_year,
      m.average_score,
      m.popularity,
      m.trending,
      m.favourites,
      m.genres,
      999999 as r
    from public.manga m, params p
    where (coalesce(m.is_adult, false) = false and m.catalogue_visibility = 'visible')
      and not ('Hentai' = any(coalesce(m.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(m.genres, '{}'::text[])))
      and coalesce(m.start_date_year, 9999) < 2015
      and coalesce(m.average_score, 0) >= 80
    order by coalesce(m.average_score, 0) desc, coalesce(m.popularity, 0) desc, m.id desc
    limit (select lim from params)
  ),
  manga_classics as (
    select
      x.id,
      x.title_english, x.title_romaji, x.title_native,
      x.cover_image_large, x.cover_image_medium,
      x.format, x.status,
      x.chapter_count,
      x.start_date_year,
      x.average_score,
      x.popularity,
      x.trending,
      x.favourites,
      x.genres
    from (
      select * from curated_classics_manga
      union all
      select * from manga_classics_fallback
      where not exists (select 1 from curated_classics_manga)
    ) x
    order by x.r asc, x.id desc
    limit (select lim from params)
  ),
  manga_trending as (
    select
      m.id,
      m.title_english, m.title_romaji, m.title_native,
      m.cover_image_large, m.cover_image_medium,
      m.format, m.status,
      m.chapters as chapter_count,
      m.start_date_year,
      m.average_score,
      m.popularity,
      m.trending,
      m.favourites,
      m.genres
    from public.mv_manga_trending m, params p
    where (coalesce(m.is_adult, false) = false and public.catalogue_manga_visible(m.id))
      and not ('Hentai' = any(coalesce(m.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(m.genres, '{}'::text[])))
    order by coalesce(m.trending, 0) desc, m.id desc
    limit (select lim from params)
  ),
  manga_top_rated as (
    select
      m.id,
      m.title_english, m.title_romaji, m.title_native,
      m.cover_image_large, m.cover_image_medium,
      m.format, m.status,
      m.chapters as chapter_count,
      m.start_date_year,
      m.average_score,
      m.popularity,
      m.trending,
      m.favourites,
      m.genres
    from public.mv_manga_top_rated m, params p
    where (coalesce(m.is_adult, false) = false and public.catalogue_manga_visible(m.id))
      and not ('Hentai' = any(coalesce(m.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(m.genres, '{}'::text[])))
      and coalesce(m.average_score, 0) >= 80
    order by coalesce(m.average_score, 0) desc, m.id desc
    limit (select lim from params)
  ),
  manga_newly_added as (
    select
      m.id,
      m.title_english, m.title_romaji, m.title_native,
      m.cover_image_large, m.cover_image_medium,
      m.format, m.status,
      m.chapters as chapter_count,
      m.start_date_year,
      m.average_score,
      m.popularity,
      m.trending,
      m.favourites,
      m.genres
    from public.manga m, params p
    where (coalesce(m.is_adult, false) = false and m.catalogue_visibility = 'visible')
      and not ('Hentai' = any(coalesce(m.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(m.genres, '{}'::text[])))
    order by m.created_at desc nulls last, m.id desc
    limit (select lim from params)
  )
  select jsonb_build_object(
    'schema_version', 1,
    'generated_at', now(),
    'rail_day', to_char((now() at time zone 'Europe/Berlin')::date, 'YYYY-MM-DD'),
    'anime', jsonb_build_object(
      'essentials', coalesce((select jsonb_agg(to_jsonb(anime_essentials)) from anime_essentials), '[]'::jsonb),
      'classics', coalesce((select jsonb_agg(to_jsonb(anime_classics)) from anime_classics), '[]'::jsonb),
      'new_to_you', '[]'::jsonb,
      'trending', coalesce((select jsonb_agg(to_jsonb(anime_trending)) from anime_trending), '[]'::jsonb),
      'top_rated', coalesce((select jsonb_agg(to_jsonb(anime_top_rated)) from anime_top_rated), '[]'::jsonb),
      'newly_added', coalesce((select jsonb_agg(to_jsonb(anime_newly_added)) from anime_newly_added), '[]'::jsonb),
      'airing_today', coalesce((select jsonb_agg(to_jsonb(anime_airing_today)) from anime_airing_today), '[]'::jsonb),
      'current_season', coalesce((select jsonb_agg(to_jsonb(anime_current_season)) from anime_current_season), '[]'::jsonb)
    ),
    'manga', jsonb_build_object(
      'essentials', coalesce((select jsonb_agg(to_jsonb(manga_essentials)) from manga_essentials), '[]'::jsonb),
      'classics', coalesce((select jsonb_agg(to_jsonb(manga_classics)) from manga_classics), '[]'::jsonb),
      'new_to_you', '[]'::jsonb,
      'trending', coalesce((select jsonb_agg(to_jsonb(manga_trending)) from manga_trending), '[]'::jsonb),
      'top_rated', coalesce((select jsonb_agg(to_jsonb(manga_top_rated)) from manga_top_rated), '[]'::jsonb),
      'newly_added', coalesce((select jsonb_agg(to_jsonb(manga_newly_added)) from manga_newly_added), '[]'::jsonb)
    )
  )
  into v_payload;

  return v_payload;
end;
$function$;

revoke all on function public.build_discover_public_snapshot_v1(integer, integer) from public, anon, authenticated;
grant execute on function public.build_discover_public_snapshot_v1(integer, integer) to service_role;

-- Restate discover_mood_v1 with `set jit = off` and `catalogue_visibility = 'visible'` inside v_realms branch.
create or replace function public.discover_mood_v1(
  p_mood text,
  p_media_type text default 'ANIME',
  p_limit integer default 24,
  p_offset integer default 0
)
returns table (
  media_type text, rank integer, id integer,
  title_english text, title_romaji text, title_native text,
  cover_image_large text, cover_image_medium text, banner_image text,
  format text, status text, episode_count integer, chapter_count integer, volumes integer,
  season_year integer, start_date_year integer,
  average_score integer, popularity integer, trending integer, favourites integer,
  genres text[], created_at timestamptz,
  franchise_id integer, list_status text,
  reason_media_id integer, reason_title text
)
language plpgsql
stable
security definer
set search_path = public, extensions
set jit = off
as $$
#variable_conflict use_column
declare
  v_uid uuid := auth.uid();
  v_uid_text text := auth.uid()::text;
  v_type text := upper(btrim(coalesce(p_media_type, '')));
  v_mood text := lower(btrim(coalesce(p_mood, '')));
  v_limit integer := least(60, greatest(1, coalesce(p_limit, 24)));
  v_offset integer := least(440, greatest(0, coalesce(p_offset, 0)));
  v_pool integer;
  v_pool_cap constant integer := 4000;
  v_got integer;
  v_distinct integer;
  v_threshold real := 0.25;
  v_cozy text[] := array['slice-of-life-iyashikei', 'food-craft', 'family-generations'];
  v_not_cozy text[] := array['horror-dread', 'tragedy-tearjerker', 'psychological-thriller'];
  v_intense text[] := array['psychological-thriller', 'horror-dread', 'dark-fantasy', 'war-military',
                            'crime-underworld', 'mind-game-strategy'];
  v_realms boolean := to_regclass('public.media_realm_membership') is not null;
  v_seed integer;
  v_seed_title text;
  v_ids integer[];
begin
  if v_type not in ('ANIME', 'MANGA') then
    raise exception 'INVALID_MEDIUM: p_media_type must be ANIME or MANGA';
  end if;
  if v_mood not in ('short', 'cozy', 'intense', 'like_last_loved') then
    raise exception 'INVALID_MOOD: p_mood must be short, cozy, intense or like_last_loved';
  end if;
  v_pool := least(v_pool_cap, (v_offset + v_limit) * 2 + 40);

  if v_mood = 'like_last_loved' then
    if v_uid is null then
      return;
    end if;
    if v_type = 'ANIME' then
      select ul.anime_id into v_seed
      from public.anime_user_lists ul
      where ul.user_id = v_uid_text and ul.list_type = 'COMPLETED'
      order by (coalesce(ul.rating, 0) >= 8) desc, ul.updated_at desc, ul.anime_id desc
      limit 1;
    else
      select ul.manga_id into v_seed
      from public.manga_user_lists ul
      where ul.user_id = v_uid_text and ul.list_type = 'COMPLETED'
      order by (coalesce(ul.rating, 0) >= 8) desc, ul.updated_at desc, ul.manga_id desc
      limit 1;
    end if;
    if v_seed is null then
      select e.media_id into v_seed
      from public.taste_signal_events e
      where e.user_id = v_uid and e.media_type = v_type and e.event_type = 'deck_love'
      order by e.created_at desc, e.id desc
      limit 1;
    end if;
    if v_seed is null then
      return;
    end if;
    if v_type = 'ANIME' then
      select coalesce(a.title_english, a.title_romaji, a.title_native) into v_seed_title
      from public.anime a where a.id = v_seed;
    else
      select coalesce(m.title_english, m.title_romaji, m.title_native) into v_seed_title
      from public.manga m where m.id = v_seed;
    end if;
    select array_agg(r.media_id order by r.ord) into v_ids
    from public.recommend_ids_similar_to_seeds(v_type, array[v_seed], 60, false)
         with ordinality as r(media_id, overlap_count, score, ord)
    where r.media_id <> v_seed;

    return query
    select * from public._discover_page_v1(
      v_uid, v_type, coalesce(v_ids, '{}'::integer[]), true, v_limit, v_offset, v_seed, v_seed_title
    );
    return;
  end if;

  loop
    if v_mood = 'short' then
      if v_type = 'ANIME' then
        select array_agg(s.aid order by s.pop desc, s.aid desc) into v_ids
        from (
          select a.id as aid, coalesce(a.popularity, 0) as pop
          from public.anime a
          where (coalesce(a.is_adult, false) = false and a.catalogue_visibility = 'visible')
            and not (coalesce(a.genres, '{}'::text[]) && array['Hentai', 'Ecchi'])
            and nullif(btrim(coalesce(a.cover_image_large, a.cover_image_medium, '')), '') is not null
            and coalesce(a.average_score, 0) >= 70
            and ((upper(coalesce(a.format, '')) in ('TV', 'ONA', 'OVA') and a.status = 'FINISHED'
                  and a.episodes between 1 and 13)
                 or (upper(coalesce(a.format, '')) = 'MOVIE' and a.duration between 1 and 25))
            and (v_uid is null or not exists (
                  select 1 from public.taste_signal_events e
                  where e.user_id = v_uid and e.media_type = 'ANIME' and e.media_id = a.id
                    and e.event_type in ('deck_skip', 'deck_known')
                    and e.created_at > now() - interval '365 days'))
            and (v_uid is null or not exists (
                  select 1 from public.anime_user_lists ul
                  where ul.user_id = v_uid_text and ul.anime_id = a.id))
          order by pop desc, aid desc
          limit v_pool
        ) s;
      else
        select array_agg(s.mid order by s.pop desc, s.mid desc) into v_ids
        from (
          select m.id as mid, coalesce(m.popularity, 0) as pop
          from public.manga m
          where (coalesce(m.is_adult, false) = false and m.catalogue_visibility = 'visible')
            and not (coalesce(m.genres, '{}'::text[]) && array['Hentai', 'Ecchi'])
            and nullif(btrim(coalesce(m.cover_image_large, m.cover_image_medium, '')), '') is not null
            and coalesce(m.average_score, 0) >= 70
            and m.status = 'FINISHED'
            and (m.chapters between 1 and 50 or (m.chapters is null and m.volumes between 1 and 5))
            and (v_uid is null or not exists (
                  select 1 from public.taste_signal_events e
                  where e.user_id = v_uid and e.media_type = 'MANGA' and e.media_id = m.id
                    and e.event_type in ('deck_skip', 'deck_known')
                    and e.created_at > now() - interval '365 days'))
            and (v_uid is null or not exists (
                  select 1 from public.manga_user_lists ul
                  where ul.user_id = v_uid_text and ul.manga_id = m.id))
          order by pop desc, mid desc
          limit v_pool
        ) s;
      end if;
    elsif v_realms then
      execute $q$
        with cand as (
          select r.media_id as mid, sum(r.weight)::real as w
          from public.media_realm_membership r
          where r.media_type = $1 and r.realm = any($2) and r.weight >= $4
          group by r.media_id
        ), excl as (
          select distinct x.media_id as mid
          from public.media_realm_membership x
          where x.media_type = $1 and x.realm = any($3) and x.weight >= $4
        )
        select array_agg(s.mid order by s.w desc, s.pop desc, s.mid desc)
        from (
          select c.mid, c.w, coalesce(t.pop, 0) as pop
          from cand c
          join (
            select a.id, a.popularity as pop, a.average_score as sc, a.genres as g, a.is_adult as adult, a.format as f,
                   coalesce(a.cover_image_large, a.cover_image_medium, '') as cover
            from public.anime a
            where $1 = 'ANIME'
              and a.catalogue_visibility = 'visible'
            union all
            select m.id, m.popularity, m.average_score, m.genres, m.is_adult, m.format,
                   coalesce(m.cover_image_large, m.cover_image_medium, '')
            from public.manga m
            where $1 = 'MANGA'
              and m.catalogue_visibility = 'visible'
          ) t on t.id = c.mid
          where coalesce(t.adult, false) = false
            and not (coalesce(t.g, '{}'::text[]) && array['Hentai', 'Ecchi'])
            and nullif(btrim(t.cover), '') is not null
            and coalesce(t.sc, 0) >= 65
            and ($1 = 'MANGA' or upper(coalesce(t.f, '')) not in ('SPECIAL', 'MUSIC', 'TV_SHORT'))
            and ($5 = false or not ('Horror' = any(coalesce(t.g, '{}'::text[]))))
            and not exists (select 1 from excl e where e.mid = c.mid)
            and ($7::uuid is null or not exists (
                  select 1 from public.taste_signal_events e
                  where e.user_id = $7 and e.media_type = $1 and e.media_id = c.mid
                    and e.event_type in ('deck_skip', 'deck_known')
                    and e.created_at > now() - interval '365 days'))
            and ($7::uuid is null or not exists (
                  select 1 from public.anime_user_lists ul
                  where $1 = 'ANIME' and ul.user_id = $7::text and ul.anime_id = c.mid))
            and ($7::uuid is null or not exists (
                  select 1 from public.manga_user_lists ul
                  where $1 = 'MANGA' and ul.user_id = $7::text and ul.manga_id = c.mid))
          order by 2 desc, 3 desc, 1 desc
          limit $6
        ) s
      $q$ into v_ids
      using v_type,
            case when v_mood = 'cozy' then v_cozy else v_intense end,
            case when v_mood = 'cozy' then v_not_cozy else array[]::text[] end,
            v_threshold, v_mood = 'cozy', v_pool, v_uid;
    elsif v_type = 'ANIME' then
      select array_agg(s.aid order by s.pop desc, s.aid desc) into v_ids
      from (
        select a.id as aid, coalesce(a.popularity, 0) as pop
        from public.anime a
        where (coalesce(a.is_adult, false) = false and a.catalogue_visibility = 'visible')
          and not (coalesce(a.genres, '{}'::text[]) && array['Hentai', 'Ecchi'])
          and nullif(btrim(coalesce(a.cover_image_large, a.cover_image_medium, '')), '') is not null
          and coalesce(a.average_score, 0) >= 65
          and upper(coalesce(a.format, '')) not in ('SPECIAL', 'MUSIC', 'TV_SHORT')
          and case when v_mood = 'cozy'
                   then 'Slice of Life' = any(coalesce(a.genres, '{}'::text[]))
                        and not (coalesce(a.genres, '{}'::text[]) && array['Horror', 'Thriller', 'Psychological'])
                   else coalesce(a.genres, '{}'::text[]) && array['Thriller', 'Horror', 'Psychological'] end
          and (v_uid is null or not exists (
                select 1 from public.taste_signal_events e
                where e.user_id = v_uid and e.media_type = 'ANIME' and e.media_id = a.id
                  and e.event_type in ('deck_skip', 'deck_known')
                  and e.created_at > now() - interval '365 days'))
          and (v_uid is null or not exists (
                select 1 from public.anime_user_lists ul
                where ul.user_id = v_uid_text and ul.anime_id = a.id))
        order by pop desc, aid desc
        limit v_pool
      ) s;
    else
      select array_agg(s.mid order by s.pop desc, s.mid desc) into v_ids
      from (
        select m.id as mid, coalesce(m.popularity, 0) as pop
        from public.manga m
        where (coalesce(m.is_adult, false) = false and m.catalogue_visibility = 'visible')
          and not (coalesce(m.genres, '{}'::text[]) && array['Hentai', 'Ecchi'])
          and nullif(btrim(coalesce(m.cover_image_large, m.cover_image_medium, '')), '') is not null
          and coalesce(m.average_score, 0) >= 65
          and case when v_mood = 'cozy'
                   then 'Slice of Life' = any(coalesce(m.genres, '{}'::text[]))
                        and not (coalesce(m.genres, '{}'::text[]) && array['Horror', 'Thriller', 'Psychological'])
                   else coalesce(m.genres, '{}'::text[]) && array['Thriller', 'Horror', 'Psychological'] end
          and (v_uid is null or not exists (
                select 1 from public.taste_signal_events e
                where e.user_id = v_uid and e.media_type = 'MANGA' and e.media_id = m.id
                  and e.event_type in ('deck_skip', 'deck_known')
                  and e.created_at > now() - interval '365 days'))
          and (v_uid is null or not exists (
                select 1 from public.manga_user_lists ul
                where ul.user_id = v_uid_text and ul.manga_id = m.id))
        order by pop desc, mid desc
        limit v_pool
      ) s;
    end if;

    v_got := coalesce(cardinality(v_ids), 0);
    exit when v_got < v_pool or v_pool >= v_pool_cap;
    select count(distinct coalesce(fc.component_label, x.mid)) into v_distinct
    from unnest(v_ids) as x(mid)
    left join public.media_franchise_components fc on fc.media_type = v_type and fc.media_id = x.mid;
    exit when v_distinct > v_offset + v_limit;
    v_pool := least(v_pool_cap, v_pool * 2);
  end loop;

  return query
  select * from public._discover_page_v1(
    v_uid, v_type, coalesce(v_ids, '{}'::integer[]), true, v_limit, v_offset
  );
end;
$$;

revoke all on function public.discover_mood_v1(text, text, integer, integer) from public, anon, authenticated;
grant execute on function public.discover_mood_v1(text, text, integer, integer) to anon, authenticated, service_role;

-- Guarded `set jit = off` on latency-sensitive RPCs.
do $jit$
begin
  if to_regprocedure('public.get_media_ladder(text,integer)') is not null then
    execute 'alter function public.get_media_ladder(text, integer) set jit = off';
  end if;
  if to_regprocedure('public.recommend_ids_premium(text,text[],integer,boolean,integer[])') is not null then
    execute 'alter function public.recommend_ids_premium(text, text[], integer, boolean, integer[]) set jit = off';
  end if;
  if to_regprocedure('public.batch_provider_availability_for_media_v3(text,text,text,text,boolean)') is not null then
    execute 'alter function public.batch_provider_availability_for_media_v3(text, text, text, text, boolean) set jit = off';
  end if;
  if to_regprocedure('public.friend_activity_page_v1(text,integer,timestamptz,uuid,uuid)') is not null then
    execute 'alter function public.friend_activity_page_v1(text, integer, timestamptz, uuid, uuid) set jit = off';
  end if;
end
$jit$;

do $guard$
begin
  if has_function_privilege('anon', 'public.build_discover_public_snapshot_v1(integer,integer)', 'execute')
     or has_function_privilege('authenticated', 'public.build_discover_public_snapshot_v1(integer,integer)', 'execute')
     or has_function_privilege('public', 'public.build_discover_public_snapshot_v1(integer,integer)', 'execute') then
    raise exception 'build_discover_public_snapshot_v1 must stay service_role-only';
  end if;
  if not has_function_privilege('service_role', 'public.build_discover_public_snapshot_v1(integer,integer)', 'execute') then
    raise exception 'build_discover_public_snapshot_v1 must grant execute to service_role';
  end if;
end
$guard$;

notify pgrst, 'reload schema';
commit;
