-- Phase 2 Wave C (M3): Taste Engine v3 (precomputed candidate pool, debounced recompute,
-- on-demand dirty refresh, neutral vs explicit signal polarity, live session delta batch,
-- personalized Discover + Taste Feed single-RPC delta).
-- STATUS: PREPARED, NOT APPLIED TO PRODUCTION. Deployment requires explicit owner authorization.
begin;
set local lock_timeout = '3s';
set local search_path = public, extensions;

-- ---------------------------------------------------------------------------
-- 1) Precomputed Taste Deck candidate pool (1,200 eligible titles: 600 anime + 600 manga)
-- ---------------------------------------------------------------------------
create table if not exists public.taste_deck_candidate_pool (
  media_type text not null check (media_type in ('ANIME', 'MANGA')),
  media_id integer not null,
  title text not null,
  cover_image_large text,
  cover_image_medium text,
  cover_image_color text,
  genres text[] not null default '{}'::text[],
  average_score integer,
  format text,
  year integer,
  synopsis text,
  episodes integer,
  chapters integer,
  volumes integer,
  seasons_count integer,
  has_dub boolean,
  has_sub boolean,
  mirrored boolean not null default false,
  popularity integer not null default 0,
  cluster text not null default 'drama',
  stratum text not null default 'mid',
  franchise_id integer,
  top_tags text[] not null default '{}'::text[],
  top_realm text,
  top_realm_family text,
  refreshed_at timestamptz not null default now(),
  primary key (media_type, media_id)
);

create index if not exists taste_deck_candidate_pool_rank_idx
  on public.taste_deck_candidate_pool (media_type, mirrored desc, popularity desc, media_id desc);

create index if not exists taste_deck_candidate_pool_cluster_idx
  on public.taste_deck_candidate_pool (media_type, cluster, popularity desc);

alter table public.taste_deck_candidate_pool enable row level security;

drop policy if exists taste_deck_candidate_pool_select_auth on public.taste_deck_candidate_pool;
create policy taste_deck_candidate_pool_select_auth
  on public.taste_deck_candidate_pool
  for select
  to authenticated
  using (true);

revoke all on table public.taste_deck_candidate_pool from public, anon, authenticated;
grant select on table public.taste_deck_candidate_pool to authenticated;
grant all on table public.taste_deck_candidate_pool to service_role;

create or replace function public.refresh_taste_deck_candidate_pool()
returns integer
language plpgsql
volatile
security definer
set search_path = public, extensions
set jit = off
as $$
declare
  v_count integer := 0;
  v_run_at timestamptz := clock_timestamp();
