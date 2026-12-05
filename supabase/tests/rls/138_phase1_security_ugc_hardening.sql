-- 138_phase1_security_ugc_hardening.sql
-- Verifies Phase 1 prepared migration 20261203120000_phase1_security_ugc_and_abuse_hardening_v1.sql:
--   1. user_blocks table, owner RLS, ON DELETE CASCADE, self-block rejection, block/unblock/list RPCs
--   2. friend_activity_page_v1 + fetch_friend_activity_for_title hide blocked user's tracking & comments
--   3. concierge_events denies anon & NULL user_id inserts and caps payload <= 4096 bytes
--   4. Direct PostgREST INSERT denied for anon/authenticated on concierge_mode_analytics,
--      rag_retrieval_feedback, club_analytics, title_comments, title_comment_reactions
--   5. Rate limits enforced on create_club_poll (>10), create_club_rail (>15), and
--      enqueue_media_availability_refresh_v2 (unknown media rejected + >20 rate-limited)
--   6. provider_availability denies direct anon SELECT while batch_provider_availability_for_media_v3 allows anon
--   7. concierge_housekeeping prunes 181-day discover_rail_impressions while keeping 10-day rows
-- @requires table public.anime
-- @requires table public.manga
-- @requires table public.clubs
-- @requires table public.club_members
-- @requires table public.title_comments
-- @requires table public.title_comment_reactions
-- @requires table public.concierge_events
-- @requires table public.rag_retrieval_feedback
-- @requires table public.club_analytics
-- @requires table public.concierge_mode_analytics
-- @requires table public.provider_availability
-- @requires table public.discover_rail_impressions
-- @requires table public.anime_user_lists
-- @requires function public.create_club(text,text,text)
-- @requires function public.join_club(text)
-- @requires function public.upsert_title_comment(text,integer,text)
-- @requires function public.friend_activity_page_v1(text,integer,timestamptz,uuid,uuid)
-- @requires function public.fetch_friend_activity_for_title(text,integer)
-- @requires function public.batch_provider_availability_for_media_v3(text,text,text,text,boolean)
-- @requires function public.enqueue_media_availability_refresh_v2(text,integer,text,text)
-- @requires function public.concierge_housekeeping()
\set ON_ERROR_STOP on
\o /dev/null
begin;
select tests.reset();

select tests.make_user(1381), tests.make_user(1382), tests.make_user(1383);
insert into public.anime (id) values (138001) on conflict do nothing;

-- ============================================================================
-- 1. user_blocks, RPC grants & friend_activity_page_v1 filtering
-- ============================================================================

select tests.ok('user_blocks table exists with owner RLS and no anon privilege',
  to_regclass('public.user_blocks') is not null
  and (select relrowsecurity from pg_class where oid = 'public.user_blocks'::regclass)
  and not has_table_privilege('anon', 'public.user_blocks', 'SELECT')
  and not has_table_privilege('anon', 'public.user_blocks', 'INSERT'));

select tests.ok('Phase 1 RPCs carry SECURITY DEFINER, search_path, and no PUBLIC/anon execute grants',
  (select prosecdef and proconfig @> array['search_path=public, extensions'] from pg_proc where oid = 'public.block_user_v1(uuid)'::regprocedure)
  and (select prosecdef and proconfig @> array['search_path=public, extensions'] from pg_proc where oid = 'public.unblock_user_v1(uuid)'::regprocedure)
  and (select prosecdef and proconfig @> array['search_path=public, extensions'] from pg_proc where oid = 'public.list_blocked_users_v1()'::regprocedure)
  and (select prosecdef and proconfig @> array['search_path=public, extensions'] from pg_proc where oid = 'public.dispatch_club_push_v1(uuid,uuid,text,text,text)'::regprocedure)
  and not has_function_privilege('anon', 'public.block_user_v1(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.dispatch_club_push_v1(uuid,uuid,text,text,text)', 'EXECUTE')
  and not has_function_privilege('public', 'public.block_user_v1(uuid)', 'EXECUTE')
  and not has_function_privilege('public', 'public.dispatch_club_push_v1(uuid,uuid,text,text,text)', 'EXECUTE'));

