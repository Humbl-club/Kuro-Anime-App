-- Phase 2 Wave B5 (M5): Public CDN Snapshot Bucket (`public-snapshots`) & Phase 2 Cron Jobs.
-- Provisions the read-only public Storage bucket for `discover/v1/bundle.json` and schedules:
--   1. `taste-deck-candidate-pool-refresh` (`17 */6 * * *`)
--   2. `discover-public-snapshot-publish` (`*/10 * * * *`, deriving edge URL & headers from live `catalogue-intake-publish-anime`)

begin;
set local lock_timeout = '3s';
set local search_path = public, extensions;

-- ---------------------------------------------------------------------------
-- 1) Public read-only Storage bucket `public-snapshots`
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public)
values ('public-snapshots', 'public-snapshots', true)
on conflict (id) do update
  set name = excluded.name,
      public = true;

do $$
begin
  if exists (
    select 1
    from information_schema.columns
    where table_schema = 'storage'
      and table_name = 'buckets'
      and column_name = 'file_size_limit'
  ) and exists (
    select 1
    from information_schema.columns
    where table_schema = 'storage'
      and table_name = 'buckets'
      and column_name = 'allowed_mime_types'
  ) then
    execute $u$
      update storage.buckets
         set public = true,
             file_size_limit = 10485760,
             allowed_mime_types = array['application/json']
       where id = 'public-snapshots'
    $u$;
  end if;
end $$;

drop policy if exists "Public snapshots are readable by anyone" on storage.objects;
create policy "Public snapshots are readable by anyone"
  on storage.objects
  for select
  to public
  using (bucket_id = 'public-snapshots');

-- ---------------------------------------------------------------------------
-- 2) Phase 2 pg_cron schedules
-- ---------------------------------------------------------------------------
do $$
declare
  v_template text;
  v_cmd text;
  v_json_re constant text := $re$(?:'|\$[A-Za-z0-9_]*\$)(?:\{\s*"handler"\s*:\s*"publish"\s*,\s*"medium"\s*:\s*"anime"\s*\}|\{\s*"medium"\s*:\s*"anime"\s*,\s*"handler"\s*:\s*"publish"\s*\})(?:'|\$[A-Za-z0-9_]*\$)$re$;
  v_fn_re constant text := $re$jsonb_build_object\(\s*'handler'\s*,\s*'publish'\s*,\s*'medium'\s*,\s*'anime'\s*\)$re$;
begin
  if to_regclass('cron.job') is null then
    return;
  end if;

  if to_regprocedure('public.refresh_taste_deck_candidate_pool()') is not null then
    perform cron.unschedule(jobid)
      from cron.job
     where jobname = 'taste-deck-candidate-pool-refresh';

    perform cron.schedule(
      'taste-deck-candidate-pool-refresh',
      '17 */6 * * *',
      $cmd$select public.refresh_taste_deck_candidate_pool();$cmd$
    );
  end if;

  -- Reuse hosted net.http_post headers & project URL without embedding secrets in SQL.
  select j.command
    into v_template
    from cron.job j
   where j.jobname = 'catalogue-intake-publish-anime'
   limit 1;

  if v_template is not null then
    v_cmd := regexp_replace(
      v_template,
      '/functions/v1/catalogue-intake',
      '/functions/v1/publish-discover-snapshot'
    );

    if v_cmd = v_template then
      raise exception 'catalogue-intake-publish-anime command did not contain expected edge function URL path';
    end if;

    if regexp_replace(v_cmd, v_json_re, '''{}''') <> v_cmd then
      v_cmd := regexp_replace(v_cmd, v_json_re, '''{}''');
    elsif regexp_replace(v_cmd, v_fn_re, 'jsonb_build_object()') <> v_cmd then
      v_cmd := regexp_replace(v_cmd, v_fn_re, 'jsonb_build_object()');
    else
      raise exception 'catalogue-intake-publish-anime command did not match expected publish payload shape';
    end if;

    perform cron.unschedule(jobid)
      from cron.job
     where jobname = 'discover-public-snapshot-publish';

    perform cron.schedule(
      'discover-public-snapshot-publish',
      '*/10 * * * *',
      v_cmd
    );
  end if;
end $$;

commit;
