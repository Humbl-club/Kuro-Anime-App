import { assert, assertEquals } from "jsr:@std/assert@1";
import {
  type AnimeMetadataSeed,
  extractWikidataTmdbCandidates,
  mapAllCountriesStreamingOptionsToRows,
  mapStreamingOptionsToRows,
  MOTN_SOURCE_NAME,
  type MotnShow,
  normalizeMotnLanguage,
  type ProviderAvailabilityUpsertRow,
  selectBestMotnMatch,
} from "./motn.ts";
import {
  type ClaimedCountryJob,
  type CompleteCountryJobParams,
  handleProviderAvailabilitySync,
  type ProviderSyncRepository,
  type SourceMapRow,
  type TopAnimeCandidate,
} from "./run.ts";

function makeReq(
  body: unknown = {},
  opts: { method?: string; headers?: Record<string, string> } = {},
): Request {
  return new Request("https://example.invalid/functions/v1/provider-availability-sync", {
    method: opts.method ?? "POST",
    headers: {
      "Content-Type": "application/json",
      "x-import-secret": "test-sync-secret",
      ...(opts.headers ?? {}),
    },
    body: opts.method && opts.method !== "POST" ? undefined : JSON.stringify(body),
  });
}

class FakeRepo implements ProviderSyncRepository {
  activeSlugs = new Set([
    "crunchyroll",
    "netflix",
    "amazon",
    "disney",
    "apple",
    "hulu",
    "max",
    "hidive",
    "youtube",
  ]);
  jobs: ClaimedCountryJob[] = [];
  seeds = new Map<number, AnimeMetadataSeed>();
  sourceMaps = new Map<string, string>();
  wikidataPayloads = new Map<number, unknown>();
  topCandidates: TopAnimeCandidate[] = [];
  siblingFreshRows = new Map<string, ProviderAvailabilityUpsertRow[]>();
  existingRows: Array<{
    id: number;
    media_type: string;
    media_id: number;
    country_code: string;
    provider_slug: string;
    availability_type: string;
    source_name: string;
  }> = [];

  claimCalls = 0;
  completions: CompleteCountryJobParams[] = [];
  savedSourceMaps: SourceMapRow[] = [];
  upsertedBatches: ProviderAvailabilityUpsertRow[][] = [];
  deletedCalls: Array<{ mediaId: number; countryCode: string; staleKeys: string[] }> = [];
  deletedGlobalCalls: Array<{ mediaId: number; staleKeys: string[] }> = [];

  loadActiveServiceSlugs(): Promise<Set<string>> {
    return Promise.resolve(this.activeSlugs);
  }

  claimJobs(_workerId: string, limit: number, _leaseSeconds: number): Promise<ClaimedCountryJob[]> {
    this.claimCalls += 1;
    return Promise.resolve(this.jobs.slice(0, limit));
  }

  completeJob(params: CompleteCountryJobParams): Promise<{ success: boolean; reason?: string }> {
    this.completions.push(params);
    return Promise.resolve({ success: true });
  }

  loadAnimeSeed(mediaId: number): Promise<AnimeMetadataSeed | null> {
    return Promise.resolve(this.seeds.get(mediaId) ?? null);
  }

  loadCachedSourceId(mediaType: string, mediaId: number): Promise<string | null> {
    return Promise.resolve(this.sourceMaps.get(`${mediaType}:${mediaId}`) ?? null);
  }

  loadWikidataPayload(mediaId: number): Promise<unknown | null> {
    return Promise.resolve(this.wikidataPayloads.get(mediaId) ?? null);
  }

  loadTopAnimeCandidates(params: {
    limit: number;
    requireWikidataId: boolean;
    staleDays: number;
  }): Promise<TopAnimeCandidate[]> {
    const filtered = params.requireWikidataId
      ? this.topCandidates.filter((c) => c.tmdbCandidates.length > 0)
      : this.topCandidates;
    return Promise.resolve(filtered.slice(0, params.limit));
  }

  loadAnimeCandidatesByIds(mediaIds: number[]): Promise<TopAnimeCandidate[]> {
    return Promise.resolve(this.topCandidates.filter((c) => mediaIds.includes(c.seed.id)));
  }

  loadFreshAvailabilityBySourceMediaId(
    sourceMediaId: string,
    _staleDays: number,
  ): Promise<ProviderAvailabilityUpsertRow[] | null> {
    return Promise.resolve(this.siblingFreshRows.get(sourceMediaId) ?? null);
  }

  saveSourceMap(row: SourceMapRow): Promise<void> {
    this.savedSourceMaps.push(row);
    if (row.status === "active") {
      this.sourceMaps.set(`${row.media_type}:${row.media_id}`, row.source_media_id);
    }
    return Promise.resolve();
  }

