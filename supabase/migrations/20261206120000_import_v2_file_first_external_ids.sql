-- Wave 3 Gate L5 (2026-12-06): File-first JSON/CSV external_id resolution in prepare_import_chunk_v2
-- Prepared only (NOT deployed). Apply through authorized deployment path after local PG17 verification.
--
-- Extends `public.prepare_import_chunk_v2` (from 20261201110000_import_v2_matching_and_tags_v1.sql)
-- so file exports (`j.source_kind = 'export'`) without a numeric MAL ID can resolve cleanly:
--   - `kuro:<id>` (e.g. Kuro JSON/CSV export): resolves directly against `public.anime.id`/`public.manga.id`
--     subject to the W4 adult-content guard.
--   - `title:<slug>` (e.g. title-only CSV/JSON export): skips numeric provider lookup and resolves
--     through Step 4 (unambiguous non-adult normalized title + optional release_year fallback).
-- Account imports (`j.source_kind = 'account'`) continue to enforce strict numeric provider IDs.

begin;

create or replace function public.prepare_import_chunk_v2(
  p_job_id uuid,
  p_items jsonb,
  p_exhausted_media jsonb default '{}'
) returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
#variable_conflict use_variable
declare
  uid uuid := auth.uid();
  j public.library_import_jobs%rowtype;
  old public.library_import_items%rowtype;
  it jsonb;
  inc jsonb;
  cur jsonb;
  fields jsonb;
  medium text;
  external text;
  title text;
  med integer;
  found_ref boolean;
  resolved boolean;
  override_med integer;
  fallback_matched boolean := false;
  is_numeric_external boolean := false;
  kuro_id_candidate integer := null;
  manual integer;
  disposition text;
  detail text;
  h text;
  m text;
  complete boolean;
  merged jsonb;
  t_en text;
  t_ro text;
  t_na text;
  norm_titles text[];
  yr integer;
  fmt text;
  candidates integer[];
