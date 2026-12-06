-- Wave 1 (2026-12-06): Outbound telemetry blind-spot remediation & Guest Mode support
-- Prepared only (NOT deployed). Apply through authorized deployment path after local PG17 verification.
--
-- Fixes:
--   1. Expands `outbound_link_events.link_kind` and `record_outbound_link()` allowlist to cover
--      the 4 live Prototype Detail callers (`trailer`, `where_to_watch_inline`, `chapter`, `official_site`)
--      plus Wave 5 physical manga commerce (`buy_print`), eliminating `INVALID_KIND` errors.
--   2. Allows anonymous Guest Mode taps (`user_id IS NULL`) through `record_outbound_link()` with
--      a bounded per-hour guest rate cap while keeping `outbound_link_events` unreadable and
--      unwritable directly by `anon`.

begin;

-- 1. Allow nullable user_id for anonymous Guest Mode telemetry rows.
alter table public.outbound_link_events
  alter column user_id drop not null;

-- 2. Replace the link_kind CHECK constraint with the full live caller set + Wave 5 buy_print.
do $$
declare
  v_con text;
begin
  for v_con in
    select c.conname
    from pg_constraint c
    join pg_class r on r.oid = c.conrelid
    join pg_namespace n on n.oid = r.relnamespace
    where n.nspname = 'public'
      and r.relname = 'outbound_link_events'
      and c.contype = 'c'
      and pg_get_constraintdef(c.oid) ilike '%link_kind%'
  loop
    execute format('alter table public.outbound_link_events drop constraint %I', v_con);
  end loop;
end $$;

alter table public.outbound_link_events
  add constraint outbound_link_events_link_kind_check
  check (link_kind in (
    'watch',
    'read',
    'provider_sheet',
    'external_reference',
    'trailer',
    'where_to_watch_inline',
    'chapter',
    'official_site',
    'buy_print'
  ));

create index if not exists idx_outbound_link_events_guest_created
  on public.outbound_link_events (created_at desc)
  where user_id is null;

-- 3. Update record_outbound_link(): signed-in OR anonymous Guest Mode, bounded rate limits.
create or replace function public.record_outbound_link(
  p_media_type text,
  p_media_id   integer,
  p_link_kind  text,
  p_provider   text
)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  _uid      uuid := auth.uid();
  _provider text := trim(coalesce(p_provider, ''));
  _recent   integer;
begin
  if p_media_type not in ('ANIME', 'MANGA') then
    raise exception 'INVALID_MEDIA_TYPE' using errcode = 'P0001';
  end if;

  if p_media_id is null or p_media_id <= 0 then
    raise exception 'INVALID_MEDIA_ID' using errcode = 'P0001';
  end if;

  if p_link_kind not in (
    'watch',
    'read',
    'provider_sheet',
    'external_reference',
    'trailer',
    'where_to_watch_inline',
    'chapter',
    'official_site',
    'buy_print'
  ) then
    raise exception 'INVALID_KIND' using errcode = 'P0001';
  end if;

  if char_length(_provider) < 1 or char_length(_provider) > 120 then
    raise exception 'INVALID_PROVIDER' using errcode = 'P0001';
  end if;

  if _uid is not null then
    -- Signed-in rate limit: 120 outbound taps per user per hour.
    select count(*) into _recent
    from public.outbound_link_events
    where user_id = _uid
      and created_at > now() - interval '1 hour';

    if _recent >= 120 then
      raise exception 'RATE_LIMITED' using errcode = 'P0001';
    end if;
  else
    -- Guest (anon) rate limit: bounded global cap per hour so anon cannot flood the ledger.
    select count(*) into _recent
    from public.outbound_link_events
    where user_id is null
      and created_at > now() - interval '1 hour';

    if _recent >= 600 then
      raise exception 'RATE_LIMITED' using errcode = 'P0001';
    end if;
  end if;

  insert into public.outbound_link_events (user_id, media_type, media_id, link_kind, provider)
  values (_uid, p_media_type, p_media_id, p_link_kind, _provider);
end;
$$;

-- 4. Explicit table & function grants (no PUBLIC execute, no anon table reads/writes).
revoke all on table public.outbound_link_events from public, anon;
revoke insert, update, delete on table public.outbound_link_events from authenticated;

revoke all on function public.record_outbound_link(text, integer, text, text) from public;
grant execute on function public.record_outbound_link(text, integer, text, text) to anon, authenticated, service_role;

revoke all on function public.purge_outbound_link_events() from public, anon, authenticated;
grant execute on function public.purge_outbound_link_events() to service_role;

commit;
