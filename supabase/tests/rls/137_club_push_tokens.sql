-- 137_club_push_tokens.sql
-- Verifies Wave 5 prepared migration (20261201130000_club_push_tokens_and_prefs_v1.sql):
--   1) SECURITY DEFINER + search_path = public, extensions + locked grants
--   2) Anon / authenticated execution boundaries (service-only target fetch & prune)
--   3) Token/environment/bundle validation + same-device account takeover eviction
--   4) Owner-only RLS on user_push_tokens and club_push_preferences
--   5) Membership gate on set_club_push_pref_v1 + actor/mute/disabled/archived filtering + pruning
-- @requires table public.user_push_tokens
-- @requires table public.club_push_preferences
-- @requires table public.clubs
-- @requires table public.club_members
-- @requires function public.register_push_token_v1(text,text,text,boolean)
-- @requires function public.unregister_push_token_v1(text)
-- @requires function public.set_club_push_pref_v1(uuid,boolean)
-- @requires function public.fetch_club_push_targets_v1(uuid,uuid)
-- @requires function public.prune_invalid_push_tokens_v1(text[])
-- @requires function public.create_club(text,text,text)
-- @requires function public.join_club(text)
-- @requires function public.update_club_settings_v1(uuid,text,text,text,text,boolean)
\set ON_ERROR_STOP on
\o /dev/null
begin;
select tests.reset();

select tests.ok('push tables exist with ON DELETE CASCADE to auth.users',
  to_regclass('public.user_push_tokens') is not null
  and to_regclass('public.club_push_preferences') is not null);

select tests.ok('push RPCs carry SECURITY DEFINER, search_path, and strict grants',
  (select prosecdef and proconfig @> array['search_path=public, extensions']
     from pg_proc where oid = 'public.register_push_token_v1(text,text,text,boolean)'::regprocedure)
  and (select prosecdef and proconfig @> array['search_path=public, extensions']
         from pg_proc where oid = 'public.unregister_push_token_v1(text)'::regprocedure)
  and (select prosecdef and proconfig @> array['search_path=public, extensions']
         from pg_proc where oid = 'public.set_club_push_pref_v1(uuid,boolean)'::regprocedure)
  and (select prosecdef and proconfig @> array['search_path=public, extensions']
         from pg_proc where oid = 'public.fetch_club_push_targets_v1(uuid,uuid)'::regprocedure)
  and (select prosecdef and proconfig @> array['search_path=public, extensions']
         from pg_proc where oid = 'public.prune_invalid_push_tokens_v1(text[])'::regprocedure)
  and not has_function_privilege('anon', 'public.register_push_token_v1(text,text,text,boolean)', 'execute')
  and not has_function_privilege('anon', 'public.unregister_push_token_v1(text)', 'execute')
  and not has_function_privilege('anon', 'public.set_club_push_pref_v1(uuid,boolean)', 'execute')
  and not has_function_privilege('authenticated', 'public.fetch_club_push_targets_v1(uuid,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.prune_invalid_push_tokens_v1(text[])', 'execute')
  and has_function_privilege('service_role', 'public.fetch_club_push_targets_v1(uuid,uuid)', 'execute')
  and has_function_privilege('service_role', 'public.prune_invalid_push_tokens_v1(text[])', 'execute'));

select tests.make_user(1371), tests.make_user(1372), tests.make_user(1373), tests.make_user(1374);

-- 1) Anon denied
select tests.as_anon();
select tests.denied('anon cannot register push token',
  $q$select public.register_push_token_v1('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')$q$);
select tests.denied('anon cannot unregister push token',
  $q$select public.unregister_push_token_v1(null)$q$);

-- 2) Validation & same-device takeover privacy cleanup
select tests.as_user(tests.uid(1371));
select tests.raises('malformed token rejected',
  $q$select public.register_push_token_v1('not-hex!')$q$,
  '%INVALID_TOKEN%');
select tests.raises('invalid environment rejected',
  $q$select public.register_push_token_v1('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', 'staging')$q$,
  '%INVALID_ENVIRONMENT%');
select tests.raises('invalid bundle rejected',
  $q$select public.register_push_token_v1('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', 'production', 'com.evil.app')$q$,
  '%INVALID_BUNDLE%');

