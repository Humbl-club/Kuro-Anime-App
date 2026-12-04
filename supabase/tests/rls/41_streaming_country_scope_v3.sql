-- 41_streaming_country_scope_v3.sql
-- Migrations: 20261202230000_streaming_availability_country_scope_v3.sql, 20261202233000_streaming_availability_rollout_and_backfill_rpc.sql, 20261203020000_streaming_watch_language_and_guest_v1.sql
-- Covers: owner RLS/grants on user_streaming_preferences & save_user_streaming_region,
--         strict per-country isolation & staleness in batch_provider_availability_for_media_v3,
--         guest anon read access on v3 & browse_anime_page_v2 + active rtlplus service,
--         country-scoped get_media_availability_status_v2, 10-min + 7-day herd fence in
--         enqueue_media_availability_refresh_v2, service-only queue & backfill RPC protection,
--         and exclusive lease claim + completion fencing.
-- @requires table public.streaming_services
-- @requires table public.provider_availability
-- @requires table public.feature_flags
\set ON_ERROR_STOP on
\set as_service 'select tests.reset(); select set_config(''request.jwt.claims'', ''{"role":"service_role"}'', true); set local role service_role;'
\o /dev/null
begin;

select tests.make_user(1), tests.make_user(2);

-- Ensure active test providers exist
insert into public.streaming_services (slug, display_name, media_types, site_patterns, priority, is_active)
values
  ('crunchyroll', 'Crunchyroll', array['ANIME'], array['crunchyroll'], 1, true),
  ('hidive', 'HIDIVE', array['ANIME'], array['hidive'], 2, true)
on conflict (slug) do update set is_active = true;

select tests.ok('rtlplus is registered and active for anime streaming',
  exists (
    select 1
    from public.streaming_services
    where slug = 'rtlplus'
      and display_name = 'RTL+'
      and 'ANIME' = any(media_types)
      and is_active = true
  ));

-- ============================ 1. Grants & RLS posture ============================
select tests.ok('streaming availability flags enabled globally at 100%',
  (select count(*) = 2
   from public.feature_flags
   where flag_name in ('streaming_availability_v1', 'streaming_availability_country_v3')
     and enabled = true
     and rollout_percentage = 100));

select tests.ok('anon can read v3 streaming & browse_anime_page_v2 while write/queue/backfill RPCs stay closed to anon',
  has_function_privilege('anon', 'public.batch_provider_availability_for_media_v3(text,text,text,text,boolean)', 'EXECUTE')
  and has_function_privilege('anon', 'public.browse_anime_page_v2(text,text,integer,integer,text,integer,timestamptz,integer,integer,integer,integer,text,text,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.save_user_streaming_region(text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.get_media_availability_status_v2(text,integer,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.enqueue_media_availability_refresh_v2(text,integer,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.claim_provider_availability_country_jobs(text,integer,integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.complete_provider_availability_country_job(text,integer,text,text,text,integer,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.get_top_anime_availability_candidates(integer,integer)', 'EXECUTE'));

select tests.ok('claim, complete & backfill RPCs are service_role only (closed to authenticated)',
  not has_function_privilege('authenticated', 'public.claim_provider_availability_country_jobs(text,integer,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.complete_provider_availability_country_job(text,integer,text,text,text,integer,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.get_top_anime_availability_candidates(integer,integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.claim_provider_availability_country_jobs(text,integer,integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.complete_provider_availability_country_job(text,integer,text,text,text,integer,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.get_top_anime_availability_candidates(integer,integer)', 'EXECUTE'));

-- ============================ 2. user_streaming_preferences ============================
select tests.as_user(tests.uid(1));
select tests.eq('user 1 saves DE override via RPC',
  (public.save_user_streaming_region(' de ')) ->> 'country_code', 'DE');
select tests.eq('user 1 reads own DE preference row',
  (select country_code from public.user_streaming_preferences), 'DE');
select tests.eq('invalid country code rejected',
  (public.save_user_streaming_region('123')) ->> 'error', 'invalid_country_code');

select tests.as_user(tests.uid(2));
select tests.eq('user 2 sees 0 preference rows',
  (select count(*) from public.user_streaming_preferences), 0::bigint);
select tests.eq('user 2 UPDATE of user 1 row affects 0 rows',
  tests.affected(format($q$update public.user_streaming_preferences set country_code='US' where user_id=%L$q$, tests.uid(1))), 0::bigint);
select tests.denied('user 2 cannot insert row for user 1',
  format($q$insert into public.user_streaming_preferences (user_id, country_code) values (%L, 'US')$q$, tests.uid(1)));

