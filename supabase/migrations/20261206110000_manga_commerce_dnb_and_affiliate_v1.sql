-- Wave 5 (2026-12-06): Physical Manga Commerce (Thalia DE/AT + Amazon DE) & DNB SRU German ISBN Intake
-- Prepared only (NOT deployed). Apply through authorized deployment path after local PG17 verification.
--
-- Scope:
--   1. `public.manga_print_editions`: CC0 1.0 German print edition / ISBN-13 catalogue populated from
--      Deutsche Nationalbibliothek (DNB) SRU (`dnb-manga-intake`). Public read; service-role write only.
--   2. `public.commerce_merchants`: Server-owned affiliate merchant configuration for Thalia DE (11%),
--      Thalia AT (12%), and Amazon DE (4.5%). Direct table access revoked from clients.
--   3. `public.upsert_manga_print_editions_v1(jsonb)`: Idempotent service-role bulk upsert for DNB intake.
--   4. `public.manga_commerce_links_v1(integer, text, integer)`: Read-only RPC (authenticated + anon Guest Mode)
--      returning ordered offers (Thalia primary, Amazon secondary), matched DNB ISBN edition metadata,
--      and mandatory UWG § 5a `Anzeige · Affiliate` disclosure metadata.

begin;

-- ============================================================
-- 1. TABLE: public.manga_print_editions (DNB SRU CC0 1.0)
-- ============================================================

create table if not exists public.manga_print_editions (
  id               bigserial   primary key,
  manga_id         integer     not null references public.manga(id) on delete cascade,
  isbn13           text        not null check (isbn13 ~ '^[0-9]{13}$'),
  dnb_idn          text,
  volume_number    integer     check (volume_number is null or volume_number > 0),
  edition_title    text        not null check (char_length(trim(edition_title)) between 1 and 300),
  publisher        text,
  language_code    text        not null default 'de' check (language_code ~ '^[a-z]{2}$'),
  market_code      text        not null default 'DE' check (market_code ~ '^[A-Z]{2}$'),
  publication_year integer     check (publication_year is null or publication_year between 1950 and 2100),
  format           text        not null default 'paperback'
                               check (format in ('paperback', 'hardcover', 'box_set', 'omnibus', 'digital')),
  source           text        not null default 'dnb_sru'
                               check (source in ('dnb_sru', 'curated')),
  verified_at      timestamptz not null default now(),
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  unique (manga_id, isbn13)
);

create index if not exists idx_manga_print_editions_manga_lang_vol
  on public.manga_print_editions (manga_id, language_code, volume_number nulls last, isbn13);

alter table public.manga_print_editions enable row level security;

drop policy if exists "manga_print_editions_public_select" on public.manga_print_editions;
create policy "manga_print_editions_public_select" on public.manga_print_editions
  for select to anon, authenticated
  using (true);

revoke all on table public.manga_print_editions from public;
grant select on table public.manga_print_editions to anon, authenticated, service_role;
revoke insert, update, delete on table public.manga_print_editions from anon, authenticated;

-- ============================================================
-- 2. TABLE: public.commerce_merchants (server-owned config)
-- ============================================================

create table if not exists public.commerce_merchants (
  slug              text        primary key,
  display_name      text        not null,
  market_codes      text[]      not null,
  priority          integer     not null check (priority > 0),
  commission_note   text        not null,
  base_search_url   text        not null,
  base_isbn_url     text        not null,
  affiliate_network text        not null check (affiliate_network in ('awin', 'amazon_partnernet')),
  affiliate_tag     text,
  awin_merchant_id  text,
  enabled           boolean     not null default true,
  updated_at        timestamptz not null default now()
);

alter table public.commerce_merchants enable row level security;

-- Clients read offers solely through `manga_commerce_links_v1()` (no direct table reads or writes).
revoke all on table public.commerce_merchants from public, anon, authenticated;
grant select, insert, update, delete on table public.commerce_merchants to service_role;

