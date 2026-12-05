-- 139_phase2_scaling_and_taste_v3.sql
-- Verifies Phase 2 prepared migrations (M1-M4):
--   20261203150000_phase2_public_discover_snapshot_v1.sql
--   20261203150100_phase2_search_instant_v1.sql
--   20261203150200_phase2_taste_v3_and_delta_v1.sql
--   20261203150300_phase2_realtime_delta_and_home_v1.sql
-- Fixture note (matching 87_discover_usability_v1.sql): curated_rail_items, media_tag_vectors,
-- taste_tag_stats, media_realm_membership, media_realm_tier and _taste_deck_title_tag_keys come
-- from migrations that do not replay in this fixture (20260731060000 / 20260731150000), so
-- production-matching stand-ins are created INSIDE this rolled-back transaction when absent.
-- @requires table public.anime
-- @requires table public.manga
-- @requires table public.anime_user_lists
-- @requires table public.manga_user_lists
-- @requires table public.taste_signal_events
-- @requires table public.user_taste_profiles
-- @requires table public.taste_profile_recompute_queue
-- @requires table public.discover_rail_impressions
-- @requires table public.tags
-- @requires table public.anime_tags
-- @requires function public.discover_bundle(integer,integer)
-- @requires function public.discover_mood_v1(text,text,integer,integer)
-- @requires function public.home_bundle_v1(text,text,integer,integer,integer,text)
\set ON_ERROR_STOP on
\o /dev/null
begin;
select tests.reset();

do $$
begin
  if to_regclass('public.curated_rail_items') is null then
    create table public.curated_rail_items (
      rail_id text not null,
      media_type text not null,
      anilist_id integer not null,
      rank integer not null
    );
  end if;
  if to_regclass('public.media_tag_vectors') is null then
    create table public.media_tag_vectors (
      media_type text,
      media_id integer,
      tag_key text,
      w real,
      l2_norm real
    );
  end if;
  if to_regclass('public.taste_tag_stats') is null then
    create table public.taste_tag_stats (
      user_id uuid not null,
      tag_key text not null,
      alpha real not null default 0,
      beta real not null default 0,
      updated_at timestamptz not null default now(),
      primary key (user_id, tag_key)
    );
  end if;
  if to_regclass('public.media_realm_membership') is null then
    create table public.media_realm_membership (
      media_type text,
      media_id integer,
      realm text,
      family text,
      weight real
    );
  end if;
  if to_regclass('public.media_realm_tier') is null then
    create table public.media_realm_tier (
      media_type text,
      media_id integer,
      realm text,
      tier text
    );
  end if;
  if to_regprocedure('public._taste_deck_title_tag_keys(text,integer)') is null then
    execute $fn$
      create function public._taste_deck_title_tag_keys(p_media_type text, p_media_id integer)
      returns table (tag_key text)
      language sql
      stable
      security definer
      set search_path = public, extensions
      as $b$
        select distinct v.tag_key
        from public.media_tag_vectors v
        where v.media_type = p_media_type and v.media_id = p_media_id;
      $b$;
    $fn$;
  end if;
  if to_regprocedure('public.current_season_name(timestamptz)') is null then
    execute $fn$
      create function public.current_season_name(p_at timestamptz default now())
      returns text
      language sql
      immutable
      as $b$
        select case
          when extract(month from p_at)::int in (12, 1, 2) then 'WINTER'
          when extract(month from p_at)::int in (3, 4, 5) then 'SPRING'
          when extract(month from p_at)::int in (6, 7, 8) then 'SUMMER'
          else 'FALL'
        end;
      $b$;
    $fn$;
  end if;
  if to_regprocedure('public._taste_genre_cluster(text[])') is null then
    execute $fn$
      create function public._taste_genre_cluster(p_genres text[])
      returns text
      language plpgsql
      immutable
      set search_path = public, extensions
      as $b$
      declare g text;
      begin
        if p_genres is null then return 'other'; end if;
        foreach g in array p_genres loop
          if lower(g) in ('action', 'adventure', 'sports') then return 'action';
          elsif lower(g) in ('drama', 'romance', 'slice of life') then return 'drama';
          elsif lower(g) in ('fantasy', 'supernatural', 'mahou shoujo') then return 'fantasy';
          elsif lower(g) in ('sci-fi', 'mecha') then return 'scifi';
          elsif lower(g) in ('comedy', 'music') then return 'comedy';
          elsif lower(g) in ('horror', 'mystery', 'psychological', 'thriller') then return 'dark';
          end if;
        end loop;
        return 'other';
      end;
      $b$;
    $fn$;
  end if;
  if to_regclass('public.media_similar_titles') is null then
    execute $fn$
      create or replace function public.recommend_ids_similar_to_seeds(
        p_media_type text,
        p_seed_ids integer[],
        p_limit integer default 10,
        p_allow_gimmicks boolean default false
      )
      returns table(media_id integer, overlap_count integer, score real)
      language sql
      stable
      security definer
      set search_path = public, extensions, pg_temp
      as $b$
        select 139007::integer, 2::integer, 0.95::real
        where upper(p_media_type) = 'ANIME'
        limit greatest(1, coalesce(p_limit, 10));
      $b$;
    $fn$;
  end if;
