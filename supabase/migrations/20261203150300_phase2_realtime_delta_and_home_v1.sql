-- Phase 2 Wave B5 (M4): Incremental Library Delta Sync, Deletion Tombstones,
-- Home Club Disclosure Signals, and List Realtime Publication Removal.
-- STATUS: PREPARED, NOT APPLIED TO PRODUCTION. Deployment requires explicit owner authorization.
begin;
set local lock_timeout = '3s';
set local search_path = public, extensions;

-- ---------------------------------------------------------------------------
-- 1) Deletion tombstones for delta sync (`library_sync_delta_v1`)
-- ---------------------------------------------------------------------------
create table if not exists public.user_list_deletions (
  user_id uuid not null references auth.users(id) on delete cascade,
  media_type text not null check (media_type in ('ANIME', 'MANGA')),
  media_id integer not null,
  deleted_at timestamptz not null default now(),
  primary key (user_id, media_type, media_id)
);

create index if not exists user_list_deletions_user_deleted_idx
  on public.user_list_deletions (user_id, deleted_at desc);

alter table public.user_list_deletions enable row level security;

drop policy if exists user_list_deletions_select_own on public.user_list_deletions;
create policy user_list_deletions_select_own
  on public.user_list_deletions
  for select
  to authenticated
  using (user_id = (select auth.uid()));

revoke all on table public.user_list_deletions from public, anon, authenticated;
grant select on table public.user_list_deletions to authenticated;
grant all on table public.user_list_deletions to service_role;

create or replace function public._record_user_list_deletion_v1()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_uid uuid;
  v_type text;
  v_mid integer;
begin
  v_uid := public._taste_parse_user_id(old.user_id);
  if v_uid is null then
    return old;
  end if;

  -- Skip tombstones during auth.users cascade teardown so deletion stays clean.
  if not exists (select 1 from auth.users u where u.id = v_uid) then
    return old;
  end if;

  if tg_table_name = 'anime_user_lists' then
    v_type := 'ANIME';
    v_mid := old.anime_id;
  elsif tg_table_name = 'manga_user_lists' then
    v_type := 'MANGA';
    v_mid := old.manga_id;
  else
    return old;
  end if;

  if v_mid is not null then
    insert into public.user_list_deletions (user_id, media_type, media_id, deleted_at)
    values (v_uid, v_type, v_mid, now())
    on conflict (user_id, media_type, media_id) do update
      set deleted_at = excluded.deleted_at;
  end if;

  return old;
end;
$$;

revoke all on function public._record_user_list_deletion_v1() from public, anon, authenticated;

create or replace function public._clear_user_list_deletion_v1()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_uid uuid;
  v_type text;
  v_mid integer;
begin
  v_uid := public._taste_parse_user_id(new.user_id);
  if v_uid is null then
    return new;
  end if;

  if tg_table_name = 'anime_user_lists' then
    v_type := 'ANIME';
    v_mid := new.anime_id;
  elsif tg_table_name = 'manga_user_lists' then
    v_type := 'MANGA';
    v_mid := new.manga_id;
  else
    return new;
  end if;

  if v_mid is not null then
    delete from public.user_list_deletions
    where user_id = v_uid
      and media_type = v_type
      and media_id = v_mid;
  end if;

  return new;
end;
$$;

revoke all on function public._clear_user_list_deletion_v1() from public, anon, authenticated;

drop trigger if exists trg_record_anime_list_deletion_v1 on public.anime_user_lists;
create trigger trg_record_anime_list_deletion_v1
  before delete on public.anime_user_lists
  for each row execute function public._record_user_list_deletion_v1();

drop trigger if exists trg_clear_anime_list_deletion_v1 on public.anime_user_lists;
create trigger trg_clear_anime_list_deletion_v1
  after insert on public.anime_user_lists
  for each row execute function public._clear_user_list_deletion_v1();

drop trigger if exists trg_record_manga_list_deletion_v1 on public.manga_user_lists;
create trigger trg_record_manga_list_deletion_v1
  before delete on public.manga_user_lists
  for each row execute function public._record_user_list_deletion_v1();

drop trigger if exists trg_clear_manga_list_deletion_v1 on public.manga_user_lists;
create trigger trg_clear_manga_list_deletion_v1
  after insert on public.manga_user_lists
  for each row execute function public._clear_user_list_deletion_v1();

