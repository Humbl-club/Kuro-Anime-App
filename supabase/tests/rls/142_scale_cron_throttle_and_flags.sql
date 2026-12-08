-- 142_scale_cron_throttle_and_flags.sql
-- Covers `20261208010000_scale_cron_throttle_and_flags_v1.sql`:
--   1. `library_realtime_v1` seeded OFF (`enabled=false, rollout_percentage=0, target_markets='{*}'`)
--      and retired flags (`rag_assist_v1`, `fm_assist_v1`, `clarify_v2`) disabled (`enabled=false, rollout_percentage=0`).
--   2. Posture and grants on `upsert_manga_chapter_release_v1` and `catalogue_cutover_parity_audit_v1`
--      (SECURITY DEFINER, `search_path = public, extensions`, service_role ONLY; anon/authenticated denied).
--   3. `service_role` non-destructive chapter upsert: preserves real titles & existing dates, upgrades
--      placeholder `'Chapter 5'` when a real title is supplied, fills NULL `release_date`, and inserts new chapters.
--   4. `service_role` `catalogue_cutover_parity_audit_v1()` JSONB shape and chapter rich-metadata counts.
-- @requires table public.feature_flags
-- @requires table public.chapters
-- @requires table public.manga
-- @requires table public.anime
-- @requires table cron.job
\set ON_ERROR_STOP on
\o /dev/null
begin;
select tests.reset();

-- ---- 1. Feature flag state -----------------------------------------------------------------
select tests.eq('library_realtime_v1 seeded disabled with wildcard target_markets',
  (select enabled::text || '|' || rollout_percentage::text || '|' || array_to_string(target_markets, ',')
     from public.feature_flags
    where flag_name = 'library_realtime_v1'),
  'false|0|*');

select tests.eq('legacy flags rag_assist_v1, fm_assist_v1, clarify_v2 are disabled at 0%',
  (select count(*)
     from public.feature_flags
    where flag_name in ('rag_assist_v1', 'fm_assist_v1', 'clarify_v2')
      and enabled = false
      and rollout_percentage = 0),
  3::bigint);

-- ---- 2. Function posture & privileges ------------------------------------------------------
select tests.ok('upsert_manga_chapter_release_v1 is SECURITY DEFINER with fixed search_path',
  (select count(*) = 1
      and bool_and(prosecdef)
      and bool_and(proconfig @> array['search_path=public, extensions'])
     from pg_proc
    where oid = 'public.upsert_manga_chapter_release_v1(integer,integer,date,text)'::regprocedure));

select tests.ok('catalogue_cutover_parity_audit_v1 is SECURITY DEFINER STABLE with fixed search_path',
  (select count(*) = 1
      and bool_and(prosecdef and provolatile = 's')
      and bool_and(proconfig @> array['search_path=public, extensions'])
     from pg_proc
    where oid = 'public.catalogue_cutover_parity_audit_v1()'::regprocedure));

select tests.ok('upsert_manga_chapter_release_v1 EXECUTE strictly service_role',
  not has_function_privilege('anon', 'public.upsert_manga_chapter_release_v1(integer,integer,date,text)', 'execute')
  and not has_function_privilege('authenticated', 'public.upsert_manga_chapter_release_v1(integer,integer,date,text)', 'execute')
  and not has_function_privilege('public', 'public.upsert_manga_chapter_release_v1(integer,integer,date,text)', 'execute')
  and has_function_privilege('service_role', 'public.upsert_manga_chapter_release_v1(integer,integer,date,text)', 'execute'));

select tests.ok('catalogue_cutover_parity_audit_v1 EXECUTE strictly service_role',
  not has_function_privilege('anon', 'public.catalogue_cutover_parity_audit_v1()', 'execute')
  and not has_function_privilege('authenticated', 'public.catalogue_cutover_parity_audit_v1()', 'execute')
  and not has_function_privilege('public', 'public.catalogue_cutover_parity_audit_v1()', 'execute')
  and has_function_privilege('service_role', 'public.catalogue_cutover_parity_audit_v1()', 'execute'));

-- ---- 3. Runtime denial for anon and authenticated ------------------------------------------
select tests.as_anon();
select tests.denied('anon cannot call upsert_manga_chapter_release_v1',
  $q$select public.upsert_manga_chapter_release_v1(1, 1, date '2026-10-01', null)$q$);
select tests.denied('anon cannot call catalogue_cutover_parity_audit_v1',
  $q$select public.catalogue_cutover_parity_audit_v1()$q$);

