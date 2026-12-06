-- 125_outbound_telemetry_and_commerce.sql
-- Verifies Wave 1 (outbound telemetry link_kinds + Guest Mode) and Wave 5 (DNB print editions,
-- Thalia DE/AT primary + Amazon DE secondary commerce links, UWG § 5a disclosure, and grants/RLS).
-- @requires table public.outbound_link_events
-- @requires table public.manga
-- @requires table public.feature_flags
\set ON_ERROR_STOP on
begin;

-- Seed test users and a manga row as superuser (fixture setup).
set local session_replication_role = replica;
insert into auth.users (id, email)
values
  ('11111111-1111-4111-8111-111111111111', 'alice@example.test'),
  ('22222222-2222-4222-8222-222222222222', 'bob@example.test')
on conflict (id) do nothing;

insert into public.manga (id, title_romaji, title_english, format, status, genres, is_adult, chapters, start_date_year)
values (9001, 'Sousou no Frieren', 'Frieren: Beyond Journey''s End', 'MANGA', 'RELEASING', array['Fantasy'], false, 130, 2020)
on conflict (id) do nothing;
set local session_replication_role = origin;

-- ---- Wave 1: All 9 outbound link_kinds succeed for authenticated AND anon (Guest Mode) -----------
select tests.as_user('11111111-1111-4111-8111-111111111111');
do $$
declare
  v_kind text;
begin
  foreach v_kind in array array[
    'watch', 'read', 'provider_sheet', 'external_reference',
    'trailer', 'where_to_watch_inline', 'chapter', 'official_site', 'buy_print'
  ] loop
    perform public.record_outbound_link('MANGA', 9001, v_kind, 'Thalia');
  end loop;
end $$;

select tests.ok('Wave 1: authenticated user recorded all 9 outbound link_kinds',
  (select count(*) from public.outbound_link_events where user_id = '11111111-1111-4111-8111-111111111111') = 9);

select tests.raises('Wave 1: invalid link_kind is still rejected with INVALID_KIND',
  $$select public.record_outbound_link('ANIME', 9001, 'bogus_kind', 'Crunchyroll')$$,
  'INVALID_KIND');

-- Bob cannot see Alice's outbound rows.
select tests.as_user('22222222-2222-4222-8222-222222222222');
select tests.ok('Wave 1: RLS isolates outbound_link_events per user',
  (select count(*) from public.outbound_link_events) = 0);

-- Anon (Guest Mode) can record outbound taps including buy_print and trailer, but cannot read table.
select tests.as_anon();
select public.record_outbound_link('ANIME', 9001, 'trailer', 'YouTube');
select public.record_outbound_link('MANGA', 9001, 'buy_print', 'thalia_de');
select tests.denied('Wave 1: anon cannot SELECT outbound_link_events directly',
  $$select * from public.outbound_link_events$$);
select tests.denied('Wave 1: anon cannot INSERT outbound_link_events directly',
  $$insert into public.outbound_link_events (media_type, media_id, link_kind, provider) values ('ANIME', 1, 'watch', 'X')$$);

select tests.reset();
select tests.ok('Wave 1: guest outbound taps stored with user_id IS NULL',
  (select count(*) from public.outbound_link_events where user_id is null and media_id = 9001) = 2);

-- ---- Wave 5: DNB print editions upsert (service_role only) + Thalia/Amazon commerce RPC ----------
select tests.ok('Wave 5: upsert_manga_print_editions_v1 is service_role only',
  not has_function_privilege('anon', 'public.upsert_manga_print_editions_v1(jsonb)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.upsert_manga_print_editions_v1(jsonb)', 'EXECUTE')
  and not has_function_privilege('public', 'public.upsert_manga_print_editions_v1(jsonb)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.upsert_manga_print_editions_v1(jsonb)', 'EXECUTE'));

select tests.ok('Wave 5: commerce_merchants is closed to direct anon/authenticated table access',
  not has_table_privilege('anon', 'public.commerce_merchants', 'SELECT')
  and not has_table_privilege('authenticated', 'public.commerce_merchants', 'SELECT'));

-- Before DNB editions exist: title-search fallback returns Thalia primary -> Amazon secondary.
select tests.as_anon();
with fallback_res as (
  select public.manga_commerce_links_v1(9001, 'DE', null) as payload
)
select tests.ok('Wave 5: title-search fallback orders Thalia DE primary, Amazon DE secondary with UWG disclosure',
  (select payload->'offers'->0->>'merchant_slug' = 'thalia_de'
      and payload->'offers'->0->>'role' = 'primary'
      and payload->'offers'->0->>'match_kind' = 'title_search'
      and payload->'offers'->1->>'merchant_slug' = 'amazon_de'
      and payload->'offers'->1->>'role' = 'secondary'
      and payload->'disclosure'->>'de' = 'Anzeige · Affiliate'
      and payload->>'edition' is null
   from fallback_res));

-- Austrian market routes primary to Thalia AT (12% AT) and secondary to Amazon DE.
with at_res as (
  select public.manga_commerce_links_v1(9001, 'AT', null) as payload
)
select tests.ok('Wave 5: AT market selects thalia_at primary and amazon_de secondary',
  (select payload->'offers'->0->>'merchant_slug' = 'thalia_at'
      and payload->'offers'->0->>'url' like 'https://www.thalia.at/%'
      and payload->'offers'->1->>'merchant_slug' = 'amazon_de'
   from at_res));
select tests.reset();