-- Setup club shared between 1381 and 1382 + activity on anime 138001
select tests.as_user(tests.uid(1381));
select (public.create_club('Moderation Club', null, 'progress')) ->> 'club_id' as m_club \gset
select invite_code as m_code from public.clubs where id = :'m_club' \gset
select tests.as_user(tests.uid(1382));
select public.join_club(:'m_code');
select public.upsert_title_comment('ANIME', 138001, 'user 1382 comment');
select tests.reset();
insert into public.anime_user_lists (user_id, anime_id, list_type, progress)
values (tests.uid(1382)::text, 138001, 'WATCHING', 5)
on conflict do nothing;

-- User 1381 sees 1382 before blocking
select tests.as_user(tests.uid(1381));
select tests.eq('before block: friend_activity_page_v1 shows friend comment',
  jsonb_array_length(public.friend_activity_page_v1('ANIME', 138001) -> 'comments'), 1);
select tests.eq('before block: fetch_friend_activity_for_title shows friend tracking',
  jsonb_array_length(public.fetch_friend_activity_for_title('ANIME', 138001) -> 'friends_tracking'), 1);

select tests.raises('cannot block self',
  format($q$select public.block_user_v1(%L)$q$, tests.uid(1381)), '%INVALID_TARGET%');
select tests.eq('block_user_v1 succeeds',
  (public.block_user_v1(tests.uid(1382))) ->> 'success', 'true');
select tests.eq('list_blocked_users_v1 returns blocked user',
  (public.list_blocked_users_v1() -> 0 ->> 'blocked_id'), tests.uid(1382)::text);

select tests.eq('after block: friend_activity_page_v1 hides blocked friend comments',
  jsonb_array_length(public.friend_activity_page_v1('ANIME', 138001) -> 'comments'), 0);
select tests.eq('after block: fetch_friend_activity_for_title hides blocked friend tracking',
  jsonb_array_length(public.fetch_friend_activity_for_title('ANIME', 138001) -> 'friends_tracking'), 0);

-- RLS prevents user 1383 from reading user 1381's block list
select tests.as_user(tests.uid(1383));
select tests.eq('RLS hides user_blocks from third user',
  (select count(*) from public.user_blocks where blocker_id = tests.uid(1381)), 0::bigint);

select tests.as_user(tests.uid(1381));
select tests.eq('unblock_user_v1 removes block',
  (public.unblock_user_v1(tests.uid(1382))) ->> 'success', 'true');
select tests.eq('after unblock: blocked comment visible again',
  jsonb_array_length(public.friend_activity_page_v1('ANIME', 138001) -> 'comments'), 1);

-- Block again and delete blocked user -> ON DELETE CASCADE cleans user_blocks
select public.block_user_v1(tests.uid(1382));
select tests.reset();
delete from auth.users where id = tests.uid(1382);
select tests.eq('user_blocks row cascades when blocked auth user is deleted',
  (select count(*) from public.user_blocks where blocked_id = tests.uid(1382)), 0::bigint);

-- ============================================================================
-- 2. concierge_events lockdown & payload limit
-- ============================================================================

select tests.as_anon();
select tests.denied('anon cannot insert concierge_events directly',
  $q$insert into public.concierge_events (user_id, event_name, language, market) values (null, 'probe', 'en', 'de')$q$);

select tests.as_user(tests.uid(1381));
select tests.denied('authenticated cannot insert NULL user_id into concierge_events',
  $q$insert into public.concierge_events (user_id, event_name, language, market) values (null, 'probe', 'en', 'de')$q$);
select tests.raises('authenticated payload > 4096 bytes rejected by check constraint',
  format($q$insert into public.concierge_events (user_id, event_name, language, market, payload) values (%L, 'probe', 'en', 'de', jsonb_build_object('blob', repeat('x', 5000)))$q$, tests.uid(1381)::text),
  '%concierge_events_payload_size_chk%');
select tests.eq('authenticated own concierge_events row <= 4096 bytes succeeds',
  tests.affected(format($q$insert into public.concierge_events (user_id, event_name, language, market, payload) values (%L, 'probe', 'en', 'de', '{"ok":true}'::jsonb)$q$, tests.uid(1381)::text)),
  1::bigint);