  replaceCountryAvailability(
    mediaType: "ANIME" | "MANGA",
    mediaId: number,
    countryCode: string,
    rows: ProviderAvailabilityUpsertRow[],
  ): Promise<{ upserted: number; deleted: number }> {
    if (rows.length > 0) this.upsertedBatches.push(rows);
    const freshKeys = new Set(rows.map((r) => `${r.provider_slug}::${r.availability_type}`));
    const stale = this.existingRows.filter((r) =>
      r.media_type === mediaType &&
      r.media_id === mediaId &&
      r.country_code === countryCode &&
      r.source_name === MOTN_SOURCE_NAME &&
      !freshKeys.has(`${r.provider_slug}::${r.availability_type}`)
    );
    const deletedKeys = stale.map((r) => `${r.provider_slug}::${r.availability_type}`);
    if (deletedKeys.length > 0) {
      this.deletedCalls.push({ mediaId, countryCode, staleKeys: deletedKeys });
    }
    return Promise.resolve({ upserted: rows.length, deleted: deletedKeys.length });
  }

  replaceAllCountriesAvailability(
    mediaType: "ANIME" | "MANGA",
    mediaId: number,
    rows: ProviderAvailabilityUpsertRow[],
  ): Promise<{ upserted: number; deleted: number }> {
    if (rows.length > 0) this.upsertedBatches.push(rows);
    const freshKeys = new Set(rows.map((r) => `${r.country_code}::${r.provider_slug}::${r.availability_type}`));
    const stale = this.existingRows.filter((r) =>
      r.media_type === mediaType &&
      r.media_id === mediaId &&
      r.source_name === MOTN_SOURCE_NAME &&
      !freshKeys.has(`${r.country_code}::${r.provider_slug}::${r.availability_type}`)
    );
    const deletedKeys = stale.map((r) => `${r.country_code}::${r.provider_slug}::${r.availability_type}`);
    if (deletedKeys.length > 0) {
      this.deletedGlobalCalls.push({ mediaId, staleKeys: deletedKeys });
    }
    return Promise.resolve({ upserted: rows.length, deleted: deletedKeys.length });
  }
}

Deno.test("auth and config checks reject unauthorized calls and missing secrets fail-closed before claiming jobs", async () => {
  const repo = new FakeRepo();

  const resGet = await handleProviderAvailabilitySync(makeReq({}, { method: "GET" }), {
    syncSecret: "test-sync-secret",
    apiKey: "test-rapidapi-key",
    repo,
  });
  assertEquals(resGet.status, 405);

  const resNoSecret = await handleProviderAvailabilitySync(makeReq({}), {
    syncSecret: null,
    apiKey: "test-rapidapi-key",
    repo,
  });
  assertEquals(resNoSecret.status, 500);

  const resBadAuth = await handleProviderAvailabilitySync(
    makeReq({}, { headers: { "x-import-secret": "wrong" } }),
    { syncSecret: "test-sync-secret", apiKey: "test-rapidapi-key", repo },
  );
  assertEquals(resBadAuth.status, 401);

  const resNoApiKey = await handleProviderAvailabilitySync(makeReq({}), {
    syncSecret: "test-sync-secret",
    apiKey: null,
    repo,
  });
  assertEquals(resNoApiKey.status, 503);
  assertEquals(repo.claimCalls, 0);

  const resBearer = await handleProviderAvailabilitySync(
    new Request("https://example.invalid/functions/v1/provider-availability-sync", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "Authorization": "Bearer test-sync-secret",
      },
      body: "{}",
    }),
    { syncSecret: "test-sync-secret", apiKey: "test-rapidapi-key", repo },
  );
  assertEquals(resBearer.status, 200);
  assertEquals(repo.claimCalls, 1);
});

Deno.test("normalizeMotnLanguage maps extended ISO 639-2/B/T and ISO 639-1 codes cleanly", () => {
  assertEquals(normalizeMotnLanguage("jpn"), "ja");
  assertEquals(normalizeMotnLanguage("deu"), "de");
  assertEquals(normalizeMotnLanguage("ger"), "de");
  assertEquals(normalizeMotnLanguage("eng"), "en");
  assertEquals(normalizeMotnLanguage("zho"), "zh");
  assertEquals(normalizeMotnLanguage("de-DE"), "de");
  assertEquals(normalizeMotnLanguage("ja"), "ja");
  assertEquals(normalizeMotnLanguage("msa"), "ms");
  assertEquals(normalizeMotnLanguage("tam"), "ta");
  assertEquals(normalizeMotnLanguage("tel"), "te");
  assertEquals(normalizeMotnLanguage("hrv"), "hr");
  assertEquals(normalizeMotnLanguage("slk"), "sk");
  assertEquals(normalizeMotnLanguage("invalid-long"), null);
  assertEquals(normalizeMotnLanguage(null), null);
});

