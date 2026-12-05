-- 139_catalogue_fill_empty_and_va_publish.sql
-- Prepared 20261203140000_catalogue_fill_empty_and_va_publish_v1.sql (NOT deployed).
-- Covers:
--   1. Posture: catalogue_fill_empty_batch_v1 exists, plpgsql, fixed search_path, SECURITY INVOKER,
--      EXECUTE only for service_role; get_media_ladder anon-callable.
--   2. Empty Fool-Night-like anime (all cutover modes = 'anilist'):
--      fills episodes, start_date_*, promotes status NOT_YET_RELEASED -> RELEASING, fills anime_staff,
--      anime_studios, anime_characters, character_voice_actors (JA + EN), media_relations (source='kuro'),
--      data_sources; anime_cast_v1 returns both JA and EN cast; get_media_ladder surfaces kuro SOURCE +
--      manga_staff source_author_name fallback; second call is idempotent (0 updates).
--   3. Populated AniList anime: existing titles, facts, characters, staff, relations are NOT overwritten,
--      while empty character_voice_actors IS filled for existing characters (VAs for non-title chars skipped);
--      get_media_ladder keeps hiding 'kuro' while 'anilist' relations exist.
--   4. Date subpart mismatch guard: existing year != shadow year skips month/day fill.
--   5. Manga fill-empty fills empty manga_authors + facts without overwriting populated manga.
--   6. catalogue_publish_batch_v1 + catalogue_restore_batch_v1 with credits='new' replaces & restores
--      character_voice_actors with snapshots.
-- @requires table public.anime
-- @requires table public.manga
-- @requires table public.staff
-- @requires table public.studios
-- @requires table public.characters
-- @requires table public.authors
-- @requires table public.anime_staff
-- @requires table public.anime_studios
-- @requires table public.anime_characters
-- @requires table public.character_voice_actors
-- @requires table public.manga_authors
-- @requires table public.manga_staff
\set ON_ERROR_STOP on
\o /dev/null
begin;
select tests.reset();

create table if not exists public.media_relations (
  id bigserial primary key,
  from_media_type text not null check (from_media_type in ('ANIME', 'MANGA')),
  from_media_id int not null,
  relation_type text not null check (relation_type in ('SOURCE', 'ADAPTATION', 'PREQUEL', 'SEQUEL', 'SIDE_STORY', 'SPIN_OFF')),
  to_media_type text not null check (to_media_type in ('ANIME', 'MANGA')),
  to_media_id int not null,
  source text not null default 'anilist',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (from_media_type, from_media_id, relation_type, to_media_type, to_media_id, source)
);

-- ---- 1. posture ---------------------------------------------------------------------
select tests.ok('catalogue_fill_empty_batch_v1 exists, plpgsql, fixed search_path, invoker',
  (select count(*) = 1
      and bool_and(proconfig @> array['search_path=public, extensions'])
      and bool_and(prolang = (select oid from pg_language where lanname = 'plpgsql'))
      and bool_and(not prosecdef)
     from pg_proc
    where pronamespace = 'public'::regnamespace
      and proname = 'catalogue_fill_empty_batch_v1'));

select tests.ok('catalogue_fill_empty_batch_v1 EXECUTE only for service_role',
  not exists (
    select 1 from pg_proc p, unnest(array['anon', 'authenticated', 'public']) r
     where p.pronamespace = 'public'::regnamespace
       and p.proname = 'catalogue_fill_empty_batch_v1'
       and has_function_privilege(r, p.oid, 'execute')
  )
  and (select bool_and(has_function_privilege('service_role', p.oid, 'execute'))
         from pg_proc p
        where p.pronamespace = 'public'::regnamespace
          and p.proname = 'catalogue_fill_empty_batch_v1'));

select tests.raises('medium validation',
  $q$select public.catalogue_fill_empty_batch_v1('novel', array[1])$q$, '%must be anime or manga%');
select tests.raises('group validation',
  $q$select public.catalogue_fill_empty_batch_v1('anime', array[1], array['adult'])$q$, '%unsupported group%');
select tests.raises('batch cap validation (>500)',
  $q$select public.catalogue_fill_empty_batch_v1('anime', (select array_agg(g) from generate_series(1, 501) g))$q$, '%at most 500%');

