import {
  type AnimeMetadataSeed,
  createMotnClient,
  expectedMotnShowType,
  extractWikidataTmdbCandidates,
  mapAllCountriesStreamingOptionsToRows,
  mapStreamingOptionsToRows,
  MOTN_SOURCE_NAME,
  type MotnClient,
  type MotnShow,
  type ProviderAvailabilityUpsertRow,
  sanitizeSecret,
  selectBestMotnMatch,
} from "./motn.ts";

export interface ClaimedCountryJob {
  id: number;
  media_type: string;
  media_id: number;
  country_code: string;
  source_name: string;
  request_reason: string;
  retry_count: number;
}

export interface CompleteCountryJobParams {
  mediaType: string;
  mediaId: number;
  countryCode: string;
  workerId: string;
  status: "ok" | "error" | "unresolved";
  nextRefreshDays: number;
  error?: string | null;
}

export interface SourceMapRow {
  media_type: "ANIME" | "MANGA";
  media_id: number;
  source_name: string;
  source_media_id: string;
  match_method: "id" | "title_year" | "manual";
  confidence: number;
  status: "active" | "inactive" | "unresolved";
  last_verified_at: string;
  updated_at: string;
}

export interface TopAnimeCandidate {
  seed: AnimeMetadataSeed;
  tmdbCandidates: string[];
}

export interface ProviderSyncRepository {
  loadActiveServiceSlugs(): Promise<Set<string>>;
  claimJobs(workerId: string, limit: number, leaseSeconds: number): Promise<ClaimedCountryJob[]>;
  completeJob(params: CompleteCountryJobParams): Promise<{ success: boolean; reason?: string }>;
  loadAnimeSeed(mediaId: number): Promise<AnimeMetadataSeed | null>;
  loadCachedSourceId(mediaType: string, mediaId: number): Promise<string | null>;
  loadWikidataPayload(mediaId: number): Promise<unknown | null>;
  loadTopAnimeCandidates(params: {
    limit: number;
    requireWikidataId: boolean;
    staleDays: number;
  }): Promise<TopAnimeCandidate[]>;
  loadAnimeCandidatesByIds(mediaIds: number[]): Promise<TopAnimeCandidate[]>;
  loadFreshAvailabilityBySourceMediaId(
    sourceMediaId: string,
    staleDays: number,
  ): Promise<ProviderAvailabilityUpsertRow[] | null>;
  saveSourceMap(row: SourceMapRow): Promise<void>;
  replaceCountryAvailability(
    mediaType: "ANIME" | "MANGA",
    mediaId: number,
    countryCode: string,
    rows: ProviderAvailabilityUpsertRow[],
  ): Promise<{ upserted: number; deleted: number }>;
  replaceAllCountriesAvailability(
    mediaType: "ANIME" | "MANGA",
    mediaId: number,
    rows: ProviderAvailabilityUpsertRow[],
  ): Promise<{ upserted: number; deleted: number }>;
}

export interface ProviderAvailabilitySyncDeps {
  syncSecret: string | null;
  apiKey: string | null;
  repo: ProviderSyncRepository;
  motnClient?: MotnClient;
  fetchImpl?: typeof fetch;
  now?: () => number;
  randomId?: () => string;
}

type SyncMode = "queue" | "top_anime" | "anime_ids";

const VALID_MODES = new Set<SyncMode>(["queue", "top_anime", "anime_ids"]);
const DAY_MS = 24 * 60 * 60 * 1000;
const UPSERT_CHUNK_SIZE = 200;
const IN_QUERY_CHUNK_SIZE = 150;