select tests.as_user(tests.uid(1));
select tests.eq('NULL resets region override to automatic',
  (public.save_user_streaming_region(NULL)) ->> 'success', 'true');
select tests.ok('stored country_code is NULL after reset',
  (select country_code is null from public.user_streaming_preferences where user_id = tests.uid(1)));

select tests.as_anon();
select tests.denied('anon denied SELECT on user_streaming_preferences',
  $q$select * from public.user_streaming_preferences$q$);
select tests.denied('anon denied save_user_streaming_region at grant',
  $q$select public.save_user_streaming_region('DE')$q$);

-- ============================ 3. Country isolation & staleness ============================
select tests.reset();
insert into public.anime (id) values (999001) on conflict do nothing;
insert into public.provider_availability
  (media_type, media_id, provider_slug, country_code, availability_type, audio_langs, subtitle_langs, web_url, last_seen_at)
values
  ('ANIME', 999001, 'crunchyroll', 'DE', 'subscription', array['ja','de'], array['de'], 'https://www.crunchyroll.com/de/series/999001', now() - interval '20 days'),
  ('ANIME', 999001, 'hidive',      'US', 'subscription', array['en'],      array['en'], 'https://www.hidive.com/tv/999001', now());

select tests.as_user(tests.uid(1));

-- Querying DE returns ONLY Crunchyroll (stale because > 14 days) and zero US HIDIVE leak
select tests.eq('DE query returns exactly 1 provider (crunchyroll)',
  (public.batch_provider_availability_for_media_v3('[{"media_type":"ANIME","media_id":999001}]', 'DE', NULL, NULL, true)) -> 0 -> 'providers' -> 0 ->> 'slug',
  'crunchyroll');
select tests.eq('DE query excludes US provider',
  jsonb_array_length((public.batch_provider_availability_for_media_v3('[{"media_type":"ANIME","media_id":999001}]', 'DE', NULL, NULL, true)) -> 0 -> 'providers'),
  1);
select tests.eq('DE query marks 20-day row is_stale=true (>14d SLA)',
  (public.batch_provider_availability_for_media_v3('[{"media_type":"ANIME","media_id":999001}]', 'DE', NULL, NULL, true)) -> 0 -> 'providers' -> 0 ->> 'is_stale',
  'true');

-- Querying US returns ONLY HIDIVE (fresh)
select tests.eq('US query returns hidive only',
  (public.batch_provider_availability_for_media_v3('[{"media_type":"ANIME","media_id":999001}]', 'US', NULL, NULL, true)) -> 0 -> 'providers' -> 0 ->> 'slug',
  'hidive');
select tests.eq('US query marks fresh row is_stale=false',
  (public.batch_provider_availability_for_media_v3('[{"media_type":"ANIME","media_id":999001}]', 'US', NULL, NULL, true)) -> 0 -> 'providers' -> 0 ->> 'is_stale',
  'false');

-- Uncovered country FR returns empty providers array
select tests.eq('FR query returns 0 providers',
  jsonb_array_length((public.batch_provider_availability_for_media_v3('[{"media_type":"ANIME","media_id":999001}]', 'FR', NULL, NULL, true)) -> 0 -> 'providers'),
  0);

-- ============================ 4. Herd fence & status_v2 ============================
select tests.eq('US has fresh rows so enqueue returns already_fresh',
  (public.enqueue_media_availability_refresh_v2('ANIME', 999001, 'US', 'detail_open')) ->> 'reason',
  'already_fresh');

select tests.eq('DE stale (20d) enqueues once',
  (public.enqueue_media_availability_refresh_v2('ANIME', 999001, 'DE', 'detail_open')) ->> 'queued',
  'true');

select tests.eq('Immediate second DE enqueue hits 10-min cooldown fence',
  (public.enqueue_media_availability_refresh_v2('ANIME', 999001, 'DE', 'detail_open')) ->> 'reason',
  'cooldown');

select tests.eq('Country status_v2 sees DE has_rows=true and pending status',
  (select has_rows::text || ':' || status from public.get_media_availability_status_v2('ANIME', 999001, 'DE')),
  'true:pending');
select tests.eq('Country status_v2 sees FR has_rows=false',
  (select has_rows from public.get_media_availability_status_v2('ANIME', 999001, 'FR')),
  false);

select tests.denied('authenticated denied SELECT on service queue table',
  $q$select * from public.provider_availability_country_queue$q$);

-- ============================ 5. Exclusive lease claim & crash recovery ============================
:as_service
select tests.eq('worker-a claims pending DE job exclusively',
  (select country_code || ':' || coalesce(media_id::text, '') from public.claim_provider_availability_country_jobs('worker-a', 10, 300) limit 1),
  'DE:999001');

