-- Phase 2 Wave B5 (M2): Single-round-trip instant search RPC (`search_media_page_v1`).
-- STATUS: PREPARED, NOT APPLIED TO PRODUCTION. Deployment requires explicit owner authorization.
-- Keeps `search_anime_page`, `search_manga_page`, `search_anime_page_v2`, `search_manga_page_v2` untouched.
begin;
set local lock_timeout = '3s';
set local search_path = public, extensions;

create or replace function public.search_media_page_v1(
  p_query text,
  p_scope text default 'both',
  p_limit integer default 24,
  p_cursor_anime_rank double precision default null,
  p_cursor_anime_popularity integer default null,
  p_cursor_anime_id integer default null,
  p_cursor_manga_rank double precision default null,
  p_cursor_manga_popularity integer default null,
  p_cursor_manga_id integer default null,
  p_trending boolean default false,
  p_new_season boolean default false,
  p_classics boolean default false,
  p_hidden_gems boolean default false,
  p_airing_only boolean default false,
  p_season text default null,
  p_season_year integer default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
set jit = off
as $$
declare
  v_scope text := lower(btrim(coalesce(p_scope, 'both')));
  v_limit integer := greatest(1, least(coalesce(p_limit, 24), 48));
  v_trimmed_query text := btrim(coalesce(p_query, ''));
  v_is_first_page boolean := (p_cursor_anime_id is null and p_cursor_manga_id is null);
  v_anime_items jsonb := '[]'::jsonb;
  v_manga_items jsonb := '[]'::jsonb;
  v_anime_total integer := 0;
  v_manga_total integer := 0;
  v_has_more_anime boolean := false;
  v_has_more_manga boolean := false;
  v_hidden_anime integer := null;
  v_hidden_manga integer := null;
  v_exhaustive_prefix_safe boolean := false;
begin
  if v_scope in ('all', 'both', '') then
    v_scope := 'both';
  elsif v_scope not in ('anime', 'manga') then
    raise exception 'INVALID_SCOPE: p_scope must be all, both, anime, or manga'
      using errcode = '22023';
  end if;

  if v_scope in ('both', 'anime') then
    with raw_anime as (
      select
        to_jsonb(r) - 'ordinality' as row_json,
        r.ordinality
      from public.search_anime_page(
        p_query,
        v_limit + 1,
        p_cursor_anime_rank,
        p_cursor_anime_popularity,
        p_cursor_anime_id,
        p_trending,
        p_new_season,
        p_classics,
        p_hidden_gems,
        p_airing_only,
        p_season,
        p_season_year
      ) with ordinality r
    )
    select
      count(*)::int,
      coalesce(
        jsonb_agg(row_json order by ordinality) filter (where ordinality <= v_limit),
        '[]'::jsonb
      )
    into v_anime_total, v_anime_items
    from raw_anime;

    v_has_more_anime := v_anime_total > v_limit;
  end if;

  if v_scope in ('both', 'manga') then
    with raw_manga as (
      select
        to_jsonb(r) - 'ordinality' as row_json,
        r.ordinality
      from public.search_manga_page(
        p_query,
        v_limit + 1,
        p_cursor_manga_rank,
        p_cursor_manga_popularity,
        p_cursor_manga_id,
        p_trending,
        p_new_season,
        p_classics,
        p_hidden_gems
      ) with ordinality r
    )
    select
      count(*)::int,
      coalesce(
        jsonb_agg(row_json order by ordinality) filter (where ordinality <= v_limit),
        '[]'::jsonb
      )
    into v_manga_total, v_manga_items
    from raw_manga;

    v_has_more_manga := v_manga_total > v_limit;
  end if;

  if v_is_first_page and length(v_trimmed_query) >= 2 then
    if v_scope in ('both', 'anime') then
      v_hidden_anime := public._search_hidden_adult_anime_v1(
        p_query,
        p_trending,
        p_new_season,
        p_classics,
        p_hidden_gems,
        p_airing_only,
        p_season,
        p_season_year
      );
    end if;
    if v_scope in ('both', 'manga') then
      v_hidden_manga := public._search_hidden_adult_manga_v1(
        p_query,
        p_trending,
        p_new_season,
        p_classics,
        p_hidden_gems
      );
    end if;
  end if;

  v_exhaustive_prefix_safe :=
    v_is_first_page
    and length(v_trimmed_query) >= 2
    and not v_has_more_anime
    and not v_has_more_manga;

  return jsonb_build_object(
    'anime_items', v_anime_items,
    'manga_items', v_manga_items,
    'hidden_adult_anime', v_hidden_anime,
    'hidden_adult_manga', v_hidden_manga,
    'has_more_anime', v_has_more_anime,
    'has_more_manga', v_has_more_manga,
    'exhaustive_prefix_safe', v_exhaustive_prefix_safe
  );
end;
$$;

revoke all on function public.search_media_page_v1(
  text, text, integer,
  double precision, integer, integer,
  double precision, integer, integer,
  boolean, boolean, boolean, boolean, boolean, text, integer
) from public, anon, authenticated;

grant execute on function public.search_media_page_v1(
  text, text, integer,
  double precision, integer, integer,
  double precision, integer, integer,
  boolean, boolean, boolean, boolean, boolean, text, integer
) to anon, authenticated, service_role;

commit;