Deno.test("mapStreamingOptionsToRows prioritizes service.id for Prime addon, deduplicates, and enforces HTTPS", () => {
  const active = new Set(["crunchyroll", "netflix", "amazon", "max"]);
  const show: MotnShow = {
    id: "tv/209867",
    showType: "series",
    title: "Frieren: Beyond Journey's End",
    streamingOptions: {
      de: [
        {
          service: { id: "prime", name: "Prime Video" },
          addon: { id: "crunchyrollde", name: "Crunchyroll" },
          type: "addon",
          link: "https://www.amazon.de/gp/video/detail/frieren",
          audios: [{ language: "jpn" }, { language: "deu" }],
          subtitles: [{ locale: { language: "deu" } }, { locale: { language: "eng" } }],
        },
        {
          service: { id: "crunchyroll", name: "Crunchyroll" },
          type: "subscription",
          link: "https://www.crunchyroll.com/series/GG5H5XQX4",
          audios: [{ language: "deu" }, { language: "jpn" }],
          subtitles: [{ locale: { language: "deu" } }],
        },
        {
          service: { id: "hbo", name: "Max" },
          type: "subscription",
          link: "https://play.max.com/show/frieren",
          audios: [{ language: "eng" }],
          subtitles: [{ locale: { language: "de" } }],
        },
        {
          service: { id: "prime", name: "Prime Video" },
          type: "buy",
          link: "https://www.amazon.de/buy-1",
          audios: [{ language: "jpn" }],
          subtitles: [{ locale: { language: "deu" } }],
        },
        {
          service: { id: "amazon", name: "Prime Video" },
          type: "buy",
          link: "https://www.amazon.de/buy-2",
          audios: [{ language: "deu" }],
          subtitles: [{ locale: { language: "eng" } }],
        },
        {
          service: { id: "adn", name: "ADN" },
          type: "subscription",
          link: "https://animationdigitalnetwork.com/video/frieren",
        },
        {
          service: { id: "netflix", name: "Netflix" },
          type: "subscription",
          link: "http://insecure.netflix.com/watch/123",
        },
      ],
    },
  };

  const rows = mapStreamingOptionsToRows({
    mediaType: "ANIME",
    mediaId: 100,
    countryCode: "DE",
    show,
    activeSlugs: active,
    seenAtIso: "2026-12-02T20:00:00.000Z",
  });

  assertEquals(rows.length, 4);
  const primeAddon = rows.find((r) => r.provider_slug === "amazon" && r.availability_type === "addon");
  assert(primeAddon);
  assertEquals(primeAddon.web_url, "https://www.amazon.de/gp/video/detail/frieren");
  assertEquals(primeAddon.audio_langs, ["de", "ja"]);
  assertEquals(primeAddon.subtitle_langs, ["de", "en"]);

  const crDirect = rows.find((r) => r.provider_slug === "crunchyroll" && r.availability_type === "subscription");
  assert(crDirect);
  assertEquals(crDirect.web_url, "https://www.crunchyroll.com/series/GG5H5XQX4");
  assertEquals(crDirect.source_name, MOTN_SOURCE_NAME);

  const maxSub = rows.find((r) => r.provider_slug === "max");
  assert(maxSub);

  const amznBuy = rows.find((r) => r.provider_slug === "amazon" && r.availability_type === "buy");
  assert(amznBuy);
  assertEquals(amznBuy.audio_langs, ["de", "ja"]);
  assertEquals(amznBuy.subtitle_langs, ["de", "en"]);
});

Deno.test("mapAllCountriesStreamingOptionsToRows maps multi-country streamingOptions in one pass", () => {
  const active = new Set(["crunchyroll", "netflix", "disney"]);
  const mapped = mapAllCountriesStreamingOptionsToRows({
    mediaType: "ANIME",
    mediaId: 42,
    activeSlugs: active,
    seenAtIso: "2026-12-02T20:00:00.000Z",
    show: {
      id: "tv/209867",
      streamingOptions: {
        de: [{ service: { id: "crunchyroll" }, type: "subscription", link: "https://www.crunchyroll.com/de/1", audios: [{ language: "deu" }] }],
        at: [{ service: { id: "crunchyroll" }, type: "subscription", link: "https://www.crunchyroll.com/at/1", audios: [{ language: "deu" }] }],
        us: [{ service: { id: "netflix" }, type: "subscription", link: "https://www.netflix.com/title/1", audios: [{ language: "eng" }] }],
        jp: [{ service: { id: "disney" }, type: "subscription", link: "https://www.disneyplus.com/1", audios: [{ language: "jpn" }] }],
        zz_invalid: [{ service: { id: "crunchyroll" }, type: "subscription", link: "https://www.crunchyroll.com/x" }],
      },
    },
  });

  assertEquals(mapped.countries, ["AT", "DE", "JP", "US"]);
  assertEquals(mapped.rows.length, 4);
});

