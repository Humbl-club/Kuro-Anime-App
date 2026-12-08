-- Scale readiness: 90%-cut steady-state pg_cron schedule, feature flag hygiene (`library_realtime_v1`
-- seeded off; legacy `rag_assist_v1`/`fm_assist_v1`/`clarify_v2` retired off), non-destructive
-- `upsert_manga_chapter_release_v1` RPC for MangaUpdates official chapter dates/titles, and
-- `catalogue_cutover_parity_audit_v1` read-only service audit RPC.
-- Prepared only (NOT deployed). Apply through authorized deployment path after local PG17 verification.

begin;

-- ============================================================
-- 1. FEATURE FLAGS: seed library_realtime_v1 off; retire legacy flags
-- ============================================================
do $$
begin
  if to_regclass('public.feature_flags') is not null then
    insert into public.feature_flags (flag_name, enabled, rollout_percentage, target_markets, description)
    values (
      'library_realtime_v1',
      false,
      0,
      array['*'],
      'Supabase Realtime Postgres Changes subscription for library delta sync (disabled at scale; foreground delta RPC owns sync)'
    )
    on conflict (flag_name) do update
      set description = excluded.description;

    update public.feature_flags
       set enabled = false,
           rollout_percentage = 0
     where flag_name in ('rag_assist_v1', 'fm_assist_v1', 'clarify_v2')
       and (enabled is distinct from false or rollout_percentage is distinct from 0);
  end if;
end $$;

-- ============================================================
-- 2. PG_CRON: steady-state 90%-cut schedules (preserving existing command/secrets)
-- ============================================================
do $$
declare
  v_job record;
  v_cmd text;
  v_unsched text;
