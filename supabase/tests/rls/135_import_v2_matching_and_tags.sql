-- 135_import_v2_matching_and_tags.sql
-- Verifies per-user manual match overrides, normalized title + year fallback
-- matching (non-adult only), additive library_tags import & undo compensation,
-- and strict RLS / provider_entry_refs isolation.
-- @requires table public.user_import_match_overrides
-- @requires table public.library_tags
-- @requires function public.prepare_import_chunk_v2(uuid,jsonb,jsonb)
\set ON_ERROR_STOP on
\o /dev/null
begin;

select tests.make_user(1351), tests.make_user(1352);

-- Seed catalogue titles with NULL external IDs (simulating post-cutoff titles),
-- one adult title sharing a title/year, one ambiguous duplicate pair, and one manga.
insert into public.anime(id, title_english, title_romaji, title_native, season_year, format, is_adult, genres) values
  (835001, 'Frieren: Beyond Journey''s End', 'Sousou no Frieren', '葬送のフリーレン', 2023, 'TV', false, array['Adventure']),
  (835002, 'Velvet Secret Title', 'Velvet Secret', null, 2025, 'OVA', true, array['Drama']),
  (835003, 'Ambivalent Work', 'Ambivalent Work', null, 2024, 'TV', false, array['Drama']),
  (835004, 'Ambivalent Work', 'Ambivalent Work', null, 2024, 'TV', false, array['Drama']),
  (835005, 'User Override Target', null, null, 2022, 'TV', false, array['Action']);

insert into public.manga(id, title_english, title_romaji, title_native, start_date_year, format, is_adult, genres) values
  (835101, 'Witch Hat Atelier', 'Tongari Boushi no Atelier', 'とんがり帽子のアトリエ', 2016, 'MANGA', false, array['Fantasy']);

-- User 1 has pre-existing tags and list entry for manga 835101
insert into public.manga_user_lists(user_id, manga_id, list_type, progress)
values (tests.uid(1351)::text, 835101, 'READING', 12);
insert into public.library_tags(user_id, medium, media_id, tag)
values
  (tests.uid(1351), 'manga', 835101, 'Existing Tag'),
  (tests.uid(1351), 'anime', 835005, 'Kuro Favorite');

select tests.as_user(tests.uid(1351));

-- ---- 1. Fallback title + year matching & adult exclusion --------------------
select public.start_library_import_v2(
  '{"provider":"anilist","source_kind":"account","source_identity":"kurotest","media":["anime","manga"],"statuses":["COMPLETED"]}'::jsonb,
  'v135-job-one-action'
)->>'job_id' as job1 \gset

select public.prepare_import_chunk_v2(:'job1'::uuid, '[
  {"medium":"anime","external_id":"999001","title":"Frieren Beyond Journeys End","release_year":2023,"values":{"status":"completed","progress":28,"tags":["Fantasy","Adventure","TagThree"]}},
  {"medium":"anime","external_id":"999002","title":"Velvet Secret Title","release_year":2025,"values":{"status":"watching","progress":1}},
  {"medium":"anime","external_id":"999003","title":"Ambivalent Work","release_year":2024,"values":{"status":"watching","progress":1}},
  {"medium":"anime","external_id":"999004","title":"Missing From Catalogue","release_year":2026,"values":{"status":"watching","progress":1}},
  {"medium":"manga","external_id":"999101","title":"Witch Hat Atelier!","release_year":2016,"values":{"status":"reading","progress":12,"tags":["existing tag","Atelier"]}}
]'::jsonb, '{"anime":true,"manga":true}'::jsonb) as chunk1 \gset

select tests.eq('normalized title+year fallback matches anime without anilist_id',
  (select media_id from public.library_import_items where job_id = :'job1'::uuid and external_id = '999001'), 835001);
select tests.eq('adult candidate is never matched by title+year fallback',
  (select disposition from public.library_import_items where job_id = :'job1'::uuid and external_id = '999002'), 'unmatched');
select tests.eq('ambiguous duplicate candidates remain unmatched for manual review',
  (select disposition from public.library_import_items where job_id = :'job1'::uuid and external_id = '999003'), 'unmatched');
select tests.eq('manga normalized title+year fallback matches existing title and marks tags as changed',
  (select changed_fields from public.library_import_items where job_id = :'job1'::uuid and external_id = '999101'), '["tags"]'::jsonb);

-- Manual match persists per-user override in user_import_match_overrides, not provider_entry_refs
select public.prepare_import_chunk_v2(:'job1'::uuid, '[
  {"medium":"anime","external_id":"999004","resolved_media_id":835005,"values":{"status":"watching","progress":1}}
]'::jsonb, '{}'::jsonb);

