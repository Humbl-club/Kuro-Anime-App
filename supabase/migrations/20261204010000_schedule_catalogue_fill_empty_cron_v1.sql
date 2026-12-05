-- Schedule hourly catalogue-intake fill_empty cron jobs, align compose-manga off :56 collision,
-- drop superseded pageviews-*-initial jobs when weekly refresh is active, and seed post-backfill
-- fill_empty cursors so newly composed titles populate within the hour.

begin;

do $$
begin
  if to_regclass('public.import_track_state') is not null then
    insert into public.import_track_state (
      track_key,
      media_type,
      track_preset,
      last_page,
      state,
      visibility,
      last_run_at,
      last_message,
      last_results
    )
    values
      (
        'catalogue-intake:fill_empty:anime',
        'ANIME',
        'catalog_backfill',
        0,
        'idle',
        'active',
        null,
        'seeded_post_dec3_backfill',
        '{"cursor":{"since":"2026-12-03T23:00:00.000Z","last_id":0}}'::jsonb
      ),
      (
        'catalogue-intake:fill_empty:manga',
        'MANGA',
        'catalog_backfill',
        0,
        'idle',
        'active',
        null,
        'seeded_post_dec3_backfill',
        '{"cursor":{"since":"2026-12-03T23:00:00.000Z","last_id":0}}'::jsonb
      )
    on conflict (track_key) do nothing;
  end if;
end $$;

do $$
declare
  v_template text;
  v_cmd_anime text;
  v_cmd_manga text;
  v_compose_cmd text;
  v_compose_sched text;
  v_json_re constant text := $re$(?:'|\$[A-Za-z0-9_]*\$)(?:\{\s*"handler"\s*:\s*"publish"\s*,\s*"medium"\s*:\s*"anime"\s*\}|\{\s*"medium"\s*:\s*"anime"\s*,\s*"handler"\s*:\s*"publish"\s*\})(?:'|\$[A-Za-z0-9_]*\$)$re$;
  v_fn_re constant text := $re$jsonb_build_object\(\s*'handler'\s*,\s*'publish'\s*,\s*'medium'\s*,\s*'anime'\s*\)$re$;
begin
  if to_regclass('cron.job') is null then
    return;
  end if;

  -- Reuse existing hosted catalogue-intake net.http_post headers/url without storing secrets in migrations.
  select j.command
    into v_template
    from cron.job j
   where j.jobname = 'catalogue-intake-publish-anime'
   limit 1;

  if v_template is not null then
    v_cmd_anime := regexp_replace(
      v_template,
      v_json_re,
      '''{"handler":"fill_empty","medium":"anime","limit":50}'''
    );
    v_cmd_manga := regexp_replace(
      v_template,
      v_json_re,
      '''{"handler":"fill_empty","medium":"manga","limit":100}'''
    );

    if v_cmd_anime = v_template or v_cmd_manga = v_template then
      v_cmd_anime := regexp_replace(
        v_template,
        v_fn_re,
        $r$jsonb_build_object('handler', 'fill_empty', 'medium', 'anime', 'limit', 50)$r$
      );
      v_cmd_manga := regexp_replace(
        v_template,
        v_fn_re,
        $r$jsonb_build_object('handler', 'fill_empty', 'medium', 'manga', 'limit', 100)$r$
      );
    end if;

    if v_cmd_anime is null
       or v_cmd_manga is null
       or v_cmd_anime = v_template
       or v_cmd_manga = v_template then
      raise exception 'catalogue-intake-publish-anime command did not match expected publish payload shape';
    end if;

    perform cron.schedule('catalogue-intake-fill-empty-anime', '3 * * * *', v_cmd_anime);
    perform cron.schedule('catalogue-intake-fill-empty-manga', '9 * * * *', v_cmd_manga);
  end if;

  -- Move compose-manga off :56 (where :55 compose-anime still holds the compose lock) to :57.
  select j.command, j.schedule
    into v_compose_cmd, v_compose_sched
    from cron.job j
   where j.jobname = 'catalogue-intake-compose-manga'
   limit 1;

  if v_compose_cmd is not null and v_compose_sched = '56 * * * *' then
    perform cron.schedule('catalogue-intake-compose-manga', '57 * * * *', v_compose_cmd);
  end if;

  -- Drop initial pageviews passes once weekly Sunday refresh is active.
  if exists (select 1 from cron.job where jobname = 'catalogue-intake-pageviews-anime-weekly' and active)
     and exists (select 1 from cron.job where jobname = 'catalogue-intake-pageviews-anime-initial') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'catalogue-intake-pageviews-anime-initial';
  end if;

  if exists (select 1 from cron.job where jobname = 'catalogue-intake-pageviews-manga-weekly' and active)
     and exists (select 1 from cron.job where jobname = 'catalogue-intake-pageviews-manga-initial') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'catalogue-intake-pageviews-manga-initial';
  end if;
end $$;

commit;