begin
  if uid is null then raise exception 'UNAUTHENTICATED'; end if;
  perform pg_advisory_xact_lock(hashtextextended('kuro.library.account:' || uid::text, 0));
  select * into j from public.library_import_jobs where id = p_job_id and user_id = uid for update;
  if not found then raise exception 'NOT_AUTHORIZED'; end if;
  if j.contract_version <> 2 then raise exception 'CONTRACT_VERSION_MISMATCH'; end if;
  if j.phase not in ('preparing','reviewing') then raise exception 'JOB_NOT_PREPARING'; end if;
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) > 100
     or jsonb_typeof(p_exhausted_media) is distinct from 'object' then
    raise exception 'INVALID_PAYLOAD';
  end if;
  if exists(select 1 from jsonb_each(p_exhausted_media) e where not(j.selection->'media' ? e.key) or jsonb_typeof(e.value) <> 'boolean') then
    raise exception 'INVALID_COVERAGE';
  end if;

  for it in select value from jsonb_array_elements(p_items) loop
    medium := lower(it->>'medium');
    external := it->>'external_id';
    manual := null;
    if jsonb_typeof(it) <> 'object' or medium is null or not(j.selection->'media' ? medium)
       or external is null or length(external) > 100 then
      raise exception 'INVALID_ITEM';
    end if;
    if it->>'resolved_media_id' is not null then
      if jsonb_typeof(it->'resolved_media_id') <> 'number' or (it->>'resolved_media_id') !~ '^[1-9][0-9]{0,9}$'
         or (it->>'resolved_media_id')::numeric > 2147483647 then
        raise exception 'INVALID_MAPPING';
      end if;
      manual := (it->>'resolved_media_id')::integer;
    end if;

    title := left(coalesce(nullif(it->>'title',''), case medium when 'anime' then 'Anime ' else 'Manga ' end || external), 500);
    med := null; cur := null; resolved := false; found_ref := false; override_med := null; fallback_matched := false;
    is_numeric_external := false; kuro_id_candidate := null;
    detail := null; fields := '[]'; disposition := null;

    begin
      if jsonb_typeof(it->'external_id') <> 'string' then
        raise exception 'INVALID_EXTERNAL_ID';
      end if;

      if external ~ '^[0-9]{1,10}$' and external::numeric <= 2147483647 and external::numeric >= 1 then
        is_numeric_external := true;
      elsif j.source_kind = 'export'
            and external ~ '^kuro:[1-9][0-9]{0,9}$'
            and substring(external from 6)::numeric <= 2147483647 then
        kuro_id_candidate := substring(external from 6)::integer;
      elsif j.source_kind = 'export' and external ~ '^title:.+' then
        -- Title-derived export identity (JSON/CSV row without MAL or Kuro ID): resolves via Step 4.
        null;
      else
        raise exception 'INVALID_EXTERNAL_ID';
      end if;

      inc := public._import_v2_values(it->'values', medium);
      if not(inc ? 'status') then raise exception 'MISSING_STATUS'; end if;
    exception when others then
      disposition := 'invalid';
      detail := case sqlerrm
        when 'INVALID_EXTERNAL_ID' then 'Invalid provider ID'
        when 'INVALID_STATUS' then 'Unsupported status'
        else 'Invalid source values'
      end;
      inc := jsonb_build_object('unavailable_fields', '[]'::jsonb);
    end;

    h := encode(digest(inc::text, 'sha256'), 'hex');
    select * into old from public.library_import_items lii
    where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external for update;

    if found then
      if old.terminal or old.decision_hash is not null then
        if old.request_hash <> h or manual is not null then raise exception 'SOURCE_ALREADY_DECIDED'; end if;
        continue;
      end if;
      if exists(select 1 from jsonb_each(old.incoming - 'custom_lists' - 'unavailable_fields' - 'tags') x
                where inc ? x.key and (inc->x.key) is distinct from x.value) then
        update public.library_import_items lii
        set disposition = 'source_changed', detail = 'Contradictory values across source appearances', changed_fields = '[]'
        where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;
        continue;
      end if;
      if old.disposition = 'source_changed' then continue; end if;

      inc := old.incoming || inc;
      select coalesce(jsonb_agg(x order by x), '[]') into merged
      from (
        select distinct value x
        from jsonb_array_elements_text(coalesce(old.incoming->'unavailable_fields', '[]') || coalesce(inc->'unavailable_fields', '[]'))
        where not(inc ? value)
      ) q;
      inc := inc || jsonb_build_object('unavailable_fields', merged);

      if old.incoming ? 'custom_lists' or inc ? 'custom_lists' then
        select coalesce(jsonb_agg(x order by x), '[]') into merged
        from (select distinct value x from jsonb_array_elements_text(coalesce(old.incoming->'custom_lists','[]') || coalesce(inc->'custom_lists','[]'))) q;
        inc := inc || jsonb_build_object('custom_lists', merged);
      end if;

      if old.incoming ? 'tags' or inc ? 'tags' then
        with cand as (
          select distinct on (lower(tag collate "und-x-icu"))
                 tag, lower(tag collate "und-x-icu") as tag_key, ord
          from (
            select normalize(btrim(val, E' \t\r\n'), NFC) as tag, ord
            from jsonb_array_elements_text(coalesce(old.incoming->'tags','[]') || coalesce(inc->'tags','[]')) with ordinality as u(val, ord)
          ) s
          where char_length(tag) between 1 and 24
          order by lower(tag collate "und-x-icu"), ord
        ),
        bounded as (select tag, tag_key from cand order by ord limit 10)
        select coalesce(jsonb_agg(tag order by tag_key), '[]') into merged from bounded;
        inc := inc || jsonb_build_object('tags', merged);
      end if;

      h := encode(digest(inc::text, 'sha256'), 'hex');
      if j.phase = 'reviewing' and inc is distinct from old.incoming then
        update public.library_import_items lii
        set disposition = 'source_changed', detail = 'Source values changed after review became ready', changed_fields = '[]'
        where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;
        continue;
      end if;

      if old.media_id is not null and (manual is null or (old.manual_resolved and manual = old.media_id)) and inc->>'unit_id' is not null
         and not exists(select 1 from public.catalogue_units u
                        where u.id = (inc->>'unit_id')::uuid and u.medium = medium
                          and (case medium when 'anime' then u.anime_id else u.manga_id end) = old.media_id
                          and (not(inc ? 'progress_label') or u.label = inc->>'progress_label')) then
        update public.library_import_items lii
        set incoming = inc, request_hash = h, disposition = 'invalid',
            detail = 'Source unit does not belong to the matched title or label', changed_fields = '[]'
        where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;
        continue;
      end if;

      if manual is not null and old.manual_resolved and old.media_id = manual then
        update public.library_import_items lii
        set incoming = inc, request_hash = h,
            changed_fields = case when old.current_values is null then old.changed_fields
                                  else public._import_v2_changed(old.current_values, inc, medium) end
        where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;
        continue;
      end if;

      if manual is null then
        update public.library_import_items lii
        set incoming = inc, request_hash = h,
            changed_fields = case when lii.current_values is not null then public._import_v2_changed(lii.current_values, inc, medium)
                                  else lii.changed_fields end,
            disposition = case when lii.current_values is not null then
                            case when jsonb_array_length(public._import_v2_changed(lii.current_values, inc, medium)) = 0
                                 then 'existing' else 'changes' end
                            else lii.disposition end
        where lii.job_id = j.id and lii.provider = j.provider and lii.medium = medium and lii.external_id = external;
        continue;
      end if;
    elsif coalesce((j.exhausted_media->>medium)::boolean, false) then
      raise exception 'SOURCE_ALREADY_EXHAUSTED';
    end if;

    if disposition is null then
      -- 1. Acting user's saved manual override (only applied directly when not actively overriding with manual)
      if manual is null then
        select o.media_id into override_med
        from public.user_import_match_overrides o
        where o.user_id = uid and o.provider = j.provider and o.medium = medium and o.external_id = external;
        if override_med is not null then
          if (medium = 'anime' and exists(select 1 from public.anime a where a.id = override_med
                                          and a.is_adult is not true and not(coalesce(a.genres, array[]::text[]) @> array['Hentai']::text[])))
             or (medium = 'manga' and exists(select 1 from public.manga g where g.id = override_med
                                          and g.is_adult is not true and not(coalesce(g.genres, array[]::text[]) @> array['Hentai']::text[]))) then
            med := override_med;
            found_ref := true;
            resolved := true;
          end if;
        end if;
      end if;

      -- 2. Catalogue provider_entry_refs (numeric provider IDs only)
      if not found_ref and is_numeric_external then
        select case when per.unresolved then null when medium = 'anime' then per.anime_id else per.manga_id end,
               not per.unresolved
        into med, resolved
        from public.provider_entry_refs per
        where per.provider = j.provider and per.medium = medium and per.external_id = external;
        found_ref := found;
      end if;

      -- 3. Direct Kuro ID (export `kuro:<id>`) or unique external ID in anime/manga table
      if not found_ref then
        if kuro_id_candidate is not null then
          if medium = 'anime' then
            select a.id into med from public.anime a where a.id = kuro_id_candidate;
          else
            select g.id into med from public.manga g where g.id = kuro_id_candidate;
          end if;
          resolved := med is not null;
        elsif is_numeric_external then
          if medium = 'anime' then
            if j.provider = 'anilist' then
              select min(a.id) into med from public.anime a where a.anilist_id = external::integer having count(*) = 1;
            else
              select min(a.id) into med from public.anime a where a.mal_id = external::integer having count(*) = 1;
            end if;
          else
            if j.provider = 'anilist' then
              select min(g.id) into med from public.manga g where g.anilist_id = external::integer having count(*) = 1;
            else
              select min(g.id) into med from public.manga g where g.mal_id = external::integer having count(*) = 1;
            end if;
          end if;
          resolved := med is not null;
        end if;
      end if;

      -- 4. Unambiguous normalized title + optional release_year fallback (non-adult titles only)
      if not found_ref and med is null and manual is null then
        t_en := public._import_v2_norm_title(it->>'title');
        t_ro := public._import_v2_norm_title(it->>'title_romaji');
        t_na := public._import_v2_norm_title(it->>'title_native');
        select array_remove(array[t_en, t_ro, t_na], null) into norm_titles;
        yr := case when (it->>'release_year') ~ '^[0-9]{4}$' then (it->>'release_year')::integer else null end;
        fmt := nullif(upper(btrim(coalesce(it->>'media_format', ''))), '');
        candidates := null;
        if coalesce(array_length(norm_titles, 1), 0) > 0 then
          if medium = 'anime' then
            select array_agg(a.id) into candidates
            from public.anime a
            where a.is_adult is not true
              and not (coalesce(a.genres, array[]::text[]) @> array['Hentai']::text[])
              and (yr is null or coalesce(a.season_year, a.start_date_year) = yr)
              and (public._import_v2_norm_title(a.title_english) = any(norm_titles)
                or public._import_v2_norm_title(a.title_romaji) = any(norm_titles)
                or public._import_v2_norm_title(a.title_native) = any(norm_titles));
            if coalesce(array_length(candidates, 1), 0) > 1 and fmt is not null then
              select array_agg(a.id) into candidates
              from public.anime a
              where a.id = any(candidates) and upper(coalesce(a.format, '')) = fmt;
            end if;
          else
            select array_agg(g.id) into candidates
            from public.manga g
            where g.is_adult is not true
              and not (coalesce(g.genres, array[]::text[]) @> array['Hentai']::text[])
              and (yr is null or g.start_date_year = yr)
              and (public._import_v2_norm_title(g.title_english) = any(norm_titles)
                or public._import_v2_norm_title(g.title_romaji) = any(norm_titles)
                or public._import_v2_norm_title(g.title_native) = any(norm_titles));
            if coalesce(array_length(candidates, 1), 0) > 1 and fmt is not null then
              select array_agg(g.id) into candidates
              from public.manga g
              where g.id = any(candidates) and upper(coalesce(g.format, '')) = fmt;
            end if;
          end if;
          if coalesce(array_length(candidates, 1), 0) = 1 then
            med := candidates[1];
            resolved := true;
            fallback_matched := true;
          end if;
        end if;
      end if;

      -- Preserve W4 adult-guard semantics: automatic match onto 18+ row never resolves identity
      if resolved and med is not null and (
        (medium = 'anime' and exists(select 1 from public.anime a where a.id = med and (a.is_adult is true or a.genres @> array['Hentai']::text[])))
        or (medium = 'manga' and exists(select 1 from public.manga g where g.id = med and (g.is_adult is true or g.genres @> array['Hentai']::text[])))
      ) then
        resolved := false;
      end if;

      if manual is not null then
        if resolved or old.identity_resolved then raise exception 'MAPPING_ALREADY_RESOLVED'; end if;
        if (medium = 'anime' and not exists(select 1 from public.anime a where a.id = manual))
           or (medium = 'manga' and not exists(select 1 from public.manga g where g.id = manual)) then
          raise exception 'INVALID_MAPPING';
        end if;
        med := manual;
      end if;

      if med is null then
        disposition := 'unmatched';
        detail := 'Catalogue identity requires review';
      else
        if inc->>'unit_id' is not null
           and not exists(select 1 from public.catalogue_units u
                          where u.id = (inc->>'unit_id')::uuid and u.medium = medium
                            and (case medium when 'anime' then u.anime_id else u.manga_id end) = med
                            and (not(inc ? 'progress_label') or u.label = inc->>'progress_label')) then
          disposition := 'invalid';
          detail := 'Source unit does not belong to the matched title';
        else
          cur := public._import_v2_row(uid::text, medium, med);
          fields := case when cur is null then '[]'::jsonb else public._import_v2_changed(cur, inc, medium) end;
          disposition := case when cur is null then 'new' when jsonb_array_length(fields) = 0 then 'existing' else 'changes' end;
          if medium = 'anime' then
            select left(coalesce(a.title_english, a.title_romaji, a.title_native, title), 500) into title from public.anime a where a.id = med;
          else
            select left(coalesce(g.title_english, g.title_romaji, g.title_native, title), 500) into title from public.manga g where g.id = med;
          end if;
        end if;
      end if;
    elsif manual is not null then
      raise exception 'INVALID_MAPPING';
    end if;

    insert into public.library_import_items(
      job_id, provider, external_id, medium, disposition, request_hash, detail, media_id, title,
      incoming, current_values, changed_fields, expected_revision, expected_lifecycle,
      identity_resolved, manual_resolved, baseline_tombstones
    )
    values(
      j.id, j.provider, external, medium, disposition, h, detail, med, title,
      inc, cur, fields, (cur->>'server_revision')::bigint, (cur->>'lifecycle_id')::uuid,
      resolved and override_med is null and not fallback_matched, manual is not null, public._import_v2_tombstones(uid::text, medium, med)
    )
    on conflict on constraint library_import_items_pkey do update set
      disposition = excluded.disposition,
      request_hash = excluded.request_hash,
      detail = excluded.detail,
      media_id = excluded.media_id,
      title = excluded.title,
      incoming = excluded.incoming,
      current_values = excluded.current_values,
      changed_fields = excluded.changed_fields,
      expected_revision = excluded.expected_revision,
      expected_lifecycle = excluded.expected_lifecycle,
      identity_resolved = excluded.identity_resolved,
      manual_resolved = excluded.manual_resolved,
      baseline_tombstones = excluded.baseline_tombstones;

    -- Save user manual match AFTER trigger check passes so adult refusals write nothing here
    if manual is not null and disposition in ('new','existing','changes') and med is not null then
      insert into public.user_import_match_overrides(user_id, provider, medium, external_id, media_id)
      values (uid, j.provider, medium, external, med)
      on conflict on constraint user_import_match_overrides_uniq do update
      set media_id = excluded.media_id, updated_at = now();
    end if;
  end loop;

  foreach m in array array['anime','manga'] loop
    if coalesce((p_exhausted_media->>m)::boolean, false) then
      j.exhausted_media := j.exhausted_media || jsonb_build_object(m, true);
    end if;
  end loop;
  complete := not exists(
    select 1 from jsonb_array_elements_text(j.selection->'media') s(medium)
    where not coalesce((j.exhausted_media->>s.medium)::boolean, false)
  );
  update public.library_import_jobs
  set exhausted_media = j.exhausted_media,
      counters = public._import_v2_counts(j.id),
      phase = case when complete then 'reviewing' else 'preparing' end,
      updated_at = clock_timestamp()
  where id = j.id;
  return public._import_v2_outcome(j.id);
end;
$$;

revoke all on function public.prepare_import_chunk_v2(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.prepare_import_chunk_v2(uuid, jsonb, jsonb) to authenticated;

commit;