Deno.test("Tier 1 queue mode fetches globally in 1 call (no country param), writes DE/AT/US/JP rows, prunes stale, completes 30d", async () => {
  const repo = new FakeRepo();
  repo.jobs = [{
    id: 1,
    media_type: "ANIME",
    media_id: 42,
    country_code: "DE",
    source_name: "licensed_provider",
    request_reason: "detail_open",
    retry_count: 0,
  }];
  repo.sourceMaps.set("ANIME:42", "tv/209867");
  repo.existingRows.push({
    id: 501,
    media_type: "ANIME",
    media_id: 42,
    country_code: "FR",
    provider_slug: "netflix",
    availability_type: "subscription",
    source_name: MOTN_SOURCE_NAME,
  });

  const fetchedUrls: string[] = [];
  const res = await handleProviderAvailabilitySync(makeReq({}), {
    syncSecret: "test-sync-secret",
    apiKey: "rapidapi-secret-value",
    repo,
    now: () => 1_764_705_600_000,
    randomId: () => "run-1",
    fetchImpl: (input, init) => {
      fetchedUrls.push(String(input));
      const headers = new Headers(init?.headers);
      assertEquals(headers.get("X-RapidAPI-Key"), "rapidapi-secret-value");
      assertEquals(headers.get("X-RapidAPI-Host"), "streaming-availability.p.rapidapi.com");
      return Promise.resolve(
        new Response(
          JSON.stringify({
            id: "tv/209867",
            showType: "series",
            title: "Frieren: Beyond Journey's End",
            streamingOptions: {
              de: [{
                service: { id: "crunchyroll" },
                type: "subscription",
                link: "https://www.crunchyroll.com/series/GG5H5XQX4",
                audios: [{ language: "jpn" }, { language: "deu" }],
                subtitles: [{ locale: { language: "deu" } }],
              }],
              at: [{
                service: { id: "crunchyroll" },
                type: "subscription",
                link: "https://www.crunchyroll.com/series/GG5H5XQX4",
                audios: [{ language: "jpn" }, { language: "deu" }],
                subtitles: [{ locale: { language: "deu" } }],
              }],
              us: [{
                service: { id: "crunchyroll" },
                type: "subscription",
                link: "https://www.crunchyroll.com/series/GG5H5XQX4",
                audios: [{ language: "eng" }],
                subtitles: [{ locale: { language: "eng" } }],
              }],
              jp: [{
                service: { id: "disney" },
                type: "subscription",
                link: "https://www.disneyplus.com/series/1",
                audios: [{ language: "jpn" }],
                subtitles: [{ locale: { language: "jpn" } }],
              }],
            },
          }),
          {
            status: 200,
            headers: {
              "x-ratelimit-api-request-limit": "1000",
              "x-ratelimit-api-request-remaining": "990",
            },
          },
        ),
      );
    },
  });

  const body = await res.json();
  assertEquals(res.status, 200);
  assertEquals(body.apiCalls, 1);
  assertEquals(body.ok, 1);
  assertEquals(body.rowsUpserted, 4);
  assertEquals(body.rowsDeleted, 1);
  assertEquals(body.countriesCovered, ["AT", "DE", "JP", "US"]);
  assertEquals(body.quotaLimit, 1000);
  assertEquals(body.quotaRemaining, 990);
  assertEquals(fetchedUrls, [
    "https://streaming-availability.p.rapidapi.com/shows/tv/209867?series_granularity=show",
  ]);
  assertEquals(repo.deletedGlobalCalls[0].staleKeys, ["FR::netflix::subscription"]);
  assertEquals(repo.completions[0].status, "ok");
  assertEquals(repo.completions[0].nextRefreshDays, 30);
});