end $$;

select tests.make_user(1391), tests.make_user(1392);

-- Seed deterministic visible & hidden/adult catalog rows + tags + tag vectors + realm membership
insert into public.anime (
  id, title_english, title_romaji, cover_image_large, cover_image_medium, banner_image,
  format, status, episodes, season_year, start_date_year, average_score, popularity,
  trending, favourites, genres, is_adult, catalogue_visibility, description_normalized
) values
  (139001, 'Phase2Query Hero Visible', 'Phase2Query Hero', 'https://cdn.example/139001.jpg', 'https://cdn.example/139001m.jpg', 'https://cdn.example/139001b.jpg',
   'TV', 'FINISHED', 12, 2022, 2022, 91, 95000, 100, 4000, array['Drama', 'Action'], false, 'visible', 'A visible hero title with full synopsis.'),
  (139002, 'Phase2Query Candidate Two', 'Phase2Query Two', 'https://cdn.example/139002.jpg', 'https://cdn.example/139002m.jpg', 'https://cdn.example/139002b.jpg',
   'TV', 'FINISHED', 24, 2021, 2021, 88, 94000, 90, 3500, array['Drama', 'Mystery'], false, 'visible', 'Second visible title for taste deck.'),
  (139003, 'Phase2Query Skip Target', 'Phase2Query Three', 'https://cdn.example/139003.jpg', 'https://cdn.example/139003m.jpg', 'https://cdn.example/139003b.jpg',
   'TV', 'FINISHED', 12, 2020, 2020, 86, 93000, 80, 3000, array['Comedy', 'Slice of Life'], false, 'visible', 'Skip/avoid test candidate one.'),
  (139004, 'Phase2Query Avoid Trigger', 'Phase2Query Four', 'https://cdn.example/139004.jpg', 'https://cdn.example/139004m.jpg', 'https://cdn.example/139004b.jpg',
   'TV', 'FINISHED', 12, 2019, 2019, 85, 92000, 70, 2500, array['Comedy', 'Slice of Life'], false, 'visible', 'Skip/avoid test candidate two.'),
  (139005, 'Phase2Query List Only Cozy', 'Phase2Query Five', 'https://cdn.example/139005.jpg', 'https://cdn.example/139005m.jpg', null,
   'TV', 'FINISHED', 12, 2018, 2018, 89, 99999, 60, 2000, array['Slice of Life'], false, 'list_only', 'Must stay hidden from discover_mood_v1 realms.'),
  (139006, 'Phase2Query Adult Hidden', 'Phase2Query Adult', 'https://cdn.example/139006.jpg', 'https://cdn.example/139006m.jpg', null,
   'OVA', 'FINISHED', 2, 2020, 2020, 82, 50000, 10, 500, array['Hentai'], true, 'visible', 'Adult row counted when excluded.'),
  (139007, 'Phase2Query Because Recommendation', 'Phase2Query Seven', 'https://cdn.example/139007.jpg', 'https://cdn.example/139007m.jpg', 'https://cdn.example/139007b.jpg',
   'TV', 'FINISHED', 12, 2023, 2023, 87, 91000, 65, 2200, array['Drama', 'Mystery'], false, 'visible', 'Untouched similar candidate with full synopsis and banner.')