-- ---------------------------------------------------------------------------
-- 2) Incremental delta sync RPC (`library_sync_delta_v1`)
-- ---------------------------------------------------------------------------
create or replace function public.library_sync_delta_v1(
  p_since timestamptz default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
set jit = off
as $$
declare
  v_uid uuid := auth.uid();
  v_user text;
  v_now timestamptz := now();
  v_cutoff timestamptz;
  v_anime_upserts jsonb := '[]'::jsonb;
  v_manga_upserts jsonb := '[]'::jsonb;
  v_anime_count integer := 0;
  v_manga_count integer := 0;
  v_deleted_anime integer[] := '{}'::integer[];
  v_deleted_manga integer[] := '{}'::integer[];
begin
  if v_uid is null then
    raise exception 'UNAUTHENTICATED';
  end if;

  if p_since is null or p_since < (v_now - interval '14 days') then
    return jsonb_build_object(
      'server_now', v_now,
      'full_resync_required', true,
      'anime_upserts', '[]'::jsonb,
      'manga_upserts', '[]'::jsonb,
      'deleted_anime_ids', '[]'::jsonb,
      'deleted_manga_ids', '[]'::jsonb
    );
  end if;

  v_user := v_uid::text;
  v_cutoff := p_since - interval '5 seconds';

  with rows as (
    select
      l.id, l.user_id, l.anime_id, l.list_type, l.progress, l.rating, l.notes, l.verdict,
      l.created_at, l.updated_at, l.repeat_count, l.started_raw, l.finished_raw,
      l.server_revision, l.lifecycle_id, l.progress_label, l.unit_id,
      l.score_raw, l.score_scale, l.entry_private, l.source_custom_lists,
      l.source_hidden, l.source_list_options, l.started_at_progress
    from public.anime_user_lists l
    where l.user_id = v_user
      and l.updated_at >= v_cutoff
    order by l.updated_at asc, l.id asc
    limit 501
  )
  select
    count(*)::int,
    coalesce(jsonb_agg(to_jsonb(r) order by r.updated_at asc, r.id asc), '[]'::jsonb)
  into v_anime_count, v_anime_upserts
  from rows r;

  if v_anime_count > 500 then
    return jsonb_build_object(
      'server_now', v_now,
      'full_resync_required', true,
      'anime_upserts', '[]'::jsonb,
      'manga_upserts', '[]'::jsonb,
      'deleted_anime_ids', '[]'::jsonb,
      'deleted_manga_ids', '[]'::jsonb
    );
  end if;

  with rows as (
    select
      l.id, l.user_id, l.manga_id, l.list_type, l.progress, l.rating, l.notes, l.verdict,
      l.created_at, l.updated_at, l.repeat_count, l.started_raw, l.finished_raw,
      l.server_revision, l.lifecycle_id, l.progress_label, l.unit_id,
      l.score_raw, l.score_scale, l.entry_private, l.source_custom_lists,
      l.source_hidden, l.source_list_options, l.volumes_progress, l.started_at_progress
    from public.manga_user_lists l
    where l.user_id = v_user
      and l.updated_at >= v_cutoff
    order by l.updated_at asc, l.id asc
    limit (501 - v_anime_count)
  )
  select
    count(*)::int,
    coalesce(jsonb_agg(to_jsonb(r) order by r.updated_at asc, r.id asc), '[]'::jsonb)
  into v_manga_count, v_manga_upserts
  from rows r;

  if (v_anime_count + v_manga_count) > 500 then
    return jsonb_build_object(
      'server_now', v_now,
      'full_resync_required', true,
      'anime_upserts', '[]'::jsonb,
      'manga_upserts', '[]'::jsonb,
      'deleted_anime_ids', '[]'::jsonb,
      'deleted_manga_ids', '[]'::jsonb
    );
  end if;

  select
    coalesce(array_agg(d.media_id order by d.media_id) filter (where d.media_type = 'ANIME'), '{}'::integer[]),
    coalesce(array_agg(d.media_id order by d.media_id) filter (where d.media_type = 'MANGA'), '{}'::integer[])
  into v_deleted_anime, v_deleted_manga
  from public.user_list_deletions d
  where d.user_id = v_uid
    and d.deleted_at >= v_cutoff;

  return jsonb_build_object(
    'server_now', v_now,
    'full_resync_required', false,
    'anime_upserts', v_anime_upserts,
    'manga_upserts', v_manga_upserts,
    'deleted_anime_ids', to_jsonb(v_deleted_anime),
    'deleted_manga_ids', to_jsonb(v_deleted_manga)
  );
end;
$$;

revoke all on function public.library_sync_delta_v1(timestamptz) from public, anon, authenticated;
grant execute on function public.library_sync_delta_v1(timestamptz) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 3) Update `home_bundle_v1` with `club_disclosure_version` + `unread_club_activity_count`
--    Preserves SECURITY INVOKER, exact parameters, JIT=off, grants, and existing payload keys.
-- ---------------------------------------------------------------------------
create or replace function public.home_bundle_v1(
  p_medium text,
  p_locale text default 'en'::text,
  p_window_days integer default 7,
  p_active_limit integer default 12,
  p_event_limit integer default 20,
  p_cursor text default null::text
)
returns jsonb
language plpgsql
stable
set search_path = public, extensions
set jit = off
as $function$
declare
  v_uid uuid := auth.uid();
  v_user text;
  v_limit integer;
  v_events integer;
  v_window integer;
  v_cursor_at timestamptz;
  v_cursor_id integer;
  v_active jsonb;
  v_upcoming jsonb;
  v_pending jsonb;
  v_club jsonb := '[]'::jsonb;
  v_club_state text := 'none';
  v_club_label text := 'Your clubs';
  v_publication bigint := 0;
  v_club_disclosure_version bigint := 0;
  v_unread_club_activity_count integer := 0;
  v_next text;
  v_event_page jsonb;
  v_pending_page jsonb;