Deno.test("mode top_anime deduplicates two seasons sharing tv/1429 into 1 API call and counts reusedFromCache", async () => {
  const repo = new FakeRepo();
  repo.topCandidates = [
    {
      seed: { id: 16498, title_english: "Attack on Titan", format: "TV", season_year: 2013 },
      tmdbCandidates: ["tv/1429"],
    },
    {
      seed: { id: 20958, title_english: "Attack on Titan Season 2", format: "TV", season_year: 2017 },
      tmdbCandidates: ["tv/1429"],
    },
  ];

  const fetchedUrls: string[] = [];
  const res = await handleProviderAvailabilitySync(
    makeReq({ mode: "top_anime", limit: 10, maxApiCalls: 10, minQuotaRemaining: 50 }),
    {
      syncSecret: "test-sync-secret",
      apiKey: "test-key",
      repo,
      now: () => 1_764_705_600_000,
      fetchImpl: (input) => {
        fetchedUrls.push(String(input));
        return Promise.resolve(
          new Response(
            JSON.stringify({
              id: "1429",
              tmdbId: "tv/1429",
              showType: "series",
              title: "Attack on Titan",
              streamingOptions: {
                de: [{
                  service: { id: "crunchyroll" },
                  type: "subscription",
                  link: "https://www.crunchyroll.com/series/aot",
                  audios: [{ language: "deu" }, { language: "jpn" }],
                  subtitles: [{ locale: { language: "deu" } }],
                }],
                us: [{
                  service: { id: "hulu" },
                  type: "subscription",
                  link: "https://www.hulu.com/series/aot",
                  audios: [{ language: "eng" }],
                  subtitles: [{ locale: { language: "eng" } }],
                }],
              },
            }),
            {
              status: 200,
              headers: {
                "x-ratelimit-api-request-limit": "1000",
                "x-ratelimit-api-request-remaining": "950",
              },
            },
          ),
        );
      },
    },
  );

  const body = await res.json();
  assertEquals(res.status, 200);
  assertEquals(body.mode, "top_anime");
  assertEquals(body.ok, 2);
  assertEquals(body.apiCalls, 1);
  assertEquals(body.reusedFromCache, 1);
  assertEquals(body.rowsUpserted, 4);
  assertEquals(body.countriesCovered, ["DE", "US"]);
  assertEquals(fetchedUrls.length, 1);
  assertEquals(repo.topCandidates.length, 2);
});

Deno.test("quota_floor stops batch cleanly and releases remaining jobs when quota remaining hits floor", async () => {
  const repo = new FakeRepo();
  repo.jobs = [
    { id: 1, media_type: "ANIME", media_id: 1, country_code: "DE", source_name: "licensed_provider", request_reason: "detail_open", retry_count: 0 },
    { id: 2, media_type: "ANIME", media_id: 2, country_code: "DE", source_name: "licensed_provider", request_reason: "detail_open", retry_count: 0 },
  ];
  repo.sourceMaps.set("ANIME:1", "tv/1");
  repo.sourceMaps.set("ANIME:2", "tv/2");

  const res = await handleProviderAvailabilitySync(
    makeReq({ limit: 5, maxApiCalls: 10, minQuotaRemaining: 50 }),
    {
      syncSecret: "test-sync-secret",
      apiKey: "test-key",
      repo,
      fetchImpl: () =>
        Promise.resolve(
          new Response(JSON.stringify({ id: "tv/1", streamingOptions: { de: [] } }), {
            status: 200,
            headers: {
              "x-ratelimit-api-request-limit": "1000",
              "x-ratelimit-api-request-remaining": "50",
            },
          }),
        ),
    },
  );

  const body = await res.json();
  assertEquals(res.status, 200);
  assertEquals(body.apiCalls, 1);
  assertEquals(body.ok, 1);
  assertEquals(body.quotaRemaining, 50);
  assertEquals(body.stoppedEarly, "quota_floor");
  assertEquals(repo.completions.length, 2);
  assertEquals(repo.completions[0].status, "ok");
  assertEquals(repo.completions[1].status, "error");
  assertEquals(repo.completions[1].error, "batch_aborted_quota_floor");
});

Deno.test("Tier 2 Wikidata extraction prioritizes movie ID for MOVIE format and TV ID otherwise", () => {
  const tvCandidates = extractWikidataTmdbCandidates(
    { props: { P4983: ["111"], P4947: ["222"] } },
    "TV",
  );
  assertEquals(tvCandidates, ["tv/111", "movie/222"]);

  const movieCandidates = extractWikidataTmdbCandidates(
    { props: { P4983: ["111"], P4947: ["372058", "bad!"] } },
    "MOVIE",
  );
  assertEquals(movieCandidates, ["movie/372058", "tv/111"]);
});

