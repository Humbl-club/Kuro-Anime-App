-- 136_branding_profile_clubs.sql
-- Verifies Wave 2 Track 2 prepared migration (20261201120000_branding_profile_clubs_v1.sql):
--   1) update_my_profile_v1 (trim, control-char strip, clear to NULL, length limit, anon/outsider safety)
--   2) clubs.crest column, constraint, and projection in fetch_club_bundle*, fetch_my_clubs*
--   3) update_club_settings_v1 authorization (owner vs admin vs member vs outsider) & validation
--   4) update_club_member_role_v1 authorization (promote/demote/ownership transfer)
-- @requires table public.profiles
-- @requires table public.clubs
-- @requires table public.club_members
-- @requires function public.update_my_profile_v1(text)
-- @requires function public.update_club_settings_v1(uuid,text,text,text,text,boolean)
-- @requires function public.update_club_member_role_v1(uuid,uuid,text)
-- @requires function public.create_club(text,text,text)
-- @requires function public.join_club(text)
-- @requires function public.fetch_club_bundle(uuid)
-- @requires function public.fetch_club_bundle_loading(uuid)
-- @requires function public.fetch_my_clubs_enriched()
-- @requires function public.fetch_my_clubs_loading()
\set ON_ERROR_STOP on
\o /dev/null
begin;
select tests.reset();

select tests.ok('clubs carries non-null crest column defaulting to knot',
  exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'clubs' and column_name = 'crest' and is_nullable = 'NO'
  ));

select tests.ok('new RPCs are SECURITY DEFINER with search_path = public, extensions and locked grants',
  to_regprocedure('public.update_my_profile_v1(text)') is not null
  and (select prosecdef and proconfig @> array['search_path=public, extensions']
         from pg_proc where oid = 'public.update_my_profile_v1(text)'::regprocedure)
  and not has_function_privilege('anon', 'public.update_my_profile_v1(text)', 'execute')
  and has_function_privilege('authenticated', 'public.update_my_profile_v1(text)', 'execute')
  and not has_function_privilege('anon', 'public.update_club_settings_v1(uuid,text,text,text,text,boolean)', 'execute')
  and has_function_privilege('authenticated', 'public.update_club_settings_v1(uuid,text,text,text,text,boolean)', 'execute')
  and not has_function_privilege('anon', 'public.update_club_member_role_v1(uuid,uuid,text)', 'execute')
  and has_function_privilege('authenticated', 'public.update_club_member_role_v1(uuid,uuid,text)', 'execute'));

select tests.make_user(1361), tests.make_user(1362), tests.make_user(1363), tests.make_user(1364);

-- 1) Profile display name RPC
select tests.as_anon();
select tests.denied('anon cannot call update_my_profile_v1',
  $q$select public.update_my_profile_v1('Ghost')$q$);

select tests.as_user(tests.uid(1361));
select tests.eq('update_my_profile_v1 trims whitespace and strips control chars',
  public.update_my_profile_v1(E'  Akira\n\t  ') ->> 'display_name',
  'Akira');
select tests.eq('display_name persisted on profiles row for caller',
  (select display_name from public.profiles where id = tests.uid(1361)),
  'Akira');

select tests.raises('update_my_profile_v1 rejects names longer than 40 chars',
  format($q$select public.update_my_profile_v1(%L)$q$, repeat('x', 41)),
  '%INVALID_DISPLAY_NAME%');

select tests.eq('update_my_profile_v1 clears display_name to NULL on empty string',
  (public.update_my_profile_v1('   ') ->> 'display_name') is null,
  true);

select tests.eq('update_my_profile_v1 restores caller name for club bundle checks',
  public.update_my_profile_v1('Sora') ->> 'display_name',
  'Sora');

-- User 2 sets own name without touching user 1
select tests.as_user(tests.uid(1362));
select tests.eq('second user sets independent display_name',
  public.update_my_profile_v1('Mina') ->> 'display_name',
  'Mina');
select tests.as_user(tests.uid(1361));
select tests.eq('first user display_name remains unchanged',
  (select display_name from public.profiles where id = tests.uid(1361)),
  'Sora');

-- 2) Club creation & crest projection across all 4 read RPCs
select (public.create_club('Midnight Studio', 'Original blurb', 'status')) ->> 'club_id' as c136_id \gset
select invite_code as c136_code from public.clubs where id = :'c136_id'::uuid \gset

select tests.eq('new club crest defaults to knot in fetch_club_bundle',
  (public.fetch_club_bundle(:'c136_id'::uuid)) #>> '{club,crest}',
  'knot');
select tests.eq('new club crest defaults to knot in fetch_club_bundle_loading',
  (public.fetch_club_bundle_loading(:'c136_id'::uuid)) #>> '{club,crest}',
  'knot');
select tests.eq('new club crest defaults to knot in fetch_my_clubs_loading',
  (public.fetch_my_clubs_loading()) #>> '{0,crest}',
  'knot');