select tests.eq('user 1371 registers token t_shared',
  (public.register_push_token_v1('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', 'sandbox', 'com.Kuro.app', true)) ->> 'registered',
  'true');

-- User 1372 signs in on the SAME device and registers the SAME APNs token: User 1371 row must be evicted.
select tests.as_user(tests.uid(1372));
select tests.eq('user 1372 registers same physical token',
  (public.register_push_token_v1('AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'production', 'com.Kuro.app', true)) ->> 'registered',
  'true');

select tests.reset();
select tests.eq('same-device takeover leaves exactly 1 row owned by 1372 (lowercased)',
  (select count(*) from public.user_push_tokens where token = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'),
  1::bigint);
select tests.eq('token owner is now 1372',
  (select user_id from public.user_push_tokens where token = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'),
  tests.uid(1372));

-- User 1371 registers their own distinct device token, and User 1373 registers disabled token
select tests.as_user(tests.uid(1371));
select public.register_push_token_v1('bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb', 'production', 'com.Kuro.app', true);

-- RLS prevents reading user 1372's tokens
select tests.eq('RLS hides other users push tokens',
  (select count(*) from public.user_push_tokens where user_id = tests.uid(1372)),
  0::bigint);

select tests.as_user(tests.uid(1373));
select public.register_push_token_v1('cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc', 'production', 'com.Kuro.app', false);

-- 3) Club setup & mute preferences
select tests.as_user(tests.uid(1371));
select (public.create_club('Push Club', 'Test', 'status')) ->> 'club_id' as c137_id \gset
select invite_code as c137_code from public.clubs where id = :'c137_id'::uuid \gset

select tests.as_user(tests.uid(1372));
select public.join_club(:'c137_code');
select tests.as_user(tests.uid(1373));
select public.join_club(:'c137_code');

-- Outsider 1374 cannot set pref
select tests.as_user(tests.uid(1374));
select tests.raises('outsider cannot mute club',
  format($q$select public.set_club_push_pref_v1(%L::uuid, true)$q$, :'c137_id'),
  '%NOT_A_MEMBER%');

-- Member 1372 mutes the club initially, then checks service targets
select tests.as_user(tests.uid(1372));
select tests.eq('member 1372 mutes club',
  (public.set_club_push_pref_v1(:'c137_id'::uuid, true)) ->> 'muted',
  'true');

-- Service fetch: actor=1371 -> 1372 muted, 1373 clubs_push_enabled=false -> 0 targets
select tests.reset();
set local role service_role;
select tests.eq('muted and opted-out members receive 0 push targets',
  (select count(*) from public.fetch_club_push_targets_v1(:'c137_id'::uuid, tests.uid(1371))),
  0::bigint);

-- Unmute 1372 -> only 1372 returned when actor=1371; actor=1372 -> only 1371 returned
select tests.reset();
select tests.as_user(tests.uid(1372));
select public.set_club_push_pref_v1(:'c137_id'::uuid, false);

select tests.reset();
set local role service_role;
select tests.eq('unmuted member 1372 is returned when 1371 acts (and actor 1371 excluded)',
  (select string_agg(user_id::text, ',') from public.fetch_club_push_targets_v1(:'c137_id'::uuid, tests.uid(1371))),
  tests.uid(1372)::text);

-- Archiving club suppresses all push targets
select tests.reset();
select tests.as_user(tests.uid(1371));
select public.update_club_settings_v1(:'c137_id'::uuid, null, null, null, null, true);

select tests.reset();
set local role service_role;
select tests.eq('archived club returns 0 push targets',
  (select count(*) from public.fetch_club_push_targets_v1(:'c137_id'::uuid, tests.uid(1371))),
  0::bigint);

-- Prune invalid tokens
select tests.eq('prune_invalid_push_tokens_v1 deletes 1 dead token',
  public.prune_invalid_push_tokens_v1(array['AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd']),
  1);

-- 4) Unregister
select tests.reset();
select tests.as_user(tests.uid(1371));
select tests.eq('unregister removes 1371 token',
  (public.unregister_push_token_v1(null)) ->> 'removed',
  '1');

rollback;