function json(status: number, body: Record<string, unknown>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

function clampInt(raw: unknown, fallback: number, min: number, max: number): number {
  const n = Number(raw);
  if (!Number.isFinite(n)) return fallback;
  return Math.max(min, Math.min(max, Math.floor(n)));
}

function chunkArray<T>(items: readonly T[], size: number): T[][] {
  const out: T[][] = [];
  for (let i = 0; i < items.length; i += size) {
    out.push(items.slice(i, i + size));
  }
  return out;
}

function isUniqueViolation(error: { code?: unknown; message?: unknown } | null | undefined): boolean {
  if (!error) return false;
  if (String(error.code ?? "") === "23505") return true;
  return String(error.message ?? "").includes("23505");
}

function timingSafeEqual(a: string, b: string): boolean {
  const aBytes = new TextEncoder().encode(a);
  const bBytes = new TextEncoder().encode(b);
  if (aBytes.length !== bBytes.length) return false;
  let diff = 0;
  for (let i = 0; i < aBytes.length; i += 1) {
    diff |= aBytes[i] ^ bBytes[i];
  }
  return diff === 0;
}

function isAuthorized(req: Request, secret: string): boolean {
  const headerSecret = req.headers.get("x-import-secret")?.trim() ?? "";
  if (headerSecret && timingSafeEqual(headerSecret, secret)) return true;

  const authHeader = req.headers.get("authorization") ?? "";
  const prefix = "Bearer ";
  if (authHeader.startsWith(prefix)) {
    const bearer = authHeader.slice(prefix.length).trim();
    if (bearer && timingSafeEqual(bearer, secret)) return true;
  }
  return false;
}

function cloneRowsForMedia(
  rows: readonly ProviderAvailabilityUpsertRow[],
  targetMediaId: number,
  seenAtIso: string,
): ProviderAvailabilityUpsertRow[] {
  return rows.map((row) => ({
    ...row,
    media_type: "ANIME",
    media_id: targetMediaId,
    last_seen_at: seenAtIso,
    updated_at: seenAtIso,
  }));
}

function summarizeDeProviders(rows: readonly ProviderAvailabilityUpsertRow[]): string[] {
  return Array.from(
    new Set(
      rows
        .filter((r) => r.country_code.toUpperCase() === "DE")
        .map((r) => r.provider_slug),
    ),
  ).sort();
}

function seedDisplayTitle(seed: AnimeMetadataSeed | null): string | null {
  if (!seed) return null;
  return seed.title_english?.trim() || seed.title_romaji?.trim() || seed.title_native?.trim() || null;
}

// deno-lint-ignore no-explicit-any
async function loadWikidataCandidatesByMediaIds(supabase: any, ids: number[]): Promise<Map<number, unknown>> {
  const payloadByMediaId = new Map<number, unknown>();
  if (ids.length === 0) return payloadByMediaId;

  const qidToMediaIds = new Map<string, number[]>();
  for (const chunkIds of chunkArray(ids, IN_QUERY_CHUNK_SIZE)) {
    const { data: links, error: linkErr } = await supabase
      .from("catalogue_id_links")
      .select("kuro_id,source_key")
      .eq("kind", "anime")
      .in("kuro_id", chunkIds)
      .eq("source", "wikidata")
      .eq("status", "accepted");
    if (linkErr) throw new Error(`catalogue_id_links batch read failed: ${linkErr.message ?? linkErr}`);
    for (const row of links ?? []) {
      const kuroId = typeof row?.kuro_id === "number" ? row.kuro_id : Number(row?.kuro_id);
      const qid = typeof row?.source_key === "string" ? row.source_key : "";
      if (!Number.isFinite(kuroId) || !qid) continue;
      const list = qidToMediaIds.get(qid) ?? [];
      list.push(kuroId);
      qidToMediaIds.set(qid, list);
    }
  }

  const allQids = Array.from(qidToMediaIds.keys());
  for (const qidChunk of chunkArray(allQids, IN_QUERY_CHUNK_SIZE)) {
    const { data: records, error: recErr } = await supabase
      .from("catalogue_source_records")
      .select("source_key,payload")
      .eq("source", "wikidata")
      .eq("medium", "anime")
      .in("source_key", qidChunk);
    if (recErr) throw new Error(`catalogue_source_records batch read failed: ${recErr.message ?? recErr}`);
    for (const rec of records ?? []) {
      const qid = typeof rec?.source_key === "string" ? rec.source_key : "";
      const list = qidToMediaIds.get(qid) ?? [];
      for (const mediaId of list) {
        if (!payloadByMediaId.has(mediaId) && rec?.payload !== undefined) {
          payloadByMediaId.set(mediaId, rec.payload);
        }
      }
    }
  }

  return payloadByMediaId;
}

// deno-lint-ignore no-explicit-any
export function createSupabaseSyncRepo(supabase: any): ProviderSyncRepository {
  async function upsertAvailabilityChunks(rows: ProviderAvailabilityUpsertRow[]): Promise<void> {
    for (const chunk of chunkArray(rows, UPSERT_CHUNK_SIZE)) {
      const { error } = await supabase
        .from("provider_availability")
        .upsert(chunk, {
          onConflict: "media_type,media_id,provider_slug,country_code,availability_type",
        });
      if (error) throw new Error(`provider_availability upsert failed: ${error.message ?? error}`);
    }
  }

  async function deleteStaleAvailabilityIds(staleIds: number[]): Promise<void> {
    for (const idChunk of chunkArray(staleIds, UPSERT_CHUNK_SIZE)) {
      const { error } = await supabase
        .from("provider_availability")
        .delete()
        .in("id", idChunk);
      if (error) throw new Error(`provider_availability delete failed: ${error.message ?? error}`);
    }
  }

  return {
    async loadActiveServiceSlugs(): Promise<Set<string>> {
      const { data, error } = await supabase
        .from("streaming_services")
        .select("slug")
        .eq("is_active", true);
      if (error) throw new Error(`streaming_services read failed: ${error.message ?? error}`);
      return new Set<string>(
        (data ?? [])
          .map((row: { slug?: unknown }) => (typeof row.slug === "string" ? row.slug : ""))
          .filter(Boolean),
      );
    },

    async claimJobs(workerId: string, limit: number, leaseSeconds: number): Promise<ClaimedCountryJob[]> {
      const { data, error } = await supabase.rpc("claim_provider_availability_country_jobs", {
        p_worker_id: workerId,
        p_limit: limit,
        p_lease_seconds: leaseSeconds,
      });
      if (error) throw new Error(`claim_provider_availability_country_jobs failed: ${error.message ?? error}`);
      return Array.isArray(data) ? (data as ClaimedCountryJob[]) : [];
    },

    async completeJob(params: CompleteCountryJobParams): Promise<{ success: boolean; reason?: string }> {
      const { data, error } = await supabase.rpc("complete_provider_availability_country_job", {
        p_media_type: params.mediaType,
        p_media_id: params.mediaId,
        p_country_code: params.countryCode,
        p_worker_id: params.workerId,
        p_status: params.status,
        p_next_refresh_days: params.nextRefreshDays,
        p_error: params.error ?? null,
      });
      if (error) throw new Error(`complete_provider_availability_country_job failed: ${error.message ?? error}`);
      if (data && typeof data === "object") {
        return data as { success: boolean; reason?: string };
      }
      return { success: false, reason: "malformed_response" };
    },

    async loadAnimeSeed(mediaId: number): Promise<AnimeMetadataSeed | null> {
      const { data, error } = await supabase
        .from("anime")
        .select("id,title_english,title_romaji,title_native,format,season_year,start_date_year")
        .eq("id", mediaId)
        .maybeSingle();
      if (error) throw new Error(`anime read failed: ${error.message ?? error}`);
      return (data as AnimeMetadataSeed | null) ?? null;
    },

    async loadCachedSourceId(mediaType: string, mediaId: number): Promise<string | null> {
      const { data, error } = await supabase
        .from("provider_source_map")
        .select("source_media_id")
        .eq("media_type", mediaType)
        .eq("media_id", mediaId)
        .eq("source_name", MOTN_SOURCE_NAME)
        .eq("status", "active")
        .maybeSingle();
      if (error) throw new Error(`provider_source_map read failed: ${error.message ?? error}`);
      return typeof data?.source_media_id === "string" ? data.source_media_id : null;
    },

    async loadWikidataPayload(mediaId: number): Promise<unknown | null> {
      const { data: link, error: linkErr } = await supabase
        .from("catalogue_id_links")
        .select("source_key")
        .eq("kind", "anime")
        .eq("kuro_id", mediaId)
        .eq("source", "wikidata")
        .eq("status", "accepted")
        .limit(1)
        .maybeSingle();
      if (linkErr) throw new Error(`catalogue_id_links read failed: ${linkErr.message ?? linkErr}`);
      const qid = typeof link?.source_key === "string" ? link.source_key : null;
      if (!qid) return null;

      const { data: record, error: recErr } = await supabase
        .from("catalogue_source_records")
        .select("payload")
        .eq("source", "wikidata")
        .eq("medium", "anime")
        .eq("source_key", qid)
        .maybeSingle();
      if (recErr) throw new Error(`catalogue_source_records read failed: ${recErr.message ?? recErr}`);
      return record?.payload ?? null;
    },

    async loadTopAnimeCandidates(params: {
      limit: number;
      requireWikidataId: boolean;
      staleDays: number;
    }): Promise<TopAnimeCandidate[]> {
      if (params.requireWikidataId) {
        const { data, error } = await supabase.rpc("get_top_anime_availability_candidates", {
          p_limit: params.limit,
          p_stale_days: params.staleDays,
        });
        if (error) {
          throw new Error(`get_top_anime_availability_candidates failed: ${error.message ?? error}`);
        }
        const candidates: TopAnimeCandidate[] = [];
        for (const row of (data ?? []) as Array<AnimeMetadataSeed & { wikidata_payload?: unknown }>) {
          const seed: AnimeMetadataSeed = {
            id: row.id,
            title_english: row.title_english ?? null,
            title_romaji: row.title_romaji ?? null,
            title_native: row.title_native ?? null,
            format: row.format ?? null,
            season_year: row.season_year ?? null,
            start_date_year: row.start_date_year ?? null,
          };
          const tmdbCandidates = extractWikidataTmdbCandidates(row.wikidata_payload ?? null, seed.format);
          if (tmdbCandidates.length === 0) continue;
          candidates.push({ seed, tmdbCandidates });
          if (candidates.length >= params.limit) break;
        }
        return candidates;
      }

      const scanLimit = Math.min(1500, Math.max(params.limit * 12, 200));
      const { data: animeRows, error: animeErr } = await supabase
        .from("anime")
        .select("id,title_english,title_romaji,title_native,format,season_year,start_date_year,popularity,favourites")
        .eq("is_adult", false)
        .order("popularity", { ascending: false, nullsFirst: false })
        .order("favourites", { ascending: false, nullsFirst: false })
        .order("id", { ascending: true })
        .limit(scanLimit);
      if (animeErr) throw new Error(`top anime read failed: ${animeErr.message ?? animeErr}`);

      const seeds = (animeRows ?? []) as AnimeMetadataSeed[];
      if (seeds.length === 0) return [];

      const staleCutoffIso = new Date(Date.now() - params.staleDays * DAY_MS).toISOString();
      const unresolvedCutoffIso = new Date(Date.now() - 14 * DAY_MS).toISOString();
      const allIds = seeds.map((s) => s.id);
      const skipIds = new Set<number>();

      for (const chunkIds of chunkArray(allIds, IN_QUERY_CHUNK_SIZE)) {
        const { data: freshRows, error: freshErr } = await supabase
          .from("provider_availability")
          .select("media_id")
          .eq("media_type", "ANIME")
          .eq("source_name", MOTN_SOURCE_NAME)
          .in("media_id", chunkIds)
          .gte("last_seen_at", staleCutoffIso);
        if (freshErr) throw new Error(`fresh provider_availability read failed: ${freshErr.message ?? freshErr}`);
        for (const row of freshRows ?? []) {
          if (typeof row?.media_id === "number") skipIds.add(row.media_id);
        }

        const { data: unresolvedRows, error: unresErr } = await supabase
          .from("provider_source_map")
          .select("media_id")
          .eq("media_type", "ANIME")
          .eq("source_name", MOTN_SOURCE_NAME)
          .eq("status", "unresolved")
          .in("media_id", chunkIds)
          .gte("updated_at", unresolvedCutoffIso);
        if (unresErr) throw new Error(`unresolved provider_source_map read failed: ${unresErr.message ?? unresErr}`);
        for (const row of unresolvedRows ?? []) {
          if (typeof row?.media_id === "number") skipIds.add(row.media_id);
        }
      }

      const eligibleSeeds = seeds.filter((s) => !skipIds.has(s.id));
      if (eligibleSeeds.length === 0) return [];

      const payloadMap = await loadWikidataCandidatesByMediaIds(
        supabase,
        eligibleSeeds.map((s) => s.id),
      );

      const candidates: TopAnimeCandidate[] = [];
      for (const seed of eligibleSeeds) {
        const tmdbCandidates = extractWikidataTmdbCandidates(payloadMap.get(seed.id) ?? null, seed.format);
        if (params.requireWikidataId && tmdbCandidates.length === 0) continue;
        candidates.push({ seed, tmdbCandidates });
        if (candidates.length >= params.limit) break;
      }
      return candidates;
    },

    async loadAnimeCandidatesByIds(mediaIds: number[]): Promise<TopAnimeCandidate[]> {
      const cleanIds = Array.from(new Set(mediaIds.filter((id) => Number.isInteger(id) && id > 0)));
      if (cleanIds.length === 0) return [];

      const seedById = new Map<number, AnimeMetadataSeed>();
      for (const chunkIds of chunkArray(cleanIds, IN_QUERY_CHUNK_SIZE)) {
        const { data, error } = await supabase
          .from("anime")
          .select("id,title_english,title_romaji,title_native,format,season_year,start_date_year")
          .in("id", chunkIds);
        if (error) throw new Error(`anime by ids read failed: ${error.message ?? error}`);
        for (const row of (data ?? []) as AnimeMetadataSeed[]) {
          seedById.set(row.id, row);
        }
      }

      const foundIds = cleanIds.filter((id) => seedById.has(id));
      const payloadMap = await loadWikidataCandidatesByMediaIds(supabase, foundIds);

      return foundIds.map((id) => {
        const seed = seedById.get(id)!;
        return {
          seed,
          tmdbCandidates: extractWikidataTmdbCandidates(payloadMap.get(id) ?? null, seed.format),
        };
      });
    },

    async loadFreshAvailabilityBySourceMediaId(
      sourceMediaId: string,
      staleDays: number,
    ): Promise<ProviderAvailabilityUpsertRow[] | null> {
      const { data: siblingMap, error: mapErr } = await supabase
        .from("provider_source_map")
        .select("media_id")
        .eq("source_name", MOTN_SOURCE_NAME)
        .eq("media_type", "ANIME")
        .eq("source_media_id", sourceMediaId)
        .eq("status", "active")
        .limit(1)
        .maybeSingle();
      if (mapErr) throw new Error(`sibling source_map read failed: ${mapErr.message ?? mapErr}`);

      const siblingId = typeof siblingMap?.media_id === "number" ? siblingMap.media_id : null;
      if (!siblingId) return null;

      const staleCutoffIso = new Date(Date.now() - staleDays * DAY_MS).toISOString();
      const { data: siblingRows, error: rowsErr } = await supabase
        .from("provider_availability")
        .select(
          "media_type,media_id,provider_slug,country_code,availability_type,audio_langs,subtitle_langs,deep_link_url,web_url,source_name,source_offer_id,last_seen_at,updated_at",
        )
        .eq("media_type", "ANIME")
        .eq("media_id", siblingId)
        .eq("source_name", MOTN_SOURCE_NAME)
        .gte("last_seen_at", staleCutoffIso)
        .limit(1000);
      if (rowsErr) throw new Error(`sibling provider_availability read failed: ${rowsErr.message ?? rowsErr}`);

      const typedRows = (siblingRows ?? []) as ProviderAvailabilityUpsertRow[];
      return typedRows.length > 0 ? typedRows : null;
    },

    async saveSourceMap(row: SourceMapRow): Promise<void> {
      const { error } = await supabase
        .from("provider_source_map")
        .upsert(row, { onConflict: "media_type,media_id,source_name" });
      if (error && !isUniqueViolation(error)) {
        throw new Error(`provider_source_map upsert failed: ${error.message ?? error}`);
      }
    },

    async replaceCountryAvailability(
      mediaType: "ANIME" | "MANGA",
      mediaId: number,
      countryCode: string,
      rows: ProviderAvailabilityUpsertRow[],
    ): Promise<{ upserted: number; deleted: number }> {
      await upsertAvailabilityChunks(rows);

      const { data: existing, error: selErr } = await supabase
        .from("provider_availability")
        .select("id,provider_slug,availability_type")
        .eq("media_type", mediaType)
        .eq("media_id", mediaId)
        .eq("country_code", countryCode)
        .eq("source_name", MOTN_SOURCE_NAME);
      if (selErr) throw new Error(`provider_availability select failed: ${selErr.message ?? selErr}`);

      const freshKeys = new Set(rows.map((r) => `${r.provider_slug}::${r.availability_type}`));
      const staleIds = (existing ?? [])
        .filter((r: { id?: unknown; provider_slug?: unknown; availability_type?: unknown }) => {
          const key = `${String(r.provider_slug ?? "")}::${String(r.availability_type ?? "")}`;
          return !freshKeys.has(key);
        })
        .map((r: { id: number }) => r.id)
        .filter((id: unknown): id is number => typeof id === "number");

      await deleteStaleAvailabilityIds(staleIds);
      return { upserted: rows.length, deleted: staleIds.length };
    },

    async replaceAllCountriesAvailability(
      mediaType: "ANIME" | "MANGA",
      mediaId: number,
      rows: ProviderAvailabilityUpsertRow[],
    ): Promise<{ upserted: number; deleted: number }> {
      await upsertAvailabilityChunks(rows);

      const { data: existing, error: selErr } = await supabase
        .from("provider_availability")
        .select("id,country_code,provider_slug,availability_type")
        .eq("media_type", mediaType)
        .eq("media_id", mediaId)
        .eq("source_name", MOTN_SOURCE_NAME);
      if (selErr) throw new Error(`provider_availability global select failed: ${selErr.message ?? selErr}`);

      const freshKeys = new Set(rows.map((r) => `${r.country_code}::${r.provider_slug}::${r.availability_type}`));
      const staleIds = (existing ?? [])
        .filter((r: { id?: unknown; country_code?: unknown; provider_slug?: unknown; availability_type?: unknown }) => {
          const key = `${String(r.country_code ?? "")}::${String(r.provider_slug ?? "")}::${String(r.availability_type ?? "")}`;
          return !freshKeys.has(key);
        })
        .map((r: { id: number }) => r.id)
        .filter((id: unknown): id is number => typeof id === "number");

      await deleteStaleAvailabilityIds(staleIds);
      return { upserted: rows.length, deleted: staleIds.length };
    },
  };
}

export async function handleProviderAvailabilitySync(
  req: Request,
  deps: ProviderAvailabilitySyncDeps,
): Promise<Response> {
  if (req.method !== "POST") {
    return json(405, { error: "Method not allowed" });
  }
  if (!deps.syncSecret) {
    return json(500, { error: "Server misconfigured" });
  }
  if (!isAuthorized(req, deps.syncSecret)) {
    return json(401, { error: "Unauthorized" });
  }
  if (!deps.apiKey && !deps.motnClient) {
    return json(503, { error: "Streaming availability provider API key is not configured" });
  }

  let payload: Record<string, unknown> = {};
  try {
    const rawText = await req.text();
    if (rawText.trim()) {
      const parsed = JSON.parse(rawText);
      if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
        return json(400, { error: "Request body must be a JSON object" });
      }
      payload = parsed as Record<string, unknown>;
    }
  } catch {
    return json(400, { error: "Invalid JSON body" });
  }

  const rawMode = payload.mode === undefined ? "queue" : String(payload.mode).trim();
  if (!VALID_MODES.has(rawMode as SyncMode)) {
    return json(400, { error: "Invalid mode; expected 'queue', 'top_anime', or 'anime_ids'" });
  }
  const mode = rawMode as SyncMode;

  const dryRun = payload.dryRun === true;
  const probeFirst = payload.probeFirst === true;
  const limit = clampInt(payload.limit, mode === "top_anime" ? 20 : 10, 1, mode === "top_anime" ? 100 : 50);
  const maxApiCalls = clampInt(payload.maxApiCalls, 15, 0, 100);
  const timeBudgetMs = clampInt(payload.timeBudgetMs, 45_000, 5_000, 120_000);
  const leaseSeconds = clampInt(payload.leaseSeconds, 300, 60, 1800);
  const staleDays = clampInt(payload.staleDays, 30, 1, 90);
  const minQuotaRemaining = clampInt(payload.minQuotaRemaining, 50, 0, 500);
  const requireWikidataId = typeof payload.requireWikidataId === "boolean"
    ? payload.requireWikidataId
    : mode === "top_anime";

  const tmdbHints = new Map<number, string[]>();
  if (payload.tmdbHints !== undefined) {
    if (
      mode !== "anime_ids" ||
      !payload.tmdbHints ||
      typeof payload.tmdbHints !== "object" ||
      Array.isArray(payload.tmdbHints)
    ) {
      return json(400, {
        error: "tmdbHints must be an object mapping mediaId to tv/<id> or movie/<id> in anime_ids mode",
      });
    }
    for (const [rawKey, rawVal] of Object.entries(payload.tmdbHints as Record<string, unknown>)) {
      const parsedId = Number(rawKey);
      if (!Number.isInteger(parsedId) || parsedId <= 0 || String(parsedId) !== rawKey.trim()) {
        return json(400, { error: `Invalid tmdbHints mediaId key: ${rawKey}` });
      }
      const rawList = Array.isArray(rawVal) ? rawVal : [rawVal];
      const validList: string[] = [];
      for (const entry of rawList) {
        if (typeof entry !== "string" || !/^(tv|movie)\/[0-9]+$/.test(entry.trim())) {
          return json(400, {
            error: `Invalid tmdbHints candidate for ${parsedId}; expected tv/<id> or movie/<id>`,
          });
        }
        validList.push(entry.trim());
      }
      if (validList.length > 0) {
        tmdbHints.set(parsedId, Array.from(new Set(validList)));
      }
    }
  }

  const rawCountry = typeof payload.countryCode === "string"
    ? payload.countryCode.trim().toUpperCase()
    : null;
  if (rawCountry !== null && !/^[A-Z]{2}$/.test(rawCountry)) {
    return json(400, { error: "Invalid countryCode; expected 2 uppercase ISO letters" });
  }

  const rawMediaId = payload.mediaId;
  let targetAnimeIds: number[] = [];
  if (mode === "anime_ids") {
    if (!Array.isArray(payload.animeIds) || payload.animeIds.length === 0 || payload.animeIds.length > 50) {
      return json(400, { error: "anime_ids mode requires a non-empty animeIds array (max 50)" });
    }
    for (const entry of payload.animeIds) {
      if (typeof entry !== "number" || !Number.isInteger(entry) || entry <= 0) {
        return json(400, { error: "animeIds entries must be positive integers" });
      }
    }
    targetAnimeIds = payload.animeIds as number[];
  }

  if (dryRun) {
    if (rawMediaId !== undefined && (typeof rawMediaId !== "number" || !Number.isInteger(rawMediaId) || rawMediaId <= 0)) {
      return json(400, { error: "dryRun mediaId must be a positive integer" });
    }
    if (mode === "queue" && rawMediaId === undefined) {
      return json(400, { error: "dryRun in queue mode requires positive integer mediaId" });
    }
  } else if (rawMediaId !== undefined) {
    return json(400, { error: "mediaId targeting is supported only when dryRun is true" });
  }

  const now = deps.now ?? Date.now;
  const startedMs = now();
  const deadlineMs = startedMs + timeBudgetMs;
  const workerId = `provider-sync:${deps.randomId ? deps.randomId() : crypto.randomUUID()}`;
  const client = deps.motnClient ?? createMotnClient({
    apiKey: deps.apiKey ?? "",
    fetchImpl: deps.fetchImpl,
    now,
  });

  const activeSlugs = await deps.repo.loadActiveServiceSlugs();

  let processed = 0;
  let ok = 0;
  let unresolved = 0;
  let errors = 0;
  let apiCalls = 0;
  let reusedFromCache = 0;
  let rowsUpserted = 0;
  let rowsDeleted = 0;
  let stoppedEarly: string | null = null;
  const countriesCoveredSet = new Set<string>();
  const topSamples: Array<Record<string, unknown>> = [];
  const dryRunSamples: Array<Record<string, unknown>> = [];
  const tmdbShowCache = new Map<string, MotnShow>();

  function isQuotaAtFloor(): boolean {
    const remaining = client.getQuota().remaining;
    return remaining !== null && remaining <= minQuotaRemaining;
  }

  function buildResponse(extra: Record<string, unknown> = {}): Response {
    const quota = client.getQuota();
    return json(200, {
      success: stoppedEarly !== "auth_error",
      mode,
      dryRun,
      workerId,
      processed,
      ok,
      unresolved,
      errors,
      apiCalls,
      reusedFromCache,
      rowsUpserted,
      rowsDeleted,
      countriesCovered: Array.from(countriesCoveredSet).sort(),
      quotaRemaining: quota.remaining,
      quotaLimit: quota.limit,
      stoppedEarly,
      topSamples,
      ...(dryRun ? { samples: dryRunSamples } : {}),
      ...extra,
    });
  }

  function recordStopAfterCallIfNeeded(): void {
    if (!stoppedEarly && isQuotaAtFloor()) {
      stoppedEarly = "quota_floor";
    }
  }

  function pushTopSample(sample: Record<string, unknown>): void {
    if (topSamples.length < 10) {
      topSamples.push(sample);
    }
  }

  async function resolveShowByIds(params: {
    mediaId: number;
    candidateIds: string[];
    countryCode: string | null;
    matchMethod: "id";
  }): Promise<{
    show: MotnShow | null;
    reusedRows: ProviderAvailabilityUpsertRow[] | null;
    fromCache: boolean;
    matchedSourceId: string | null;
    sourceMapToSave: SourceMapRow | null;
    terminalError: { kind: "rate_limited" | "auth_error" | "error"; message: string } | null;
    abortedBeforeCall: "max_api_calls" | "budget" | "quota_floor" | null;
  }> {
    for (const cand of params.candidateIds) {
      const memCached = tmdbShowCache.get(cand);
      if (memCached) {
        const isoNow = new Date(now()).toISOString();
        return {
          show: memCached,
          reusedRows: null,
          fromCache: true,
          matchedSourceId: cand,
          sourceMapToSave: {
            media_type: "ANIME",
            media_id: params.mediaId,
            source_name: MOTN_SOURCE_NAME,
            source_media_id: cand,
            match_method: params.matchMethod,
            confidence: 1.0,
            status: "active",
            last_verified_at: isoNow,
            updated_at: isoNow,
          },
          terminalError: null,
          abortedBeforeCall: null,
        };
      }

      if (params.countryCode === null) {
        const siblingRows = await deps.repo.loadFreshAvailabilityBySourceMediaId(cand, staleDays);
        if (siblingRows && siblingRows.length > 0) {
          const isoNow = new Date(now()).toISOString();
          return {
            show: null,
            reusedRows: siblingRows,
            fromCache: true,
            matchedSourceId: cand,
            sourceMapToSave: {
              media_type: "ANIME",
              media_id: params.mediaId,
              source_name: MOTN_SOURCE_NAME,
              source_media_id: cand,
              match_method: params.matchMethod,
              confidence: 1.0,
              status: "active",
              last_verified_at: isoNow,
              updated_at: isoNow,
            },
            terminalError: null,
            abortedBeforeCall: null,
          };
        }
      }

      if (isQuotaAtFloor()) {
        return {
          show: null,
          reusedRows: null,
          fromCache: false,
          matchedSourceId: null,
          sourceMapToSave: null,
          terminalError: null,
          abortedBeforeCall: "quota_floor",
        };
      }
      if (apiCalls >= maxApiCalls || now() >= deadlineMs) {
        return {
          show: null,
          reusedRows: null,
          fromCache: false,
          matchedSourceId: null,
          sourceMapToSave: null,
          terminalError: null,
          abortedBeforeCall: apiCalls >= maxApiCalls ? "max_api_calls" : "budget",
        };
      }

      apiCalls += 1;
      const res = await client.fetchShowById(cand, params.countryCode, deadlineMs);
      recordStopAfterCallIfNeeded();

      if (res.kind === "ok") {
        if (params.countryCode === null) {
          tmdbShowCache.set(cand, res.show);
          if (res.show.tmdbId) tmdbShowCache.set(res.show.tmdbId, res.show);
        }
        const isoNow = new Date(now()).toISOString();
        return {
          show: res.show,
          reusedRows: null,
          fromCache: false,
          matchedSourceId: cand,
          sourceMapToSave: {
            media_type: "ANIME",
            media_id: params.mediaId,
            source_name: MOTN_SOURCE_NAME,
            source_media_id: cand,
            match_method: params.matchMethod,
            confidence: 1.0,
            status: "active",
            last_verified_at: isoNow,
            updated_at: isoNow,
          },
          terminalError: null,
          abortedBeforeCall: null,
        };
      }
      if (res.kind === "rate_limited") {
        return {
          show: null,
          reusedRows: null,
          fromCache: false,
          matchedSourceId: null,
          sourceMapToSave: null,
          terminalError: { kind: "rate_limited", message: `rate_limited_${res.retryAfterMs}ms` },
          abortedBeforeCall: null,
        };
      }
      if (res.kind === "auth_error") {
        return {
          show: null,
          reusedRows: null,
          fromCache: false,
          matchedSourceId: null,
          sourceMapToSave: null,
          terminalError: { kind: "auth_error", message: `provider_auth_error_${res.status}` },
          abortedBeforeCall: null,
        };
      }
      if (res.kind === "error") {
        return {
          show: null,
          reusedRows: null,
          fromCache: false,
          matchedSourceId: null,
          sourceMapToSave: null,
          terminalError: { kind: "error", message: sanitizeSecret(res.message, deps.apiKey) },
          abortedBeforeCall: null,
        };
      }
      if (stoppedEarly) {
        return {
          show: null,
          reusedRows: null,
          fromCache: false,
          matchedSourceId: null,
          sourceMapToSave: null,
          terminalError: null,
          abortedBeforeCall: "quota_floor",
        };
      }
    }

    return {
      show: null,
      reusedRows: null,
      fromCache: false,
      matchedSourceId: null,
      sourceMapToSave: null,
      terminalError: null,
      abortedBeforeCall: null,
    };
  }

  // ---- Dry-run targeted single mediaId (global when countryCode omitted) ----
  if (dryRun && rawMediaId !== undefined) {
    const mediaId = rawMediaId as number;
    const cachedId = await deps.repo.loadCachedSourceId("ANIME", mediaId);
    const seed = await deps.repo.loadAnimeSeed(mediaId);
    const wikidataPayload = await deps.repo.loadWikidataPayload(mediaId);
    const tmdbCands = extractWikidataTmdbCandidates(wikidataPayload, seed?.format);
    const idCandidates = Array.from(new Set([cachedId, ...tmdbCands].filter((v): v is string => Boolean(v))));

    let resolved = await resolveShowByIds({
      mediaId,
      candidateIds: idCandidates,
      countryCode: rawCountry,
      matchMethod: "id",
    });

    if (!resolved.show && !resolved.terminalError && !resolved.abortedBeforeCall && seed) {
      const searchTitle = seedDisplayTitle(seed);
      if (searchTitle && apiCalls < maxApiCalls && now() < deadlineMs && !isQuotaAtFloor()) {
        apiCalls += 1;
        const searchRes = await client.searchShowsByTitle(
          searchTitle,
          rawCountry ?? "DE",
          expectedMotnShowType(seed.format),
          deadlineMs,
        );
        recordStopAfterCallIfNeeded();
        if (searchRes.kind === "ok") {
          const match = selectBestMotnMatch(seed, searchRes.shows);
          if (match) {
            if (rawCountry === null && apiCalls < maxApiCalls && now() < deadlineMs && !isQuotaAtFloor()) {
              apiCalls += 1;
              const globalRes = await client.fetchShowById(match.show.id, null, deadlineMs);
              recordStopAfterCallIfNeeded();
              resolved.show = globalRes.kind === "ok" ? globalRes.show : match.show;
            } else {
              resolved.show = match.show;
            }
          }
        } else if (searchRes.kind === "rate_limited") {
          resolved.terminalError = { kind: "rate_limited", message: `rate_limited_${searchRes.retryAfterMs}ms` };
        } else if (searchRes.kind === "auth_error") {
          resolved.terminalError = { kind: "auth_error", message: `provider_auth_error_${searchRes.status}` };
        } else {
          resolved.terminalError = { kind: "error", message: sanitizeSecret(searchRes.message, deps.apiKey) };
        }
      }
    }

    if (resolved.abortedBeforeCall) stoppedEarly = resolved.abortedBeforeCall;
    if (resolved.terminalError) {
      if (resolved.terminalError.kind === "auth_error") stoppedEarly = "auth_error";
      else if (resolved.terminalError.kind === "rate_limited") stoppedEarly = "rate_limited";
      errors += 1;
      processed += 1;
      return buildResponse({ claimed: 1, error: resolved.terminalError.message });
    }

    processed += 1;
    if (!resolved.show) {
      unresolved += 1;
      return buildResponse({ claimed: 1 });
    }

    const isoNow = new Date(now()).toISOString();
    const mapped = rawCountry === null
      ? mapAllCountriesStreamingOptionsToRows({
          mediaType: "ANIME",
          mediaId,
          show: resolved.show,
          activeSlugs,
          seenAtIso: isoNow,
        })
      : {
          rows: mapStreamingOptionsToRows({
            mediaType: "ANIME",
            mediaId,
            countryCode: rawCountry,
            show: resolved.show,
            activeSlugs,
            seenAtIso: isoNow,
          }),
          countries: [rawCountry],
        };

    for (const r of mapped.rows) countriesCoveredSet.add(r.country_code);
    rowsUpserted += mapped.rows.length;
    ok += 1;

    const deProviders = summarizeDeProviders(mapped.rows);
    const sample = {
      mediaId,
      title: seedDisplayTitle(seed) ?? resolved.show.title ?? null,
      countryCode: rawCountry,
      sourceMediaId: resolved.show.id,
      countriesCount: mapped.countries.length,
      rowsCount: mapped.rows.length,
      deProviders,
      rows: mapped.rows,
    };
    dryRunSamples.push(sample);
    pushTopSample({
      mediaId,
      title: seedDisplayTitle(seed) ?? resolved.show.title ?? null,
      sourceMediaId: resolved.show.id,
      matchMethod: cachedId ? "cached" : (resolved.sourceMapToSave?.match_method ?? "title_year"),
      countriesCount: mapped.countries.length,
      rowsUpserted: mapped.rows.length,
      deProviders,
    });
    return buildResponse({ claimed: 1 });
  }

  // ---- Candidate backfill mode: top_anime / anime_ids ----
  if (mode === "top_anime" || mode === "anime_ids") {
    const candidates = mode === "top_anime"
      ? await deps.repo.loadTopAnimeCandidates({ limit, requireWikidataId, staleDays })
      : await deps.repo.loadAnimeCandidatesByIds(targetAnimeIds);

    if (dryRun) {
      for (const cand of candidates) {
        dryRunSamples.push({
          mediaId: cand.seed.id,
          title: seedDisplayTitle(cand.seed),
          format: cand.seed.format ?? null,
          tmdbCandidates: cand.tmdbCandidates,
        });
      }
      if (probeFirst && candidates.length > 0) {
        const first = candidates[0];
        const cachedId = await deps.repo.loadCachedSourceId("ANIME", first.seed.id);
        const ids = Array.from(new Set([cachedId, ...first.tmdbCandidates].filter((v): v is string => Boolean(v))));
        const probeRes = await resolveShowByIds({
          mediaId: first.seed.id,
          candidateIds: ids,
          countryCode: null,
          matchMethod: "id",
        });
        if (probeRes.abortedBeforeCall) stoppedEarly = probeRes.abortedBeforeCall;
        if (probeRes.terminalError?.kind === "auth_error") stoppedEarly = "auth_error";
        else if (probeRes.terminalError?.kind === "rate_limited") stoppedEarly = "rate_limited";
        if (probeRes.show) {
          const mapped = mapAllCountriesStreamingOptionsToRows({
            mediaType: "ANIME",
            mediaId: first.seed.id,
            show: probeRes.show,
            activeSlugs,
            seenAtIso: new Date(now()).toISOString(),
          });
          for (const r of mapped.rows) countriesCoveredSet.add(r.country_code);
          dryRunSamples[0] = {
            ...dryRunSamples[0],
            sourceMediaId: probeRes.show.id,
            countriesCount: mapped.countries.length,
            rowsCount: mapped.rows.length,
            deProviders: summarizeDeProviders(mapped.rows),
          };
          ok += 1;
        }
        processed = 1;
      }
      return buildResponse({ selectedCount: candidates.length });
    }

    for (const candidate of candidates) {
      if (stoppedEarly) break;
      const mediaId = candidate.seed.id;

      try {
        const cachedId = await deps.repo.loadCachedSourceId("ANIME", mediaId);
        const hintedIds = tmdbHints.get(mediaId) ?? [];
        const allIdCandidates = Array.from(
          new Set([...hintedIds, cachedId, ...candidate.tmdbCandidates].filter((v): v is string => Boolean(v))),
        );

        let resolvedShow: MotnShow | null = null;
        let reusedRows: ProviderAvailabilityUpsertRow[] | null = null;
        let resolvedFromCache = false;
        let sourceMapToSave: SourceMapRow | null = null;
        let matchMethod = "cached";

        if (allIdCandidates.length > 0) {
          const idRes = await resolveShowByIds({
            mediaId,
            candidateIds: allIdCandidates,
            countryCode: null,
            matchMethod: "id",
          });

          if (idRes.abortedBeforeCall) {
            stoppedEarly = idRes.abortedBeforeCall;
            break;
          }
          if (idRes.terminalError) {
            errors += 1;
            processed += 1;
            if (
              idRes.terminalError.kind === "auth_error" ||
              idRes.terminalError.kind === "rate_limited" ||
              idRes.terminalError.message === "time budget exceeded"
            ) {
              stoppedEarly = idRes.terminalError.kind === "auth_error"
                ? "auth_error"
                : (idRes.terminalError.kind === "rate_limited" ? "rate_limited" : "budget");
              break;
            }
            continue;
          }
          resolvedShow = idRes.show;
          reusedRows = idRes.reusedRows;
          resolvedFromCache = idRes.fromCache;
          sourceMapToSave = cachedId === idRes.matchedSourceId ? null : idRes.sourceMapToSave;
          if (resolvedFromCache) {
            matchMethod = "sibling_cache";
          } else {
            matchMethod = sourceMapToSave?.match_method ?? "cached";
          }
        }

        // Fallback title+year search when Wikidata ID is optional/absent.
        if (!resolvedShow && !reusedRows && !requireWikidataId && !stoppedEarly) {
          const searchTitle = seedDisplayTitle(candidate.seed);
          if (searchTitle) {
            if (isQuotaAtFloor()) {
              stoppedEarly = "quota_floor";
              break;
            }
            if (apiCalls >= maxApiCalls || now() >= deadlineMs) {
              stoppedEarly = apiCalls >= maxApiCalls ? "max_api_calls" : "budget";
              break;
            }
            apiCalls += 1;
            const searchRes = await client.searchShowsByTitle(
              searchTitle,
              "DE",
              expectedMotnShowType(candidate.seed.format),
              deadlineMs,
            );
            recordStopAfterCallIfNeeded();

            if (searchRes.kind === "ok") {
              const match = selectBestMotnMatch(candidate.seed, searchRes.shows);
              if (match) {
                if (apiCalls < maxApiCalls && now() < deadlineMs && !isQuotaAtFloor()) {
                  apiCalls += 1;
                  const globalRes = await client.fetchShowById(match.show.id, null, deadlineMs);
                  recordStopAfterCallIfNeeded();
                  if (globalRes.kind === "ok") {
                    resolvedShow = globalRes.show;
                    tmdbShowCache.set(match.show.id, globalRes.show);
                  } else {
                    resolvedShow = match.show;
                  }
                } else {
                  resolvedShow = match.show;
                }
                const isoNow = new Date(now()).toISOString();
                sourceMapToSave = {
                  media_type: "ANIME",
                  media_id: mediaId,
                  source_name: MOTN_SOURCE_NAME,
                  source_media_id: match.show.id,
                  match_method: "title_year",
                  confidence: match.confidence,
                  status: "active",
                  last_verified_at: isoNow,
                  updated_at: isoNow,
                };
                matchMethod = "title_year";
              }
            } else if (searchRes.kind === "rate_limited") {
              errors += 1;
              processed += 1;
              stoppedEarly = "rate_limited";
              break;
            } else if (searchRes.kind === "auth_error") {
              errors += 1;
              processed += 1;
              stoppedEarly = "auth_error";
              break;
            } else {
              errors += 1;
              processed += 1;
              if (searchRes.message === "time budget exceeded") {
                stoppedEarly = "budget";
                break;
              }
              continue;
            }
          }
        }

        const isoNow = new Date(now()).toISOString();
        if (!resolvedShow && !reusedRows) {
          await deps.repo.saveSourceMap({
            media_type: "ANIME",
            media_id: mediaId,
            source_name: MOTN_SOURCE_NAME,
            source_media_id: `unresolved:${mediaId}`,
            match_method: "id",
            confidence: 0,
            status: "unresolved",
            last_verified_at: isoNow,
            updated_at: isoNow,
          });
          unresolved += 1;
          processed += 1;
          continue;
        }

        let rowsToSave: ProviderAvailabilityUpsertRow[];
        let coveredCountries: string[];
        let sourceMediaId: string;

        if (resolvedFromCache) {
          reusedFromCache += 1;
        }

        if (reusedRows !== null) {
          rowsToSave = cloneRowsForMedia(reusedRows, mediaId, isoNow);
          coveredCountries = Array.from(new Set(rowsToSave.map((r) => r.country_code))).sort();
          sourceMediaId = sourceMapToSave?.source_media_id ?? cachedId ?? "sibling_cache";
        } else {
          const mapped = mapAllCountriesStreamingOptionsToRows({
            mediaType: "ANIME",
            mediaId,
            show: resolvedShow!,
            activeSlugs,
            seenAtIso: isoNow,
          });
          rowsToSave = mapped.rows;
          coveredCountries = mapped.countries;
          sourceMediaId = sourceMapToSave?.source_media_id ?? resolvedShow!.id;
        }

        if (sourceMapToSave) {
          await deps.repo.saveSourceMap(sourceMapToSave);
        }

        const replaced = await deps.repo.replaceAllCountriesAvailability(
          "ANIME",
          mediaId,
          rowsToSave,
        );
        rowsUpserted += replaced.upserted;
        rowsDeleted += replaced.deleted;
        for (const cc of coveredCountries) countriesCoveredSet.add(cc);

        ok += 1;
        processed += 1;
        pushTopSample({
          mediaId,
          title: seedDisplayTitle(candidate.seed) ?? resolvedShow?.title ?? null,
          sourceMediaId,
          matchMethod,
          countriesCount: coveredCountries.length,
          rowsUpserted: replaced.upserted,
          deProviders: summarizeDeProviders(rowsToSave),
        });
      } catch {
        errors += 1;
        processed += 1;
      }
    }

    return buildResponse({ candidatesConsidered: candidates.length });
  }

  // ---- Default queue mode ----
  const jobs = await deps.repo.claimJobs(workerId, limit, leaseSeconds);

  async function releaseRemaining(fromIdx: number, reason: string) {
    for (let j = fromIdx; j < jobs.length; j += 1) {
      const rem = jobs[j];
      try {
        await deps.repo.completeJob({
          mediaType: rem.media_type,
          mediaId: rem.media_id,
          countryCode: rem.country_code,
          workerId,
          status: "error",
          nextRefreshDays: 1,
          error: reason,
        });
      } catch {
        // Best-effort release; lease TTL expires automatically as fallback.
      }
    }
  }

  for (let i = 0; i < jobs.length; i += 1) {
    const job = jobs[i];
    if (stoppedEarly) {
      await releaseRemaining(i, `batch_aborted_${stoppedEarly}`);
      break;
    }
    if (isQuotaAtFloor()) {
      stoppedEarly = "quota_floor";
      await releaseRemaining(i, "batch_aborted_quota_floor");
      break;
    }
    if (apiCalls >= maxApiCalls) {
      stoppedEarly = "max_api_calls";
      await releaseRemaining(i, "batch_aborted_max_api_calls");
      break;
    }
    if (now() >= deadlineMs) {
      stoppedEarly = "budget";
      await releaseRemaining(i, "batch_aborted_budget");
      break;
    }

    const mediaType = job.media_type.toUpperCase();
    const countryCode = job.country_code.toUpperCase();

    if (mediaType !== "ANIME") {
      await deps.repo.completeJob({
        mediaType,
        mediaId: job.media_id,
        countryCode,
        workerId,
        status: "unresolved",
        nextRefreshDays: 30,
        error: "manga_not_supported",
      });
      processed += 1;
      unresolved += 1;
      continue;
    }

    try {
      let resolvedShow: MotnShow | null = null;
      let reusedRows: ProviderAvailabilityUpsertRow[] | null = null;
      let sourceMapToSave: SourceMapRow | null = null;
      let resolvedViaGlobal = false;
      let terminalError: { kind: "rate_limited" | "auth_error" | "error"; message: string } | null = null;

      // Tier 1: cached source mapping -> global 1-call fetch
      const cachedId = await deps.repo.loadCachedSourceId("ANIME", job.media_id);
      if (cachedId) {
        const tier1 = await resolveShowByIds({
          mediaId: job.media_id,
          candidateIds: [cachedId],
          countryCode: null,
          matchMethod: "id",
        });
        if (tier1.abortedBeforeCall) {
          stoppedEarly = tier1.abortedBeforeCall;
          await releaseRemaining(i, `batch_aborted_${stoppedEarly}`);
          break;
        }
        terminalError = tier1.terminalError;
        resolvedShow = tier1.show;
        reusedRows = tier1.reusedRows;
        resolvedViaGlobal = Boolean(tier1.show || tier1.reusedRows);
      }

      const seed = !resolvedShow && !reusedRows && !terminalError
        ? await deps.repo.loadAnimeSeed(job.media_id)
        : null;

      if (!resolvedShow && !reusedRows && !terminalError && !seed) {
        await deps.repo.completeJob({
          mediaType: "ANIME",
          mediaId: job.media_id,
          countryCode,
          workerId,
          status: "unresolved",
          nextRefreshDays: 14,
          error: "anime_seed_missing",
        });
        processed += 1;
        unresolved += 1;
        continue;
      }

      // Tier 2: Wikidata P4983 / P4947 TMDB ID candidates -> global 1-call fetch
      if (!resolvedShow && !reusedRows && !terminalError && seed && !stoppedEarly) {
        const wikidataPayload = await deps.repo.loadWikidataPayload(job.media_id);
        const candidates = extractWikidataTmdbCandidates(wikidataPayload, seed.format)
          .filter((cand) => cand !== cachedId);
        if (candidates.length > 0) {
          const tier2 = await resolveShowByIds({
            mediaId: job.media_id,
            candidateIds: candidates,
            countryCode: null,
            matchMethod: "id",
          });
          if (tier2.abortedBeforeCall) {
            stoppedEarly = tier2.abortedBeforeCall;
            await releaseRemaining(i, `batch_aborted_${stoppedEarly}`);
            break;
          }
          terminalError = tier2.terminalError;
          resolvedShow = tier2.show;
          reusedRows = tier2.reusedRows;
          sourceMapToSave = tier2.sourceMapToSave;
          resolvedViaGlobal = Boolean(tier2.show || tier2.reusedRows);
        }
      }

      // Tier 3: title + year search fallback, followed by global fetch when budget permits
      if (!resolvedShow && !reusedRows && !terminalError && seed && !stoppedEarly) {
        const searchTitle = seedDisplayTitle(seed);
        if (searchTitle) {
          if (isQuotaAtFloor()) {
            stoppedEarly = "quota_floor";
            await releaseRemaining(i, "batch_aborted_quota_floor");
            break;
          }
          if (apiCalls >= maxApiCalls || now() >= deadlineMs) {
            stoppedEarly = apiCalls >= maxApiCalls ? "max_api_calls" : "budget";
            await releaseRemaining(i, `batch_aborted_${stoppedEarly}`);
            break;
          }
          apiCalls += 1;
          const searchRes = await client.searchShowsByTitle(
            searchTitle,
            countryCode,
            expectedMotnShowType(seed.format),
            deadlineMs,
          );
          recordStopAfterCallIfNeeded();

          if (searchRes.kind === "ok") {
            const match = selectBestMotnMatch(seed, searchRes.shows);
            if (match) {
              if (apiCalls < maxApiCalls && now() < deadlineMs && !isQuotaAtFloor()) {
                apiCalls += 1;
                const globalRes = await client.fetchShowById(match.show.id, null, deadlineMs);
                recordStopAfterCallIfNeeded();
                if (globalRes.kind === "ok") {
                  resolvedShow = globalRes.show;
                  resolvedViaGlobal = true;
                  tmdbShowCache.set(match.show.id, globalRes.show);
                } else {
                  resolvedShow = match.show;
                }
              } else {
                resolvedShow = match.show;
              }
              const isoNow = new Date(now()).toISOString();
              sourceMapToSave = {
                media_type: "ANIME",
                media_id: job.media_id,
                source_name: MOTN_SOURCE_NAME,
                source_media_id: match.show.id,
                match_method: "title_year",
                confidence: match.confidence,
                status: "active",
                last_verified_at: isoNow,
                updated_at: isoNow,
              };
            }
          } else if (searchRes.kind === "rate_limited") {
            terminalError = { kind: "rate_limited", message: `rate_limited_${searchRes.retryAfterMs}ms` };
          } else if (searchRes.kind === "auth_error") {
            terminalError = { kind: "auth_error", message: `provider_auth_error_${searchRes.status}` };
          } else {
            terminalError = { kind: "error", message: sanitizeSecret(searchRes.message, deps.apiKey) };
          }
        }
      }

      if (terminalError) {
        const cleanMsg = sanitizeSecret(terminalError.message, deps.apiKey);
        await deps.repo.completeJob({
          mediaType: "ANIME",
          mediaId: job.media_id,
          countryCode,
          workerId,
          status: "error",
          nextRefreshDays: 1,
          error: cleanMsg,
        });
        processed += 1;
        errors += 1;

        if (
          terminalError.kind === "rate_limited" ||
          terminalError.kind === "auth_error" ||
          cleanMsg === "time budget exceeded"
        ) {
          stoppedEarly = terminalError.kind === "auth_error"
            ? "auth_error"
            : (terminalError.kind === "rate_limited" ? "rate_limited" : "budget");
          await releaseRemaining(i + 1, `batch_aborted_${stoppedEarly}`);
          break;
        }
        continue;
      }

      if (!resolvedShow && !reusedRows) {
        await deps.repo.completeJob({
          mediaType: "ANIME",
          mediaId: job.media_id,
          countryCode,
          workerId,
          status: "unresolved",
          nextRefreshDays: 14,
          error: "not_found_or_low_confidence",
        });
        processed += 1;
        unresolved += 1;
        continue;
      }

      const isoNow = new Date(now()).toISOString();
      if (sourceMapToSave) {
        await deps.repo.saveSourceMap(sourceMapToSave);
      }

      let rowsToSave: ProviderAvailabilityUpsertRow[];
      let replaced: { upserted: number; deleted: number };

      if (reusedRows !== null) {
        reusedFromCache += 1;
        rowsToSave = cloneRowsForMedia(reusedRows, job.media_id, isoNow);
        replaced = await deps.repo.replaceAllCountriesAvailability("ANIME", job.media_id, rowsToSave);
      } else if (resolvedViaGlobal) {
        const mapped = mapAllCountriesStreamingOptionsToRows({
          mediaType: "ANIME",
          mediaId: job.media_id,
          show: resolvedShow!,
          activeSlugs,
          seenAtIso: isoNow,
        });
        rowsToSave = mapped.rows;
        replaced = await deps.repo.replaceAllCountriesAvailability("ANIME", job.media_id, rowsToSave);
      } else {
        rowsToSave = mapStreamingOptionsToRows({
          mediaType: "ANIME",
          mediaId: job.media_id,
          countryCode,
          show: resolvedShow!,
          activeSlugs,
          seenAtIso: isoNow,
        });
        replaced = await deps.repo.replaceCountryAvailability("ANIME", job.media_id, countryCode, rowsToSave);
      }

      rowsUpserted += replaced.upserted;
      rowsDeleted += replaced.deleted;
      for (const r of rowsToSave) countriesCoveredSet.add(r.country_code);

      await deps.repo.completeJob({
        mediaType: "ANIME",
        mediaId: job.media_id,
        countryCode,
        workerId,
        status: "ok",
        nextRefreshDays: 30,
        error: null,
      });

      processed += 1;
      ok += 1;
      if (stoppedEarly) {
        await releaseRemaining(i + 1, `batch_aborted_${stoppedEarly}`);
        break;
      }
    } catch (err) {
      const msg = sanitizeSecret(err instanceof Error ? err.message : String(err), deps.apiKey);
      try {
        await deps.repo.completeJob({
          mediaType: "ANIME",
          mediaId: job.media_id,
          countryCode,
          workerId,
          status: "error",
          nextRefreshDays: 1,
          error: msg,
        });
      } catch {
        // Ignore follow-up completion failures so lease timeout can recover.
      }
      processed += 1;
      errors += 1;
    }
  }

  return buildResponse({ claimed: jobs.length });
}