Deno.test("Tier 2 Wikidata fallback resolves movie ID, saves provider_source_map, and handles empty options cleanly", async () => {
  const repo = new FakeRepo();
  repo.jobs = [{
    id: 2,
    media_type: "ANIME",
    media_id: 77,
    country_code: "DE",
    source_name: "licensed_provider",
    request_reason: "detail_open",
    retry_count: 0,
  }];
  repo.seeds.set(77, {
    id: 77,
    title_english: "Your Name.",
    format: "MOVIE",
    season_year: 2016,
  });
  repo.wikidataPayloads.set(77, { props: { P4947: ["372058"] } });
  repo.existingRows.push({
    id: 900,
    media_type: "ANIME",
    media_id: 77,
    country_code: "DE",
    provider_slug: "crunchyroll",
    availability_type: "subscription",
    source_name: MOTN_SOURCE_NAME,
  });

  const res = await handleProviderAvailabilitySync(makeReq({}), {
    syncSecret: "test-sync-secret",
    apiKey: "test-key",
    repo,
    now: () => 1_764_705_600_000,
    randomId: () => "run-2",
    fetchImpl: () =>
      Promise.resolve(
        new Response(
          JSON.stringify({
            id: "movie/372058",
            showType: "movie",
            title: "Your Name.",
            releaseYear: 2016,
            streamingOptions: { de: [] },
          }),
          { status: 200 },
        ),
      ),
  });

  const body = await res.json();
  assertEquals(body.ok, 1);
  assertEquals(body.rowsUpserted, 0);
  assertEquals(body.rowsDeleted, 1);
  assertEquals(repo.savedSourceMaps[0].source_media_id, "movie/372058");
  assertEquals(repo.savedSourceMaps[0].match_method, "id");
  assertEquals(repo.completions[0].status, "ok");
});

Deno.test("Tier 3 title+year fallback saves confident match with 1 search call and rejects year/type mismatches", async () => {
  const goodMatch = selectBestMotnMatch(
    { id: 10, title_english: "Attack on Titan", format: "TV", season_year: 2013 },
    [
      { id: "movie/999", showType: "movie", title: "Attack on Titan", releaseYear: 2015 },
      { id: "tv/1429", showType: "series", title: "Attack on Titan", firstAirYear: 2013 },
    ],
  );
  assertEquals(goodMatch?.show.id, "tv/1429");

  const badYearMatch = selectBestMotnMatch(
    { id: 11, title_english: "Dorohedoro", format: "TV", season_year: 2020 },
    [{ id: "tv/888", showType: "series", title: "Dorohedoro", firstAirYear: 2009 }],
  );
  assertEquals(badYearMatch, null);

  const repo = new FakeRepo();
  repo.jobs = [{
    id: 3,
    media_type: "ANIME",
    media_id: 10,
    country_code: "US",
    source_name: "licensed_provider",
    request_reason: "detail_open",
    retry_count: 0,
  }];
  repo.seeds.set(10, { id: 10, title_english: "Attack on Titan", format: "TV", season_year: 2013 });

  const res = await handleProviderAvailabilitySync(makeReq({ maxApiCalls: 1 }), {
    syncSecret: "test-sync-secret",
    apiKey: "test-key",
    repo,
    fetchImpl: () =>
      Promise.resolve(
        new Response(
          JSON.stringify([
            {
              id: "tv/1429",
              showType: "series",
              title: "Attack on Titan",
              firstAirYear: 2013,
              streamingOptions: {
                us: [{
                  service: { id: "hulu" },
                  type: "subscription",
                  link: "https://www.hulu.com/series/attack-on-titan",
                  audios: [{ language: "eng" }],
                  subtitles: [{ locale: { language: "eng" } }],
                }],
              },
            },
          ]),
          { status: 200 },
        ),
      ),
  });

  const body = await res.json();
  assertEquals(body.apiCalls, 1);
  assertEquals(body.ok, 1);
  assertEquals(repo.savedSourceMaps[0].match_method, "title_year");
  assertEquals(repo.upsertedBatches[0][0].provider_slug, "hulu");
});

Deno.test("MANGA jobs use 0 API calls and complete unresolved for 30 days", async () => {
  const repo = new FakeRepo();
  repo.jobs = [{
    id: 4,
    media_type: "MANGA",
    media_id: 977,
    country_code: "DE",
    source_name: "licensed_provider",
    request_reason: "detail_open",
    retry_count: 0,
  }];

  const res = await handleProviderAvailabilitySync(makeReq({}), {
    syncSecret: "test-sync-secret",
    apiKey: "test-key",
    repo,
  });
  const body = await res.json();
  assertEquals(body.apiCalls, 0);
  assertEquals(body.unresolved, 1);
  assertEquals(repo.completions[0].status, "unresolved");
  assertEquals(repo.completions[0].nextRefreshDays, 30);
});