insert into public.commerce_merchants (
  slug, display_name, market_codes, priority, commission_note,
  base_search_url, base_isbn_url, affiliate_network, affiliate_tag, awin_merchant_id, enabled
)
values
  (
    'thalia_de',
    'Thalia',
    array['DE', 'CH'],
    1,
    '11% DE via Awin',
    'https://www.thalia.de/suche?sq={query}',
    'https://www.thalia.de/suche?sq={isbn}',
    'awin',
    null,
    null,
    true
  ),
  (
    'thalia_at',
    'Thalia',
    array['AT'],
    1,
    '12% AT via Awin',
    'https://www.thalia.at/suche?sq={query}',
    'https://www.thalia.at/suche?sq={isbn}',
    'awin',
    null,
    null,
    true
  ),
  (
    'amazon_de',
    'Amazon',
    array['DE', 'AT', 'CH'],
    2,
    '4.5% DE via Amazon PartnerNet',
    'https://www.amazon.de/s?k={query}&i=stripbooks',
    'https://www.amazon.de/s?k={isbn}&i=stripbooks',
    'amazon_partnernet',
    null,
    null,
    true
  )
on conflict (slug) do update set
  display_name      = excluded.display_name,
  market_codes      = excluded.market_codes,
  priority          = excluded.priority,
  commission_note   = excluded.commission_note,
  base_search_url   = excluded.base_search_url,
  base_isbn_url     = excluded.base_isbn_url,
  affiliate_network = excluded.affiliate_network,
  updated_at        = now();

-- Ensure affiliate_links_v1 stays seeded OFF and documents DACH physical manga commerce.
insert into public.feature_flags (flag_name, enabled, rollout_percentage, target_markets, description)
values (
  'affiliate_links_v1',
  false,
  0,
  array['DE', 'AT', 'CH'],
  'Physical manga print commerce (Thalia primary, Amazon secondary, UWG § 5a Anzeige · Affiliate disclosure)'
)
on conflict (flag_name) do update set
  description = excluded.description
where public.feature_flags.enabled = false;

-- ============================================================
-- 3. RPC: upsert_manga_print_editions_v1 (service_role ONLY)
-- ============================================================