select tests.eq('worker-b sees 0 jobs while worker-a holds active lease',
  (select count(*) from public.claim_provider_availability_country_jobs('worker-b', 10, 300)),
  0::bigint);

select tests.eq('wrong worker-b completion is fenced out',
  (public.complete_provider_availability_country_job('ANIME', 999001, 'DE', 'worker-b', 'ok', 7, NULL)) ->> 'reason',
  'lease_mismatch_or_missing');

-- Simulate worker-a crash (expired lease)
update public.provider_availability_country_queue
set lease_expires_at = now() - interval '10 seconds'
where media_type = 'ANIME' and media_id = 999001 and country_code = 'DE';

select tests.eq('worker-b reclaims expired lease cleanly',
  (select country_code from public.claim_provider_availability_country_jobs('worker-b', 10, 300) limit 1),
  'DE');

select tests.eq('worker-b completes job with ok',
  (public.complete_provider_availability_country_job('ANIME', 999001, 'DE', 'worker-b', 'ok', 7, NULL)) ->> 'success',
  'true');

-- ============================ 6. Guest anon v3 streaming read & browse_anime_page_v2 ============================
select tests.reset();
insert into public.streaming_services (slug, display_name, media_types, site_patterns, priority, is_active)
values ('rtlplus', 'RTL+', array['ANIME'], array['rtl+', 'rtlplus', 'plus.rtl.de'], 10, true)
on conflict (slug) do update set is_active = true;

insert into public.anime (id, title_romaji, format, is_adult, catalogue_visibility, popularity, genres)
values
  (999101, 'German Dub Probe', 'TV', false, 'visible', 9001, array['Action']),
  (999102, 'Global Sub Probe', 'TV', false, 'visible', 9000, array['Action'])
on conflict (id) do update
  set is_adult = false,
      catalogue_visibility = 'visible',
      popularity = excluded.popularity,
      genres = excluded.genres;

insert into public.provider_availability
  (media_type, media_id, provider_slug, country_code, availability_type, audio_langs, subtitle_langs, web_url, last_seen_at)
values
  ('ANIME', 999101, 'rtlplus', 'DE', 'subscription', array['ja','de'], array['de'], 'https://plus.rtl.de/test/999101', now()),
  ('ANIME', 999102, 'crunchyroll', 'US', 'subscription', array['en'], array[]::text[], 'https://www.crunchyroll.com/test/999102', now()),
  ('ANIME', 999102, 'crunchyroll', 'FR', 'subscription', array['ja'], array['fr'], 'https://www.crunchyroll.com/fr/test/999102', now());

select tests.as_anon();

select tests.eq('anon reads rtlplus via batch_provider_availability_for_media_v3',
  (public.batch_provider_availability_for_media_v3('[{"media_type":"ANIME","media_id":999101}]', 'DE', NULL, NULL, true)) -> 0 -> 'providers' -> 0 ->> 'slug',
  'rtlplus');

select tests.eq('anon browse_anime_page_v2 returns DE dub anime (999101) in DE',
  (select coalesce(array_agg(id order by id), array[]::int[])
   from public.browse_anime_page_v2(p_watch_language => 'de', p_watch_country => 'DE', p_watch_track => 'dub')
   where id in (999101, 999102)),
  array[999101]);

select tests.eq('anon browse_anime_page_v2 excludes FR sub anime from DE scope',
  (select count(*)
   from public.browse_anime_page_v2(p_watch_language => 'fr', p_watch_country => 'DE', p_watch_track => 'sub')
   where id in (999101, 999102)),
  0::bigint);

select tests.eq('anon browse_anime_page_v2 finds FR sub anime worldwide (p_watch_country NULL)',
  (select coalesce(array_agg(id order by id), array[]::int[])
   from public.browse_anime_page_v2(p_watch_language => 'fr', p_watch_country => NULL, p_watch_track => 'sub')
   where id in (999101, 999102)),
  array[999102]);

select tests.eq('anon browse_anime_page_v2 distinguishes dub vs sub cleanly in US',
  (select count(*)
   from public.browse_anime_page_v2(p_watch_language => 'en', p_watch_country => 'US', p_watch_track => 'sub')
   where id in (999101, 999102)),
  0::bigint);

select tests.eq('anon browse_anime_page_v2 returns US en dub anime on dub track',
  (select coalesce(array_agg(id order by id), array[]::int[])
   from public.browse_anime_page_v2(p_watch_language => 'en', p_watch_country => 'US', p_watch_track => 'dub')
   where id in (999101, 999102)),
  array[999102]);

select tests.reset();
rollback;
