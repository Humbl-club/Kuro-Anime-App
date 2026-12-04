-- 140_catalogue_fill_empty_cron.sql
-- Covers:
--   1. Post-backfill import_track_state cursors seeded for fill_empty anime & manga.
--   2. Re-applying ON CONFLICT DO NOTHING preserves existing/advanced cursors cleanly.
--   3. Payload substitution patterns used to derive fill_empty cron commands from publish-anime
--      work identically across compact, spaced, and key-reversed JSONB literals without touching headers.
-- @requires table public.import_track_state
\set ON_ERROR_STOP on
\o /dev/null
begin;
select tests.reset();

-- ---- 1. Seeded import_track_state cursors ------------------------------------------------
select tests.eq('fill_empty anime cursor seeded in import_track_state',
  (select media_type || '|' || track_preset || '|' || state || '|' || visibility || '|'
          || (last_results -> 'cursor' ->> 'since') || '|' || (last_results -> 'cursor' ->> 'last_id')
     from public.import_track_state
    where track_key = 'catalogue-intake:fill_empty:anime'),
  'ANIME|catalog_backfill|idle|active|2026-12-03T23:00:00.000Z|0');

select tests.eq('fill_empty manga cursor seeded in import_track_state',
  (select media_type || '|' || track_preset || '|' || state || '|' || visibility || '|'
          || (last_results -> 'cursor' ->> 'since') || '|' || (last_results -> 'cursor' ->> 'last_id')
     from public.import_track_state
    where track_key = 'catalogue-intake:fill_empty:manga'),
  'MANGA|catalog_backfill|idle|active|2026-12-03T23:00:00.000Z|0');

-- ---- 2. Idempotency: ON CONFLICT DO NOTHING does not clobber advanced cursor -------------
update public.import_track_state
   set state = 'success',
       last_results = '{"cursor":{"since":"2026-12-04T01:03:00.000Z","last_id":999}}'::jsonb
 where track_key = 'catalogue-intake:fill_empty:anime';

insert into public.import_track_state (
  track_key, media_type, track_preset, last_page, state, visibility, last_run_at, last_message, last_results
)
values (
  'catalogue-intake:fill_empty:anime',
  'ANIME',
  'catalog_backfill',
  0,
  'idle',
  'active',
  null,
  'seeded_post_dec3_backfill',
  '{"cursor":{"since":"2026-12-03T23:00:00.000Z","last_id":0}}'::jsonb
)
on conflict (track_key) do nothing;

select tests.eq('ON CONFLICT DO NOTHING preserves advanced fill_empty cursor',
  (select state || '|' || (last_results -> 'cursor' ->> 'last_id')
     from public.import_track_state
    where track_key = 'catalogue-intake:fill_empty:anime'),
  'success|999');

-- ---- 3. Command regex substitution shapes -------------------------------------------------
do $$
declare
  v_json_re constant text := $re$(?:'|\$[A-Za-z0-9_]*\$)(?:\{\s*"handler"\s*:\s*"publish"\s*,\s*"medium"\s*:\s*"anime"\s*\}|\{\s*"medium"\s*:\s*"anime"\s*,\s*"handler"\s*:\s*"publish"\s*\})(?:'|\$[A-Za-z0-9_]*\$)$re$;
  v_compact text := $c$select net.http_post(url := 'https://x.supabase.co/functions/v1/catalogue-intake', headers := jsonb_build_object('x-import-secret', 'tok'), body := '{"handler":"publish","medium":"anime"}'::jsonb)$c$;
  v_spaced text := $c$select net.http_post(url := 'https://x.supabase.co/functions/v1/catalogue-intake', headers := jsonb_build_object('x-import-secret', 'tok'), body := '{"handler": "publish", "medium": "anime"}'::jsonb)$c$;
  v_reversed text := $c$select net.http_post(url := 'https://x.supabase.co/functions/v1/catalogue-intake', headers := jsonb_build_object('x-import-secret', 'tok'), body := '{"medium":"anime","handler":"publish"}'::jsonb)$c$;
  v_dollar text := $c$select net.http_post(url := $k08$https://x.supabase.co/functions/v1/catalogue-intake$k08$, headers := jsonb_build_object('x-import-secret', $ksec$tok$ksec$), body := $kbody${"handler":"publish","medium":"anime"}$kbody$::jsonb)$c$;
  v_out text;
begin
  v_out := regexp_replace(v_compact, v_json_re, '''{"handler":"fill_empty","medium":"anime","limit":50}''');
  if v_out <> $c$select net.http_post(url := 'https://x.supabase.co/functions/v1/catalogue-intake', headers := jsonb_build_object('x-import-secret', 'tok'), body := '{"handler":"fill_empty","medium":"anime","limit":50}'::jsonb)$c$ then
    raise exception 'compact rewrite mismatch: %', v_out;
  end if;

  v_out := regexp_replace(v_spaced, v_json_re, '''{"handler":"fill_empty","medium":"manga","limit":100}''');
  if v_out <> $c$select net.http_post(url := 'https://x.supabase.co/functions/v1/catalogue-intake', headers := jsonb_build_object('x-import-secret', 'tok'), body := '{"handler":"fill_empty","medium":"manga","limit":100}'::jsonb)$c$ then
    raise exception 'spaced rewrite mismatch: %', v_out;
  end if;

  v_out := regexp_replace(v_reversed, v_json_re, '''{"handler":"fill_empty","medium":"anime","limit":50}''');
  if v_out <> $c$select net.http_post(url := 'https://x.supabase.co/functions/v1/catalogue-intake', headers := jsonb_build_object('x-import-secret', 'tok'), body := '{"handler":"fill_empty","medium":"anime","limit":50}'::jsonb)$c$ then
    raise exception 'reversed rewrite mismatch: %', v_out;
  end if;

  v_out := regexp_replace(v_dollar, v_json_re, '''{"handler":"fill_empty","medium":"anime","limit":50}''');
  if v_out <> $c$select net.http_post(url := $k08$https://x.supabase.co/functions/v1/catalogue-intake$k08$, headers := jsonb_build_object('x-import-secret', $ksec$tok$ksec$), body := '{"handler":"fill_empty","medium":"anime","limit":50}'::jsonb)$c$ then
    raise exception 'dollar-quoted rewrite mismatch: %', v_out;
  end if;
end $$;

rollback;