begin
  if v_uid is null then
    raise exception 'UNAUTHENTICATED';
  end if;
  if p_medium not in ('anime', 'manga') then
    raise exception 'INVALID_MEDIUM';
  end if;
  v_user := v_uid::text;
  v_limit := least(50, greatest(1, coalesce(p_active_limit, 12)));
  v_events := least(50, greatest(1, coalesce(p_event_limit, 20)));
  v_window := least(90, greatest(1, coalesce(p_window_days, 7)));

  if p_cursor is not null and p_cursor <> '' then
    begin
      v_cursor_at := split_part(p_cursor, '|', 1)::timestamptz;
      v_cursor_id := split_part(p_cursor, '|', 2)::integer;
    exception when others then
      raise exception 'INVALID_CURSOR';
    end;
  end if;

  if p_medium = 'anime' then
    with resume_page as materialized (
      select l.* from public.anime_home_resume_v1 l
      where l.user_id = v_user
        and (v_cursor_at is null or l.updated_at < v_cursor_at
          or (l.updated_at = v_cursor_at and l.anime_id < v_cursor_id))
      order by l.updated_at desc, l.anime_id desc
      limit v_limit + 1
    ), page as (
      select l.anime_id as media_id, l.list_type, l.progress, l.progress_label, l.server_revision,
             l.lifecycle_id, l.updated_at, l.unit_id,
             coalesce(a.title_english, a.title_romaji, a.title_native, 'Untitled') as title,
             a.banner_image, a.cover_image_large, a.format, a.episodes, a.status as catalogue_status,
             a.next_episode_number, a.next_airing_at,
             sp.series_id, sec.ordinal as section_ordinal, sec.kind as section_kind, sec.name as section_name,
             mat.base_color, mat.deep_color, mat.wash_color, mat.edge_color, mat.ink_color, mat.image_digest
      from resume_page l
      join public.anime a on a.id = l.anime_id
      left join lateral (select sp.* from public.series_entry_spans sp
        join public.series sr on sr.id = sp.series_id and sr.grouping_state = 'approved'
        join public.series_sections ss on ss.id = sp.section_id and ss.state = 'approved'
        where sp.anime_id = l.anime_id order by ss.sort_order, sp.id limit 1) sp on true
      left join public.series_sections sec on sec.id = sp.section_id
      left join public.artwork_materials mat on mat.image_url = coalesce(a.banner_image, a.cover_image_large) and mat.is_current
      where l.user_id = v_user
        and l.list_type in ('WATCHING', 'PLANNING')
        and (
          v_cursor_at is null
          or l.updated_at < v_cursor_at
          or (l.updated_at = v_cursor_at and l.anime_id < v_cursor_id)
        )
      order by l.updated_at desc, l.anime_id desc
      limit v_limit + 1
    )
    select coalesce(jsonb_agg(jsonb_build_object(
      'media_id', media_id,
      'list_type', list_type,
      'progress', progress,
      'progress_label', progress_label,
      'server_revision', server_revision,
      'lifecycle_id', lifecycle_id,
      'unit_id', unit_id,
      'title', title,
      'banner_image', banner_image,
      'cover_image', cover_image_large,
      'format', format,
      'episodes', episodes,
      'catalogue_status', catalogue_status,
      'next_episode_number', next_episode_number,
      'next_airing_at', next_airing_at,
      'series_id', series_id,
      'section_ordinal', section_ordinal,
      'section_kind', section_kind,
      'section_name', section_name,
      'material', case when image_digest is null then null else jsonb_build_object(
        'image_digest', image_digest, 'base', base_color, 'deep', deep_color,
        'wash', wash_color, 'edge', edge_color, 'ink', ink_color
      ) end
    ) order by updated_at desc, media_id desc), '[]'::jsonb),
    (select case when count(*) > v_limit then
       (select updated_at::text || '|' || media_id::text from page order by updated_at desc, media_id desc offset v_limit - 1 limit 1)
       else null end from page)
    into v_active, v_next
    from (
      select * from page
      order by updated_at desc, media_id desc
      limit v_limit
    ) p;
  else
    with page as (
      select l.manga_id as media_id, l.list_type, l.progress, l.progress_label, l.server_revision,
             l.lifecycle_id, l.updated_at, l.unit_id, l.volumes_progress,
             coalesce(m.title_english, m.title_romaji, m.title_native, 'Untitled') as title,
             m.cover_image_large, m.format, m.chapters, m.volumes, m.status as catalogue_status,
             m.latest_chapter, m.next_chapter_number, m.next_chapter_at,
             sp.series_id,
             mat.base_color, mat.deep_color, mat.wash_color, mat.edge_color, mat.ink_color, mat.image_digest
      from public.manga_home_resume_v1 l
      join public.manga m on m.id = l.manga_id
      left join lateral (select sp.* from public.series_entry_spans sp
        join public.series sr on sr.id = sp.series_id and sr.grouping_state = 'approved'
        where sp.manga_id = l.manga_id order by sp.id limit 1) sp on true
      left join public.artwork_materials mat on mat.image_url = m.cover_image_large and mat.is_current
      where l.user_id = v_user
        and l.list_type in ('READING', 'PLANNING')
        and (
          v_cursor_at is null
          or l.updated_at < v_cursor_at
          or (l.updated_at = v_cursor_at and l.manga_id < v_cursor_id)
        )
      order by l.updated_at desc, l.manga_id desc
      limit v_limit
    )
    select coalesce(jsonb_agg(jsonb_build_object(
      'media_id', media_id,
      'list_type', list_type,
      'progress', progress,
      'progress_label', progress_label,
      'volumes_progress', volumes_progress,
      'server_revision', server_revision,
      'lifecycle_id', lifecycle_id,
      'unit_id', unit_id,
      'title', title,
      'cover_image', cover_image_large,
      'format', format,
      'chapters', chapters,
      'latest_chapter', latest_chapter,
      'next_chapter_number', next_chapter_number,
      'next_chapter_at', next_chapter_at,
      'volumes', volumes,
      'catalogue_status', catalogue_status,
      'series_id', series_id,
      'material', case when image_digest is null then null else jsonb_build_object(
        'image_digest', image_digest, 'base', base_color, 'deep', deep_color,
        'wash', wash_color, 'edge', edge_color, 'ink', ink_color
      ) end
    ) order by updated_at desc, media_id desc), '[]'::jsonb)
    into v_active
    from page;

    v_next := null;
    if (
      select count(*) from (
        select 1 from public.manga_home_resume_v1 l
        where l.user_id = v_user and l.list_type in ('READING', 'PLANNING')
          and (v_cursor_at is null or l.updated_at < v_cursor_at or (l.updated_at = v_cursor_at and l.manga_id < v_cursor_id))
        limit v_limit + 1
      ) s
    ) > v_limit then
      select l.updated_at::text || '|' || l.manga_id::text into v_next
      from public.manga_home_resume_v1 l
      where l.user_id = v_user and l.list_type in ('READING', 'PLANNING')
        and (v_cursor_at is null or l.updated_at < v_cursor_at or (l.updated_at = v_cursor_at and l.manga_id < v_cursor_id))
      order by l.updated_at desc, l.manga_id desc
      offset v_limit - 1
      limit 1;
    end if;
  end if;

  v_pending_page := public.home_pending_page_v1(p_medium, v_events, null);
  v_pending := v_pending_page -> 'items';

  begin
    with eligible as (
      select c.id, c.media_id, c.media_type, c.spoiler_scope, c.created_at,
             case when c.spoiler_scope = 'none' then c.text else null end as body,
             public.club_peer_display_name(c.user_id) as display_name
      from public.title_comments c
      where c.user_id <> v_uid
        and public.shares_club_at_least(c.user_id, 'status')
        and (
          (p_medium = 'anime' and c.media_type = 'ANIME')
          or (p_medium = 'manga' and c.media_type = 'MANGA')
        )
        and exists (
          select 1 from public.anime_user_lists al
          where p_medium = 'anime' and al.user_id = v_user and al.anime_id = c.media_id
          union all
          select 1 from public.manga_user_lists ml
          where p_medium = 'manga' and ml.user_id = v_user and ml.manga_id = c.media_id
        )
      order by c.created_at desc
      limit 6
    )
    select coalesce(jsonb_agg(jsonb_build_object(
      'comment_id', id,
      'media_id', media_id,
      'media_type', media_type,
      'spoiler_scope', spoiler_scope,
      'text', body,
      'display_name', display_name,
      'created_at', created_at
    ) order by created_at desc), '[]'::jsonb)
    into v_club
    from eligible;

    if jsonb_array_length(coalesce(v_club, '[]'::jsonb)) = 0 then
      v_club_state := 'none';
      v_club := '[]'::jsonb;
    else
      v_club_state := 'ok';
      v_club_label := 'Your clubs';
    end if;
  exception when others then
    v_club := '[]'::jsonb;
    v_club_state := 'error';
    v_club_label := 'Your clubs';
  end;

  -- Piggybacked club disclosure version & recent unread club activity indicator
  -- via RLS-protected club_activity_signals + club_membership_signals.
  begin
    select
      coalesce((select sum(s.revision)::bigint from public.club_activity_signals s), 0)
      + coalesce((select sum(ms.revision)::bigint from public.club_membership_signals ms where ms.user_id = v_uid), 0),
      coalesce((select count(*)::integer from public.club_activity_signals s where s.changed_at > now() - interval '24 hours'), 0)
    into v_club_disclosure_version, v_unread_club_activity_count;
  exception when others then
    v_club_disclosure_version := 0;
    v_unread_club_activity_count := 0;
  end;

  select revision into v_publication
  from public.home_publications
  where user_id = v_user and medium = p_medium;
  v_publication := coalesce(v_publication, 0);

  v_event_page := public.home_events_page_v1(p_medium, v_window, v_events, null);
  v_upcoming := v_event_page -> 'items';
  return jsonb_build_object(
    'medium', p_medium,
    'locale', coalesce(p_locale, 'en'),
    'window_days', v_window,
    'as_of', now(),
    'home_revision', v_publication,
    'active', coalesce(v_active, '[]'::jsonb),
    'upcoming', coalesce(v_upcoming, '[]'::jsonb),
    'upcoming_total', v_event_page -> 'total',
    'events_cursor', v_event_page ->> 'next_cursor',
    'pending', v_pending,
    'pending_total', v_pending_page -> 'total',
    'pending_cursor', v_pending_page ->> 'next_cursor',
    'schedule_state', case
      when p_medium = 'manga' and jsonb_array_length(coalesce(v_upcoming, '[]'::jsonb)) = 0
        then 'no_verified_schedule'
      else 'ok'
    end,
    'next_cursor', v_next,
    'club', jsonb_build_object('state', v_club_state, 'label', v_club_label, 'items', coalesce(v_club, '[]'::jsonb)),
    'club_disclosure_version', v_club_disclosure_version,
    'unread_club_activity_count', v_unread_club_activity_count
  );
end;
$function$;

revoke all on function public.home_bundle_v1(text, text, integer, integer, integer, text) from public, anon, authenticated;
grant execute on function public.home_bundle_v1(text, text, integer, integer, integer, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4) Drop `anime_user_lists` & `manga_user_lists` from `supabase_realtime`
-- ---------------------------------------------------------------------------
do $$
begin
  if exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'anime_user_lists'
  ) then
    alter publication supabase_realtime drop table public.anime_user_lists;
  end if;

  if exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'manga_user_lists'
  ) then
    alter publication supabase_realtime drop table public.manga_user_lists;
  end if;
end
$$;

commit;