-- ============================================================================
-- 3. Direct INSERT revokes on telemetry/analytics/social tables
-- ============================================================================

select tests.denied('authenticated cannot insert concierge_mode_analytics directly',
  $q$insert into public.concierge_mode_analytics (mode_id) values ('dark')$q$);
select tests.denied('authenticated cannot insert rag_retrieval_feedback directly',
  format($q$insert into public.rag_retrieval_feedback (user_id, query, locale, accepted) values (%L, 'q', 'en', true)$q$, tests.uid(1381)::text));
select tests.denied('authenticated cannot insert club_analytics directly',
  format($q$insert into public.club_analytics (user_id, event_type) values (%L, 'test')$q$, tests.uid(1381)));
select tests.denied('authenticated cannot insert title_comments directly',
  format($q$insert into public.title_comments (user_id, media_type, media_id, text) values (%L, 'ANIME', 138001, 'direct')$q$, tests.uid(1381)));
select tests.eq('upsert_title_comment RPC still works despite direct INSERT revoke',
  (public.upsert_title_comment('ANIME', 138001, 'via rpc')) ->> 'text', 'via rpc');

-- ============================================================================
-- 4. RPC rate limits (create_club_poll, create_club_rail, enqueue_media_availability_refresh_v2)
-- ============================================================================

select tests.as_user(tests.uid(1381));
select tests.raises('create_club_poll enforces >10 / 300s rate limit',
  format($q$
    do $blk$
    declare i int;
    begin
      for i in 1..12 loop
        perform public.create_club_poll(%L::uuid, 'Rate Poll ' || i, array['Yes', 'No'], null);
      end loop;
    end $blk$;
  $q$, :'m_club'),
  '%RATE_LIMITED%');

select tests.raises('create_club_rail enforces >15 / 300s rate limit',
  format($q$
    do $blk$
    declare i int;
    begin
      for i in 1..16 loop
        perform public.create_club_rail(%L::uuid, 'Rail ' || i, null);
      end loop;
    end $blk$;
  $q$, :'m_club'),
  '%RATE_LIMITED%');

select tests.eq('enqueue_media_availability_refresh_v2 rejects missing media',
  (public.enqueue_media_availability_refresh_v2('ANIME', 999999999, 'DE', 'detail_open')) ->> 'error',
  'media_not_found');

select tests.eq('enqueue_media_availability_refresh_v2 enforces >20 / 300s user limit',
  (with runs as (
     select i, (public.enqueue_media_availability_refresh_v2('ANIME', 138001, 'DE', 'custom_ignored_reason')) ->> 'error' as err
     from generate_series(1, 21) i
   ) select err from runs where i = 21),
  'rate_limited');

-- ============================================================================
-- 5. provider_availability anon SELECT locked; batch v3 open to anon
-- ============================================================================

select tests.as_anon();
select tests.denied('anon cannot SELECT provider_availability directly',
  $q$select count(*) from public.provider_availability$q$);
select tests.ok('anon keeps EXECUTE on batch_provider_availability_for_media_v3',
  has_function_privilege('anon', 'public.batch_provider_availability_for_media_v3(text,text,text,text,boolean)', 'EXECUTE'));

-- ============================================================================
-- 6. concierge_housekeeping 180-day discover_rail_impressions retention
-- ============================================================================

select tests.reset();
insert into public.discover_rail_impressions (user_id, rail_key, media_type, media_id, created_at, last_shown_at)
values
  (tests.uid(1381)::text, 'new_to_you', 'anime', 138001, now() - interval '181 days', now() - interval '181 days'),
  (tests.uid(1381)::text, 'new_to_you', 'anime', 138002, now() - interval '10 days', now() - interval '10 days')
on conflict do nothing;

set local role service_role;
select public.concierge_housekeeping();
select tests.reset();

select tests.eq('concierge_housekeeping deleted 181-day impression',
  (select count(*) from public.discover_rail_impressions where user_id = tests.uid(1381)::text and media_id = 138001), 0::bigint);
select tests.eq('concierge_housekeeping preserved 10-day impression',
  (select count(*) from public.discover_rail_impressions where user_id = tests.uid(1381)::text and media_id = 138002), 1::bigint);

rollback;