-- Service-role DNB intake upsert (idempotent + rejects malformed ISBNs).
set local role service_role;
with up as (
  select public.upsert_manga_print_editions_v1(jsonb_build_array(
    jsonb_build_object(
      'manga_id', 9001,
      'isbn13', '9783753907345',
      'dnb_idn', '1245678901',
      'volume_number', 1,
      'edition_title', 'Frieren - Nach dem Ende der Reise 01',
      'publisher', 'altraverse',
      'publication_year', 2022,
      'format', 'paperback'
    ),
    jsonb_build_object(
      'manga_id', 9001,
      'isbn13', '9783753907352',
      'dnb_idn', '1245678902',
      'volume_number', 2,
      'edition_title', 'Frieren - Nach dem Ende der Reise 02',
      'publisher', 'altraverse',
      'publication_year', 2022,
      'format', 'paperback'
    ),
    jsonb_build_object(
      'manga_id', 9001,
      'isbn13', 'BAD-ISBN',
      'edition_title', 'Invalid'
    ),
    jsonb_build_object(
      'manga_id', 'not-a-number',
      'isbn13', '9783753907345',
      'edition_title', 'Non-numeric manga_id must be skipped without aborting batch'
    )
  )) as res
)
select tests.ok('Wave 5: DNB upsert inserts 2 valid ISBN-13 rows and skips 2 invalid rows (incl. non-numeric manga_id)',
  (select (res->>'upserted')::int = 2 and (res->>'skipped')::int = 2 from up));

-- Configure affiliate tags in transaction to verify Awin & Amazon PartnerNet URL wrapping.
update public.commerce_merchants
set affiliate_tag = '123456', awin_merchant_id = '14394'
where slug = 'thalia_de';

update public.commerce_merchants
set affiliate_tag = 'kuroapp-21'
where slug = 'amazon_de';
reset role;

select tests.as_user('11111111-1111-4111-8111-111111111111');
with isbn_res as (
  select public.manga_commerce_links_v1(9001, 'DE', 1) as payload
)
select tests.ok('Wave 5: DNB ISBN-13 match produces Awin-wrapped Thalia URL and PartnerNet-tagged Amazon URL',
  (select (payload->>'editions_count')::int = 2
      and payload->'edition'->>'isbn13' = '9783753907345'
      and payload->'edition'->>'publisher' = 'altraverse'
      and payload->'offers'->0->>'match_kind' = 'isbn'
      and (payload->'offers'->0->>'is_affiliate')::boolean = true
      and payload->'offers'->0->>'url' like 'https://www.awin1.com/cread.php?awinmid=14394&awinaffid=123456&ued=%9783753907345%'
      and payload->'offers'->1->>'match_kind' = 'isbn'
      and (payload->'offers'->1->>'is_affiliate')::boolean = true
      and payload->'offers'->1->>'url' = 'https://www.amazon.de/s?k=9783753907345&i=stripbooks&tag=kuroapp-21'
   from isbn_res));

-- ---- Wave 3 Gate L5: File-first JSON/CSV external_ids (kuro:<id> and title:<slug>) ----------------
do $$
declare
  v_job_id uuid;
  v_acct_job_id uuid;
  v_out jsonb;
  v_acct_out jsonb;
begin
  -- Export job accepts kuro:9001 and title:frieren external_ids and resolves both to manga 9001.
  v_out := public.start_library_import_v2(
    jsonb_build_object(
      'provider', 'myanimelist',
      'source_kind', 'export',
      'source_identity', 'kuro-export.json|deadbeef',
      'media', jsonb_build_array('manga'),
      'statuses', jsonb_build_array()
    ),
    'wave3-l5-export-test-0001'
  );
  v_job_id := (v_out->>'job_id')::uuid;

  v_out := public.prepare_import_chunk_v2(
    v_job_id,
    jsonb_build_array(
      jsonb_build_object(
        'medium', 'manga',
        'external_id', 'kuro:9001',
        'title', 'Frieren: Beyond Journey''s End',
        'values', jsonb_build_object('status', 'reading', 'progress', 12)
      ),
      jsonb_build_object(
        'medium', 'manga',
        'external_id', 'title:sousou no frieren',
        'title', 'Sousou no Frieren',
        'values', jsonb_build_object('status', 'completed', 'progress', 130)
      )
    ),
    jsonb_build_object('manga', true)
  );

  perform tests.ok(
    'Wave 3 Gate L5: export prepare_import_chunk_v2 resolves kuro:<id> and title:<slug> rows cleanly',
    (select count(*) = 2
     from public.library_import_items
     where job_id = v_job_id
       and media_id = 9001
       and disposition = 'new')
  );

  -- Cancel export job so the same user can open an account job next.
  perform public.cancel_library_import_v2(v_job_id);

  -- Account import still rejects non-numeric external_ids as invalid.
  v_acct_out := public.start_library_import_v2(
    jsonb_build_object(
      'provider', 'myanimelist',
      'source_kind', 'account',
      'source_identity', '424242',
      'media', jsonb_build_array('manga'),
      'statuses', jsonb_build_array()
    ),
    'wave3-l5-account-test-0001'
  );
  v_acct_job_id := (v_acct_out->>'job_id')::uuid;

  perform public.prepare_import_chunk_v2(
    v_acct_job_id,
    jsonb_build_array(
      jsonb_build_object(
        'medium', 'manga',
        'external_id', 'title:sousou no frieren',
        'title', 'Sousou no Frieren',
        'values', jsonb_build_object('status', 'reading', 'progress', 1)
      )
    ),
    jsonb_build_object('manga', true)
  );

  perform tests.ok(
    'Wave 3 Gate L5: account import still rejects non-numeric external_id as invalid',
    (select disposition = 'invalid' and detail = 'Invalid provider ID'
     from public.library_import_items
     where job_id = v_acct_job_id and external_id = 'title:sousou no frieren')
  );
end $$;

select tests.reset();
rollback;
