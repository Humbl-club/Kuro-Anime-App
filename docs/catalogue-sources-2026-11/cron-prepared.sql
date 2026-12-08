-- Catalogue-intake cron jobs. PREPARED, NOT APPLIED (catalogue Task 15 Step 7; spec section 3.1).
-- Generated from supabase/functions/catalogue-intake/cron_schedule.ts: edit that file, then regenerate with
--   deno run supabase/functions/catalogue-intake/cron_schedule.ts > docs/catalogue-sources-2026-11/cron-prepared.sql
-- Applying this file is a hosted change and needs the owner's explicit approval, after catalogue-intake is deployed.
-- pg_cron runs in UTC. Run it with psql variables copied from an existing import job's command (never committed):
--   \set project_url '...' \set import_secret '...' \set service_jwt '...'
-- Schedule only after the matching migrations are applied and the function is deployed (--no-verify-jwt).
-- A job name that already exists is replaced by cron.schedule(name, ...).

-- wikidata anime
select cron.schedule('catalogue-intake-wikidata-anime', '0 */6 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"wikidata","medium":"anime"}'));

-- wikidata manga
select cron.schedule('catalogue-intake-wikidata-manga', '15 */6 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"wikidata","medium":"manga"}'));

-- ann anime
select cron.schedule('catalogue-intake-ann-anime', '30 */6 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"ann","medium":"anime"}'));

-- mangaupdates manga
select cron.schedule('catalogue-intake-mangaupdates-a', '0,30 0-2,5-23 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"mangaupdates","medium":"manga"}'));

-- mangaupdates manga
select cron.schedule('catalogue-intake-mangaupdates-b', '0 3 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"mangaupdates","medium":"manga"}'));

-- mangaupdates manga
select cron.schedule('catalogue-intake-mangaupdates-c', '30 4 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"mangaupdates","medium":"manga"}'));

-- mangaupdates_new manga
select cron.schedule('catalogue-intake-mangaupdates-new-a', '45 0,6,12,18 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"mangaupdates_new","medium":"manga"}'));

-- create manga
select cron.schedule('catalogue-intake-create-manga', '10 1,7,13,19 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"create","medium":"manga","mode":"insert","minYear":2024,"limit":25}'));

-- create anime
select cron.schedule('catalogue-intake-create-anime', '15 1,7,13,19 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"create","medium":"anime","mode":"insert","minYear":2024,"limit":300}'));

-- pageviews anime (refresh)
select cron.schedule('catalogue-intake-pageviews-anime-weekly', '0-50/10 0-11 * * 0', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"pageviews","medium":"anime"}'));

-- pageviews manga (refresh)
select cron.schedule('catalogue-intake-pageviews-manga-weekly', '5-55/10 0-11 * * 0', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"pageviews","medium":"manga"}'));

-- compose anime
select cron.schedule('catalogue-intake-compose-anime', '25 1,7,13,19 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"compose","medium":"anime","limit":200}'));

-- compose manga
select cron.schedule('catalogue-intake-compose-manga', '30 1,7,13,19 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"compose","medium":"manga"}'));

-- publish anime
select cron.schedule('catalogue-intake-publish-anime', '40 1,7,13,19 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"publish","medium":"anime"}'));

-- publish manga
select cron.schedule('catalogue-intake-publish-manga', '45 1,7,13,19 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"publish","medium":"manga"}'));

-- fill_empty anime
select cron.schedule('catalogue-intake-fill-empty-anime', '50 1,7,13,19 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"fill_empty","medium":"anime","limit":100}'));

-- fill_empty manga
select cron.schedule('catalogue-intake-fill-empty-manga', '55 1,7,13,19 * * *', format(
  $cmd$select net.http_post(url := %L || '/functions/v1/catalogue-intake',
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || %L, 'x-import-secret', %L),
    body := %L::jsonb)$cmd$,
  :'project_url', :'service_jwt', :'import_secret', '{"handler":"fill_empty","medium":"manga","limit":150}'));

-- Legacy initial/high-frequency jobs superseded by the steady-state 90%-cut schedule:
--   select cron.unschedule('catalogue-intake-pageviews-anime-initial');
--   select cron.unschedule('catalogue-intake-pageviews-manga-initial');
--   select cron.unschedule('catalogue-intake-mangaupdates-new-b');
--   select cron.unschedule('catalogue-intake-mangaupdates-new-c');