on conflict (id) do update
  set title_english = excluded.title_english,
      cover_image_large = excluded.cover_image_large,
      banner_image = excluded.banner_image,
      average_score = excluded.average_score,
      popularity = excluded.popularity,
      genres = excluded.genres,
      is_adult = excluded.is_adult,
      catalogue_visibility = excluded.catalogue_visibility,
      description_normalized = excluded.description_normalized;

insert into public.manga (
  id, title_english, title_romaji, cover_image_large, cover_image_medium, banner_image,
  format, status, chapters, volumes, start_date_year, average_score, popularity,
  trending, favourites, genres, is_adult, catalogue_visibility, description_normalized
) values
  (139101, 'Phase2Query Manga Essential', 'Phase2Query Manga', 'https://cdn.example/139101.jpg', 'https://cdn.example/139101m.jpg', 'https://cdn.example/139101b.jpg',
   'MANGA', 'FINISHED', 48, 6, 2019, 90, 85000, 75, 2900, array['Drama', 'Mystery'], false, 'visible', 'Essential visible manga for Phase 2 checks.')
on conflict (id) do update
  set title_english = excluded.title_english,
      cover_image_large = excluded.cover_image_large,
      banner_image = excluded.banner_image,
      average_score = excluded.average_score,
      popularity = excluded.popularity,
      genres = excluded.genres,
      is_adult = excluded.is_adult,
      catalogue_visibility = excluded.catalogue_visibility,
      description_normalized = excluded.description_normalized;

insert into public.tags (id, name, category, is_general_spoiler, is_media_spoiler, is_adult) values
  (139501, 'Phase2 Found Family', 'Theme', false, false, false),
  (139502, 'Phase2 Ensemble Cast', 'Theme', false, false, false),
  (139503, 'Slapstick', 'Theme', false, false, false)
on conflict (id) do nothing;

insert into public.anime_tags (anime_id, tag_id, rank, is_spoiler) values
  (139001, 139501, 90, false),
  (139001, 139502, 85, false),
  (139002, 139501, 90, false),
  (139002, 139502, 85, false),
  (139003, 139503, 80, false),
  (139004, 139503, 80, false),
  (139007, 139501, 90, false),
  (139007, 139502, 85, false)
on conflict do nothing;

insert into public.media_realm_membership (media_type, media_id, realm, weight) values
  ('ANIME', 139001, 'slice-of-life-iyashikei', 0.90),
  ('ANIME', 139005, 'slice-of-life-iyashikei', 0.95)
on conflict do nothing;

insert into public.media_tag_vectors (media_type, media_id, tag_key, w, l2_norm) values
  ('ANIME', 139001, 'genre:drama', 0.80, 1.0),
  ('ANIME', 139001, 'found family', 0.60, 1.0),
  ('ANIME', 139002, 'genre:drama', 0.80, 1.0),
  ('ANIME', 139002, 'found family', 0.60, 1.0),
  ('ANIME', 139003, 'slapstick', 0.75, 1.0),
  ('ANIME', 139004, 'slapstick', 0.75, 1.0)
on conflict do nothing;

-- ============================================================================
-- M1: Public Discover snapshot builder, discover_mood_v1 realms filter & JIT off
-- ============================================================================

select tests.ok('M1: build_discover_public_snapshot_v1 is service_role-only SECURITY DEFINER with jit=off',
  (select prosecdef
      and proconfig @> array['search_path=public, extensions']
      and proconfig @> array['jit=off']
   from pg_proc
   where oid = 'public.build_discover_public_snapshot_v1(integer,integer)'::regprocedure)
  and not has_function_privilege('anon', 'public.build_discover_public_snapshot_v1(integer,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.build_discover_public_snapshot_v1(integer,integer)', 'EXECUTE')
  and not has_function_privilege('public', 'public.build_discover_public_snapshot_v1(integer,integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.build_discover_public_snapshot_v1(integer,integer)', 'EXECUTE'));