Deno.test("429 rate limits and maxApiCalls cap release remaining claimed jobs cleanly without leaking secrets", async () => {
  const repo = new FakeRepo();
  repo.jobs = [
    { id: 10, media_type: "ANIME", media_id: 1, country_code: "DE", source_name: "licensed_provider", request_reason: "detail_open", retry_count: 0 },
    { id: 11, media_type: "ANIME", media_id: 2, country_code: "DE", source_name: "licensed_provider", request_reason: "detail_open", retry_count: 0 },
  ];
  repo.sourceMaps.set("ANIME:1", "tv/1");
  repo.sourceMaps.set("ANIME:2", "tv/2");

  const secretKey = "SUPER_SECRET_RAPIDAPI_KEY_12345";
  const res = await handleProviderAvailabilitySync(makeReq({}), {
    syncSecret: "test-sync-secret",
    apiKey: secretKey,
    repo,
    fetchImpl: () =>
      Promise.resolve(
        new Response(`rate limited for ${secretKey}`, {
          status: 429,
          headers: { "retry-after": "30" },
        }),
      ),
  });

  const rawText = await res.text();
  assert(!rawText.includes(secretKey), "API key must never appear in response");
  const body = JSON.parse(rawText);
  assertEquals(body.stoppedEarly, "rate_limited");
  assertEquals(body.errors, 1);
  assertEquals(repo.completions.length, 2);
  assertEquals(repo.completions[0].status, "error");
  assertEquals(repo.completions[1].status, "error");
  assertEquals(repo.completions[1].error, "batch_aborted_rate_limited");
});

Deno.test("maxApiCalls cap and 401 auth errors stop cleanly and release remaining claimed jobs", async () => {
  const repoCap = new FakeRepo();
  repoCap.jobs = [
    { id: 20, media_type: "ANIME", media_id: 1, country_code: "DE", source_name: "licensed_provider", request_reason: "detail_open", retry_count: 0 },
    { id: 21, media_type: "ANIME", media_id: 2, country_code: "DE", source_name: "licensed_provider", request_reason: "detail_open", retry_count: 0 },
  ];
  repoCap.sourceMaps.set("ANIME:1", "tv/1");
  repoCap.sourceMaps.set("ANIME:2", "tv/2");

  const resCap = await handleProviderAvailabilitySync(makeReq({ limit: 5, maxApiCalls: 1 }), {
    syncSecret: "test-sync-secret",
    apiKey: "test-key",
    repo: repoCap,
    fetchImpl: () =>
      Promise.resolve(new Response(JSON.stringify({ id: "tv/1", streamingOptions: { de: [] } }), { status: 200 })),
  });
  const bodyCap = await resCap.json();
  assertEquals(resCap.status, 200);
  assertEquals(bodyCap.success, true);
  assertEquals(bodyCap.apiCalls, 1);
  assertEquals(bodyCap.ok, 1);
  assertEquals(bodyCap.stoppedEarly, "max_api_calls");
  assertEquals(repoCap.completions.length, 2);
  assertEquals(repoCap.completions[0].status, "ok");
  assertEquals(repoCap.completions[1].status, "error");
  assertEquals(repoCap.completions[1].error, "batch_aborted_max_api_calls");

  const repoAuth = new FakeRepo();
  repoAuth.jobs = [
    { id: 30, media_type: "ANIME", media_id: 3, country_code: "DE", source_name: "licensed_provider", request_reason: "detail_open", retry_count: 0 },
    { id: 31, media_type: "ANIME", media_id: 4, country_code: "DE", source_name: "licensed_provider", request_reason: "detail_open", retry_count: 0 },
  ];
  repoAuth.sourceMaps.set("ANIME:3", "tv/3");
  repoAuth.sourceMaps.set("ANIME:4", "tv/4");

  const resAuth = await handleProviderAvailabilitySync(makeReq({}), {
    syncSecret: "test-sync-secret",
    apiKey: "bad-key",
    repo: repoAuth,
    fetchImpl: () => Promise.resolve(new Response("forbidden", { status: 401 })),
  });
  const bodyAuth = await resAuth.json();
  assertEquals(bodyAuth.success, false);
  assertEquals(bodyAuth.stoppedEarly, "auth_error");
  assertEquals(bodyAuth.errors, 1);
  assertEquals(repoAuth.completions.length, 2);
  assertEquals(repoAuth.completions[0].error, "provider_auth_error_401");
  assertEquals(repoAuth.completions[1].error, "batch_aborted_auth_error");
});