select tests.eq('new club crest defaults to knot in fetch_my_clubs_enriched',
  (public.fetch_my_clubs_enriched()) #>> '{0,crest}',
  'knot');

-- Join user 2 (future admin) and user 3 (member); user 4 stays outsider
select tests.as_user(tests.uid(1362));
select public.join_club(:'c136_code');
select tests.as_user(tests.uid(1363));
select public.join_club(:'c136_code');

-- 3) update_club_member_role_v1
select tests.as_user(tests.uid(1363));
select tests.raises('member cannot change roles',
  format($q$select public.update_club_member_role_v1(%L::uuid, %L::uuid, 'admin')$q$, :'c136_id', tests.uid(1362)),
  '%OWNER_ONLY%');

select tests.as_user(tests.uid(1361));
select tests.raises('owner cannot target self with update_club_member_role_v1',
  format($q$select public.update_club_member_role_v1(%L::uuid, %L::uuid, 'admin')$q$, :'c136_id', tests.uid(1361)),
  '%INVALID_TARGET%');
select tests.raises('owner cannot change role of outsider',
  format($q$select public.update_club_member_role_v1(%L::uuid, %L::uuid, 'admin')$q$, :'c136_id', tests.uid(1364)),
  '%TARGET_NOT_A_MEMBER%');

select tests.eq('owner promotes member 1362 to admin',
  public.update_club_member_role_v1(:'c136_id'::uuid, tests.uid(1362), 'admin') ->> 'role',
  'admin');

-- 4) update_club_settings_v1
select tests.as_user(tests.uid(1364));
select tests.raises('outsider gets NOT_A_MEMBER from update_club_settings_v1',
  format($q$select public.update_club_settings_v1(%L::uuid, 'Hijacked')$q$, :'c136_id'),
  '%NOT_A_MEMBER%');

select tests.as_user(tests.uid(1363));
select tests.raises('regular member gets FORBIDDEN from update_club_settings_v1',
  format($q$select public.update_club_settings_v1(%L::uuid, 'Hijacked')$q$, :'c136_id'),
  '%FORBIDDEN%');

select tests.as_user(tests.uid(1362));
select tests.raises('admin cannot alter sharing_level (OWNER_ONLY)',
  format($q$select public.update_club_settings_v1(%L::uuid, null, null, 'progress', null, null)$q$, :'c136_id'),
  '%OWNER_ONLY%');
select tests.raises('admin cannot archive club (OWNER_ONLY)',
  format($q$select public.update_club_settings_v1(%L::uuid, null, null, null, null, true)$q$, :'c136_id'),
  '%OWNER_ONLY%');
select tests.eq('admin updates name, description, and crest',
  public.update_club_settings_v1(:'c136_id'::uuid, 'Studio Film Club', 'Friday screenings', null, 'moon', null) ->> 'crest',
  'moon');

select tests.as_user(tests.uid(1361));
select tests.raises('invalid crest rejected',
  format($q$select public.update_club_settings_v1(%L::uuid, null, null, null, 'rocket', null)$q$, :'c136_id'),
  '%INVALID_CREST%');
select tests.eq('owner updates sharing_level and clears description with empty string',
  (public.update_club_settings_v1(:'c136_id'::uuid, null, '', 'progress', 'torii', null)) ->> 'description' is null,
  true);
select tests.eq('fetch_club_bundle reflects updated crest torii',
  (public.fetch_club_bundle(:'c136_id'::uuid)) #>> '{club,crest}',
  'torii');
select tests.eq('fetch_my_clubs_loading reflects updated crest torii',
  (public.fetch_my_clubs_loading()) #>> '{0,crest}',
  'torii');

-- 5) Ownership transfer atomically makes target owner and demotes former owner to admin
select tests.eq('owner transfers ownership to 1362',
  public.update_club_member_role_v1(:'c136_id'::uuid, tests.uid(1362), 'owner') ->> 'role',
  'owner');
select tests.eq('former owner is now admin',
  (select role from public.club_members where club_id = :'c136_id'::uuid and user_id = tests.uid(1361)),
  'admin');

-- Switch to new owner (F34 own-row SELECT on club_members hides other members' raw rows)
select tests.as_user(tests.uid(1362));
select tests.eq('new owner holds owner role',
  (select role from public.club_members where club_id = :'c136_id'::uuid and user_id = tests.uid(1362)),
  'owner');
select tests.eq('fetch_club_bundle reports my_role owner for new owner',
  (public.fetch_club_bundle(:'c136_id'::uuid)) ->> 'my_role',
  'owner');

-- 6) New owner can demote former owner to member
select tests.eq('new owner demotes former owner to member',
  public.update_club_member_role_v1(:'c136_id'::uuid, tests.uid(1361), 'member') ->> 'role',
  'member');

rollback;