select tests.reset();
select tests.make_user(1421);
select tests.as_user(tests.uid(1421));
select tests.denied('authenticated cannot call upsert_manga_chapter_release_v1',
  $q$select public.upsert_manga_chapter_release_v1(1, 1, date '2026-10-01', null)$q$);
select tests.denied('authenticated cannot call catalogue_cutover_parity_audit_v1',
  $q$select public.catalogue_cutover_parity_audit_v1()$q$);

-- ---- 4. service_role non-destructive chapter upsert & parity audit -------------------------
select tests.reset();
insert into public.manga (id, anilist_id, title_romaji, catalogue_visibility)
values (1420001, 9142001, 'Scale Test Manga', 'visible')
on conflict (id) do nothing;

insert into public.chapters (manga_id, number, title, release_date)
values
  (1420001, 1, 'Romance Dawn', date '1997-07-22'),
  (1420001, 5, 'Chapter 5', null);

set local role service_role;

-- Preserves existing real title and release_date
select tests.eq('upsert preserves real title and existing release_date on conflict',
  (public.upsert_manga_chapter_release_v1(1420001, 1, date '2026-10-01', 'Overwrite Attempt')) ->> 'upserted',
  'true');

-- Upgrades placeholder "Chapter 5" and fills NULL release_date
select tests.eq('upsert upgrades placeholder Chapter 5 and fills NULL release_date',
  (public.upsert_manga_chapter_release_v1(1420001, 5, date '2026-10-05', 'The Unlikely Hero')) ->> 'upserted',
  'true');

-- Inserts new chapter with default "Chapter 6" when title is null
select tests.eq('upsert inserts new chapter with fallback title when null',
  (public.upsert_manga_chapter_release_v1(1420001, 6, date '2026-10-12', null)) ->> 'upserted',
  'true');

-- Invalid input / missing manga fails closed without raising
select tests.eq('upsert rejects chapter < 1 cleanly',
  (public.upsert_manga_chapter_release_v1(1420001, 0, date '2026-10-12', null)) ->> 'reason',
  'invalid_input');

select tests.eq('upsert rejects unknown manga cleanly',
  (public.upsert_manga_chapter_release_v1(99999999, 1, date '2026-10-12', null)) ->> 'reason',
  'manga_not_found');

reset role;

select tests.eq('chapter 1 kept Romance Dawn and 1997-07-22',
  (select title || '|' || release_date::text from public.chapters where manga_id = 1420001 and number = 1),
  'Romance Dawn|1997-07-22');

select tests.eq('chapter 5 upgraded to The Unlikely Hero and filled 2026-10-05',
  (select title || '|' || release_date::text from public.chapters where manga_id = 1420001 and number = 5),
  'The Unlikely Hero|2026-10-05');

select tests.eq('chapter 6 inserted with Chapter 6 and 2026-10-12',
  (select title || '|' || release_date::text from public.chapters where manga_id = 1420001 and number = 6),
  'Chapter 6|2026-10-12');

-- Parity audit JSON shape & seeded rich chapter counts
set local role service_role;
select tests.ok('catalogue_cutover_parity_audit_v1 returns expected top-level and rich-metadata keys',
  (
    with audit as (select public.catalogue_cutover_parity_audit_v1() as doc)
    select (doc ? 'generated_at')
       and (doc ? 'cutover')
       and (doc ? 'anime')
       and (doc ? 'manga')
       and ((doc -> 'anime') ? 'total')
       and ((doc -> 'anime') ? 'accepted_source_links')
       and ((doc -> 'anime') ? 'kuro_index_titles')
       and ((doc -> 'anime') ? 'with_staff')
       and ((doc -> 'anime') ? 'with_media_provider_availability')
       and ((doc -> 'manga') ? 'total')
       and ((doc -> 'manga') ? 'accepted_source_links')
       and ((doc -> 'manga') ? 'kuro_index_titles')
       and ((doc -> 'manga') ? 'with_authors')
       and ((doc -> 'manga') ? 'chapters_total')
       and ((doc -> 'manga') ? 'chapters_with_release_date')
       and ((doc -> 'manga') ? 'chapters_with_real_title')
       and ((doc -> 'manga') ? 'with_media_provider_availability')
       and ((doc -> 'manga' ->> 'chapters_with_release_date')::int >= 3)
       and ((doc -> 'manga' ->> 'chapters_with_real_title')::int >= 2)
      from audit
  ));

rollback;