begin
  if to_regclass('cron.job') is null then
    return;
  end if;

  -- Drop superseded initial/high-frequency jobs if present.
  for v_unsched in
    select unnest(array[
      'catalogue-intake-pageviews-anime-initial',
      'catalogue-intake-pageviews-manga-initial',
      'catalogue-intake-mangaupdates-new-b',
      'catalogue-intake-mangaupdates-new-c'
    ])
  loop
    perform cron.unschedule(j.jobid)
      from cron.job j
     where j.jobname = v_unsched;
  end loop;

  for v_job in
    select *
      from (
        values
          ('discover-public-snapshot-publish',    '12 * * * *'),
          ('catalogue-intake-wikidata-anime',     '0 */6 * * *'),
          ('catalogue-intake-wikidata-manga',     '15 */6 * * *'),
          ('catalogue-intake-ann-anime',          '30 */6 * * *'),
          ('catalogue-intake-mangaupdates-a',     '0,30 0-2,5-23 * * *'),
          ('catalogue-intake-mangaupdates-b',     '0 3 * * *'),
          ('catalogue-intake-mangaupdates-c',     '30 4 * * *'),
          ('catalogue-intake-mangaupdates-new-a', '45 0,6,12,18 * * *'),
          ('catalogue-intake-create-manga',       '10 1,7,13,19 * * *'),
          ('catalogue-intake-create-anime',       '15 1,7,13,19 * * *'),
          ('catalogue-intake-compose-anime',      '25 1,7,13,19 * * *'),
          ('catalogue-intake-compose-manga',      '30 1,7,13,19 * * *'),
          ('catalogue-intake-publish-anime',      '40 1,7,13,19 * * *'),
          ('catalogue-intake-publish-manga',      '45 1,7,13,19 * * *'),
          ('catalogue-intake-fill-empty-anime',   '50 1,7,13,19 * * *'),
          ('catalogue-intake-fill-empty-manga',   '55 1,7,13,19 * * *')
      ) as t(jobname, new_schedule)
  loop
    select j.command
      into v_cmd
      from cron.job j
     where j.jobname = v_job.jobname
     limit 1;

    if v_cmd is null then
      continue;
    end if;

    if v_job.jobname = 'catalogue-intake-fill-empty-anime' then
      v_cmd := regexp_replace(v_cmd, '"limit"\s*:\s*\d+', '"limit":100');
      v_cmd := regexp_replace(v_cmd, '''limit''\s*,\s*\d+', '''limit'', 100');
    elsif v_job.jobname = 'catalogue-intake-fill-empty-manga' then
      v_cmd := regexp_replace(v_cmd, '"limit"\s*:\s*\d+', '"limit":150');
      v_cmd := regexp_replace(v_cmd, '''limit''\s*,\s*\d+', '''limit'', 150');
    end if;

    perform cron.schedule(v_job.jobname, v_job.new_schedule, v_cmd);
  end loop;
end $$;

-- ============================================================
-- 3. RPC: upsert_manga_chapter_release_v1 (service_role ONLY)
-- ============================================================
create or replace function public.upsert_manga_chapter_release_v1(
  p_manga_id integer,
  p_chapter_number integer,
  p_release_date date,
  p_title text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_clean_title text;
  v_is_real_title boolean;
begin
  if p_manga_id is null or p_manga_id < 1
     or p_chapter_number is null or p_chapter_number < 1
     or p_release_date is null then
    return jsonb_build_object('upserted', false, 'reason', 'invalid_input');
  end if;

  if not exists (select 1 from public.manga m where m.id = p_manga_id) then
    return jsonb_build_object('upserted', false, 'reason', 'manga_not_found');
  end if;

  v_clean_title := left(nullif(btrim(p_title), ''), 300);
  v_is_real_title := v_clean_title is not null and not (v_clean_title ~* '^chapter\s*\d+$');

  insert into public.chapters (manga_id, number, title, release_date)
  values (
    p_manga_id,
    p_chapter_number,
    coalesce(v_clean_title, 'Chapter ' || p_chapter_number),
    p_release_date
  )
  on conflict (manga_id, number) where (number is not null) do update
    set release_date = coalesce(public.chapters.release_date, excluded.release_date),
        title = case
          when v_is_real_title
               and (
                 public.chapters.title is null
                 or btrim(public.chapters.title) = ''
                 or public.chapters.title ~* '^chapter\s*\d+$'
               )
          then v_clean_title
          else public.chapters.title
        end,
        updated_at = now();

  return jsonb_build_object(
    'upserted', true,
    'manga_id', p_manga_id,
    'chapter_number', p_chapter_number
  );
end;
$$;

revoke all on function public.upsert_manga_chapter_release_v1(integer, integer, date, text) from public, anon, authenticated;
grant execute on function public.upsert_manga_chapter_release_v1(integer, integer, date, text) to service_role;

-- ============================================================
-- 4. RPC: catalogue_cutover_parity_audit_v1 (service_role ONLY)
-- ============================================================
create or replace function public.catalogue_cutover_parity_audit_v1()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_anime_total integer := 0;
  v_anime_visible integer := 0;
  v_anime_pop integer := 0;
  v_anime_score integer := 0;
  v_manga_total integer := 0;
  v_manga_visible integer := 0;
  v_manga_pop integer := 0;
  v_manga_score integer := 0;

  v_anime_links integer := 0;
  v_manga_links integer := 0;
  v_anime_kuro_index_rows integer := 0;
  v_anime_kuro_index_titles integer := 0;
  v_manga_kuro_index_rows integer := 0;
  v_manga_kuro_index_titles integer := 0;

  v_anime_staff integer := 0;
  v_anime_studios integer := 0;
  v_anime_characters integer := 0;
  v_anime_vas integer := 0;
  v_manga_authors integer := 0;

  v_chapters_total integer := 0;
  v_chapters_with_date integer := 0;
  v_chapters_with_real_title integer := 0;
  v_manga_with_chapters integer := 0;

  v_avail_anime integer := 0;
  v_avail_manga integer := 0;
  v_cutover jsonb := '{}'::jsonb;
begin
  select count(*)::int,
         count(*) filter (where catalogue_visibility = 'visible')::int,
         count(*) filter (where popularity is not null and popularity > 0)::int,
         count(*) filter (where average_score is not null)::int
    into v_anime_total, v_anime_visible, v_anime_pop, v_anime_score
    from public.anime;

  select count(*)::int,
         count(*) filter (where catalogue_visibility = 'visible')::int,
         count(*) filter (where popularity is not null and popularity > 0)::int,
         count(*) filter (where average_score is not null)::int
    into v_manga_total, v_manga_visible, v_manga_pop, v_manga_score
    from public.manga;

  if to_regclass('public.catalogue_id_links') is not null then
    select count(distinct kuro_id) filter (where kind = 'anime')::int,
           count(distinct kuro_id) filter (where kind = 'manga')::int
      into v_anime_links, v_manga_links
      from public.catalogue_id_links
     where status = 'accepted';
  end if;

  if to_regclass('public.catalogue_shadow_values') is not null then
    select count(*) filter (where medium = 'anime')::int,
           count(distinct media_id) filter (where medium = 'anime')::int,
           count(*) filter (where medium = 'manga')::int,
           count(distinct media_id) filter (where medium = 'manga')::int
      into v_anime_kuro_index_rows, v_anime_kuro_index_titles, v_manga_kuro_index_rows, v_manga_kuro_index_titles
      from public.catalogue_shadow_values
     where source = 'kuro_index';
  end if;

  if to_regclass('public.anime_staff') is not null then
    select count(distinct anime_id)::int into v_anime_staff from public.anime_staff;
  end if;
  if to_regclass('public.anime_studios') is not null then
    select count(distinct anime_id)::int into v_anime_studios from public.anime_studios;
  end if;
  if to_regclass('public.anime_characters') is not null then
    select count(distinct anime_id)::int into v_anime_characters from public.anime_characters;
  end if;
  if to_regclass('public.character_voice_actors') is not null then
    select count(distinct anime_id)::int into v_anime_vas from public.character_voice_actors;
  end if;
  if to_regclass('public.manga_authors') is not null then
    select count(distinct manga_id)::int into v_manga_authors from public.manga_authors;
  end if;

  if to_regclass('public.chapters') is not null then
    select count(*)::int,
           count(*) filter (where release_date is not null)::int,
           count(*) filter (where title is not null and btrim(title) <> '' and not (title ~* '^chapter\s*\d+$'))::int,
           count(distinct manga_id)::int
      into v_chapters_total, v_chapters_with_date, v_chapters_with_real_title, v_manga_with_chapters
      from public.chapters;
  end if;

  if to_regclass('public.provider_availability') is not null then
    select count(distinct media_id) filter (where media_type = 'ANIME')::int,
           count(distinct media_id) filter (where media_type = 'MANGA')::int
      into v_avail_anime, v_avail_manga
      from public.provider_availability;
  end if;

  if to_regclass('public.catalogue_cutover') is not null then
    select coalesce(jsonb_object_agg(field_group, mode), '{}'::jsonb)
      into v_cutover
      from public.catalogue_cutover;
  end if;

  return jsonb_build_object(
    'generated_at', now(),
    'cutover', v_cutover,
    'anime', jsonb_build_object(
      'total', v_anime_total,
      'visible', v_anime_visible,
      'with_popularity', v_anime_pop,
      'with_average_score', v_anime_score,
      'accepted_source_links', v_anime_links,
      'kuro_index_shadow_rows', v_anime_kuro_index_rows,
      'kuro_index_titles', v_anime_kuro_index_titles,
      'with_staff', v_anime_staff,
      'with_studios', v_anime_studios,
      'with_characters', v_anime_characters,
      'with_voice_actors', v_anime_vas,
      'with_media_provider_availability', v_avail_anime
    ),
    'manga', jsonb_build_object(
      'total', v_manga_total,
      'visible', v_manga_visible,
      'with_popularity', v_manga_pop,
      'with_average_score', v_manga_score,
      'accepted_source_links', v_manga_links,
      'kuro_index_shadow_rows', v_manga_kuro_index_rows,
      'kuro_index_titles', v_manga_kuro_index_titles,
      'with_authors', v_manga_authors,
      'with_chapters', v_manga_with_chapters,
      'chapters_total', v_chapters_total,
      'chapters_with_release_date', v_chapters_with_date,
      'chapters_with_real_title', v_chapters_with_real_title,
      'with_media_provider_availability', v_avail_manga
    )
  );
end;
$$;

revoke all on function public.catalogue_cutover_parity_audit_v1() from public, anon, authenticated;
grant execute on function public.catalogue_cutover_parity_audit_v1() to service_role;

commit;