begin
  with eligible_anime as (
    select
      'ANIME'::text as media_type,
      a.id as media_id,
      coalesce(nullif(a.title_english, ''), a.title_romaji, a.title_native, 'Untitled') as title,
      a.cover_image_large,
      a.cover_image_medium,
      a.cover_image_color,
      coalesce(a.genres, '{}'::text[]) as genres,
      a.average_score,
      a.format,
      coalesce(a.season_year, a.start_date_year) as year,
      left(coalesce(a.description_normalized, ''), 300) as synopsis,
      a.episodes,
      null::integer as chapters,
      null::integer as volumes,
      case when a.format = 'TV' then public._taste_deck_seasons_count(a.id) else null::integer end as seasons_count,
      (a.cover_image_large like '%/storage/v1/%') as mirrored,
      coalesce(a.popularity, 0) as popularity
    from public.anime a
    where coalesce(a.is_adult, false) = false
      and a.catalogue_visibility = 'visible'
      and not ('Hentai' = any(coalesce(a.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(a.genres, '{}'::text[])))
      and coalesce(a.format, '') not in ('SPECIAL', 'MUSIC', 'TV_SHORT')
      and coalesce(a.average_score, 0) >= 70
      and a.cover_image_large is not null
    order by (a.cover_image_large like '%/storage/v1/%') desc, coalesce(a.popularity, 0) desc, a.id desc
    limit 600
  ),
  eligible_manga as (
    select
      'MANGA'::text as media_type,
      m.id as media_id,
      coalesce(nullif(m.title_english, ''), m.title_romaji, m.title_native, 'Untitled') as title,
      m.cover_image_large,
      m.cover_image_medium,
      m.cover_image_color,
      coalesce(m.genres, '{}'::text[]) as genres,
      m.average_score,
      m.format,
      m.start_date_year as year,
      left(coalesce(m.description_normalized, ''), 300) as synopsis,
      null::integer as episodes,
      m.chapters,
      m.volumes,
      null::integer as seasons_count,
      (m.cover_image_large like '%/storage/v1/%') as mirrored,
      coalesce(m.popularity, 0) as popularity
    from public.manga m
    where coalesce(m.is_adult, false) = false
      and m.catalogue_visibility = 'visible'
      and not ('Hentai' = any(coalesce(m.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(m.genres, '{}'::text[])))
      and coalesce(m.average_score, 0) >= 70
      and m.cover_image_large is not null
    order by (m.cover_image_large like '%/storage/v1/%') desc, coalesce(m.popularity, 0) desc, m.id desc
    limit 600
  ),
  combined as (
    select * from eligible_anime
    union all
    select * from eligible_manga
  ),
  ranked_strata as (
    select
      c.*,
      percent_rank() over (order by c.popularity asc, c.media_id asc) as pr
    from combined c
  ),
  stage as materialized (
    select
      r.media_type,
      r.media_id,
      r.title,
      r.cover_image_large,
      r.cover_image_medium,
      r.cover_image_color,
      r.genres,
      r.average_score,
      r.format,
      r.year,
      r.synopsis,
      r.episodes,
      r.chapters,
      r.volumes,
      r.seasons_count,
      avail.has_dub,
      avail.has_sub,
      r.mirrored,
      r.popularity,
      coalesce(public._taste_genre_cluster(r.genres), 'drama') as cluster,
      case
        when r.pr >= 0.9 then 'head'
        when r.pr < 0.4 and coalesce(r.average_score, 0) >= 75 then 'gems'
        when r.pr >= 0.1 and r.pr < 0.6 then 'mid'
        else 'tail'
      end as stratum,
      fc.component_label as franchise_id,
      coalesce(tt.top_tags, '{}'::text[]) as top_tags,
      rl.realm as top_realm,
      rl.family as top_realm_family
    from ranked_strata r
    left join public.media_franchise_components fc
      on fc.media_type = r.media_type
     and fc.media_id = r.media_id
    left join lateral (
      select
        bool_or(exists (
          select 1
          from unnest(pa.audio_langs) as lang
          where lower(trim(lang)) not in ('', 'ja', 'jpn', 'japanese', 'unknown')
        )) as has_dub,
        bool_or(coalesce(array_length(pa.subtitle_langs, 1), 0) > 0) as has_sub
      from public.provider_availability pa
      where pa.media_type = r.media_type
        and pa.media_id = r.media_id
    ) avail on true
    left join lateral (
      select array_agg(v.tag_key order by abs(v.w) desc, v.tag_key asc) as top_tags
      from (
        select v2.tag_key, v2.w
        from public.media_tag_vectors v2
        where v2.media_type = r.media_type
          and v2.media_id = r.media_id
        order by abs(v2.w) desc, v2.tag_key asc
        limit 10
      ) v
    ) tt on true
    left join lateral (
      select t.realm, rm.family
      from public.media_realm_tier t
      join public.realm_meta rm on rm.realm = t.realm
      where t.media_type = r.media_type
        and t.media_id = r.media_id
      order by rm.sort asc, t.realm asc
      limit 1
    ) rl on true
  )
  insert into public.taste_deck_candidate_pool (
    media_type, media_id, title, cover_image_large, cover_image_medium, cover_image_color,
    genres, average_score, format, year, synopsis, episodes, chapters, volumes,
    seasons_count, has_dub, has_sub, mirrored, popularity, cluster, stratum,
    franchise_id, top_tags, top_realm, top_realm_family, refreshed_at
  )
  select
    s.media_type, s.media_id, s.title, s.cover_image_large, s.cover_image_medium, s.cover_image_color,
    s.genres, s.average_score, s.format, s.year, s.synopsis, s.episodes, s.chapters, s.volumes,
    s.seasons_count, s.has_dub, s.has_sub, s.mirrored, s.popularity, s.cluster, s.stratum,
    s.franchise_id, s.top_tags, s.top_realm, s.top_realm_family, v_run_at
  from stage s
  on conflict (media_type, media_id) do update
    set title = excluded.title,
        cover_image_large = excluded.cover_image_large,
        cover_image_medium = excluded.cover_image_medium,
        cover_image_color = excluded.cover_image_color,
        genres = excluded.genres,
        average_score = excluded.average_score,
        format = excluded.format,
        year = excluded.year,
        synopsis = excluded.synopsis,
        episodes = excluded.episodes,
        chapters = excluded.chapters,
        volumes = excluded.volumes,
        seasons_count = excluded.seasons_count,
        has_dub = excluded.has_dub,
        has_sub = excluded.has_sub,
        mirrored = excluded.mirrored,
        popularity = excluded.popularity,
        cluster = excluded.cluster,
        stratum = excluded.stratum,
        franchise_id = excluded.franchise_id,
        top_tags = excluded.top_tags,
        top_realm = excluded.top_realm,
        top_realm_family = excluded.top_realm_family,
        refreshed_at = excluded.refreshed_at;

  delete from public.taste_deck_candidate_pool p
  where p.refreshed_at < v_run_at;

  select count(*)::integer into v_count from public.taste_deck_candidate_pool;
  return v_count;
end;
$$;

revoke all on function public.refresh_taste_deck_candidate_pool() from public, anon, authenticated;
grant execute on function public.refresh_taste_deck_candidate_pool() to service_role;

-- ---------------------------------------------------------------------------
-- 2) Schema extensions for Concierge skip exclusions and debounced recompute
-- ---------------------------------------------------------------------------
alter table public.user_taste_profiles
  add column if not exists skipped_anime_ids integer[] not null default '{}'::integer[],
  add column if not exists skipped_manga_ids integer[] not null default '{}'::integer[];

alter table public.taste_profile_recompute_queue
  add column if not exists not_before timestamptz not null default now();

create or replace function public._taste_enqueue_recompute(p_user_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_reason text := coalesce(p_reason, 'signal');
  v_not_before timestamptz := now() + case
    when coalesce(p_reason, '') like 'deck_%' then interval '3 minutes'
    else interval '10 minutes'
  end;
begin
  if p_user_id is null then
    return;
  end if;

  insert into public.taste_profile_recompute_queue as q (
    user_id, reason, requested_at, processed_at, not_before
  )
  values (
    p_user_id, v_reason, now(), null, v_not_before
  )
  on conflict (user_id) do update
    set reason = excluded.reason,
        requested_at = case
          when q.processed_at is null then q.requested_at
          else excluded.requested_at
        end,
        processed_at = null,
        not_before = case
          when q.processed_at is null then least(q.not_before, excluded.not_before)
          else excluded.not_before
        end;
end;
$$;

revoke all on function public._taste_enqueue_recompute(uuid, text) from public, anon, authenticated;
grant execute on function public._taste_enqueue_recompute(uuid, text) to service_role;

-- ---------------------------------------------------------------------------
-- 3) Recompute user taste profile: O(1) franchise lookup, >=2 skip guard, skipped IDs
-- ---------------------------------------------------------------------------
drop function if exists public.recompute_user_taste_profile(uuid);

create function public.recompute_user_taste_profile(p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = public, extensions
set jit = off
as $$
declare
  v_event_count integer;
  v_strong_count integer;
  v_evidence double precision;
  v_confidence real;
  v_vector jsonb;
  v_skipped_anime integer[] := '{}'::integer[];
  v_skipped_manga integer[] := '{}'::integer[];
begin
  if p_user_id is null then
    return;
  end if;

  select
    count(*),
    count(*) filter (where abs(e.event_strength) >= 0.3),
    coalesce(sum(case when abs(e.event_strength) >= 0.3 then 1.0 else 0.5 end), 0)
  into v_event_count, v_strong_count, v_evidence
  from public.taste_signal_events e
  where e.user_id = p_user_id
    and e.event_type <> 'deck_pass';

  v_confidence := case
    when v_strong_count >= 30 then 0.20
    when v_strong_count >= 15 then 0.15
    when v_strong_count >= 5 then 0.10
    else 0.05
  end;

  select
    coalesce(array_agg(distinct e.media_id order by e.media_id) filter (where e.media_type = 'ANIME'), '{}'::integer[]),
    coalesce(array_agg(distinct e.media_id order by e.media_id) filter (where e.media_type = 'MANGA'), '{}'::integer[])
  into v_skipped_anime, v_skipped_manga
  from public.taste_signal_events e
  where e.user_id = p_user_id
    and e.event_type = 'deck_skip'
    and e.created_at > now() - interval '365 days';

  with
  ev as (
    select
      e.media_type,
      e.media_id,
      e.event_strength::double precision
        * case when e.is_import then 0.25 else 1.0 end
        * power(0.5, greatest(extract(epoch from (now() - e.created_at)) / 86400.0, 0.0) / 180.0) as w,
      (e.event_strength < 0) as negative_event
    from public.taste_signal_events e
    where e.user_id = p_user_id
      and e.event_type <> 'deck_pass'
  ),
  contrib as (
    select
      c.media_type,
      c.media_id,
      v.tag_key,
      c.w * v.w::double precision as weight,
      c.negative_event
    from ev c
    join public.media_tag_vectors v
      on v.media_type = c.media_type
     and v.media_id = c.media_id
  ),
  title_abs as (
    select media_type, media_id, sum(abs(weight)) as abs_mass
    from contrib
    group by media_type, media_id
  ),
  total_pos as (
    select coalesce(sum(greatest(weight, 0)), 0) as v from contrib
  ),
  title_scale as (
    select
      ta.media_type,
      ta.media_id,
      case
        when ta.abs_mass > 0 and (select v from total_pos) > 0
          then least(1.0, 0.08 * (select v from total_pos) / ta.abs_mass)
        else 1.0
      end as scale
    from title_abs ta
  ),
  capped as (
    select c.tag_key, c.media_type, c.media_id,
           c.weight * ts.scale as weight,
           c.negative_event
    from contrib c
    join title_scale ts
      on ts.media_type = c.media_type
     and ts.media_id = c.media_id
  ),
  capped_labeled as (
    select
      c.tag_key,
      c.weight,
      c.negative_event,
      coalesce(
        c.media_type || ':' || fc.component_label::text,
        c.media_type || ':' || c.media_id::text
      ) as family
    from capped c
    left join public.media_franchise_components fc
      on fc.media_type = c.media_type
     and fc.media_id = c.media_id
  ),
  family_abs as (
    select family,
           sum(abs(weight)) as abs_mass,
           sum(greatest(weight, 0)) as pos_mass
    from capped_labeled
    group by family
  ),
  family_total as (
    select coalesce(sum(pos_mass), 0) as v from family_abs
  ),
  family_scale as (
    select
      fa.family,
      case
        when fa.abs_mass > 0 and (select v from family_total) > 0
          then least(1.0, 0.15 * (select v from family_total) / fa.abs_mass)
        else 1.0
      end as scale
    from family_abs fa
  ),
  final_contrib as (
    select cl.tag_key, cl.weight * fs.scale as weight, cl.negative_event
    from capped_labeled cl
    join family_scale fs on fs.family = cl.family
  ),
  agg as (
    select
      tag_key,
      sum(weight) as weight
    from final_contrib
    group by tag_key
  ),
  floored as (
    select
      tag_key,
      greatest(weight, -1.0) as weight
    from agg
  ),
  vec_norm as (
    select nullif(sqrt(sum(weight * weight)), 0) as n from floored
  ),
  normalized as (
    select
      f.tag_key,
      case when (select n from vec_norm) is null then 0.0
           else f.weight / (select n from vec_norm) end as weight
    from floored f
  ),
  avoid_contrib as (
    select c.media_type, c.media_id, lower(t.name) as tag_key,
           c.w * (coalesce(at.rank, 0)::double precision / 100.0) as weight,
           c.negative_event
    from ev c
    join public.anime_tags at on c.media_type = 'ANIME' and at.anime_id = c.media_id
    join public.tags t on t.id = at.tag_id
    union all
    select c.media_type, c.media_id, lower(t.name),
           c.w * (coalesce(mt.rank, 0)::double precision / 100.0),
           c.negative_event
    from ev c
    join public.manga_tags mt on c.media_type = 'MANGA' and mt.manga_id = c.media_id
    join public.tags t on t.id = mt.tag_id
    union all
    select c.media_type, c.media_id, 'genre:' || lower(g),
           c.w * 0.6, c.negative_event
    from ev c
    join public.anime a on c.media_type = 'ANIME' and a.id = c.media_id
    cross join lateral unnest(coalesce(a.genres, '{}'::text[])) as g
    union all
    select c.media_type, c.media_id, 'genre:' || lower(g),
           c.w * 0.6, c.negative_event
    from ev c
    join public.manga m on c.media_type = 'MANGA' and m.id = c.media_id
    cross join lateral unnest(coalesce(m.genres, '{}'::text[])) as g
  ),
  avoid_agg as (
    select
      tag_key,
      count(*) filter (where negative_event) as neg_events,
      sum(weight) filter (where weight < 0) as neg_weight,
      sum(weight) filter (where weight > 0) as pos_weight
    from avoid_contrib
    group by tag_key
  ),
  avoided as (
    select tag_key
    from avoid_agg
    where neg_events >= 2
      and (coalesce(pos_weight, 0) + coalesce(neg_weight, 0)) < 0
  ),
  vec_json as (
    select coalesce(jsonb_object_agg(tag_key, w), '{}'::jsonb) as j
    from (
      select tag_key, round(weight::numeric, 4) as w
      from (
        select
          n2.tag_key,
          n2.weight,
          row_number() over (
            partition by (n2.tag_key not like 'genre:%')
            order by abs(n2.weight) desc, n2.tag_key asc
          ) as rn
        from normalized n2
      ) s
      where round(s.weight::numeric, 4) <> 0
        and (
          (s.tag_key like 'genre:%' and abs(s.weight) > 0.001)
          or (s.tag_key not like 'genre:%' and s.rn <= 60)
        )
    ) t
  ),
  avoided_json as (
    select coalesce(jsonb_agg(tag_key order by tag_key), '[]'::jsonb) as j
    from avoided
  ),
  user_vec as (
    select kv.key as tag_key, kv.value::double precision as w
    from jsonb_each_text((select j from vec_json)) kv
  ),
  user_norm as (
    select nullif(sqrt(sum(uv.w * uv.w)), 0) as n from user_vec uv
  ),
  sig_norm as (
    select rs.realm, nullif(sqrt(sum(rs.weight::double precision * rs.weight)), 0) as n
    from public.realm_signatures rs
    group by rs.realm
  ),
  realm_scored as (
    select
      rs.realm,
      min(rs.family) as family,
      sum(uv.w * rs.weight::double precision)
        / ((select n from user_norm) * max(sn.n)) as weight
    from user_vec uv
    join public.realm_signatures rs on rs.tag_key = uv.tag_key
    join sig_norm sn on sn.realm = rs.realm
    where (select n from user_norm) is not null
    group by rs.realm
  ),
  realms_json as (
    select coalesce(
      jsonb_agg(to_jsonb(x) order by x.weight desc, x.realm asc),
      '[]'::jsonb
    ) as j
    from (
      select r2.realm, r2.family, round(r2.weight::numeric, 4) as weight
      from realm_scored r2
      where r2.weight > 0
      order by r2.weight desc, r2.realm asc
      limit 6
    ) x
  )
  select jsonb_build_object(
    'vector', (select j from vec_json),
    'avoided_tags', (select j from avoided_json),
    'realms', (select j from realms_json),
    'evidence', round(v_evidence::numeric, 2),
    'confidence', v_confidence,
    'event_count', v_event_count,
    'computed_at', now()
  )
  into v_vector;

  insert into public.user_taste_profiles as p (
    user_id, vector, skipped_anime_ids, skipped_manga_ids, updated_at
  )
  values (p_user_id, v_vector, v_skipped_anime, v_skipped_manga, now())
  on conflict (user_id) do update
    set vector = excluded.vector,
        skipped_anime_ids = excluded.skipped_anime_ids,
        skipped_manga_ids = excluded.skipped_manga_ids,
        updated_at = now();
end;
$$;

revoke all on function public.recompute_user_taste_profile(uuid) from public, anon, authenticated;
grant execute on function public.recompute_user_taste_profile(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- 4) Budgeted queue drain (`drain_taste_recompute_queue_v2`) + cron-compatible
--    0-arg `drain_taste_recompute_queue()` (preserving `limit 5` + `skip locked`)
--    + on-demand dirty refresh
-- ---------------------------------------------------------------------------
drop function if exists public.drain_taste_recompute_queue(integer, integer);

create or replace function public.drain_taste_recompute_queue_v2(
  p_batch integer default 25,
  p_budget_ms integer default 4000
)
returns integer
language plpgsql
security definer
set search_path = public, extensions
set jit = off
as $$
declare
  v_user_id uuid;
  v_limit integer := greatest(1, least(coalesce(p_batch, 25), 100));
  v_budget_ms integer := greatest(250, least(coalesce(p_budget_ms, 4000), 25000));
  v_started timestamptz := clock_timestamp();
  v_processed integer := 0;
begin
  for v_user_id in
    select q.user_id
    from public.taste_profile_recompute_queue q
    where q.processed_at is null
      and q.not_before <= now()
    order by q.requested_at asc
    limit v_limit
    for update of q skip locked
  loop
    exit when extract(epoch from (clock_timestamp() - v_started)) * 1000.0 >= v_budget_ms;
    begin
      perform public.recompute_user_taste_profile(v_user_id);
      update public.taste_profile_recompute_queue
      set processed_at = now(),
          last_error = null
      where user_id = v_user_id;
      v_processed := v_processed + 1;
    exception when others then
      update public.taste_profile_recompute_queue
      set processed_at = now(),
          last_error = jsonb_build_object(
            'error', SQLERRM,
            'sqlstate', SQLSTATE,
            'at', now()
          )
      where user_id = v_user_id;
      raise warning 'recompute_user_taste_profile failed for %: %', v_user_id, SQLERRM;
    end;
  end loop;

  return v_processed;
end;
$$;

revoke all on function public.drain_taste_recompute_queue_v2(integer, integer) from public, anon, authenticated;
grant execute on function public.drain_taste_recompute_queue_v2(integer, integer) to service_role;

create or replace function public.drain_taste_recompute_queue()
returns void
language plpgsql
security definer
set search_path = public, extensions
set jit = off
as $$
declare
  v_user_id uuid;
  v_started timestamptz := clock_timestamp();
begin
  for v_user_id in
    select q.user_id
    from public.taste_profile_recompute_queue q
    where q.processed_at is null
      and q.not_before <= now()
    order by q.requested_at asc
    limit 5
    for update of q skip locked
  loop
    exit when extract(epoch from (clock_timestamp() - v_started)) * 1000.0 >= 4000;
    begin
      perform public.recompute_user_taste_profile(v_user_id);
      update public.taste_profile_recompute_queue
      set processed_at = now(),
          last_error = null
      where user_id = v_user_id;
    exception when others then
      update public.taste_profile_recompute_queue
      set processed_at = now(),
          last_error = jsonb_build_object(
            'error', SQLERRM,
            'sqlstate', SQLSTATE,
            'at', now()
          )
      where user_id = v_user_id;
      raise warning 'recompute_user_taste_profile failed for %: %', v_user_id, SQLERRM;
    end;
  end loop;
end;
$$;

revoke all on function public.drain_taste_recompute_queue() from public, anon, authenticated;
grant execute on function public.drain_taste_recompute_queue() to service_role;

create or replace function public.refresh_my_taste_profile_if_dirty()
returns table (
  vector jsonb,
  updated_at timestamptz
)
language plpgsql
volatile
security definer
set search_path = public, extensions
set jit = off
as $$
declare
  v_uid uuid := auth.uid();
  v_is_dirty boolean := false;
  v_last_updated timestamptz := null;
begin
  if v_uid is null then
    raise exception 'not authenticated';
  end if;

  select exists (
    select 1
    from public.taste_profile_recompute_queue q
    where q.user_id = v_uid
      and q.processed_at is null
  )
  into v_is_dirty;

  select p.updated_at
  into v_last_updated
  from public.user_taste_profiles p
  where p.user_id = v_uid;

  if v_is_dirty and (v_last_updated is null or v_last_updated < now() - interval '30 seconds') then
    perform public.recompute_user_taste_profile(v_uid);
    update public.taste_profile_recompute_queue
    set processed_at = now(),
        last_error = null
    where user_id = v_uid
      and processed_at is null;
  end if;

  return query
  select p.vector, p.updated_at
  from public.user_taste_profiles p
  where p.user_id = v_uid;
end;
$$;

revoke all on function public.refresh_my_taste_profile_if_dirty() from public, anon, authenticated;
grant execute on function public.refresh_my_taste_profile_if_dirty() to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 5) record_taste_deck_signal with optional p_write_list (defaults true)
-- ---------------------------------------------------------------------------
drop function if exists public.record_taste_deck_signal(text, integer, text);
drop function if exists public.record_taste_deck_signal(text, integer, text, boolean);

create function public.record_taste_deck_signal(
  p_media_type text,
  p_media_id integer,
  p_action text,
  p_write_list boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
set jit = off
as $$
declare
  v_uid uuid := auth.uid();
  v_media_type text := upper(trim(coalesce(p_media_type, '')));
  v_action text := lower(trim(coalesce(p_action, '')));
  v_event_type text;
  v_strength real;
  v_deleted integer := 0;
  v_prior_event_type text;
  v_day_count integer;
begin
  if v_uid is null then
    raise exception 'not authenticated';
  end if;
  if v_media_type not in ('ANIME', 'MANGA') then
    raise exception 'unsupported media type: %', p_media_type using errcode = '22023';
  end if;
  if p_media_id is null then
    raise exception 'media_id required' using errcode = '22023';
  end if;
  if v_action not in ('love', 'known', 'skip', 'pass', 'retract') then
    raise exception 'unsupported deck action: %', p_action using errcode = '22023';
  end if;

  if v_action <> 'retract' then
    select count(*) into v_day_count
    from public.taste_signal_events
    where user_id = v_uid
      and event_type in ('deck_love', 'deck_known', 'deck_skip', 'deck_pass')
      and created_at > now() - interval '1 day';
    if v_day_count >= 300 then
      raise exception 'taste deck signal rate limit exceeded'
        using errcode = 'P0001', detail = 'RATE_LIMITED';
    end if;
  end if;

  with d as (
    delete from public.taste_signal_events
    where user_id = v_uid
      and media_type = v_media_type
      and media_id = p_media_id
      and event_type in ('deck_love', 'deck_known', 'deck_skip', 'deck_pass')
    returning event_type
  )
  select count(*), max(d.event_type)
    into v_deleted, v_prior_event_type
  from d;

  if v_prior_event_type is not null then
    perform public._taste_deck_apply_tag_stats(
      v_uid, v_media_type, p_media_id, replace(v_prior_event_type, 'deck_', ''), -1
    );
    delete from public.taste_tag_stats s
    where s.user_id = v_uid
      and s.alpha = 0
      and s.beta = 0
      and s.tag_key in (
        select k.tag_key
        from public._taste_deck_title_tag_keys(v_media_type, p_media_id) k
      );
  end if;

  if v_action = 'retract' then
    if v_deleted > 0 and coalesce(v_prior_event_type, '') <> 'deck_pass' then
      perform public._taste_enqueue_recompute(v_uid, 'deck_retract');
    end if;
    return jsonb_build_object(
      'ok', true,
      'action', 'retract',
      'media_type', v_media_type,
      'media_id', case when v_deleted > 0 then p_media_id else null end,
      'deleted', v_deleted
    );
  end if;

  v_event_type := case v_action
    when 'love' then 'deck_love'
    when 'known' then 'deck_known'
    when 'skip' then 'deck_skip'
    when 'pass' then 'deck_pass'
  end;
  v_strength := case v_action
    when 'love' then 0.55
    when 'known' then 0.25
    when 'skip' then -0.45
    when 'pass' then 0.00
  end;

  insert into public.taste_signal_events (
    user_id, media_id, media_type, event_type, event_strength,
    signal_value, source_transition, is_import
  ) values (
    v_uid, p_media_id, v_media_type, v_event_type, v_strength,
    jsonb_build_object('action', v_action),
    jsonb_build_object('source', 'taste_deck'),
    false
  );

  if v_action = 'love' and coalesce(p_write_list, true) then
    begin
      if v_media_type = 'ANIME' then
        insert into public.anime_user_lists (user_id, anime_id, list_type, progress)
        values (v_uid::text, p_media_id, 'PLANNING', 0)
        on conflict (user_id, anime_id) do nothing;
      else
        insert into public.manga_user_lists (user_id, manga_id, list_type, progress)
        values (v_uid::text, p_media_id, 'PLANNING', 0)
        on conflict (user_id, manga_id) do nothing;
      end if;
    exception
      when others then
        null;
    end;
  end if;

  perform public._taste_deck_apply_tag_stats(v_uid, v_media_type, p_media_id, v_action, 1);

  if v_action = 'pass' then
    if v_prior_event_type is not null and v_prior_event_type <> 'deck_pass' then
      perform public._taste_enqueue_recompute(v_uid, v_event_type);
    end if;
  else
    perform public._taste_enqueue_recompute(v_uid, v_event_type);
  end if;

  return jsonb_build_object(
    'ok', true,
    'action', v_action,
    'event_type', v_event_type,
    'event_strength', v_strength,
    'media_type', v_media_type,
    'media_id', p_media_id,
    'replaced_prior', v_deleted > 0
  );
end;
$$;

revoke all on function public.record_taste_deck_signal(text, integer, text, boolean) from public, anon, authenticated;
grant execute on function public.record_taste_deck_signal(text, integer, text, boolean) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6) fetch_taste_deck_batch_v3: precomputed pool + live session delta + 30d pass cooldown
-- ---------------------------------------------------------------------------
create or replace function public.fetch_taste_deck_batch_v3(
  p_medium text default 'anime',
  p_limit integer default 24,
  p_exclude_ids integer[] default '{}'::integer[]
)
returns table (
  media_type text,
  media_id integer,
  title text,
  cover_image_large text,
  cover_image_medium text,
  cover_image_color text,
  genres text[],
  average_score integer,
  format text,
  year integer,
  synopsis text,
  episodes integer,
  chapters integer,
  volumes integer,
  seasons_count integer,
  has_dub boolean,
  has_sub boolean,
  cluster text,
  stratum text,
  franchise_id integer,
  top_tags text[],
  slot text,
  rank_score double precision
)
language plpgsql
stable
security definer
set search_path = public, extensions
set jit = off
as $$
declare
  v_uid uuid := auth.uid();
  v_user text;
  v_medium text := upper(btrim(coalesce(p_medium, 'anime')));
  v_lim integer := greatest(4, least(coalesce(p_limit, 24), 48));
  v_exclude integer[] := coalesce(p_exclude_ids, '{}'::integer[]);
  v_profile jsonb := null;
  v_profile_updated_at timestamptz := '-infinity'::timestamptz;
  v_avoided jsonb := '[]'::jsonb;
  v_evidence double precision := 0;
  v_explore_ratio double precision;
  v_exploit_slots integer;
  v_explore_slots integer;
begin
  if v_uid is null then
    raise exception 'not authenticated';
  end if;
  if v_medium not in ('ANIME', 'MANGA', 'BOTH') then
    raise exception 'INVALID_MEDIUM: p_medium must be anime, manga, or both' using errcode = '22023';
  end if;
  v_user := v_uid::text;

  select p.vector, coalesce(p.updated_at, '-infinity'::timestamptz)
  into v_profile, v_profile_updated_at
  from public.user_taste_profiles p
  where p.user_id = v_uid;

  if v_profile is not null then
    v_evidence := coalesce((v_profile->>'evidence')::double precision, 0);
    v_avoided := coalesce(v_profile->'avoided_tags', '[]'::jsonb);
  end if;

  -- Also incorporate uncomputed session event count into exploration decay.
  select v_evidence + coalesce(count(*) filter (where abs(e.event_strength) >= 0.3), 0)
  into v_evidence
  from public.taste_signal_events e
  where e.user_id = v_uid
    and e.created_at > v_profile_updated_at
    and e.event_type <> 'deck_pass';

  v_explore_ratio := greatest(0.25, 0.75 * exp(-v_evidence / 50.0));
  v_explore_slots := greatest(1, least(v_lim, round(v_lim * v_explore_ratio)::integer));
  v_exploit_slots := v_lim - v_explore_slots;

  return query
  with stored_vec as (
    select kv.key as tag_key, kv.value::double precision as uval
    from jsonb_each_text(coalesce(v_profile->'vector', '{}'::jsonb)) kv
  ),
  session_delta as (
    select
      v.tag_key,
      sum(e.event_strength::double precision * v.w::double precision) as delta_w
    from public.taste_signal_events e
    join public.media_tag_vectors v
      on v.media_type = e.media_type
     and v.media_id = e.media_id
    where e.user_id = v_uid
      and e.created_at > v_profile_updated_at
      and e.event_type <> 'deck_pass'
    group by v.tag_key
  ),
  effective_vec as (
    select
      coalesce(s.tag_key, d.tag_key) as tag_key,
      (coalesce(s.uval, 0.0) + least(greatest(coalesce(d.delta_w, 0.0) * 0.25, -0.5), 0.5)) as uval
    from stored_vec s
    full outer join session_delta d on d.tag_key = s.tag_key
  ),
  effective_norm as (
    select nullif(sqrt(sum(ev.uval * ev.uval)), 0.0) as unorm
    from effective_vec ev
  ),
  signaled_families as (
    select distinct rm.family
    from public.taste_signal_events e
    join public.media_realm_tier t
      on t.media_type = e.media_type
     and t.media_id = e.media_id
    join public.realm_meta rm on rm.realm = t.realm
    where e.user_id = v_uid
      and e.event_type <> 'deck_pass'
      and e.created_at > now() - interval '30 days'
  ),
  eligible as (
    select p.*
    from public.taste_deck_candidate_pool p
    where (v_medium = 'BOTH' or p.media_type = v_medium)
      and not (p.media_id = any(v_exclude))
      and not exists (
        select 1 from public.anime_user_lists al
        where p.media_type = 'ANIME' and al.user_id = v_user and al.anime_id = p.media_id
      )
      and not exists (
        select 1 from public.manga_user_lists ml
        where p.media_type = 'MANGA' and ml.user_id = v_user and ml.manga_id = p.media_id
      )
      and not exists (
        select 1 from public.taste_signal_events e
        where e.user_id = v_uid
          and e.media_type = p.media_type
          and e.media_id = p.media_id
          and (
            e.event_type in ('deck_love', 'deck_known')
            or (e.event_type = 'deck_skip' and e.created_at > now() - interval '365 days')
            or (e.event_type = 'deck_pass' and e.created_at > now() - interval '30 days')
          )
      )
    order by p.mirrored desc, p.popularity desc, p.media_id desc
    limit least(240, greatest(v_lim * 4, 72))
  ),
  scored as (
    select
      e.*,
      least(greatest(
        case
          when en.unorm is not null and coalesce(fit_q.tnorm, 0) > 0
            then fit_q.dot / (en.unorm * fit_q.tnorm)
          else 0.0
        end
        + case
            when exists (
              select 1
              from unnest(e.genres) as g
              where v_avoided ? ('genre:' || lower(g))
            ) or exists (
              select 1
              from unnest(e.top_tags) as tk
              where v_avoided ? tk
            ) then -0.45
            else 0.0
          end,
        -1.0), 1.0) as fit,
      coalesce(ucb_q.ucb, 1.0) * case
        when e.top_realm_family is not null
          and not exists (select 1 from signaled_families sf where sf.family = e.top_realm_family)
          then 1.5
        else 1.0
      end as ucb
    from eligible e
    cross join effective_norm en
    left join lateral (
      select
        coalesce(sum(ev.uval * v.w::double precision), 0.0) as dot,
        max(v.l2_norm)::double precision as tnorm
      from public.media_tag_vectors v
      join effective_vec ev on ev.tag_key = v.tag_key
      where v.media_type = e.media_type
        and v.media_id = e.media_id
    ) fit_q on true
    left join lateral (
      select
        avg(
          (coalesce(s.alpha, 0)::double precision + 1.0)
            / (coalesce(s.alpha, 0)::double precision + coalesce(s.beta, 0)::double precision + 2.0)
          + 0.5 / sqrt(coalesce(s.alpha, 0)::double precision + coalesce(s.beta, 0)::double precision + 1.0)
        ) as ucb
      from unnest(e.top_tags) as tk(tag_key)
      left join public.taste_tag_stats s
        on s.user_id = v_uid
       and s.tag_key = tk.tag_key
    ) ucb_q on true
  ),
  slotted as (
    select
      s.*,
      (s.fit * (0.5 + 0.5 * coalesce(s.average_score, 75)::double precision / 100.0)) as exploit_raw,
      row_number() over (
        order by (s.fit * (0.5 + 0.5 * coalesce(s.average_score, 75)::double precision / 100.0)) desc,
                 s.popularity desc, s.media_id desc
      ) as exploit_rn,
      row_number() over (
        order by s.ucb desc, s.popularity desc, s.media_id desc
      ) as explore_rn
    from scored s
  ),
  labeled as (
    select
      s.*,
      case
        when s.exploit_rn <= v_exploit_slots then 'exploit'
        when s.explore_rn <= (v_explore_slots + 6) then 'explore'
        else 'exploit'
      end as out_slot,
      case
        when s.exploit_rn <= v_exploit_slots then greatest(0.0, least(1.0, (s.exploit_raw + 1.0) / 2.0))
        else least(1.0, greatest(0.0, s.ucb / 1.5))
      end as out_score
    from slotted s
  )
  select
    l.media_type,
    l.media_id,
    l.title,
    l.cover_image_large,
    l.cover_image_medium,
    l.cover_image_color,
    l.genres,
    l.average_score,
    l.format,
    l.year,
    l.synopsis,
    l.episodes,
    l.chapters,
    l.volumes,
    l.seasons_count,
    l.has_dub,
    l.has_sub,
    l.cluster,
    l.stratum,
    l.franchise_id,
    l.top_tags,
    l.out_slot as slot,
    l.out_score as rank_score
  from labeled l
  order by l.out_score desc, l.mirrored desc, l.popularity desc, l.media_id desc
  limit v_lim;
end;
$$;

revoke all on function public.fetch_taste_deck_batch_v3(text, integer, integer[]) from public, anon, authenticated;
grant execute on function public.fetch_taste_deck_batch_v3(text, integer, integer[]) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 7) discover_personal_delta_v1: 1 RPC for personalized NTY + because_you + hidden_keys
--    Includes synopsis + banner_image so Taste Feed performs zero N+1 detail GETs.
-- ---------------------------------------------------------------------------
create or replace function public.discover_personal_delta_v1(
  p_anime_limit integer default 20,
  p_manga_limit integer default 20,
  p_because_limit integer default 8
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
set jit = off
as $$
declare
  v_uid uuid := auth.uid();
  v_user text;
  v_anime_lim integer := greatest(1, least(coalesce(p_anime_limit, 20), 40));
  v_manga_lim integer := greatest(1, least(coalesce(p_manga_limit, 20), 40));
  v_because_lim integer := greatest(1, least(coalesce(p_because_limit, 8), 24));
  v_profile jsonb := null;
  v_profile_updated_at timestamptz := null;
  v_avoided jsonb := '[]'::jsonb;
  v_evidence double precision := 0;
  v_unorm double precision := 0;
  v_w double precision := 0;
  v_anime_nty jsonb := '[]'::jsonb;
  v_manga_nty jsonb := '[]'::jsonb;
  v_because jsonb := '[]'::jsonb;
  v_hidden_keys jsonb := '[]'::jsonb;
  v_seed_count integer := 0;
  v_anime_seeds integer[] := '{}'::integer[];
  v_manga_seeds integer[] := '{}'::integer[];
  v_seed1_type text := null;
  v_seed1_id integer := null;
  v_reason text := null;
  v_anime_recs integer[] := '{}'::integer[];
  v_manga_recs integer[] := '{}'::integer[];
  v_out_types text[] := '{}'::text[];
  v_out_ids integer[] := '{}'::integer[];
  v_a_len integer := 0;
  v_m_len integer := 0;
  v_i integer;
begin
  if v_uid is null then
    raise exception 'not authenticated';
  end if;
  v_user := v_uid::text;

  select p.vector, p.updated_at
  into v_profile, v_profile_updated_at
  from public.user_taste_profiles p
  where p.user_id = v_uid;

  if v_profile is not null then
    v_evidence := coalesce((v_profile->>'evidence')::double precision, 0);
    v_avoided := coalesce(v_profile->'avoided_tags', '[]'::jsonb);
    select coalesce(sqrt(sum(uv.uval * uv.uval)), 0)
    into v_unorm
    from (
      select value::double precision as uval
      from jsonb_each_text(coalesce(v_profile->'vector', '{}'::jsonb))
    ) uv;
  end if;

  v_w := case
    when v_evidence > 0 and v_unorm > 0
      then 0.20 * v_evidence / (v_evidence + 20.0)
    else 0.0
  end;

  -- Personalized anime NTY (returns AnimeCard fields + synopsis + banner_image)
  with candidates as (
    select
      a.id,
      a.title_english, a.title_romaji, a.title_native,
      a.cover_image_large, a.cover_image_medium, a.cover_image_color, a.banner_image,
      a.format, a.status,
      a.episodes as episode_count,
      a.season_year, a.start_date_year,
      a.average_score, a.popularity, a.trending, a.favourites, a.genres, a.created_at,
      left(coalesce(a.description_normalized, ''), 300) as synopsis
    from public.anime a
    where coalesce(a.is_adult, false) = false
      and a.catalogue_visibility = 'visible'
      and not ('Hentai' = any(coalesce(a.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(a.genres, '{}'::text[])))
      and coalesce(a.format, '') not in ('SPECIAL', 'MUSIC', 'TV_SHORT')
      and coalesce(a.average_score, 0) >= 80
      and not exists (
        select 1 from public.anime_user_lists ul
        where ul.user_id = v_user and ul.anime_id = a.id
      )
      and not exists (
        select 1 from public.taste_signal_events e
        where e.user_id = v_uid
          and e.media_type = 'ANIME'
          and e.media_id = a.id
          and e.event_type in ('deck_skip', 'deck_known')
          and e.created_at > now() - interval '365 days'
      )
    order by coalesce(a.popularity, 0) desc, coalesce(a.average_score, 0) desc, a.id desc
    limit greatest(v_anime_lim * 5, 60)
  ),
  scored as (
    select
      c.*,
      case
        when coalesce(max(c.popularity) over (), 0) > 0
          then coalesce(c.popularity, 0)::double precision / max(c.popularity) over ()
        else 0.0
      end as editorial_prior,
      least(greatest(
        case
          when v_w > 0 and coalesce(f.tnorm, 0) > 0
            then f.dot / (v_unorm * f.tnorm)
          else 0.0
        end
        + case when exists (
            select 1 from unnest(coalesce(c.genres, '{}'::text[])) as g
            where v_avoided ? ('genre:' || lower(g))
          ) then -0.5 else 0.0 end,
        -1.0), 1.0) as fit
    from candidates c
    left join lateral (
      select
        coalesce(sum(v.w::double precision * kv.value::double precision), 0.0) as dot,
        max(v.l2_norm)::double precision as tnorm
      from public.media_tag_vectors v
      join jsonb_each_text(coalesce(v_profile->'vector', '{}'::jsonb)) kv
        on kv.key = v.tag_key
      where v.media_type = 'ANIME'
        and v.media_id = c.id
    ) f on true
  ),
  picked as (
    select
      s.*,
      row_number() over (
        order by ((1.0 - v_w) * s.editorial_prior + v_w * s.fit) desc,
                 coalesce(s.popularity, 0) desc, s.id desc
      ) as rn
    from scored s
    order by ((1.0 - v_w) * s.editorial_prior + v_w * s.fit) desc,
             coalesce(s.popularity, 0) desc, s.id desc
    limit v_anime_lim
  )
  select coalesce(jsonb_agg(to_jsonb(p) - 'rn' - 'editorial_prior' - 'fit' order by p.rn), '[]'::jsonb)
  into v_anime_nty
  from picked p;

  -- Personalized manga NTY (returns MangaCard fields + synopsis + banner_image)
  with candidates as (
    select
      m.id,
      m.title_english, m.title_romaji, m.title_native,
      m.cover_image_large, m.cover_image_medium, m.cover_image_color, m.banner_image,
      m.format, m.status,
      m.chapters as chapter_count,
      m.volumes,
      m.start_date_year,
      m.average_score, m.popularity, m.trending, m.favourites, m.genres, m.created_at,
      left(coalesce(m.description_normalized, ''), 300) as synopsis
    from public.manga m
    where coalesce(m.is_adult, false) = false
      and m.catalogue_visibility = 'visible'
      and not ('Hentai' = any(coalesce(m.genres, '{}'::text[])))
      and not ('Ecchi' = any(coalesce(m.genres, '{}'::text[])))
      and coalesce(m.average_score, 0) >= 80
      and not exists (
        select 1 from public.manga_user_lists ul
        where ul.user_id = v_user and ul.manga_id = m.id
      )
      and not exists (
        select 1 from public.taste_signal_events e
        where e.user_id = v_uid
          and e.media_type = 'MANGA'
          and e.media_id = m.id
          and e.event_type in ('deck_skip', 'deck_known')
          and e.created_at > now() - interval '365 days'
      )
    order by coalesce(m.popularity, 0) desc, coalesce(m.average_score, 0) desc, m.id desc
    limit greatest(v_manga_lim * 5, 60)
  ),
  scored as (
    select
      c.*,
      case
        when coalesce(max(c.popularity) over (), 0) > 0
          then coalesce(c.popularity, 0)::double precision / max(c.popularity) over ()
        else 0.0
      end as editorial_prior,
      least(greatest(
        case
          when v_w > 0 and coalesce(f.tnorm, 0) > 0
            then f.dot / (v_unorm * f.tnorm)
          else 0.0
        end
        + case when exists (
            select 1 from unnest(coalesce(c.genres, '{}'::text[])) as g
            where v_avoided ? ('genre:' || lower(g))
          ) then -0.5 else 0.0 end,
        -1.0), 1.0) as fit
    from candidates c
    left join lateral (
      select
        coalesce(sum(v.w::double precision * kv.value::double precision), 0.0) as dot,
        max(v.l2_norm)::double precision as tnorm
      from public.media_tag_vectors v
      join jsonb_each_text(coalesce(v_profile->'vector', '{}'::jsonb)) kv
        on kv.key = v.tag_key
      where v.media_type = 'MANGA'
        and v.media_id = c.id
    ) f on true
  ),
  picked as (
    select
      s.*,
      row_number() over (
        order by ((1.0 - v_w) * s.editorial_prior + v_w * s.fit) desc,
                 coalesce(s.popularity, 0) desc, s.id desc
      ) as rn
    from scored s
    order by ((1.0 - v_w) * s.editorial_prior + v_w * s.fit) desc,
             coalesce(s.popularity, 0) desc, s.id desc
    limit v_manga_lim
  )
  select coalesce(jsonb_agg(to_jsonb(p) - 'rn' - 'editorial_prior' - 'fit' order by p.rn), '[]'::jsonb)
  into v_manga_nty
  from picked p;

  -- Seeds for because_you: top positive taste signal events (or high-rated library entry fallback)
  with positive as (
    select e.media_type, e.media_id, sum(e.event_strength) as s, max(e.created_at) as last_at
    from public.taste_signal_events e
    where e.user_id = v_uid
      and e.event_strength > 0
    group by e.media_type, e.media_id
  ),
  ranked as (
    select p.media_type, p.media_id,
           row_number() over (order by p.s desc, p.last_at desc, p.media_type, p.media_id) as rn
    from positive p
  )
  select
    count(*)::integer,
    coalesce(array_agg(r.media_id) filter (where r.media_type = 'ANIME'), '{}'::integer[]),
    coalesce(array_agg(r.media_id) filter (where r.media_type = 'MANGA'), '{}'::integer[]),
    max(r.media_type) filter (where r.rn = 1),
    max(r.media_id) filter (where r.rn = 1)
  into v_seed_count, v_anime_seeds, v_manga_seeds, v_seed1_type, v_seed1_id
  from ranked r
  where r.rn <= 3;

  if v_seed_count < 2 then
    -- Fallback to top high-rated list entry if user hasn't accumulated 2 taste signals yet
    with fallback_seed as (
      select 'ANIME'::text as mt, al.anime_id as mid, coalesce(al.rating, 0) as rt, al.updated_at
      from public.anime_user_lists al
      where al.user_id = v_user and al.list_type in ('COMPLETED', 'WATCHING') and coalesce(al.rating, 0) >= 8
      union all
      select 'MANGA'::text as mt, ml.manga_id as mid, coalesce(ml.rating, 0) as rt, ml.updated_at
      from public.manga_user_lists ml
      where ml.user_id = v_user and ml.list_type in ('COMPLETED', 'READING') and coalesce(ml.rating, 0) >= 8
      order by rt desc, updated_at desc
      limit 1
    )
    select fs.mt, fs.mid into v_seed1_type, v_seed1_id from fallback_seed fs;
    if v_seed1_type = 'ANIME' then v_anime_seeds := array[v_seed1_id];
    elsif v_seed1_type = 'MANGA' then v_manga_seeds := array[v_seed1_id];
    end if;
  end if;

  if v_seed1_id is not null then
    if v_seed1_type = 'ANIME' then
      select coalesce(nullif(a.title_english, ''), a.title_romaji) into v_reason
      from public.anime a where a.id = v_seed1_id;
    else
      select coalesce(nullif(m.title_english, ''), m.title_romaji) into v_reason
      from public.manga m where m.id = v_seed1_id;
    end if;

    if array_length(v_anime_seeds, 1) is not null then
      select array_agg(x.media_id order by x.score desc, x.media_id desc)
      into v_anime_recs
      from public.recommend_ids_similar_to_seeds('ANIME', v_anime_seeds, v_because_lim, false) x;
    end if;
    if array_length(v_manga_seeds, 1) is not null then
      select array_agg(x.media_id order by x.score desc, x.media_id desc)
      into v_manga_recs
      from public.recommend_ids_similar_to_seeds('MANGA', v_manga_seeds, v_because_lim, false) x;
    end if;

    v_a_len := coalesce(array_length(v_anime_recs, 1), 0);
    v_m_len := coalesce(array_length(v_manga_recs, 1), 0);
    for v_i in 1..greatest(v_a_len, v_m_len) loop
      if v_i <= v_a_len and coalesce(array_length(v_out_ids, 1), 0) < v_because_lim then
        v_out_types := v_out_types || 'ANIME'::text;
        v_out_ids := v_out_ids || v_anime_recs[v_i];
      end if;
      if v_i <= v_m_len and coalesce(array_length(v_out_ids, 1), 0) < v_because_lim then
        v_out_types := v_out_types || 'MANGA'::text;
        v_out_ids := v_out_ids || v_manga_recs[v_i];
      end if;
    end loop;

    with ordered as (
      select t.mt, t.mi, t.ord
      from unnest(v_out_types, v_out_ids) with ordinality as t(mt, mi, ord)
    ),
    cards as (
      select
        o.ord,
        'ANIME'::text as media_type,
        a.id as media_id,
        coalesce(nullif(a.title_english, ''), a.title_romaji) as title,
        a.cover_image_large,
        a.cover_image_medium,
        a.cover_image_color,
        a.banner_image,
        a.genres,
        a.average_score,
        a.format,
        coalesce(a.season_year, a.start_date_year) as year,
        left(coalesce(a.description_normalized, ''), 300) as synopsis,
        a.episodes,
        null::integer as chapters,
        null::integer as volumes,
        v_reason as reason_title,
        rt.realm
      from ordered o
      join public.anime a on o.mt = 'ANIME' and a.id = o.mi
      left join public.media_realm_tier rt on rt.media_type = 'ANIME' and rt.media_id = a.id
      where a.catalogue_visibility = 'visible'
        and not exists (
          select 1 from public.taste_signal_events e
          where e.user_id = v_uid and e.media_type = 'ANIME' and e.media_id = a.id
            and (
              e.event_type in ('deck_love', 'deck_known')
              or (e.event_type = 'deck_skip' and e.created_at > now() - interval '365 days')
            )
        )
      union all
      select
        o.ord,
        'MANGA'::text as media_type,
        m.id as media_id,
        coalesce(nullif(m.title_english, ''), m.title_romaji) as title,
        m.cover_image_large,
        m.cover_image_medium,
        m.cover_image_color,
        m.banner_image,
        m.genres,
        m.average_score,
        m.format,
        m.start_date_year as year,
        left(coalesce(m.description_normalized, ''), 300) as synopsis,
        null::integer as episodes,
        m.chapters,
        m.volumes,
        v_reason as reason_title,
        rt.realm
      from ordered o
      join public.manga m on o.mt = 'MANGA' and m.id = o.mi
      left join public.media_realm_tier rt on rt.media_type = 'MANGA' and rt.media_id = m.id
      where m.catalogue_visibility = 'visible'
        and not exists (
          select 1 from public.taste_signal_events e
          where e.user_id = v_uid and e.media_type = 'MANGA' and e.media_id = m.id
            and (
              e.event_type in ('deck_love', 'deck_known')
              or (e.event_type = 'deck_skip' and e.created_at > now() - interval '365 days')
            )
        )
    )
    select coalesce(jsonb_agg(to_jsonb(c) - 'ord' order by c.ord), '[]'::jsonb)
    into v_because
    from cards c;
  end if;

  select coalesce(
    jsonb_agg(distinct (lower(e.media_type) || '-' || e.media_id::text)),
    '[]'::jsonb
  )
  into v_hidden_keys
  from public.taste_signal_events e
  where e.user_id = v_uid
    and e.event_type in ('deck_skip', 'deck_known')
    and e.created_at > now() - interval '365 days';

  return jsonb_build_object(
    'anime_new_to_you', v_anime_nty,
    'manga_new_to_you', v_manga_nty,
    'because_you', v_because,
    'hidden_keys', v_hidden_keys,
    'profile_updated_at', v_profile_updated_at
  );
end;
$$;

revoke all on function public.discover_personal_delta_v1(integer, integer, integer) from public, anon, authenticated;
grant execute on function public.discover_personal_delta_v1(integer, integer, integer) to authenticated, service_role;

-- Populate the candidate pool initially when vector/realm materialized views exist
do $$
begin
  if to_regclass('public.media_tag_vectors') is not null
     and to_regclass('public.media_realm_tier') is not null then
    perform public.refresh_taste_deck_candidate_pool();
  end if;
end $$;

commit;