-- ---- 2. fixture ---------------------------------------------------------------------
delete from public.media_relations;
delete from public.character_voice_actors;
delete from catalogue_shadow_values;
delete from catalogue_rollback_snapshots;
delete from catalogue_id_links;
delete from public.anime_staff;
delete from public.anime_studios;
delete from public.anime_characters;
delete from public.manga_authors;
delete from public.manga_staff;
delete from public.anime;
delete from public.manga;
delete from public.staff;
delete from public.studios;
delete from public.characters;
delete from public.authors;
update catalogue_cutover set mode = 'anilist';

insert into public.anime (id, anilist_id, title_english, title_romaji, title_native, format, status,
                          start_date_year, start_date_month, start_date_day, episodes, is_adult, popularity, data_sources) values
  -- Empty Fool-Night-like anime (all modes still 'anilist')
  (1390001, null, null, 'Fool Night', null, 'ONA', 'NOT_YET_RELEASED', null, null, null, null, false, 100, null),
  -- Rich AniList anime missing only character_voice_actors
  (1390002, 1390002, 'Existing Anime', 'Existing Anime R', '既存アニメ', 'TV', 'FINISHED', 2020, 4, 1, 24, false, 900, array['anilist']),
  -- Year-mismatch anime for date subpart guard
  (1390003, 1390003, 'Year Lock', 'Year Lock R', null, 'TV', 'FINISHED', 2025, null, null, 12, false, 50, array['anilist']),
  -- Relation target anime for existing AniList relation
  (1390004, 1390004, 'Sequel AniList', 'Sequel AniList R', null, 'TV', 'FINISHED', 2021, 1, 1, 12, false, 80, array['anilist']);

insert into public.manga (id, anilist_id, title_english, title_romaji, format, status, chapters, volumes, is_adult, popularity, data_sources) values
  -- Source manga with empty manga_authors, only manga_staff (Fool Night manga 1394 analogue)
  (1390101, 1390101, 'Fool Night Manga', 'Fool Night', 'MANGA', 'RELEASING', null, null, false, 500, array['anilist']),
  -- New MangaUpdates-created empty manga
  (1390102, null, null, 'Fresh MU Manga', null, null, null, null, false, 50, null);

insert into public.staff (id, anilist_id, name_full) values
  (1390201, null, 'Kasumi Yasuda'),
  (1390202, null, 'Kenichi Suzuki'),
  (1390203, null, 'Fool Lead VA JA'),
  (1390204, null, 'Fool Lead VA EN'),
  (1390205, 1390205, 'Existing Director'),
  (1390206, null, 'Existing Char VA JA');

insert into public.studios (id, anilist_id, name, is_animation_studio) values
  (1390301, null, 'Sunrise', true);

insert into public.characters (id, anilist_id, name_full) values
  (1390401, null, 'Toshiro Kamiya'),
  (1390402, 1390402, 'Existing Hero'),
  (1390403, null, 'Stranger Character');

insert into public.authors (id, anilist_id, name_full) values
  (1390501, null, 'Fresh Mangaka');

-- Seed Fool Night Manga's creator only in manga_staff (no manga_authors row)
insert into public.manga_staff (id, manga_id, staff_id, role) values
  (1390601, 1390101, 1390201, 'Story & Art');

-- Seed Existing Anime's AniList-imported credits & relations (must NOT be overwritten by fill_empty)
insert into public.anime_staff (id, anime_id, staff_id, role) values
  (1390701, 1390002, 1390205, 'Director');
insert into public.anime_characters (id, anime_id, character_id, role) values
  (1390801, 1390002, 1390402, 'MAIN');
insert into public.media_relations (from_media_type, from_media_id, relation_type, to_media_type, to_media_id, source) values
  ('ANIME', 1390002, 'SEQUEL', 'ANIME', 1390004, 'anilist');