select tests.ok('M1: discover_mood_v1 and hot RPCs have jit=off',
  (select proconfig @> array['jit=off'] from pg_proc where oid = 'public.discover_mood_v1(text,text,integer,integer)'::regprocedure)
  and (select proconfig @> array['jit=off'] from pg_proc where oid = 'public.get_media_ladder(text,integer)'::regprocedure)
  and (select proconfig @> array['jit=off'] from pg_proc where oid = 'public.batch_provider_availability_for_media_v3(text,text,text,text,boolean)'::regprocedure)
  and (select proconfig @> array['jit=off'] from pg_proc where oid = 'public.friend_activity_page_v1(text,integer,timestamptz,uuid,uuid)'::regprocedure));

select count(*) as imp_before from public.discover_rail_impressions \gset
set local role service_role;
select public.build_discover_public_snapshot_v1(30, 24) as snap \gset
select tests.reset();

select tests.ok('M1: snapshot includes schema_version=1, non-empty essentials, empty new_to_you, and zero impression writes',
  ((:'snap'::jsonb ->> 'schema_version')::int = 1)
  and jsonb_array_length(:'snap'::jsonb -> 'anime' -> 'essentials') >= 1
  and jsonb_array_length(:'snap'::jsonb -> 'manga' -> 'essentials') >= 1
  and jsonb_array_length(:'snap'::jsonb -> 'anime' -> 'new_to_you') = 0
  and jsonb_array_length(:'snap'::jsonb -> 'manga' -> 'new_to_you') = 0
  and (select count(*) from public.discover_rail_impressions) = :imp_before);

select tests.as_anon();
select tests.ok('M1: discover_mood_v1 realms filter hides list_only anime and includes visible anime',
  exists (select 1 from public.discover_mood_v1('cozy', 'ANIME', 24, 0) where id = 139001)
  and not exists (select 1 from public.discover_mood_v1('cozy', 'ANIME', 24, 0) where id = 139005));

-- ============================================================================
-- M2: Single-round-trip instant search RPC (`search_media_page_v1`)
-- ============================================================================

select tests.ok('M2: search_media_page_v1 has jit=off and anon/authenticated execute only (no public)',
  (select proconfig @> array['jit=off']
   from pg_proc
   where oid = 'public.search_media_page_v1(text,text,integer,double precision,integer,integer,double precision,integer,integer,boolean,boolean,boolean,boolean,boolean,text,integer)'::regprocedure)
  and has_function_privilege('anon', 'public.search_media_page_v1(text,text,integer,double precision,integer,integer,double precision,integer,integer,boolean,boolean,boolean,boolean,boolean,text,integer)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.search_media_page_v1(text,text,integer,double precision,integer,integer,double precision,integer,integer,boolean,boolean,boolean,boolean,boolean,text,integer)', 'EXECUTE')
  and not has_function_privilege('public', 'public.search_media_page_v1(text,text,integer,double precision,integer,integer,double precision,integer,integer,boolean,boolean,boolean,boolean,boolean,text,integer)', 'EXECUTE'));

select public.search_media_page_v1('Phase2Query', 'all', 24) as sres \gset
select tests.ok('M2: search_media_page_v1 normalizes scope=all, returns anime+manga, sets exhaustive_prefix_safe & adult count',
  jsonb_array_length(:'sres'::jsonb -> 'anime_items') >= 1
  and jsonb_array_length(:'sres'::jsonb -> 'manga_items') >= 1
  and (:'sres'::jsonb ->> 'exhaustive_prefix_safe')::boolean = true
  and (:'sres'::jsonb ->> 'hidden_adult_anime')::int >= 1);

-- ============================================================================
-- M3: Taste Engine v3 pool, signal polarity, avoided guard, dirty refresh & delta
-- ============================================================================

select tests.reset();
select tests.ok('M3: taste_deck_candidate_pool has RLS and blocks anon SELECT',
  (select relrowsecurity from pg_class where oid = 'public.taste_deck_candidate_pool'::regclass)
  and not has_table_privilege('anon', 'public.taste_deck_candidate_pool', 'SELECT')
  and has_table_privilege('authenticated', 'public.taste_deck_candidate_pool', 'SELECT')
  and not has_function_privilege('anon', 'public.refresh_taste_deck_candidate_pool()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.refresh_taste_deck_candidate_pool()', 'EXECUTE'));