create or replace function public.upsert_manga_print_editions_v1(p_rows jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_upserted integer := 0;
  v_skipped  integer := 0;
  v_item     jsonb;
  v_manga_id integer;
  v_isbn13   text;
  v_title    text;
  v_vol      integer;
  v_year     integer;
  v_fmt      text;
  v_lang     text;
  v_market   text;
  v_source   text;
begin
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception 'INVALID_ROWS' using errcode = 'P0001';
  end if;

  if jsonb_array_length(p_rows) > 500 then
    raise exception 'BATCH_TOO_LARGE' using errcode = 'P0001';
  end if;

  for v_item in select value from jsonb_array_elements(p_rows)
  loop
    v_manga_id := case
      when nullif(trim(coalesce(v_item->>'manga_id', '')), '') ~ '^[1-9][0-9]{0,8}$'
      then (v_item->>'manga_id')::integer
      else null
    end;
    v_isbn13   := regexp_replace(coalesce(v_item->>'isbn13', ''), '[^0-9]', '', 'g');
    v_title    := left(trim(coalesce(v_item->>'edition_title', '')), 300);
    v_vol      := case
      when nullif(trim(coalesce(v_item->>'volume_number', '')), '') ~ '^[1-9][0-9]{0,5}$'
      then (v_item->>'volume_number')::integer
      else null
    end;
    v_year     := case
      when nullif(trim(coalesce(v_item->>'publication_year', '')), '') ~ '^[0-9]{4}$'
      then (v_item->>'publication_year')::integer
      else null
    end;
    v_fmt      := lower(coalesce(nullif(trim(v_item->>'format'), ''), 'paperback'));
    v_lang     := lower(coalesce(nullif(trim(v_item->>'language_code'), ''), 'de'));
    v_market   := upper(coalesce(nullif(trim(v_item->>'market_code'), ''), 'DE'));
    v_source   := lower(coalesce(nullif(trim(v_item->>'source'), ''), 'dnb_sru'));

    if v_manga_id is null
       or v_manga_id <= 0
       or v_isbn13 !~ '^[0-9]{13}$'
       or char_length(v_title) < 1
       or (v_vol is not null and v_vol <= 0)
       or (v_year is not null and (v_year < 1950 or v_year > 2100))
       or v_fmt not in ('paperback', 'hardcover', 'box_set', 'omnibus', 'digital')
       or v_lang !~ '^[a-z]{2}$'
       or v_market !~ '^[A-Z]{2}$'
       or v_source not in ('dnb_sru', 'curated')
       or not exists (select 1 from public.manga m where m.id = v_manga_id)
    then
      v_skipped := v_skipped + 1;
      continue;
    end if;

    insert into public.manga_print_editions (
      manga_id, isbn13, dnb_idn, volume_number, edition_title, publisher,
      language_code, market_code, publication_year, format, source, verified_at, updated_at
    )
    values (
      v_manga_id,
      v_isbn13,
      nullif(left(trim(coalesce(v_item->>'dnb_idn', '')), 64), ''),
      v_vol,
      v_title,
      nullif(left(trim(coalesce(v_item->>'publisher', '')), 120), ''),
      v_lang,
      v_market,
      v_year,
      v_fmt,
      v_source,
      now(),
      now()
    )
    on conflict (manga_id, isbn13) do update set
      dnb_idn          = coalesce(excluded.dnb_idn, public.manga_print_editions.dnb_idn),
      volume_number    = coalesce(excluded.volume_number, public.manga_print_editions.volume_number),
      edition_title    = excluded.edition_title,
      publisher        = coalesce(excluded.publisher, public.manga_print_editions.publisher),
      publication_year = coalesce(excluded.publication_year, public.manga_print_editions.publication_year),
      format           = excluded.format,
      verified_at      = now(),
      updated_at       = now();

    v_upserted := v_upserted + 1;
  end loop;

  return jsonb_build_object(
    'upserted', v_upserted,
    'skipped', v_skipped
  );
end;
$$;

revoke all on function public.upsert_manga_print_editions_v1(jsonb) from public, anon, authenticated;
grant execute on function public.upsert_manga_print_editions_v1(jsonb) to service_role;

-- ============================================================
-- 4. RPC: manga_commerce_links_v1 (authenticated + anon Guest)
-- ============================================================

create or replace function public.manga_commerce_links_v1(
  p_manga_id      integer,
  p_market        text default 'DE',
  p_volume_number integer default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_market       text := upper(trim(coalesce(p_market, 'DE')));
  v_manga        record;
  v_edition      record;
  v_has_edition  boolean := false;
  v_editions_cnt integer := 0;
  v_query_raw    text;
  v_query_enc    text := '';
  v_offers       jsonb := '[]'::jsonb;
  v_merchant     record;
  v_base_url     text;
  v_final_url    text;
  v_ued_enc      text;
  v_is_affiliate boolean;
  v_match_kind   text;
  v_role         text;
  v_bytes        bytea;
  v_idx          integer;
  v_b            integer;
  v_flag_enabled boolean := false;
begin
  if p_manga_id is null or p_manga_id <= 0 then
    raise exception 'INVALID_MEDIA_ID' using errcode = 'P0001';
  end if;

  if v_market not in ('DE', 'AT', 'CH') then
    v_market := 'DE';
  end if;

  select coalesce(enabled, false) into v_flag_enabled
  from public.feature_flags
  where flag_name = 'affiliate_links_v1'
  limit 1;

  select id, title_english, title_romaji, title_native
  into v_manga
  from public.manga
  where id = p_manga_id;

  if not found then
    return jsonb_build_object(
      'manga_id', p_manga_id,
      'market', v_market,
      'flag_enabled', v_flag_enabled,
      'disclosure', jsonb_build_object('de', 'Anzeige · Affiliate', 'en', 'Ad · Affiliate'),
      'editions_count', 0,
      'edition', null,
      'offers', '[]'::jsonb
    );
  end if;

  select count(*) into v_editions_cnt
  from public.manga_print_editions
  where manga_id = p_manga_id
    and language_code = 'de';

  select isbn13, dnb_idn, volume_number, edition_title, publisher, publication_year, format
  into v_edition
  from public.manga_print_editions
  where manga_id = p_manga_id
    and language_code = 'de'
  order by
    case when p_volume_number is not null and volume_number = p_volume_number then 0 else 1 end,
    case when volume_number = 1 then 0 else 1 end,
    volume_number asc nulls last,
    verified_at desc
  limit 1;
  v_has_edition := found;

  v_query_raw := trim(coalesce(nullif(trim(v_manga.title_english), ''), nullif(trim(v_manga.title_romaji), ''), 'Manga')) || ' Manga';
  if p_volume_number is not null and p_volume_number > 0 then
    v_query_raw := v_query_raw || ' Band ' || p_volume_number::text;
  end if;

  -- RFC 3986 UTF-8 percent-encoding for the search query.
  v_bytes := convert_to(v_query_raw, 'UTF8');
  for v_idx in 0 .. octet_length(v_bytes) - 1 loop
    v_b := get_byte(v_bytes, v_idx);
    if (v_b between 48 and 57) or (v_b between 65 and 90) or (v_b between 97 and 122) or v_b in (45, 46, 95, 126) then
      v_query_enc := v_query_enc || chr(v_b);
    elsif v_b = 32 then
      v_query_enc := v_query_enc || '%20';
    else
      v_query_enc := v_query_enc || '%' || upper(lpad(to_hex(v_b), 2, '0'));
    end if;
  end loop;

  for v_merchant in
    select slug, display_name, priority, base_search_url, base_isbn_url,
           affiliate_network, affiliate_tag, awin_merchant_id
    from public.commerce_merchants
    where enabled = true
      and v_market = any(market_codes)
    order by priority asc, slug asc
  loop
    if v_has_edition then
      v_base_url := replace(v_merchant.base_isbn_url, '{isbn}', v_edition.isbn13);
      v_match_kind := 'isbn';
    else
      v_base_url := replace(v_merchant.base_search_url, '{query}', v_query_enc);
      v_match_kind := 'title_search';
    end if;

    v_is_affiliate := false;
    v_final_url := v_base_url;

    if v_merchant.affiliate_network = 'awin'
       and nullif(trim(coalesce(v_merchant.affiliate_tag, '')), '') is not null
       and nullif(trim(coalesce(v_merchant.awin_merchant_id, '')), '') is not null
    then
      -- Percent-encode destination URL for Awin cread.php wrapper.
      v_ued_enc := '';
      v_bytes := convert_to(v_base_url, 'UTF8');
      for v_idx in 0 .. octet_length(v_bytes) - 1 loop
        v_b := get_byte(v_bytes, v_idx);
        if (v_b between 48 and 57) or (v_b between 65 and 90) or (v_b between 97 and 122) or v_b in (45, 46, 95, 126) then
          v_ued_enc := v_ued_enc || chr(v_b);
        else
          v_ued_enc := v_ued_enc || '%' || upper(lpad(to_hex(v_b), 2, '0'));
        end if;
      end loop;
      v_final_url := 'https://www.awin1.com/cread.php?awinmid='
        || trim(v_merchant.awin_merchant_id)
        || '&awinaffid=' || trim(v_merchant.affiliate_tag)
        || '&ued=' || v_ued_enc;
      v_is_affiliate := true;
    elsif v_merchant.affiliate_network = 'amazon_partnernet'
          and nullif(trim(coalesce(v_merchant.affiliate_tag, '')), '') is not null
    then
      v_final_url := v_base_url || '&tag=' || trim(v_merchant.affiliate_tag);
      v_is_affiliate := true;
    end if;

    v_role := case when v_merchant.priority = 1 then 'primary' else 'secondary' end;

    v_offers := v_offers || jsonb_build_array(jsonb_build_object(
      'merchant_slug', v_merchant.slug,
      'display_name', v_merchant.display_name,
      'role', v_role,
      'url', v_final_url,
      'match_kind', v_match_kind,
      'is_affiliate', v_is_affiliate,
      'isbn13', case when v_has_edition then v_edition.isbn13 else null end
    ));
  end loop;

  return jsonb_build_object(
    'manga_id', p_manga_id,
    'market', v_market,
    'flag_enabled', v_flag_enabled,
    'disclosure', jsonb_build_object('de', 'Anzeige · Affiliate', 'en', 'Ad · Affiliate'),
    'editions_count', v_editions_cnt,
    'edition', case
      when v_has_edition then jsonb_build_object(
        'isbn13', v_edition.isbn13,
        'dnb_idn', v_edition.dnb_idn,
        'volume_number', v_edition.volume_number,
        'edition_title', v_edition.edition_title,
        'publisher', v_edition.publisher,
        'publication_year', v_edition.publication_year,
        'format', v_edition.format
      )
      else null
    end,
    'offers', v_offers
  );
end;
$$;

revoke all on function public.manga_commerce_links_v1(integer, text, integer) from public;
grant execute on function public.manga_commerce_links_v1(integer, text, integer) to anon, authenticated, service_role;

commit;
