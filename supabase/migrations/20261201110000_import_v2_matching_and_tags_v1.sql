-- PREPARED ONLY: owner approval required to deploy.
-- Import v2 per-user manual match overrides, normalized title + year fallback
-- matching (excluding adult titles), and additive library_tags support.
begin;
set local lock_timeout = '3s';
set local search_path = public, extensions;

-- ---------------------------------------------------------------------------------------------------------------------
-- Per-user manual match overrides (private to the acting user; cascades on account deletion)
-- ---------------------------------------------------------------------------------------------------------------------
create table if not exists public.user_import_match_overrides (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  provider text not null check (provider in ('anilist', 'myanimelist')),
  medium text not null check (medium in ('anime', 'manga')),
  external_id text not null check (length(external_id) between 1 and 100),
  media_id integer not null check (media_id > 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint user_import_match_overrides_uniq unique (user_id, provider, medium, external_id)
);

create index if not exists user_import_match_overrides_user_updated_idx
  on public.user_import_match_overrides (user_id, updated_at desc);

alter table public.user_import_match_overrides enable row level security;

drop policy if exists user_import_match_overrides_select_own on public.user_import_match_overrides;
create policy user_import_match_overrides_select_own
  on public.user_import_match_overrides for select to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists user_import_match_overrides_insert_own on public.user_import_match_overrides;
create policy user_import_match_overrides_insert_own
  on public.user_import_match_overrides for insert to authenticated
  with check ((select auth.uid()) = user_id);

drop policy if exists user_import_match_overrides_update_own on public.user_import_match_overrides;
create policy user_import_match_overrides_update_own
  on public.user_import_match_overrides for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

drop policy if exists user_import_match_overrides_delete_own on public.user_import_match_overrides;
create policy user_import_match_overrides_delete_own
  on public.user_import_match_overrides for delete to authenticated
  using ((select auth.uid()) = user_id);

revoke all on table public.user_import_match_overrides from public, anon;
grant select, insert, update, delete on table public.user_import_match_overrides to authenticated;
grant all on table public.user_import_match_overrides to service_role;

-- ---------------------------------------------------------------------------------------------------------------------
-- Locale-independent normalized title matching helper + partial non-adult catalogue indexes
-- ---------------------------------------------------------------------------------------------------------------------
create or replace function public._import_v2_norm_title(p_raw text) returns text
language sql
immutable
set search_path = public, extensions
as $$
  select nullif(
    regexp_replace(
      lower(normalize(btrim(coalesce(p_raw, '')), NFKC)),
      E'[\\s\\u0021-\\u002F\\u003A-\\u0040\\u005B-\\u0060\\u007B-\\u007E\\u2000-\\u206F\\u3000-\\u303F・〜～「」『』【】（）]+',
      '',
      'g'
    ),
    ''
  );
$$;

create index if not exists anime_import_norm_en_idx
  on public.anime (public._import_v2_norm_title(title_english))
  where is_adult is not true;
create index if not exists anime_import_norm_ro_idx
  on public.anime (public._import_v2_norm_title(title_romaji))
  where is_adult is not true;
create index if not exists anime_import_norm_na_idx
  on public.anime (public._import_v2_norm_title(title_native))
  where is_adult is not true;

create index if not exists manga_import_norm_en_idx
  on public.manga (public._import_v2_norm_title(title_english))
  where is_adult is not true;
create index if not exists manga_import_norm_ro_idx
  on public.manga (public._import_v2_norm_title(title_romaji))
  where is_adult is not true;
create index if not exists manga_import_norm_na_idx
  on public.manga (public._import_v2_norm_title(title_native))
  where is_adult is not true;

-- ---------------------------------------------------------------------------------------------------------------------
-- Import v2 value validation, baseline row reads, additive tags merge & storage
-- ---------------------------------------------------------------------------------------------------------------------
create or replace function public._import_v2_values(p_values jsonb, p_medium text) returns jsonb
language plpgsql
immutable
set search_path = public, extensions
as $$
#variable_conflict use_variable
declare
  v jsonb := '{}';
  k text;
  a jsonb;
  t jsonb;
  raw numeric;
  scale text;
  maximum integer;
  rating integer;
  normalized_status text;
begin
  if jsonb_typeof(p_values) <> 'object' or octet_length(p_values::text) > 65536 then
    raise exception 'INVALID_VALUES';
  end if;
  a := coalesce(p_values->'unavailable_fields', '[]');
  if jsonb_typeof(a) <> 'array' or jsonb_array_length(a) > 32
     or exists(select 1 from jsonb_array_elements(a) e where jsonb_typeof(e) <> 'string') then
    raise exception 'INVALID_UNAVAILABLE_FIELDS';
  end if;
  select coalesce(jsonb_agg(x order by x), '[]') into a
  from (select distinct value x from jsonb_array_elements_text(a)) q;
  v := jsonb_build_object('unavailable_fields', a);

  if p_values->>'status' is not null and not(a ? 'status') then
    normalized_status := public._import_v2_status(p_values->>'status', p_medium);
    if normalized_status is null or (p_medium = 'anime' and normalized_status = 'READING')
       or (p_medium = 'manga' and normalized_status = 'WATCHING') then
      raise exception 'INVALID_STATUS';
    end if;
    v := v || jsonb_build_object('status', normalized_status);
  end if;

  foreach k in array array['progress','volumes_progress','repeat_count'] loop
    if p_values->>k is not null and not(a ? k) then
      if jsonb_typeof(p_values->k) <> 'number' or (p_values->>k) !~ '^[0-9]{1,9}$' then
        raise exception 'INVALID_COUNT';
      end if;
      if k = 'volumes_progress' and p_medium <> 'manga' then
        raise exception 'INVALID_VOLUMES';
      end if;
      v := v || jsonb_build_object(k, (p_values->>k)::integer);
    end if;
  end loop;

  foreach k in array array['progress_label','unit_id','notes','started_raw','finished_raw','source_list_options'] loop
    if p_values->>k is not null and not(a ? k)
       and not(k in ('unit_id','progress_label') and a ? 'progress')
       and not(k in ('started_raw','finished_raw') and a ? 'dates')
       and btrim(p_values->>k) <> '' then
      if jsonb_typeof(p_values->k) <> 'string' or length(p_values->>k) > 16384 then
        raise exception 'INVALID_TEXT';
      end if;
      if k = 'unit_id' and (p_values->>k) !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        raise exception 'INVALID_UNIT';
      end if;
      v := v || jsonb_build_object(k, p_values->>k);
    end if;
  end loop;

  foreach k in array array['private','hidden_from_status_lists'] loop
    if p_values->>k is not null and not(a ? k or a ? 'privacy') then
      if jsonb_typeof(p_values->k) <> 'boolean' then
        raise exception 'INVALID_PRIVACY';
      end if;
      v := v || jsonb_build_object(k, p_values->k);
    end if;
  end loop;

  if p_values->'custom_lists' is not null and jsonb_typeof(p_values->'custom_lists') <> 'null' and not(a ? 'custom_lists') then
    if jsonb_typeof(p_values->'custom_lists') <> 'array' or jsonb_array_length(p_values->'custom_lists') > 100
       or exists(select 1 from jsonb_array_elements(p_values->'custom_lists') e where jsonb_typeof(e) <> 'string' or length(e#>>'{}') > 200) then
      raise exception 'INVALID_MEMBERSHIPS';
    end if;
    select coalesce(jsonb_agg(x order by x), '[]') into t
    from (select distinct value x from jsonb_array_elements_text(p_values->'custom_lists') where btrim(value) <> '') q;
    if jsonb_array_length(t) > 0 then v := v || jsonb_build_object('custom_lists', t); end if;
  end if;

  if p_values->'tags' is not null and jsonb_typeof(p_values->'tags') <> 'null' and not(a ? 'tags') then
    if jsonb_typeof(p_values->'tags') <> 'array' or jsonb_array_length(p_values->'tags') > 100
       or exists(select 1 from jsonb_array_elements(p_values->'tags') e where jsonb_typeof(e) <> 'string' or length(e#>>'{}') > 200) then
      raise exception 'INVALID_TAGS';
    end if;
    with clean as (
      select distinct on (lower(tag collate "und-x-icu"))
             tag,
             ord
      from (
        select normalize(btrim(val, E' \t\r\n'), NFC) as tag, ord
        from jsonb_array_elements_text(p_values->'tags') with ordinality as u(val, ord)
      ) s
      where char_length(tag) between 1 and 24
      order by lower(tag collate "und-x-icu"), ord
    ),
    bounded as (
      select tag from clean order by ord limit 10
    )
    select coalesce(jsonb_agg(tag order by lower(tag collate "und-x-icu")), '[]'::jsonb) into t from bounded;
    if jsonb_array_length(t) > 0 then v := v || jsonb_build_object('tags', t); end if;
  end if;

  if nullif(p_values->>'score_raw', '') is not null
     and not(a ? 'score_raw' or a ? 'score' or a ? 'score_scale' or a ? 'normalized_rating') then
    if (p_values->>'score_raw') !~ '^[0-9]{1,3}(\.[0-9]{1,3})?$' then
      raise exception 'INVALID_SCORE';
    end if;
    raw := (p_values->>'score_raw')::numeric;
    if raw > 0 then
      scale := p_values->>'score_scale';
      maximum := case scale
        when 'POINT_100' then 100
        when 'POINT_10' then 10
        when 'POINT_10_DECIMAL' then 10
        when 'MAL_10' then 10
        when 'POINT_5' then 5
        when 'POINT_3' then 3
      end;
      if maximum is null or raw > maximum then raise exception 'INVALID_SCORE_SCALE'; end if;
      if p_values->>'normalized_rating' is not null then
        if jsonb_typeof(p_values->'normalized_rating') <> 'number'
           or (p_values->>'normalized_rating') !~ '^([1-9]|10)$' then
          raise exception 'INVALID_RATING';
        end if;
        rating := (p_values->>'normalized_rating')::integer;
      else
        rating := greatest(1, least(10, round(raw * 10 / maximum)::integer));
      end if;
      v := v || jsonb_build_object('score_raw', trim_scale(raw)::text, 'score_scale', scale, 'normalized_rating', rating);
    end if;
  end if;
  return v;
end;
$$;

create or replace function public._import_v2_row(
  p_user text,
  p_medium text,
  p_media integer,
  p_lock boolean default false
) returns jsonb
language plpgsql
set search_path = public, extensions
as $$
#variable_conflict use_variable
declare
  r jsonb;
  tags_arr jsonb := '[]'::jsonb;
begin
  if p_medium = 'anime' then
    if p_lock then
      select to_jsonb(l) into r from public.anime_user_lists l where user_id = p_user and anime_id = p_media for update;
    else
      select to_jsonb(l) into r from public.anime_user_lists l where user_id = p_user and anime_id = p_media;
    end if;
  else
    if p_lock then
      select to_jsonb(l) into r from public.manga_user_lists l where user_id = p_user and manga_id = p_media for update;
    else
      select to_jsonb(l) into r from public.manga_user_lists l where user_id = p_user and manga_id = p_media;
    end if;
  end if;
  if r is null then return null; end if;

  if to_regclass('public.library_tags') is not null then
    select coalesce(jsonb_agg(t.tag order by t.tag_key), '[]'::jsonb) into tags_arr
    from public.library_tags t
    where t.user_id = p_user::uuid and t.medium = p_medium and t.media_id = p_media;
  end if;

  return jsonb_build_object(
    'status', r->'list_type',
    'progress', r->'progress',
    'progress_label', r->'progress_label',
    'unit_id', r->'unit_id',
    'volumes_progress', r->'volumes_progress',
    'score_raw', trim_scale((r->>'score_raw')::numeric)::text,
    'score_scale', r->'score_scale',
    'normalized_rating', r->'rating',
    'notes', r->'notes',
    'repeat_count', r->'repeat_count',
    'started_raw', r->'started_raw',
    'finished_raw', r->'finished_raw',
    'private', r->'entry_private',
    'custom_lists', r->'source_custom_lists',
    'hidden_from_status_lists', r->'source_hidden',
    'source_list_options', r->'source_list_options',
    'tags', tags_arr,
    'unavailable_fields', '[]'::jsonb,
    'server_revision', r->'server_revision',
    'lifecycle_id', r->'lifecycle_id'
  );
end;
$$;

create or replace function public._import_v2_target(
  p_current jsonb,
  p_incoming jsonb,
  p_fields jsonb,
  p_medium text
) returns jsonb
language plpgsql
immutable
set search_path = public, extensions
as $$
#variable_conflict use_variable
declare
  t jsonb := coalesce(p_current, jsonb_build_object(
    'status', case p_medium when 'manga' then 'READING' else 'WATCHING' end,
    'progress', 0,
    'progress_label', null,
    'unit_id', null,
    'volumes_progress', null,
    'score_raw', null,
    'score_scale', null,
    'normalized_rating', null,
    'notes', null,
    'repeat_count', 0,
    'started_raw', null,
    'finished_raw', null,
    'private', false,
    'custom_lists', '[]'::jsonb,
    'hidden_from_status_lists', false,
    'source_list_options', null,
    'tags', '[]'::jsonb,
    'unavailable_fields', '[]'::jsonb
  ));
  f text;
  k text;
  merged_tags jsonb;
  existing_count integer;
begin
  for f in select value from jsonb_array_elements_text(p_fields) loop
    if f = 'progress' then
      if p_incoming ? 'progress' then
        if (t->'progress') is distinct from (p_incoming->'progress') then
          t := t || jsonb_build_object('unit_id', null, 'progress_label', null);
        end if;
        t := t || jsonb_build_object('progress', p_incoming->'progress');
      end if;
      if p_incoming ? 'progress_label' and not(p_incoming ? 'unit_id')
         and (t->'progress_label') is distinct from (p_incoming->'progress_label') then
        t := t || jsonb_build_object('unit_id', null);
      end if;
      if p_incoming ? 'unit_id' and not(p_incoming ? 'progress_label')
         and (t->'unit_id') is distinct from (p_incoming->'unit_id') then
        t := t || jsonb_build_object('progress_label', null);
      end if;
      foreach k in array array['unit_id','progress_label'] loop
        if p_incoming ? k then t := t || jsonb_build_object(k, p_incoming->k); end if;
      end loop;
    elsif f = 'tags' then
      if p_incoming ? 'tags' and jsonb_typeof(p_incoming->'tags') = 'array' then
        existing_count := jsonb_array_length(coalesce(t->'tags', '[]'::jsonb));
        if existing_count < 10 then
          with cur_tags as (
            select tag, lower(tag collate "und-x-icu") as tag_key
            from (
              select normalize(btrim(value, E' \t\r\n'), NFC) as tag
              from jsonb_array_elements_text(coalesce(t->'tags', '[]'::jsonb))
            ) s
            where char_length(tag) between 1 and 24
          ),
          fresh_tags as (
            select tag, tag_key, ord
            from (
              select distinct on (lower(tag collate "und-x-icu"))
                     tag, lower(tag collate "und-x-icu") as tag_key, ord
              from (
                select normalize(btrim(val, E' \t\r\n'), NFC) as tag, ord
                from jsonb_array_elements_text(p_incoming->'tags') with ordinality as u(val, ord)
              ) s
              where char_length(tag) between 1 and 24
              order by lower(tag collate "und-x-icu"), ord
            ) d
            where not exists (select 1 from cur_tags c where c.tag_key = d.tag_key)
            order by ord
            limit greatest(0, 10 - existing_count)
          ),
          combined as (
            select tag, tag_key from cur_tags
            union all
            select tag, tag_key from fresh_tags
          )
          select coalesce(jsonb_agg(tag order by tag_key), '[]'::jsonb) into merged_tags from combined;
          t := t || jsonb_build_object('tags', merged_tags);
        end if;
      end if;
    else
      for k in select unnest(case f
        when 'status' then array['status']
        when 'score' then array['score_raw','score_scale','normalized_rating']
        when 'notes' then array['notes']
        when 'privacy' then array['private','hidden_from_status_lists']
        when 'volumes_progress' then array['volumes_progress']
        when 'repeat_count' then array['repeat_count']
        when 'dates' then array['started_raw','finished_raw']
        when 'custom_lists' then array['custom_lists']
        when 'source_options' then array['source_list_options']
        else array[]::text[]
      end) loop
        if p_incoming ? k then t := t || jsonb_build_object(k, p_incoming->k); end if;
      end loop;
    end if;
  end loop;
  return t;
end;
$$;

create or replace function public._import_v2_changed(
  p_current jsonb,
  p_incoming jsonb,
  p_medium text
) returns jsonb
language plpgsql
immutable
set search_path = public, extensions
as $$
#variable_conflict use_variable
declare
  f text;
  changed jsonb := '[]';
begin
  foreach f in array array['status','progress','score','notes','privacy','volumes_progress','repeat_count','dates','custom_lists','source_options','tags'] loop
    if public._import_v2_target(p_current, p_incoming, jsonb_build_array(f), p_medium) is distinct from p_current then
      changed := changed || jsonb_build_array(f);
    end if;
  end loop;
  return changed;
end;
$$;

create or replace function public._import_v2_store(
  p_user text,
  p_medium text,
  p_media integer,
  p_target jsonb,
  p_insert boolean
) returns jsonb
language plpgsql
set search_path = public, extensions
as $$
declare
  v_existing integer := 0;
  v_room integer := 0;
begin
  if p_medium = 'anime' then
    if p_insert then
      insert into public.anime_user_lists(
        user_id, anime_id, list_type, progress, unit_id, progress_label, notes, rating,
        score_raw, score_scale, repeat_count, started_raw, finished_raw, entry_private,
        source_custom_lists, source_hidden, source_list_options
      )
      values(
        p_user, p_media, p_target->>'status', (p_target->>'progress')::integer,
        (p_target->>'unit_id')::uuid, p_target->>'progress_label', p_target->>'notes',
        (p_target->>'normalized_rating')::integer, (p_target->>'score_raw')::numeric,
        p_target->>'score_scale', (p_target->>'repeat_count')::integer,
        p_target->>'started_raw', p_target->>'finished_raw', (p_target->>'private')::boolean,
        p_target->'custom_lists', (p_target->>'hidden_from_status_lists')::boolean,
        p_target->>'source_list_options'
      );
    else
      update public.anime_user_lists set
        list_type = p_target->>'status',
        progress = (p_target->>'progress')::integer,
        unit_id = (p_target->>'unit_id')::uuid,
        progress_label = p_target->>'progress_label',
        notes = p_target->>'notes',
        rating = (p_target->>'normalized_rating')::integer,
        score_raw = (p_target->>'score_raw')::numeric,
        score_scale = p_target->>'score_scale',
        repeat_count = (p_target->>'repeat_count')::integer,
        started_raw = p_target->>'started_raw',
        finished_raw = p_target->>'finished_raw',
        entry_private = (p_target->>'private')::boolean,
        source_custom_lists = p_target->'custom_lists',
        source_hidden = (p_target->>'hidden_from_status_lists')::boolean,
        source_list_options = p_target->>'source_list_options'
      where user_id = p_user and anime_id = p_media;
    end if;
  else
    if p_insert then
      insert into public.manga_user_lists(
        user_id, manga_id, list_type, progress, unit_id, progress_label, notes, rating,
        score_raw, score_scale, repeat_count, volumes_progress, started_raw, finished_raw,
        entry_private, source_custom_lists, source_hidden, source_list_options
      )
      values(
        p_user, p_media, p_target->>'status', (p_target->>'progress')::integer,
        (p_target->>'unit_id')::uuid, p_target->>'progress_label', p_target->>'notes',
        (p_target->>'normalized_rating')::integer, (p_target->>'score_raw')::numeric,
        p_target->>'score_scale', (p_target->>'repeat_count')::integer,
        (p_target->>'volumes_progress')::integer, p_target->>'started_raw',
        p_target->>'finished_raw', (p_target->>'private')::boolean,
        p_target->'custom_lists', (p_target->>'hidden_from_status_lists')::boolean,
        p_target->>'source_list_options'
      );
    else
      update public.manga_user_lists set
        list_type = p_target->>'status',
        progress = (p_target->>'progress')::integer,
        unit_id = (p_target->>'unit_id')::uuid,
        progress_label = p_target->>'progress_label',
        notes = p_target->>'notes',
        rating = (p_target->>'normalized_rating')::integer,
        score_raw = (p_target->>'score_raw')::numeric,
        score_scale = p_target->>'score_scale',
        repeat_count = (p_target->>'repeat_count')::integer,
        volumes_progress = (p_target->>'volumes_progress')::integer,
        started_raw = p_target->>'started_raw',
        finished_raw = p_target->>'finished_raw',
        entry_private = (p_target->>'private')::boolean,
        source_custom_lists = p_target->'custom_lists',
        source_hidden = (p_target->>'hidden_from_status_lists')::boolean,
        source_list_options = p_target->>'source_list_options'
      where user_id = p_user and manga_id = p_media;
    end if;
  end if;

  if to_regclass('public.library_tags') is not null
     and p_target ? 'tags'
     and jsonb_typeof(p_target->'tags') = 'array'
     and jsonb_array_length(p_target->'tags') > 0 then
    select count(*) into v_existing
    from public.library_tags lt
    where lt.user_id = p_user::uuid and lt.medium = p_medium and lt.media_id = p_media;
    v_room := greatest(0, 10 - v_existing);
    if v_room > 0 then
      with cand as (
        select distinct on (lower(tag collate "und-x-icu"))
               tag, lower(tag collate "und-x-icu") as tag_key, ord
        from (
          select normalize(btrim(val, E' \t\r\n'), NFC) as tag, ord
          from jsonb_array_elements_text(p_target->'tags') with ordinality as u(val, ord)
        ) s
        where char_length(tag) between 1 and 24
        order by lower(tag collate "und-x-icu"), ord
      ),
      fresh as (
        select c.tag
        from cand c
        where not exists (
          select 1 from public.library_tags lt
          where lt.user_id = p_user::uuid and lt.medium = p_medium and lt.media_id = p_media and lt.tag_key = c.tag_key
        )
        order by c.ord
        limit v_room
      )
      insert into public.library_tags(user_id, medium, media_id, tag)
      select p_user::uuid, p_medium, p_media, f.tag from fresh f
      on conflict on constraint library_tags_pkey do nothing;
    end if;
  end if;

  return public._import_v2_row(p_user, p_medium, p_media);
end;
$$;

-- ---------------------------------------------------------------------------------------------------------------------
-- prepare_import_chunk_v2:
--   1. public.user_import_match_overrides (acting user)
--   2. public.provider_entry_refs
--   3. unique public.anime / public.manga external ID match
--   4. unambiguous non-adult normalized title + optional release_year fallback
--   Plus preserves W4 _import_item_adult_guard_v1 semantics and persists non-adult manual matches per-user.
-- ---------------------------------------------------------------------------------------------------------------------
create or replace function public.prepare_import_chunk_v2(
  p_job_id uuid,
  p_items jsonb,
  p_exhausted_media jsonb default '{}'
) returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
#variable_conflict use_variable
declare
  uid uuid := auth.uid();
  j public.library_import_jobs%rowtype;
  old public.library_import_items%rowtype;
  it jsonb;
  inc jsonb;
  cur jsonb;
  fields jsonb;
  medium text;
  external text;
  title text;
  med integer;
  found_ref boolean;
  resolved boolean;
  override_med integer;
  fallback_matched boolean := false;
  manual integer;
  disposition text;
  detail text;
  h text;
  m text;
  complete boolean;
  merged jsonb;
  t_en text;
  t_ro text;
  t_na text;
  norm_titles text[];
  yr integer;
  fmt text;
  candidates integer[];
begin
  if uid is null then raise exception 'UNAUTHENTICATED'; end if;
  perform pg_advisory_xact_lock(hashtextextended('kuro.library.account:' || uid::text, 0));
  select * into j from public.library_import_jobs where id = p_job_id and user_id = uid for update;
  if not found then raise exception 'NOT_AUTHORIZED'; end if;
  if j.contract_version <> 2 then raise exception 'CONTRACT_VERSION_MISMATCH'; end if;
  if j.phase not in ('preparing','reviewing') then raise exception 'JOB_NOT_PREPARING'; end if;
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) > 100
     or jsonb_typeof(p_exhausted_media) is distinct from 'object' then
    raise exception 'INVALID_PAYLOAD';
  end if;
  if exists(select 1 from jsonb_each(p_exhausted_media) e where not(j.selection->'media' ? e.key) or jsonb_typeof(e.value) <> 'boolean') then
    raise exception 'INVALID_COVERAGE';
  end if;

  for it in select value from jsonb_array_elements(p_items) loop
    medium := lower(it->>'medium');
    external := it->>'external_id';
    manual := null;
    if jsonb_typeof(it) <> 'object' or medium is null or not(j.selection->'media' ? medium)
       or external is null or length(external) > 100 then
      raise exception 'INVALID_ITEM';
    end if;
    if it->>'resolved_media_id' is not null then
      if jsonb_typeof(it->'resolved_media_id') <> 'number' or (it->>'resolved_media_id') !~ '^[1-9][0-9]{0,9}$'
         or (it->>'resolved_media_id')::numeric > 2147483647 then
        raise exception 'INVALID_MAPPING';
      end if;
      manual := (it->>'resolved_media_id')::integer;
    end if;

    title := left(coalesce(nullif(it->>'title',''), case medium when 'anime' then 'Anime ' else 'Manga ' end || external), 500);
    med := null; cur := null; resolved := false; found_ref := false; override_med := null; fallback_matched := false;
    detail := null; fields := '[]'; disposition := null;

    begin
      if jsonb_typeof(it->'external_id') <> 'string' or external !~ '^[0-9]{1,10}$'
         or external::numeric > 2147483647 or external::numeric < 1 then
        raise exception 'INVALID_EXTERNAL_ID';
      end if;
      inc := public._import_v2_values(it->'values', medium);
      if not(inc ? 'status') then raise exception 'MISSING_STATUS'; end if;
    exception when others then
      disposition := 'invalid';
      detail := case sqlerrm
        when 'INVALID_EXTERNAL_ID' then 'Invalid provider ID'
        when 'INVALID_STATUS' then 'Unsupported status'
        else 'Invalid source values'
      end;
      inc := jsonb_build_object('unavailable_fields', '[]'::jsonb);
    end;

    h := encode(digest(inc::text, 'sha256'), 'hex');
    select * into old from public.library_import_items lii
    where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external for update;

    if found then
      if old.terminal or old.decision_hash is not null then
        if old.request_hash <> h or manual is not null then raise exception 'SOURCE_ALREADY_DECIDED'; end if;
        continue;
      end if;
      if exists(select 1 from jsonb_each(old.incoming - 'custom_lists' - 'unavailable_fields' - 'tags') x
                where inc ? x.key and (inc->x.key) is distinct from x.value) then
        update public.library_import_items lii
        set disposition = 'source_changed', detail = 'Contradictory values across source appearances', changed_fields = '[]'
        where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;
        continue;
      end if;
      if old.disposition = 'source_changed' then continue; end if;

      inc := old.incoming || inc;
      select coalesce(jsonb_agg(x order by x), '[]') into merged
      from (
        select distinct value x
        from jsonb_array_elements_text(coalesce(old.incoming->'unavailable_fields', '[]') || coalesce(inc->'unavailable_fields', '[]'))
        where not(inc ? value)
      ) q;
      inc := inc || jsonb_build_object('unavailable_fields', merged);

      if old.incoming ? 'custom_lists' or inc ? 'custom_lists' then
        select coalesce(jsonb_agg(x order by x), '[]') into merged
        from (select distinct value x from jsonb_array_elements_text(coalesce(old.incoming->'custom_lists','[]') || coalesce(inc->'custom_lists','[]'))) q;
        inc := inc || jsonb_build_object('custom_lists', merged);
      end if;

      if old.incoming ? 'tags' or inc ? 'tags' then
        with cand as (
          select distinct on (lower(tag collate "und-x-icu"))
                 tag, lower(tag collate "und-x-icu") as tag_key, ord
          from (
            select normalize(btrim(val, E' \t\r\n'), NFC) as tag, ord
            from jsonb_array_elements_text(coalesce(old.incoming->'tags','[]') || coalesce(inc->'tags','[]')) with ordinality as u(val, ord)
          ) s
          where char_length(tag) between 1 and 24
          order by lower(tag collate "und-x-icu"), ord
        ),
        bounded as (select tag, tag_key from cand order by ord limit 10)
        select coalesce(jsonb_agg(tag order by tag_key), '[]') into merged from bounded;
        inc := inc || jsonb_build_object('tags', merged);
      end if;

      h := encode(digest(inc::text, 'sha256'), 'hex');
      if j.phase = 'reviewing' and inc is distinct from old.incoming then
        update public.library_import_items lii
        set disposition = 'source_changed', detail = 'Source values changed after review became ready', changed_fields = '[]'
        where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;
        continue;
      end if;

      if old.media_id is not null and (manual is null or (old.manual_resolved and manual = old.media_id)) and inc->>'unit_id' is not null
         and not exists(select 1 from public.catalogue_units u
                        where u.id = (inc->>'unit_id')::uuid and u.medium = medium
                          and (case medium when 'anime' then u.anime_id else u.manga_id end) = old.media_id
                          and (not(inc ? 'progress_label') or u.label = inc->>'progress_label')) then
        update public.library_import_items lii
        set incoming = inc, request_hash = h, disposition = 'invalid',
            detail = 'Source unit does not belong to the matched title or label', changed_fields = '[]'
        where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;
        continue;
      end if;

      if manual is not null and old.manual_resolved and old.media_id = manual then
        update public.library_import_items lii
        set incoming = inc, request_hash = h,
            changed_fields = case when old.current_values is null then old.changed_fields
                                  else public._import_v2_changed(old.current_values, inc, medium) end
        where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;
        continue;
      end if;

      if manual is null then
        update public.library_import_items lii
        set incoming = inc, request_hash = h,
            changed_fields = case when lii.current_values is not null then public._import_v2_changed(lii.current_values, inc, medium)
                                  else lii.changed_fields end,
            disposition = case when lii.current_values is not null then
                            case when jsonb_array_length(public._import_v2_changed(lii.current_values, inc, medium)) = 0
                                 then 'existing' else 'changes' end
                            else lii.disposition end
        where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;
        continue;
      end if;
    elsif coalesce((j.exhausted_media->>medium)::boolean, false) then
      raise exception 'SOURCE_ALREADY_EXHAUSTED';
    end if;

    if disposition is null then
      -- 1. Acting user's saved manual override (only applied directly when not actively overriding with manual)
      if manual is null then
        select o.media_id into override_med
        from public.user_import_match_overrides o
        where o.user_id = uid and o.provider = j.provider and o.medium = medium and o.external_id = external;
        if override_med is not null then
          if (medium = 'anime' and exists(select 1 from public.anime a where a.id = override_med
                                          and a.is_adult is not true and not(coalesce(a.genres, array[]::text[]) @> array['Hentai']::text[])))
             or (medium = 'manga' and exists(select 1 from public.manga g where g.id = override_med
                                          and g.is_adult is not true and not(coalesce(g.genres, array[]::text[]) @> array['Hentai']::text[]))) then
            med := override_med;
            found_ref := true;
            resolved := true;
          end if;
        end if;
      end if;

      -- 2. Catalogue provider_entry_refs
      if not found_ref then
        select case when per.unresolved then null when medium = 'anime' then per.anime_id else per.manga_id end,
               not per.unresolved
        into med, resolved
        from public.provider_entry_refs per
        where per.provider = j.provider and per.medium = medium and per.external_id = external;
        found_ref := found;
      end if;

      -- 3. Unique external ID in anime/manga table
      if not found_ref then
        if medium = 'anime' then
          if j.provider = 'anilist' then
            select min(a.id) into med from public.anime a where a.anilist_id = external::integer having count(*) = 1;
          else
            select min(a.id) into med from public.anime a where a.mal_id = external::integer having count(*) = 1;
          end if;
        else
          if j.provider = 'anilist' then
            select min(g.id) into med from public.manga g where g.anilist_id = external::integer having count(*) = 1;
          else
            select min(g.id) into med from public.manga g where g.mal_id = external::integer having count(*) = 1;
          end if;
        end if;
        resolved := med is not null;
      end if;

      -- 4. Unambiguous normalized title + optional release_year fallback (non-adult titles only)
      if not found_ref and med is null and manual is null then
        t_en := public._import_v2_norm_title(it->>'title');
        t_ro := public._import_v2_norm_title(it->>'title_romaji');
        t_na := public._import_v2_norm_title(it->>'title_native');
        select array_remove(array[t_en, t_ro, t_na], null) into norm_titles;
        yr := case when (it->>'release_year') ~ '^[0-9]{4}$' then (it->>'release_year')::integer else null end;
        fmt := nullif(upper(btrim(coalesce(it->>'media_format', ''))), '');
        candidates := null;
        if coalesce(array_length(norm_titles, 1), 0) > 0 then
          if medium = 'anime' then
            select array_agg(a.id) into candidates
            from public.anime a
            where a.is_adult is not true
              and not (coalesce(a.genres, array[]::text[]) @> array['Hentai']::text[])
              and (yr is null or coalesce(a.season_year, a.start_date_year) = yr)
              and (public._import_v2_norm_title(a.title_english) = any(norm_titles)
                or public._import_v2_norm_title(a.title_romaji) = any(norm_titles)
                or public._import_v2_norm_title(a.title_native) = any(norm_titles));
            if coalesce(array_length(candidates, 1), 0) > 1 and fmt is not null then
              select array_agg(a.id) into candidates
              from public.anime a
              where a.id = any(candidates) and upper(coalesce(a.format, '')) = fmt;
            end if;
          else
            select array_agg(g.id) into candidates
            from public.manga g
            where g.is_adult is not true
              and not (coalesce(g.genres, array[]::text[]) @> array['Hentai']::text[])
              and (yr is null or g.start_date_year = yr)
              and (public._import_v2_norm_title(g.title_english) = any(norm_titles)
                or public._import_v2_norm_title(g.title_romaji) = any(norm_titles)
                or public._import_v2_norm_title(g.title_native) = any(norm_titles));
            if coalesce(array_length(candidates, 1), 0) > 1 and fmt is not null then
              select array_agg(g.id) into candidates
              from public.manga g
              where g.id = any(candidates) and upper(coalesce(g.format, '')) = fmt;
            end if;
          end if;
          if coalesce(array_length(candidates, 1), 0) = 1 then
            med := candidates[1];
            resolved := true;
            fallback_matched := true;
          end if;
        end if;
      end if;

      -- Preserve W4 adult-guard semantics: automatic match onto 18+ row never resolves identity
      if resolved and med is not null and (
        (medium = 'anime' and exists(select 1 from public.anime a where a.id = med and (a.is_adult is true or a.genres @> array['Hentai']::text[])))
        or (medium = 'manga' and exists(select 1 from public.manga g where g.id = med and (g.is_adult is true or g.genres @> array['Hentai']::text[])))
      ) then
        resolved := false;
      end if;

      if manual is not null then
        if resolved or old.identity_resolved then raise exception 'MAPPING_ALREADY_RESOLVED'; end if;
        if (medium = 'anime' and not exists(select 1 from public.anime a where a.id = manual))
           or (medium = 'manga' and not exists(select 1 from public.manga g where g.id = manual)) then
          raise exception 'INVALID_MAPPING';
        end if;
        med := manual;
      end if;

      if med is null then
        disposition := 'unmatched';
        detail := 'Catalogue identity requires review';
      else
        if inc->>'unit_id' is not null
           and not exists(select 1 from public.catalogue_units u
                          where u.id = (inc->>'unit_id')::uuid and u.medium = medium
                            and (case medium when 'anime' then u.anime_id else u.manga_id end) = med
                            and (not(inc ? 'progress_label') or u.label = inc->>'progress_label')) then
          disposition := 'invalid';
          detail := 'Source unit does not belong to the matched title';
        else
          cur := public._import_v2_row(uid::text, medium, med);
          fields := case when cur is null then '[]'::jsonb else public._import_v2_changed(cur, inc, medium) end;
          disposition := case when cur is null then 'new' when jsonb_array_length(fields) = 0 then 'existing' else 'changes' end;
          if medium = 'anime' then
            select left(coalesce(a.title_english, a.title_romaji, a.title_native, title), 500) into title from public.anime a where a.id = med;
          else
            select left(coalesce(g.title_english, g.title_romaji, g.title_native, title), 500) into title from public.manga g where g.id = med;
          end if;
        end if;
      end if;
    elsif manual is not null then
      raise exception 'INVALID_MAPPING';
    end if;

    insert into public.library_import_items(
      job_id, provider, external_id, medium, disposition, request_hash, detail, media_id, title,
      incoming, current_values, changed_fields, expected_revision, expected_lifecycle,
      identity_resolved, manual_resolved, baseline_tombstones
    )
    values(
      j.id, j.provider, external, medium, disposition, h, detail, med, title,
      inc, cur, fields, (cur->>'server_revision')::bigint, (cur->>'lifecycle_id')::uuid,
      resolved and override_med is null and not fallback_matched, manual is not null, public._import_v2_tombstones(uid::text, medium, med)
    )
    on conflict on constraint library_import_items_pkey do update set
      disposition = excluded.disposition,
      request_hash = excluded.request_hash,
      detail = excluded.detail,
      media_id = excluded.media_id,
      title = excluded.title,
      incoming = excluded.incoming,
      current_values = excluded.current_values,
      changed_fields = excluded.changed_fields,
      expected_revision = excluded.expected_revision,
      expected_lifecycle = excluded.expected_lifecycle,
      identity_resolved = excluded.identity_resolved,
      manual_resolved = excluded.manual_resolved,
      baseline_tombstones = excluded.baseline_tombstones;

    -- Save user manual match AFTER trigger check passes so adult refusals write nothing here
    if manual is not null and disposition in ('new','existing','changes') and med is not null then
      insert into public.user_import_match_overrides(user_id, provider, medium, external_id, media_id)
      values (uid, j.provider, medium, external, med)
      on conflict on constraint user_import_match_overrides_uniq do update
      set media_id = excluded.media_id, updated_at = now();
    end if;
  end loop;

  foreach m in array array['anime','manga'] loop
    if coalesce((p_exhausted_media->>m)::boolean, false) then
      j.exhausted_media := j.exhausted_media || jsonb_build_object(m, true);
    end if;
  end loop;
  complete := not exists(
    select 1 from jsonb_array_elements_text(j.selection->'media') s(medium)
    where not coalesce((j.exhausted_media->>s.medium)::boolean, false)
  );
  update public.library_import_jobs
  set exhausted_media = j.exhausted_media,
      counters = public._import_v2_counts(j.id),
      phase = case when complete then 'reviewing' else 'preparing' end,
      updated_at = clock_timestamp()
  where id = j.id;
  return public._import_v2_outcome(j.id);
end;
$$;

-- ---------------------------------------------------------------------------------------------------------------------
-- apply_import_chunk_v2 + undo_library_import_chunk_v2: accept 'tags' field approval and revert newly added tags
-- ---------------------------------------------------------------------------------------------------------------------
create or replace function public.apply_import_chunk_v2(
  p_job_id uuid,
  p_action_id text,
  p_decisions jsonb
) returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
#variable_conflict use_variable
declare
  uid uuid := auth.uid();
  j public.library_import_jobs%rowtype;
  i public.library_import_items%rowtype;
  d jsonb;
  fields jsonb;
  cur jsonb;
  t jsonb;
  after_row jsonb;
  h text;
  dh text;
  action text;
  medium text;
  external text;
  effects text[] := array[]::text[];
  outcome jsonb;
  receipt jsonb;
begin
  if uid is null then raise exception 'UNAUTHENTICATED'; end if;
  perform pg_advisory_xact_lock(hashtextextended('kuro.library.account:' || uid::text, 0));
  select * into j from public.library_import_jobs where id = p_job_id and user_id = uid for update;
  if not found then raise exception 'NOT_AUTHORIZED'; end if;
  if j.contract_version <> 2 then raise exception 'CONTRACT_VERSION_MISMATCH'; end if;
  if p_action_id is null or length(p_action_id) not between 8 and 128
     or jsonb_typeof(p_decisions) is distinct from 'array'
     or jsonb_array_length(p_decisions) not between 1 and 100 then
    raise exception 'INVALID_DECISIONS';
  end if;

  h := encode(digest(p_decisions::text, 'sha256'), 'hex');
  receipt := j.apply_receipts->(p_action_id || ':' || h);
  if receipt is not null then
    if receipt->>'hash' <> h then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
    return receipt->'response';
  end if;
  if not j.history_available then raise exception 'HISTORY_UNAVAILABLE'; end if;
  if j.phase not in ('reviewing','applying') then raise exception 'JOB_NOT_APPLYING'; end if;
  if exists(select 1 from jsonb_array_elements_text(j.selection->'media') s(medium)
            where not coalesce((j.exhausted_media->>s.medium)::boolean, false)) then
    raise exception 'SOURCE_INCOMPLETE';
  end if;

  for d in select value from jsonb_array_elements(p_decisions) order by value->>'medium', value->>'external_id' loop
    medium := d->>'medium';
    external := d->>'external_id';
    action := d->>'action';
    fields := coalesce(d->'fields', '[]');
    if medium is null or medium not in ('anime','manga') or external is null or action is null
       or action not in ('add','keep','update','defer') or jsonb_typeof(fields) <> 'array'
       or exists(select 1 from jsonb_array_elements(fields) e
                 where jsonb_typeof(e) <> 'string'
                    or (e#>>'{}') not in ('status','progress','score','notes','privacy','volumes_progress','repeat_count','dates','custom_lists','source_options','tags')) then
      raise exception 'INVALID_DECISION';
    end if;

    select * into i from public.library_import_items lii
    where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external for update;
    if not found then raise exception 'UNKNOWN_REVIEW_ITEM'; end if;

    dh := encode(digest(d::text, 'sha256'), 'hex');
    if i.decision_hash is not null then
      if i.decision_hash <> dh or i.decision_action_id <> p_action_id then raise exception 'DECISION_ALREADY_FINAL'; end if;
      continue;
    end if;
    if (i.manual_resolved and action <> 'defer' and (d->>'resolved_media_id') is distinct from i.media_id::text)
       or (d->>'resolved_media_id' is not null and (d->>'resolved_media_id') is distinct from i.media_id::text) then
      raise exception 'UNREVIEWED_MAPPING';
    end if;
    if i.disposition = 'source_changed' and action <> 'defer' then raise exception 'SOURCE_CHANGED'; end if;

    if action = 'defer' then
      update public.library_import_items lii
      set terminal = true, decision_hash = dh, decision_action_id = p_action_id,
          disposition = case when lii.disposition in ('invalid','unmatched','source_changed','conflict')
                             then lii.disposition else 'conflict' end,
          detail = coalesce(lii.detail, 'Deferred for review')
      where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;
      continue;
    end if;

    if i.disposition in ('invalid','unmatched','source_changed') or i.media_id is null then
      raise exception 'ITEM_REQUIRES_REVIEW';
    end if;
    if (d->>'expected_revision') is distinct from i.expected_revision::text
       or (d->>'expected_lifecycle') is distinct from i.expected_lifecycle::text then
      raise exception 'REVIEW_BASELINE_MISMATCH';
    end if;

    cur := public._import_v2_row(uid::text, medium, i.media_id, true);
    if (cur->>'server_revision') is distinct from i.expected_revision::text
       or (cur->>'lifecycle_id') is distinct from i.expected_lifecycle::text
       or (cur is null and public._import_v2_tombstones(uid::text, medium, i.media_id) is distinct from i.baseline_tombstones) then
      update public.library_import_items lii
      set disposition = 'conflict', terminal = true, detail = 'Library entry changed since review',
          decision_hash = dh, decision_action_id = p_action_id
      where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;
      continue;
    end if;

    if action = 'keep' then
      if cur is null then raise exception 'KEEP_REQUIRES_EXISTING'; end if;
      update public.library_import_items lii
      set disposition = 'unchanged', terminal = true, decision_hash = dh, decision_action_id = p_action_id
      where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;
      continue;
    end if;

    if (action = 'add' and cur is not null) or (action = 'update' and cur is null) then
      raise exception 'INVALID_DECISION';
    end if;
    if action = 'add' then
      fields := to_jsonb(array['status','progress','score','notes','privacy','volumes_progress','repeat_count','dates','custom_lists','source_options','tags']);
    end if;

    t := public._import_v2_target(cur, i.incoming, fields, medium);
    if t is not distinct from cur then
      update public.library_import_items lii
      set disposition = 'unchanged', terminal = true, decision_hash = dh, decision_action_id = p_action_id
      where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;
      continue;
    end if;

    after_row := public._import_v2_store(uid::text, medium, i.media_id, t, cur is null);
    update public.library_import_items lii
    set disposition = case when cur is null then 'added' else 'updated' end,
        terminal = true,
        decision_hash = dh,
        decision_action_id = p_action_id,
        before_image = cur,
        after_image = after_row,
        post_revision = (after_row->>'server_revision')::bigint,
        post_lifecycle = (after_row->>'lifecycle_id')::uuid,
        applied_effect = true
    where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;

    if not(medium = any(effects)) then effects := array_append(effects, medium); end if;
  end loop;

  perform public._import_v2_publish(j.id, uid, effects);
  update public.library_import_jobs
  set counters = public._import_v2_counts(j.id), phase = 'applying', updated_at = clock_timestamp()
  where id = j.id;
  outcome := public._import_v2_outcome(j.id);
  update public.library_import_jobs
  set apply_receipts = apply_receipts || jsonb_build_object(p_action_id || ':' || h, jsonb_build_object('hash', h, 'response', outcome))
  where id = j.id;
  return outcome;
end;
$$;

create or replace function public.undo_library_import_chunk_v2(
  p_job_id uuid,
  p_action_id text,
  p_cursor text default null,
  p_limit integer default 100
) returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
#variable_conflict use_variable
declare
  uid uuid := auth.uid();
  j public.library_import_jobs%rowtype;
  i public.library_import_items%rowtype;
  c jsonb;
  cur jsonb;
  m text;
  e text;
  last_m text;
  last_e text;
  next text;
  key text := coalesce(p_cursor, '@first');
  h text;
  receipt jsonb;
  outcome jsonb;
  effects text[] := array[]::text[];
  reason text;
  reverted integer := 0;
  skipped integer := 0;
begin
  if uid is null then raise exception 'UNAUTHENTICATED'; end if;
  perform pg_advisory_xact_lock(hashtextextended('kuro.library.account:' || uid::text, 0));
  select * into j from public.library_import_jobs where id = p_job_id and user_id = uid for update;
  if not found then raise exception 'NOT_AUTHORIZED'; end if;
  if j.contract_version <> 2 then raise exception 'CONTRACT_VERSION_MISMATCH'; end if;
  if p_action_id is null or length(p_action_id) not between 8 and 128 or p_limit is null or p_limit not between 1 and 100 then
    raise exception 'INVALID_UNDO';
  end if;
  if not j.history_available then raise exception 'HISTORY_UNAVAILABLE'; end if;
  if j.undo_action_id is not null and j.undo_action_id <> p_action_id then raise exception 'IDEMPOTENCY_CONFLICT'; end if;

  h := encode(digest(jsonb_build_object('cursor', p_cursor, 'limit', p_limit)::text, 'sha256'), 'hex');
  receipt := j.undo_receipts->key;
  if receipt is not null then
    if receipt->>'hash' <> h then raise exception 'IDEMPOTENCY_CONFLICT'; end if;
    return receipt->'response';
  end if;
  if j.phase = 'undone' then raise exception 'UNDO_ALREADY_FINISHED'; end if;
  if p_cursor is distinct from j.undo_next_cursor then raise exception 'INVALID_UNDO_CURSOR'; end if;

  c := public._import_v2_decode(p_cursor);
  m := c->>'medium';
  e := c->>'external_id';
  if c is not null and (m is null or e is null or m not in ('anime','manga')) then
    raise exception 'INVALID_CURSOR';
  end if;

  update public.library_import_jobs
  set phase = 'undoing', state = 'cancelled', undo_action_id = p_action_id, updated_at = clock_timestamp()
  where id = j.id;

  for i in
    select * from public.library_import_items x
    where job_id = j.id and applied_effect and (m is null or (x.medium, x.external_id) > (m, e))
    order by x.medium, x.external_id
    limit p_limit
    for update
  loop
    last_m := i.medium;
    last_e := i.external_id;
    reason := null;
    cur := public._import_v2_row(uid::text, i.medium, i.media_id, true);
    if cur is null then
      reason := 'removed';
    elsif (cur->>'lifecycle_id') is distinct from i.post_lifecycle::text then
      reason := 'replaced';
    elsif (cur->>'server_revision') is distinct from i.post_revision::text then
      reason := 'edited';
    end if;

    if reason is null then
      if to_regclass('public.library_tags') is not null
         and jsonb_typeof(i.after_image->'tags') = 'array' then
        delete from public.library_tags lt
        where lt.user_id = uid
          and lt.medium = i.medium
          and lt.media_id = i.media_id
          and lt.tag_key in (
            select lower(normalize(btrim(val, E' \t\r\n'), NFC) collate "und-x-icu")
            from jsonb_array_elements_text(i.after_image->'tags') val
            except
            select lower(normalize(btrim(prev, E' \t\r\n'), NFC) collate "und-x-icu")
            from jsonb_array_elements_text(coalesce(i.before_image->'tags', '[]'::jsonb)) prev
          );
      end if;

      if i.before_image is null then
        if i.medium = 'anime' then
          delete from public.anime_user_lists where user_id = uid::text and anime_id = i.media_id;
        else
          delete from public.manga_user_lists where user_id = uid::text and manga_id = i.media_id;
        end if;
      else
        perform public._import_v2_store(uid::text, i.medium, i.media_id, i.before_image, false);
      end if;
      reason := 'reverted';
      reverted := reverted + 1;
      if not(i.medium = any(effects)) then effects := array_append(effects, i.medium); end if;
    else
      skipped := skipped + 1;
    end if;

    update public.library_import_items lii
    set undo_disposition = reason
    where lii.job_id = j.id and lii.provider = j.provider and lii.medium = i.medium and lii.external_id = i.external_id;
  end loop;

  if last_m is not null and exists(
    select 1 from public.library_import_items x
    where job_id = j.id and applied_effect and (x.medium, x.external_id) > (last_m, last_e)
  ) then
    next := public._import_v2_cursor(jsonb_build_object('medium', last_m, 'external_id', last_e));
  end if;
  perform public._import_v2_publish(j.id, uid, effects);
  update public.library_import_jobs
  set undo_reverted = undo_reverted + reverted,
      undo_skipped = undo_skipped + skipped,
      undo_next_cursor = next,
      phase = case when next is null then 'undone' else 'undoing' end,
      completed_at = case when next is null then clock_timestamp() else completed_at end,
      updated_at = clock_timestamp()
  where id = j.id;
  outcome := jsonb_build_object(
    'job', public._import_v2_outcome(j.id),
    'reverted', j.undo_reverted + reverted,
    'skipped', j.undo_skipped + skipped,
    'next_cursor', next
  );
  update public.library_import_jobs
  set undo_receipts = undo_receipts || jsonb_build_object(key, jsonb_build_object('hash', h, 'response', outcome))
  where id = j.id;
  if next is null then perform public._import_v2_prune(uid); end if;
  return outcome;
end;
$$;

-- Restrict internal helpers to SECURITY DEFINER callers only; keep RPC execute grants for authenticated
do $restrict$
declare helper regprocedure;
begin
  for helper in
    select p.oid::regprocedure
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname like '\_import\_v2\_%' escape '\'
  loop
    execute format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', helper);
  end loop;
end;
$restrict$;

revoke all on function public.prepare_import_chunk_v2(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.prepare_import_chunk_v2(uuid, jsonb, jsonb) to authenticated;
revoke all on function public.apply_import_chunk_v2(uuid, text, jsonb) from public, anon;
grant execute on function public.apply_import_chunk_v2(uuid, text, jsonb) to authenticated;
revoke all on function public.undo_library_import_chunk_v2(uuid, text, text, integer) from public, anon;
grant execute on function public.undo_library_import_chunk_v2(uuid, text, text, integer) to authenticated;

notify pgrst, 'reload schema';
commit;