set local role service_role;
select public.refresh_taste_deck_candidate_pool() as pool_count \gset
select tests.ok('M3: refresh_taste_deck_candidate_pool populates visible candidates',
  :pool_count >= 5
  and exists (select 1 from public.taste_deck_candidate_pool where media_type = 'ANIME' and media_id = 139001));

-- Authenticated signal polarity checks (pass vs love vs skip)
select tests.as_user(tests.uid(1391));
select public.record_taste_deck_signal('ANIME', 139002, 'pass') as pass_sig \gset
select public.record_taste_deck_signal('ANIME', 139001, 'love', false) as love_nolist_sig \gset
select tests.reset();
select tests.ok('M3: neutral pass writes deck_pass strength 0.00 and does NOT write anime_user_lists or enqueue recompute alone',
  (:'pass_sig'::jsonb ->> 'event_strength') = '0'
  and (select count(*) from public.anime_user_lists where user_id = tests.uid(1391)::text and anime_id = 139002) = 0);
select tests.ok('M3: love with p_write_list=false skips anime_user_lists and enqueues recompute (only 1 dirty queue row)',
  (:'love_nolist_sig'::jsonb ->> 'ok')::boolean
  and (select count(*) from public.anime_user_lists where user_id = tests.uid(1391)::text and anime_id = 139001) = 0
  and (select reason from public.taste_profile_recompute_queue where user_id = tests.uid(1391) and processed_at is null) = 'deck_love');

-- Verify pass alone on a clean user does NOT enqueue recompute
select tests.as_user(tests.uid(1392));
select public.record_taste_deck_signal('ANIME', 139002, 'pass');
select tests.reset();
select tests.eq('M3: neutral pass without prior non-pass signal leaves 0 pending recomputes',
  (select count(*) from public.taste_profile_recompute_queue where user_id = tests.uid(1392) and processed_at is null), 0::bigint);
delete from public.taste_signal_events where user_id = tests.uid(1392);

select tests.as_user(tests.uid(1391));
select public.record_taste_deck_signal('ANIME', 139002, 'love') as love_default_sig \gset
select tests.ok('M3: love with default p_write_list=true writes PLANNING list entry',
  (:'love_default_sig'::jsonb ->> 'ok')::boolean
  and exists (select 1 from public.anime_user_lists where user_id = tests.uid(1391)::text and anime_id = 139002 and list_type = 'PLANNING'));

-- Explicit skip once -> neg_events=1 -> slapstick NOT avoided after recompute
select public.record_taste_deck_signal('ANIME', 139003, 'skip');
select tests.reset();
set local role service_role;
select public.recompute_user_taste_profile(tests.uid(1391));

select tests.ok('M3: single skip (neg_events = 1) does NOT put tag in avoided_tags',
  not ((select vector -> 'avoided_tags' from public.user_taste_profiles where user_id = tests.uid(1391)) ? 'slapstick'));

-- Debounced queue check: future not_before row skipped by drain_taste_recompute_queue_v2(25, 4000)
insert into public.taste_profile_recompute_queue (user_id, reason, requested_at, processed_at, not_before)
values (tests.uid(1392), 'debounce_test', now(), null, now() + interval '3 minutes')
on conflict (user_id) do update
  set processed_at = null,
      not_before = excluded.not_before;

select tests.eq('M3: drain_taste_recompute_queue_v2(25, 4000) skips future not_before rows',
  public.drain_taste_recompute_queue_v2(25, 4000), 0);

-- Second skip on another slapstick anime -> neg_events=2 -> slapstick avoided on dirty recompute
select tests.as_user(tests.uid(1391));
select public.record_taste_deck_signal('ANIME', 139004, 'skip');
select tests.reset();
update public.user_taste_profiles set updated_at = now() - interval '60 seconds' where user_id = tests.uid(1391);

select tests.as_user(tests.uid(1391));
select (public.refresh_my_taste_profile_if_dirty()).vector as refreshed_vec \gset
select tests.reset();
select tests.ok('M3: refresh_my_taste_profile_if_dirty recomputes dirty stale profile and records avoided_tags on neg_events >= 2',
  (:'refreshed_vec'::jsonb -> 'avoided_tags') ? 'slapstick'
  and (select count(*) from public.taste_profile_recompute_queue where user_id = tests.uid(1391) and processed_at is null) = 0);

