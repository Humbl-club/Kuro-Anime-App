-- 141_catalogue_create_anime_and_hardening.sql
-- Covers:
--   1. catalogue_find_title_candidates_v1 posture (SECURITY INVOKER, search_path, jit=off, statement_timeout=20s, service_role only).
--   2. Title matching with non-empty synonyms and NULL / empty title_synonyms rows across both anime and manga.
--   3. create:anime cursor fast-forward logic (only advances insert cursor with after IS NULL) and cron payload rewrites.
-- @requires table public.anime
-- @requires table public.manga
-- @requires table public.import_track_state
\set ON_ERROR_STOP on
\o /dev/null
begin;
select tests.reset();

-- ---- 1. Function posture & privileges ------------------------------------------------------
select tests.ok('catalogue_find_title_candidates_v1 has jit=off, statement_timeout=20s, fixed search_path, invoker',
  (select count(*) = 1
      and bool_and(proconfig @> array['search_path=public, extensions', 'jit=off', 'statement_timeout=20s'])
      and bool_and(not prosecdef)
     from pg_proc
    where pronamespace = 'public'::regnamespace
      and proname = 'catalogue_find_title_candidates_v1'));

select tests.ok('catalogue_find_title_candidates_v1 EXECUTE strictly service_role',
  not has_function_privilege('anon', 'public.catalogue_find_title_candidates_v1(text,text[],integer,integer,integer)', 'execute')
  and not has_function_privilege('authenticated', 'public.catalogue_find_title_candidates_v1(text,text[],integer,integer,integer)', 'execute')
  and not has_function_privilege('public', 'public.catalogue_find_title_candidates_v1(text,text[],integer,integer,integer)', 'execute')
  and has_function_privilege('service_role', 'public.catalogue_find_title_candidates_v1(text,text[],integer,integer,integer)', 'execute'));

-- ---- 2. Synonym cardinality guard & NULL/empty array safety --------------------------------
delete from catalogue_shadow_values;
delete from catalogue_id_links;
delete from public.anime;
delete from public.manga;

insert into public.anime (id, anilist_id, title_english, title_romaji, title_synonyms, start_date_year, format)
values
  (1410001, 200101, 'Null Synonyms Anime', null, null, 2025, 'TV'),
  (1410002, 200102, 'Empty Synonyms Anime', 'Sora no Kiseki', array[]::text[], 2025, 'TV'),
  (1410003, 200103, null, 'Bocchi Rock', array['Bocchi the Rock!!'], 2024, 'MOVIE');

insert into public.manga (id, anilist_id, title_english, title_synonyms, start_date_year, format, country_of_origin)
values
  (1410101, 300101, 'Null Synonyms Manga', null, 2025, 'MANGA', 'JP'),
  (1410102, 300102, null, array['Fool Night Special'], 2024, 'MANGA', 'JP');

select tests.eq('anime matches title_english/romaji/synonym cleanly despite null/empty synonym rows',
  (select string_agg((elem ->> 'id'), ',' order by (elem ->> 'id')::int)
     from jsonb_array_elements(
       public.catalogue_find_title_candidates_v1(
         'anime',
         array['Null Synonyms Anime', 'sora no kiseki', 'bocchi the rock!!'],
         2023,
         2026,
         50
       )
     ) elem),
  '1410001,1410002,1410003');

select tests.eq('manga matches title_english and synonym cleanly despite null synonym row',
  (select string_agg((elem ->> 'id'), ',' order by (elem ->> 'id')::int)
     from jsonb_array_elements(
       public.catalogue_find_title_candidates_v1(
         'manga',
         array['Null Synonyms Manga', 'fool night special'],
         2023,
         2026,
         50
       )
     ) elem),
  '1410101,1410102');

select tests.as_anon();
select tests.denied('anon cannot execute catalogue_find_title_candidates_v1',
  $q$select public.catalogue_find_title_candidates_v1('anime', array['Null Synonyms Anime'], 2024, 2026, 10)$q$);
select tests.reset();

-- ---- 3. Cursor fast-forward logic & cron rewrite shapes ------------------------------------
insert into public.import_track_state (track_key, media_type, track_preset, state, last_results)
values
  ('catalogue-intake:create:anime', 'ANIME', 'catalog_backfill', 'success', '{"cursor":{"mode":"insert","after":null}}'::jsonb)
on conflict (track_key) do update set last_results = excluded.last_results;

update public.import_track_state
   set last_results = jsonb_set(coalesce(last_results, '{}'::jsonb), '{cursor,after}', '"20000"'::jsonb, true)
 where track_key = 'catalogue-intake:create:anime'
   and last_results -> 'cursor' ->> 'mode' = 'insert'
   and last_results -> 'cursor' ->> 'after' is null;

select tests.eq('create:anime null insert cursor fast-forwards to 20000',
  (select last_results -> 'cursor' ->> 'after' from public.import_track_state where track_key = 'catalogue-intake:create:anime'),
  '20000');

update public.import_track_state
   set last_results = jsonb_set(last_results, '{cursor,after}', '"35123"'::jsonb, true)
 where track_key = 'catalogue-intake:create:anime';

update public.import_track_state
   set last_results = jsonb_set(coalesce(last_results, '{}'::jsonb), '{cursor,after}', '"20000"'::jsonb, true)
 where track_key = 'catalogue-intake:create:anime'
   and last_results -> 'cursor' ->> 'mode' = 'insert'
   and last_results -> 'cursor' ->> 'after' is null;

select tests.eq('create:anime non-null cursor is preserved',
  (select last_results -> 'cursor' ->> 'after' from public.import_track_state where track_key = 'catalogue-intake:create:anime'),
  '35123');

do $$
declare
  v_pub_re constant text := $re$(?:'|\$[A-Za-z0-9_]*\$)(?:\{\s*"handler"\s*:\s*"publish"\s*,\s*"medium"\s*:\s*"anime"\s*\}|\{\s*"medium"\s*:\s*"anime"\s*,\s*"handler"\s*:\s*"publish"\s*\})(?:'|\$[A-Za-z0-9_]*\$)$re$;
  v_dollar text := $c$select net.http_post(url := $k08$https://x.supabase.co/functions/v1/catalogue-intake$k08$, headers := jsonb_build_object('x-import-secret', $ksec$tok$ksec$), body := $kbody${"handler":"publish","medium":"anime"}$kbody$::jsonb)$c$;
  v_out text;
begin
  v_out := regexp_replace(v_dollar, v_pub_re, '''{"handler":"create","medium":"anime","mode":"insert","minYear":2024,"limit":300}''');
  if v_out <> $c$select net.http_post(url := $k08$https://x.supabase.co/functions/v1/catalogue-intake$k08$, headers := jsonb_build_object('x-import-secret', $ksec$tok$ksec$), body := '{"handler":"create","medium":"anime","mode":"insert","minYear":2024,"limit":300}'::jsonb)$c$ then
    raise exception 'create-anime rewrite mismatch: %', v_out;
  end if;
  v_out := regexp_replace(v_dollar, v_pub_re, '''{"handler":"compose","medium":"anime","limit":200}''');
  if v_out <> $c$select net.http_post(url := $k08$https://x.supabase.co/functions/v1/catalogue-intake$k08$, headers := jsonb_build_object('x-import-secret', $ksec$tok$ksec$), body := '{"handler":"compose","medium":"anime","limit":200}'::jsonb)$c$ then
    raise exception 'compose-anime rewrite mismatch: %', v_out;
  end if;
end $$;

rollback;
