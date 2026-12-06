-- Harden catalogue_find_title_candidates_v1 (jit=off, 20s timeout, non-empty synonym guard),
-- cap hourly catalogue-intake-compose-anime to 200 titles to stay within Edge CPU limits,
-- advance create:anime cursor past pre-20000 items (0 unlinked >=2024 titles), and schedule
-- hourly catalogue-intake-create-anime (minYear 2024, insert mode, limit 300).

begin;

create or replace function public.catalogue_find_title_candidates_v1(
  p_medium text,
  p_titles text[],
  p_year_min integer default null,
  p_year_max integer default null,
  p_limit integer default 100
)
returns jsonb
language plpgsql
stable
set search_path = public, extensions
set jit = off
set statement_timeout = '20s'
as $$
declare
  _clean text[];
  _lim integer;
  _rows jsonb;
begin
  if p_medium is null or p_medium not in ('anime', 'manga') then
    raise exception 'catalogue_find_title_candidates_v1: medium must be anime or manga' using errcode = '22023';
  end if;
  select coalesce(array_agg(distinct lower(btrim(t))), '{}')
    into _clean
    from unnest(coalesce(p_titles, '{}'::text[])) t
   where btrim(t) <> '';
  if coalesce(array_length(_clean, 1), 0) = 0 then
    return '[]'::jsonb;
  end if;
  _lim := least(greatest(coalesce(p_limit, 100), 1), 250);

  if p_medium = 'anime' then
    select coalesce(jsonb_agg(row_obj), '[]'::jsonb)
      into _rows
      from (
        select jsonb_build_object(
                 'id', a.id,
                 'title_english', a.title_english,
                 'title_romaji', a.title_romaji,
                 'title_native', a.title_native,
                 'title_synonyms', a.title_synonyms,
                 'start_date_year', a.start_date_year,
                 'format', a.format
               ) as row_obj
          from public.anime a
         where (
                 lower(btrim(coalesce(a.title_english, ''))) = any (_clean)
                 or lower(btrim(coalesce(a.title_romaji, ''))) = any (_clean)
                 or lower(btrim(coalesce(a.title_native, ''))) = any (_clean)
                 or (
                   cardinality(coalesce(a.title_synonyms, '{}'::text[])) > 0
                   and exists (
                     select 1
                       from unnest(a.title_synonyms) s
                      where lower(btrim(s)) = any (_clean)
                   )
                 )
               )
           and (p_year_min is null or a.start_date_year is null or a.start_date_year >= p_year_min)
           and (p_year_max is null or a.start_date_year is null or a.start_date_year <= p_year_max)
         order by a.id asc
         limit _lim
      ) sub;
  else
    select coalesce(jsonb_agg(row_obj), '[]'::jsonb)
      into _rows
      from (
        select jsonb_build_object(
                 'id', m.id,
                 'title_english', m.title_english,
                 'title_romaji', m.title_romaji,
                 'title_native', m.title_native,
                 'title_synonyms', m.title_synonyms,
                 'start_date_year', m.start_date_year,
                 'format', m.format,
                 'country_of_origin', m.country_of_origin
               ) as row_obj
          from public.manga m
         where (
                 lower(btrim(coalesce(m.title_english, ''))) = any (_clean)
                 or lower(btrim(coalesce(m.title_romaji, ''))) = any (_clean)
                 or lower(btrim(coalesce(m.title_native, ''))) = any (_clean)
                 or (
                   cardinality(coalesce(m.title_synonyms, '{}'::text[])) > 0
                   and exists (
                     select 1
                       from unnest(m.title_synonyms) s
                      where lower(btrim(s)) = any (_clean)
                   )
                 )
               )
           and (p_year_min is null or m.start_date_year is null or m.start_date_year >= p_year_min)
           and (p_year_max is null or m.start_date_year is null or m.start_date_year <= p_year_max)
         order by m.id asc
         limit _lim
      ) sub;
  end if;

  return _rows;
end;
$$;

revoke all on function public.catalogue_find_title_candidates_v1(text, text[], integer, integer, integer) from public, anon, authenticated;
grant execute on function public.catalogue_find_title_candidates_v1(text, text[], integer, integer, integer) to service_role;

do $$
begin
  if to_regclass('public.import_track_state') is not null then
    update public.import_track_state
       set last_results = jsonb_set(coalesce(last_results, '{}'::jsonb), '{cursor,after}', '"20000"'::jsonb, true),
           updated_at = now()
     where track_key = 'catalogue-intake:create:anime'
       and last_results -> 'cursor' ->> 'mode' = 'insert'
       and last_results -> 'cursor' ->> 'after' is null;
  end if;
end $$;

do $$
declare
  v_template text;
  v_cmd_create_anime text;
  v_cmd_compose_anime text;
  v_pub_re constant text := $re$(?:'|\$[A-Za-z0-9_]*\$)(?:\{\s*"handler"\s*:\s*"publish"\s*,\s*"medium"\s*:\s*"anime"\s*\}|\{\s*"medium"\s*:\s*"anime"\s*,\s*"handler"\s*:\s*"publish"\s*\})(?:'|\$[A-Za-z0-9_]*\$)$re$;
  v_fn_re constant text := $re$jsonb_build_object\(\s*'handler'\s*,\s*'publish'\s*,\s*'medium'\s*,\s*'anime'\s*\)$re$;
begin
  if to_regclass('cron.job') is null then
    return;
  end if;

  select j.command
    into v_template
    from cron.job j
   where j.jobname = 'catalogue-intake-publish-anime'
   limit 1;

  if v_template is null then
    return;
  end if;

  v_cmd_create_anime := regexp_replace(
    v_template,
    v_pub_re,
    '''{"handler":"create","medium":"anime","mode":"insert","minYear":2024,"limit":300}'''
  );
  v_cmd_compose_anime := regexp_replace(
    v_template,
    v_pub_re,
    '''{"handler":"compose","medium":"anime","limit":200}'''
  );

  if v_cmd_create_anime = v_template or v_cmd_compose_anime = v_template then
    v_cmd_create_anime := regexp_replace(
      v_template,
      v_fn_re,
      $r$jsonb_build_object('handler', 'create', 'medium', 'anime', 'mode', 'insert', 'minYear', 2024, 'limit', 300)$r$
    );
    v_cmd_compose_anime := regexp_replace(
      v_template,
      v_fn_re,
      $r$jsonb_build_object('handler', 'compose', 'medium', 'anime', 'limit', 200)$r$
    );
  end if;

  if v_cmd_create_anime is null
     or v_cmd_compose_anime is null
     or v_cmd_create_anime = v_template
     or v_cmd_compose_anime = v_template then
    raise exception 'catalogue-intake-publish-anime command did not match expected publish payload shape';
  end if;

  perform cron.schedule('catalogue-intake-create-anime', '23 * * * *', v_cmd_create_anime);
  perform cron.schedule('catalogue-intake-compose-anime', '55 * * * *', v_cmd_compose_anime);
end $$;

commit;