select tests.ok('M3: user_taste_profiles populates skipped_anime_ids',
  (select skipped_anime_ids @> array[139003, 139004] from public.user_taste_profiles where user_id = tests.uid(1391)));

-- Fresh user 1392: pass & skip cooldowns + p_exclude_ids
select tests.as_user(tests.uid(1392));
select public.record_taste_deck_signal('ANIME', 139002, 'pass');
select public.record_taste_deck_signal('ANIME', 139003, 'skip');
select tests.ok('M3: fetch_taste_deck_batch_v3 excludes passed, skipped, and p_exclude_ids while returning pool titles',
  not exists (select 1 from public.fetch_taste_deck_batch_v3('anime', 24, array[139004]) where media_id in (139002, 139003, 139004))
  and exists (select 1 from public.fetch_taste_deck_batch_v3('anime', 24, array[139004]) where media_id = 139001));

-- Personal delta RPC for user 1391
select tests.as_user(tests.uid(1391));
select public.discover_personal_delta_v1(12, 12, 8) as delta_res \gset
select tests.ok('M3: discover_personal_delta_v1 returns hidden_keys + because_you with synopsis/banner_image',
  (:'delta_res'::jsonb -> 'hidden_keys') ? 'anime-139003'
  and jsonb_typeof(:'delta_res'::jsonb -> 'anime_new_to_you') = 'array'
  and jsonb_typeof(:'delta_res'::jsonb -> 'manga_new_to_you') = 'array'
  and jsonb_typeof(:'delta_res'::jsonb -> 'because_you') = 'array'
  and exists (
    select 1 from jsonb_array_elements(:'delta_res'::jsonb -> 'because_you') elem
    where elem ? 'synopsis' and elem ? 'banner_image'
  ));

-- ============================================================================
-- M4: Deletion tombstones, incremental library_sync_delta_v1, home disclosure, realtime
-- ============================================================================

insert into public.manga_user_lists (user_id, manga_id, list_type, progress)
values (tests.uid(1391)::text, 139101, 'READING', 3)
on conflict (user_id, manga_id) do update set progress = 3;

delete from public.anime_user_lists where user_id = tests.uid(1391)::text and anime_id = 139002;
select tests.ok('M4: deleting anime_user_lists records user_list_deletions tombstone visible only to owner',
  exists (select 1 from public.user_list_deletions where user_id = tests.uid(1391) and media_type = 'ANIME' and media_id = 139002));

select tests.as_user(tests.uid(1392));
select tests.eq('M4: RLS hides other user tombstones',
  (select count(*) from public.user_list_deletions where user_id = tests.uid(1391)), 0::bigint);

select tests.as_user(tests.uid(1391));
select public.library_sync_delta_v1(null) as full_req \gset
select public.library_sync_delta_v1(now() - interval '5 minutes') as inc_req \gset
select tests.ok('M4: library_sync_delta_v1 requires full resync on NULL cursor and streams incremental changes + deletions',
  (:'full_req'::jsonb ->> 'full_resync_required')::boolean = true
  and (:'inc_req'::jsonb ->> 'full_resync_required')::boolean = false
  and jsonb_array_length(:'inc_req'::jsonb -> 'manga_upserts') >= 1
  and (:'inc_req'::jsonb -> 'deleted_anime_ids') @> '[139002]'::jsonb);

-- Re-inserting clears tombstone
insert into public.anime_user_lists (user_id, anime_id, list_type, progress)
values (tests.uid(1391)::text, 139002, 'WATCHING', 1);
select tests.eq('M4: re-inserting clears tombstone from user_list_deletions',
  (select count(*) from public.user_list_deletions where user_id = tests.uid(1391) and media_type = 'ANIME' and media_id = 139002),
  0::bigint);

select public.home_bundle_v1('anime', 'en', 7, 12, 8, null) as hb \gset
select tests.ok('M4: home_bundle_v1 includes club_disclosure_version and unread_club_activity_count',
  (:'hb'::jsonb ? 'club_disclosure_version')
  and (:'hb'::jsonb ? 'unread_club_activity_count'));

select tests.reset();
select tests.ok('M4: anime_user_lists and manga_user_lists are absent from supabase_realtime publication',
  not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename in ('anime_user_lists', 'manga_user_lists')
  ));

rollback;