select tests.eq('manual match stores a user_import_match_overrides row',
  (select media_id from public.user_import_match_overrides where user_id = tests.uid(1351) and provider = 'anilist' and medium = 'anime' and external_id = '999004'), 835005);
select tests.eq('manual match leaves global provider_entry_refs untouched',
  (select count(*) from public.provider_entry_refs where provider = 'anilist' and external_id = '999004'), 0::bigint);

-- ---- 2. Apply & Undo additive tags merge -------------------------------------
select public.import_items_page_v2(:'job1'::uuid, null, 50) as review1 \gset
select jsonb_agg(
  jsonb_build_object(
    'medium', e->>'medium',
    'external_id', e->>'external_id',
    'expected_revision', e->'expected_revision',
    'expected_lifecycle', e->'expected_lifecycle',
    'resolved_media_id', case when e->>'external_id' = '999004' then e->'media_id' else null end,
    'action', case
      when e->>'external_id' in ('999002','999003') then 'defer'
      when e->>'external_id' = '999001' then 'add'
      when e->>'external_id' = '999101' then 'update'
      else 'add'
    end,
    'fields', case when e->>'external_id' = '999101' then '["tags"]'::jsonb else '[]'::jsonb end
  ) order by e->>'medium', e->>'external_id'
) as decisions1
from jsonb_array_elements(:'review1'::jsonb->'items') e \gset

select public.apply_import_chunk_v2(:'job1'::uuid, 'v135-apply-action-one', :'decisions1'::jsonb);
select public.finish_library_import_v2(:'job1'::uuid);

select tests.eq('new anime receives all imported tags',
  (select jsonb_agg(tag order by tag_key) from public.library_tags where user_id = tests.uid(1351) and medium = 'anime' and media_id = 835001),
  '["Adventure","Fantasy","TagThree"]'::jsonb);
select tests.eq('existing manga merges imported tags additively without case duplicates or wiping pre-existing tag',
  (select jsonb_agg(tag order by tag_key) from public.library_tags where user_id = tests.uid(1351) and medium = 'manga' and media_id = 835101),
  '["Atelier","Existing Tag"]'::jsonb);

-- Undo reverts added anime tags AND only the newly added manga tag, keeping pre-existing tag
select public.undo_library_import_chunk_v2(:'job1'::uuid, 'v135-undo-action-one');
select tests.eq('undo removes tags on added title',
  (select count(*) from public.library_tags where user_id = tests.uid(1351) and medium = 'anime' and media_id = 835001), 0::bigint);
select tests.eq('undo keeps pre-existing tag on updated manga',
  (select jsonb_agg(tag order by tag_key) from public.library_tags where user_id = tests.uid(1351) and medium = 'manga' and media_id = 835101),
  '["Existing Tag"]'::jsonb);

-- ---- 3. Re-import auto-applies user 1 override; invisible to user 2 ----------
select public.start_library_import_v2(
  '{"provider":"anilist","source_kind":"account","source_identity":"kurotest","media":["anime"],"statuses":["COMPLETED"]}'::jsonb,
  'v135-job-two-action'
)->>'job_id' as job2 \gset
select public.prepare_import_chunk_v2(:'job2'::uuid, '[
  {"medium":"anime","external_id":"999004","title":"Missing From Catalogue","values":{"status":"watching","progress":2}}
]'::jsonb, '{"anime":true}'::jsonb);
select tests.eq('re-import resolves from user_import_match_overrides automatically for owner',
  (select media_id from public.library_import_items where job_id = :'job2'::uuid and external_id = '999004'), 835005);

select tests.as_user(tests.uid(1352));
select tests.eq('outsider RLS sees 0 user_import_match_overrides rows',
  (select count(*) from public.user_import_match_overrides), 0::bigint);
select public.start_library_import_v2(
  '{"provider":"anilist","source_kind":"account","source_identity":"other","media":["anime"],"statuses":["COMPLETED"]}'::jsonb,
  'v135-job-three-action'
)->>'job_id' as job3 \gset
select public.prepare_import_chunk_v2(:'job3'::uuid, '[
  {"medium":"anime","external_id":"999004","title":"Missing From Catalogue","values":{"status":"watching","progress":2}}
]'::jsonb, '{"anime":true}'::jsonb);
select tests.eq('user 1 manual match override does not apply to user 2',
  (select disposition from public.library_import_items where job_id = :'job3'::uuid and external_id = '999004'), 'unmatched');

rollback;