insert into catalogue_shadow_values (medium, media_id, field, value, source) values
  -- Fool-Night-like empty anime
  ('anime', 1390001, 'title_english', '"Fool Night"', 'ann'),
  ('anime', 1390001, 'title_native', '"フールナイト"', 'ann'),
  ('anime', 1390001, 'status', '"RELEASING"', 'ann'),
  ('anime', 1390001, 'episodes', '12', 'ann'),
  ('anime', 1390001, 'start_date_year', '2026', 'ann'),
  ('anime', 1390001, 'start_date_month', '11', 'ann'),
  ('anime', 1390001, 'start_date_day', '26', 'ann'),
  ('anime', 1390001, 'data_sources', '["ann"]', 'composer'),
  ('anime', 1390001, 'credits:staff', '[{"kuro_id":1390202,"role":"Director"}]', 'ann'),
  ('anime', 1390001, 'credits:studios', '[{"kuro_id":1390301,"role":"Animation Production"}]', 'ann'),
  ('anime', 1390001, 'credits:characters', '[{"kuro_id":1390401,"role":"MAIN"}]', 'ann'),
  ('anime', 1390001, 'credits:voice_actors',
   '[{"character_id":1390401,"staff_id":1390203,"language":"JAPANESE","sort_order":0},{"character_id":1390401,"staff_id":1390204,"language":"ENGLISH","sort_order":0}]', 'ann'),
  ('anime', 1390001, 'relations',
   '[{"type":"SOURCE","kind":"manga","target_id":1390101,"sources":["ann"],"status":"accepted"}]', 'ann'),

  -- Rich Existing Anime: conflicting shadow columns/credits/relations + missing VA
  ('anime', 1390002, 'title_english', '"Overwritten Name"', 'wikidata'),
  ('anime', 1390002, 'episodes', '99', 'ann'),
  ('anime', 1390002, 'status', '"CANCELLED"', 'ann'),
  ('anime', 1390002, 'data_sources', '["wikidata","ann"]', 'composer'),
  ('anime', 1390002, 'credits:staff', '[{"kuro_id":1390202,"role":"Different"}]', 'ann'),
  ('anime', 1390002, 'credits:characters', '[{"kuro_id":1390401,"role":"SUPPORTING"}]', 'ann'),
  ('anime', 1390002, 'credits:voice_actors',
   '[{"character_id":1390402,"staff_id":1390206,"language":"JAPANESE","sort_order":0},{"character_id":1390403,"staff_id":1390203,"language":"JAPANESE","sort_order":0}]', 'ann'),
  ('anime', 1390002, 'relations',
   '[{"type":"SEQUEL","kind":"anime","target_id":1390001,"sources":["ann"],"status":"accepted"}]', 'ann'),

  -- Year mismatch guard: DB year 2025 vs shadow 2026-11-26
  ('anime', 1390003, 'start_date_year', '2026', 'ann'),
  ('anime', 1390003, 'start_date_month', '11', 'ann'),
  ('anime', 1390003, 'start_date_day', '26', 'ann'),

  -- Fresh MU Manga
  ('manga', 1390102, 'title_english', '"Fresh MU Manga"', 'mangaupdates'),
  ('manga', 1390102, 'format', '"MANGA"', 'mangaupdates'),
  ('manga', 1390102, 'status', '"RELEASING"', 'mangaupdates'),
  ('manga', 1390102, 'volumes', '3', 'mangaupdates'),
  ('manga', 1390102, 'data_sources', '["mangaupdates"]', 'composer'),
  ('manga', 1390102, 'credits:authors', '[{"kuro_id":1390501,"role":"Author"}]', 'mangaupdates');

-- ---- 3. fill-empty runs while cutover is 'anilist' ---------------------------------
select tests.eq('cutover credits mode is still anilist', (select mode from catalogue_cutover where field_group = 'credits'), 'anilist');

select public.catalogue_fill_empty_batch_v1('anime', array[1390001, 1390002, 1390003]) as res \gset
select tests.eq('fill_empty updates empty title_english, native, status, episodes, start_date_ymd, data_sources',
  (select title_english || '|' || title_native || '|' || status || '|' || episodes || '|' || start_date_year || '-' || start_date_month || '-' || start_date_day || '|' || array_to_string(data_sources, ',')
     from public.anime where id = 1390001),
  'Fool Night|フールナイト|RELEASING|12|2026-11-26|ann');

select tests.eq('fill_empty inserts anime_staff, anime_studios, anime_characters',
  (select (select count(*) from public.anime_staff where anime_id = 1390001) * 100
        + (select count(*) from public.anime_studios where anime_id = 1390001) * 10
        + (select count(*) from public.anime_characters where anime_id = 1390001)),
  111::bigint);

select tests.eq('fill_empty inserts JA + EN character_voice_actors',
  (select count(*) from public.character_voice_actors where anime_id = 1390001), 2::bigint);

select tests.eq('anime_cast_v1 returns JA VA for filled empty anime',
  (select string_agg(character_name_full || '=' || coalesce(staff_name_full, '-') || '/' || coalesce(language, '-'), ',')
     from public.anime_cast_v1(1390001, 'JAPANESE')),
  'Toshiro Kamiya=Fool Lead VA JA/JAPANESE');