Deno.test("dryRun with mediaId supports optional countryCode (global when omitted) and writes nothing", async () => {
  const repo = new FakeRepo();
  repo.sourceMaps.set("ANIME:42", "tv/209867");

  const resGlobal = await handleProviderAvailabilitySync(
    makeReq({ dryRun: true, mediaId: 42 }),
    {
      syncSecret: "test-sync-secret",
      apiKey: "test-key",
      repo,
      now: () => 1_764_705_600_000,
      fetchImpl: () =>
        Promise.resolve(
          new Response(
            JSON.stringify({
              id: "tv/209867",
              title: "Frieren: Beyond Journey's End",
              streamingOptions: {
                de: [{
                  service: { id: "netflix" },
                  type: "subscription",
                  link: "https://www.netflix.com/title/81726714",
                  audios: [{ language: "deu" }, { language: "jpn" }],
                  subtitles: [{ locale: { language: "deu" } }],
                }],
                us: [{
                  service: { id: "crunchyroll" },
                  type: "subscription",
                  link: "https://www.crunchyroll.com/series/frieren",
                  audios: [{ language: "eng" }],
                }],
              },
            }),
            { status: 200 },
          ),
        ),
    },
  );

  const bodyGlobal = await resGlobal.json();
  assertEquals(resGlobal.status, 200);
  assertEquals(bodyGlobal.dryRun, true);
  assertEquals(bodyGlobal.ok, 1);
  assertEquals(bodyGlobal.samples[0].countriesCount, 2);
  assertEquals(bodyGlobal.samples[0].rowsCount, 2);
  assertEquals(bodyGlobal.samples[0].deProviders, ["netflix"]);
  assertEquals(repo.claimCalls, 0);
  assertEquals(repo.completions.length, 0);
  assertEquals(repo.upsertedBatches.length, 0);
  assertEquals(repo.deletedCalls.length, 0);
  assertEquals(repo.deletedGlobalCalls.length, 0);
});

Deno.test("rtlplus alias maps rtl service, tmdbHints + maxApiCalls=0 clones sibling with 0 API calls, and bad tmdbHints reject 400", async () => {
  const show: MotnShow = {
    id: "tv/1429",
    title: "Attack on Titan",
    streamingOptions: {
      de: [
        {
          service: { id: "rtl", name: "RTL+" },
          type: "subscription",
          link: "https://plus.rtl.de/video-tv/serien/attack-on-titan-1",
          audios: [{ language: "deu" }, { language: "jpn" }],
          subtitles: [{ locale: { language: "deu" } }],
        },
      ],
    },
  };
  const mapped = mapAllCountriesStreamingOptionsToRows({
    mediaType: "ANIME",
    mediaId: 2,
    show,
    activeSlugs: new Set(["crunchyroll", "rtlplus"]),
    seenAtIso: "2026-12-03T01:00:00.000Z",
  });
  assertEquals(mapped.rows.length, 1);
  assertEquals(mapped.rows[0].provider_slug, "rtlplus");

  const repo = new FakeRepo();
  repo.topCandidates = [
    {
      seed: { id: 10, title_english: "Attack on Titan Season 2", format: "TV", season_year: 2017 },
      tmdbCandidates: [],
    },
  ];
  repo.siblingFreshRows.set("tv/1429", mapped.rows);

  let fetchCalls = 0;
  const res = await handleProviderAvailabilitySync(
    makeReq({
      mode: "anime_ids",
      animeIds: [10],
      maxApiCalls: 0,
      tmdbHints: { "10": "tv/1429" },
    }),
    {
      syncSecret: "test-sync-secret",
      apiKey: "test-key",
      repo,
      now: () => 1_764_723_600_000,
      fetchImpl: () => {
        fetchCalls += 1;
        return Promise.resolve(new Response("unexpected", { status: 500 }));
      },
    },
  );
  const body = await res.json();
  assertEquals(res.status, 200);
  assertEquals(body.apiCalls, 0);
  assertEquals(fetchCalls, 0);
  assertEquals(body.reusedFromCache, 1);
  assertEquals(body.ok, 1);
  assertEquals(repo.savedSourceMaps.length, 1);
  assertEquals(repo.savedSourceMaps[0].media_id, 10);
  assertEquals(repo.savedSourceMaps[0].source_media_id, "tv/1429");
  assertEquals(repo.upsertedBatches.length, 1);
  assertEquals(repo.upsertedBatches[0][0].media_id, 10);
  assertEquals(repo.upsertedBatches[0][0].provider_slug, "rtlplus");

  const badRes = await handleProviderAvailabilitySync(
    makeReq({
      mode: "anime_ids",
      animeIds: [10],
      maxApiCalls: 0,
      tmdbHints: { "10": "bad-id" },
    }),
    {
      syncSecret: "test-sync-secret",
      apiKey: "test-key",
      repo,
    },
  );
  assertEquals(badRes.status, 400);
});
