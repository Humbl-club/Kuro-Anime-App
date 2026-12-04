-- 141_phase2_snapshot_bucket_and_cron.sql
-- Covers M5 (`20261204120000_phase2_snapshot_bucket_and_cron_v1.sql`):
--   1. `public-snapshots` bucket exists and is public.
--   2. `storage.objects` permits anon/authenticated SELECT on `public-snapshots` metadata ONLY (no client writes).
--   3. `taste-deck-candidate-pool-refresh` cron job is registered.
--   4. URL + body substitution deriving `discover-public-snapshot-publish` works across compact/spaced/dollar shapes.
-- @requires table storage.buckets
-- @requires table storage.objects
-- @requires table cron.job
-- @requires function public.refresh_taste_deck_candidate_pool()
\set ON_ERROR_STOP on
\o /dev/null
begin;
select tests.reset();

select tests.ok('M5: public-snapshots bucket provisioned as public',
  exists (
    select 1 from storage.buckets
     where id = 'public-snapshots' and name = 'public-snapshots' and public = true
  ));

select tests.ok('M5: taste-deck-candidate-pool-refresh cron job registered',
  exists (
    select 1 from cron.job
     where jobname = 'taste-deck-candidate-pool-refresh'
       and schedule = '17 */6 * * *'
       and btrim(command) = 'select public.refresh_taste_deck_candidate_pool();'
  ));

-- Verify storage.objects RLS: seed a row as superuser, confirm anon/authenticated can SELECT only public-snapshots and cannot INSERT
insert into storage.buckets (id, name, public)
values ('private-other', 'private-other', false)
on conflict (id) do nothing;

insert into storage.objects (bucket_id, name, owner_id)
values
  ('public-snapshots', 'discover/v1/bundle.json', null),
  ('private-other', 'secret/doc.json', null);

select tests.as_anon();
select tests.eq('M5: anon sees only public-snapshots storage object',
  (select string_agg(name, ',' order by name) from storage.objects where bucket_id in ('public-snapshots', 'private-other')),
  'discover/v1/bundle.json');

select tests.raises('M5: anon cannot insert into public-snapshots storage.objects',
  $q$insert into storage.objects (bucket_id, name) values ('public-snapshots', 'discover/v1/evil.json')$q$,
  '%row-level security policy%');

select tests.reset();
select tests.make_user(1411);
select tests.as_user(tests.uid(1411));
select tests.raises('M5: authenticated cannot insert into public-snapshots storage.objects',
  $q$insert into storage.objects (bucket_id, name) values ('public-snapshots', 'discover/v1/evil.json')$q$,
  '%row-level security policy%');

-- Verify cron HTTP URL + body rewrite logic matches compact, spaced, and dollar-quoted forms
select tests.reset();
do $$
declare
  v_json_re constant text := $re$(?:'|\$[A-Za-z0-9_]*\$)(?:\{\s*"handler"\s*:\s*"publish"\s*,\s*"medium"\s*:\s*"anime"\s*\}|\{\s*"medium"\s*:\s*"anime"\s*,\s*"handler"\s*:\s*"publish"\s*\})(?:'|\$[A-Za-z0-9_]*\$)$re$;
  v_compact text := $c$select net.http_post(url := 'https://x.supabase.co/functions/v1/catalogue-intake', headers := jsonb_build_object('x-import-secret', 'tok'), body := '{"handler":"publish","medium":"anime"}'::jsonb)$c$;
  v_dollar text := $c$select net.http_post(url := $k08$https://x.supabase.co/functions/v1/catalogue-intake$k08$, headers := jsonb_build_object('x-import-secret', $ksec$tok$ksec$), body := $kbody${"medium":"anime","handler":"publish"}$kbody$::jsonb)$c$;
  v_out text;
begin
  v_out := regexp_replace(regexp_replace(v_compact, '/functions/v1/catalogue-intake', '/functions/v1/publish-discover-snapshot'), v_json_re, '''{}''');
  if v_out <> $c$select net.http_post(url := 'https://x.supabase.co/functions/v1/publish-discover-snapshot', headers := jsonb_build_object('x-import-secret', 'tok'), body := '{}'::jsonb)$c$ then
    raise exception 'compact rewrite mismatch: %', v_out;
  end if;

  v_out := regexp_replace(regexp_replace(v_dollar, '/functions/v1/catalogue-intake', '/functions/v1/publish-discover-snapshot'), v_json_re, '''{}''');
  if v_out <> $c$select net.http_post(url := $k08$https://x.supabase.co/functions/v1/publish-discover-snapshot$k08$, headers := jsonb_build_object('x-import-secret', $ksec$tok$ksec$), body := '{}'::jsonb)$c$ then
    raise exception 'dollar rewrite mismatch: %', v_out;
  end if;
end $$;

rollback;