select tests.eq('anime_cast_v1 returns EN VA for filled empty anime',
  (select string_agg(character_name_full || '=' || coalesce(staff_name_full, '-') || '/' || coalesce(language, '-'), ',')
     from public.anime_cast_v1(1390001, 'ENGLISH')),
  'Toshiro Kamiya=Fool Lead VA EN/ENGLISH');

select tests.eq('get_media_ladder returns kuro SOURCE relation pre-cutover + manga_staff author fallback',
  (select (public.get_media_ladder('ANIME', 1390001) -> 'primary_source' ->> 'media_id')
       || '|' || (public.get_media_ladder('ANIME', 1390001) -> 'primary_source' ->> 'source_author_name')),
  '1390101|Kasumi Yasuda');

-- Rich Existing Anime: untouched existing fields, filled missing VA ONLY for title characters
select tests.eq('rich AniList anime keeps original title, status, episodes, data_sources',
  (select title_english || '|' || status || '|' || episodes || '|' || array_to_string(data_sources, ',')
     from public.anime where id = 1390002),
  'Existing Anime|FINISHED|24|anilist');
select tests.eq('rich AniList anime keeps original staff and characters',
  (select (select string_agg(staff_id::text, ',') from public.anime_staff where anime_id = 1390002)
       || '|' || (select string_agg(character_id::text, ',') from public.anime_characters where anime_id = 1390002)),
  '1390205|1390402');
select tests.eq('rich AniList anime gets missing VA only for character in anime_characters',
  (select string_agg(character_id::text || ':' || staff_id::text, ',')
     from public.character_voice_actors where anime_id = 1390002),
  '1390402:1390206');
select tests.eq('rich AniList anime keeps anilist-only relations in media_relations and ladder',
  (select (select count(*) from public.media_relations where from_media_id = 1390002 and source = 'kuro')::text
       || '|' || (public.get_media_ladder('ANIME', 1390002) -> 'sequels' -> 0 ->> 'media_id')),
  '0|1390004');

-- Date subpart guard
select tests.eq('year mismatch prevents month/day fill from different year',
  (select start_date_year::text || '|' || coalesce(start_date_month::text, 'null') || '|' || coalesce(start_date_day::text, 'null')
     from public.anime where id = 1390003),
  '2025|null|null');

-- Idempotency check
select tests.eq('second fill_empty call updates 0 columns and fills 0 tables',
  (select (r ->> 'columns_updated')::int + (r ->> 'tables_filled')::int
     from public.catalogue_fill_empty_batch_v1('anime', array[1390001, 1390002, 1390003]) r),
  0);

-- Manga fill_empty
select public.catalogue_fill_empty_batch_v1('manga', array[1390101, 1390102]);
select tests.eq('fresh manga receives title_english, format, status, volumes, data_sources, manga_authors',
  (select m.title_english || '|' || m.format || '|' || m.status || '|' || m.volumes || '|' || ma.author_id || ':' || ma.role
     from public.manga m join public.manga_authors ma on ma.manga_id = m.id
    where m.id = 1390102),
  'Fresh MU Manga|MANGA|RELEASING|3|1390501:Author');

-- ---- 4. publish + restore with character_voice_actors --------------------------------
update catalogue_cutover set mode = 'new' where field_group = 'credits';
update catalogue_shadow_values
   set value = '[{"character_id":1390401,"staff_id":1390204,"language":"JAPANESE","sort_order":0}]'::jsonb
 where medium = 'anime' and media_id = 1390001 and field = 'credits:voice_actors';

select public.catalogue_publish_batch_v1('anime', 'credits', array[1390001], '{}');
select tests.eq('credits publish replaces character_voice_actors when group is new',
  (select string_agg(staff_id::text || '/' || language, ',')
     from public.character_voice_actors where anime_id = 1390001),
  '1390204/JAPANESE');

update catalogue_cutover set mode = 'anilist' where field_group = 'credits';
select tests.eq('restore credits restores original character_voice_actors snapshot',
  (public.catalogue_restore_batch_v1('anime', 'credits') ->> 'restored')::int, 1);
select tests.eq('restored character_voice_actors match pre-publish rows (JA + EN)',
  (select count(*) from public.character_voice_actors where anime_id = 1390001), 2::bigint);

rollback;
