import { parseRetryAfter } from "../_shared/anilist_client.ts";
import { readBounded } from "../_shared/polite_fetch.ts";

export const MOTN_BASE_URL = "https://streaming-availability.p.rapidapi.com";
export const MOTN_RAPIDAPI_HOST = "streaming-availability.p.rapidapi.com";
export const MOTN_SOURCE_NAME = "movie_of_the_night";
export const MOTN_ATTRIBUTION_NAME = "Movie of the Night";

const ALLOWED_AVAILABILITY_TYPES = new Set([
  "subscription",
  "free",
  "addon",
  "rent",
  "buy",
]);

const SERVICE_ALIASES: Record<string, string> = {
  crunchyroll: "crunchyroll",
  netflix: "netflix",
  prime: "amazon",
  amazon: "amazon",
  primevideo: "amazon",
  disney: "disney",
  disneyplus: "disney",
  apple: "apple",
  appletv: "apple",
  appletvplus: "apple",
  hulu: "hulu",
  max: "max",
  hbo: "max",
  hbomax: "max",
  hidive: "hidive",
  youtube: "youtube",
  rtl: "rtlplus",
  rtlplus: "rtlplus",
};

const ISO_639_2_TO_1: Record<string, string> = {
  jpn: "ja",
  deu: "de",
  ger: "de",
  eng: "en",
  fra: "fr",
  fre: "fr",
  spa: "es",
  ita: "it",
  por: "pt",
  kor: "ko",
  zho: "zh",
  chi: "zh",
  cmn: "zh",
  yue: "zh",
  nld: "nl",
  dut: "nl",
  pol: "pl",
  rus: "ru",
  ara: "ar",
  tur: "tr",
  swe: "sv",
  nor: "no",
  nob: "no",
  nno: "no",
  dan: "da",
  fin: "fi",
  ces: "cs",
  cze: "cs",
  hun: "hu",
  ron: "ro",
  rum: "ro",
  ell: "el",
  gre: "el",
  heb: "he",
  hin: "hi",
  tha: "th",
  vie: "vi",
  ind: "id",
  ukr: "uk",
  msa: "ms",
  may: "ms",
  tam: "ta",
  tel: "te",
  ben: "bn",
  fil: "tl",
  tgl: "tl",
  cat: "ca",
  hrv: "hr",
  slk: "sk",
  slo: "sk",
  slv: "sl",
  bul: "bg",
  lit: "lt",
  lav: "lv",
  est: "et",
  srp: "sr",
  isl: "is",
  ice: "is",
  fas: "fa",
  per: "fa",
  mal: "ml",
  kan: "kn",
  mar: "mr",
  pan: "pa",
  urd: "ur",
  baq: "eu",
  eus: "eu",
  glg: "gl",
  cym: "cy",
  wel: "cy",
  gle: "ga",
};

export interface MotnLocale {
  language?: string | null;
  region?: string | null;
}

export interface MotnAudio {
  language?: string | null;
  region?: string | null;
  locale?: MotnLocale | null;
}

export interface MotnSubtitle {
  language?: string | null;
  region?: string | null;
  closedCaptions?: boolean | null;
  locale?: MotnLocale | null;
}

export interface MotnService {
  id?: string | null;
  name?: string | null;
}

export interface MotnStreamingOption {
  service?: MotnService | null;
  addon?: MotnService | null;
  type?: string | null;
  link?: string | null;
  videoLink?: string | null;
  audios?: MotnAudio[] | null;
  subtitles?: MotnSubtitle[] | null;
}

export interface MotnShow {
  id: string;
  showType?: string | null;
  title?: string | null;
  originalTitle?: string | null;
  releaseYear?: number | null;
  firstAirYear?: number | null;
  imdbId?: string | null;
  tmdbId?: string | null;
  streamingOptions?: Record<string, MotnStreamingOption[] | undefined> | null;
}

export type MotnLookupResult =
  | { kind: "ok"; show: MotnShow }
  | { kind: "not_found" }
  | { kind: "rate_limited"; retryAfterMs: number }
  | { kind: "auth_error"; status: number }
  | { kind: "error"; status: number | null; message: string };

export type MotnSearchResult =
  | { kind: "ok"; shows: MotnShow[] }
  | { kind: "rate_limited"; retryAfterMs: number }
  | { kind: "auth_error"; status: number }
  | { kind: "error"; status: number | null; message: string };

export interface AnimeMetadataSeed {
  id: number;
  title_english?: string | null;
  title_romaji?: string | null;
  title_native?: string | null;
  format?: string | null;
  season_year?: number | null;
  start_date_year?: number | null;
}

export interface ProviderAvailabilityUpsertRow {
  media_type: "ANIME" | "MANGA";
  media_id: number;
  provider_slug: string;
  country_code: string;
  availability_type: string;
  audio_langs: string[];
  subtitle_langs: string[];
  deep_link_url: string | null;
  web_url: string | null;
  source_name: string;
  source_offer_id: string | null;
  last_seen_at: string;
  updated_at: string;
}

export interface MotnQuota {
  limit: number | null;
  remaining: number | null;
}

export interface MotnClient {
  fetchShowById(showId: string, countryCode?: string | null, deadlineMs?: number): Promise<MotnLookupResult>;
  searchShowsByTitle(
    title: string,
    countryCode: string,
    showType: "series" | "movie" | null,
    deadlineMs?: number,
  ): Promise<MotnSearchResult>;
  getQuota(): MotnQuota;
}

export interface MotnClientOptions {
  apiKey: string;
  fetchImpl?: typeof fetch;
  sleep?: (ms: number) => Promise<void>;
  now?: () => number;
  minIntervalMs?: number;
  timeoutMs?: number;
  maxBytes?: number;
}

export function sanitizeSecret(text: string, secret: string | null | undefined): string {
  const clean = secret && secret.length > 0 ? text.split(secret).join("[REDACTED]") : text;
  return clean.length > 240 ? `${clean.slice(0, 237)}...` : clean;
}

export function normalizeMotnLanguage(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  let token = raw.trim().toLowerCase();
  if (!token) return null;
  const sepIdx = token.search(/[-_]/);
  if (sepIdx > 0) token = token.slice(0, sepIdx);
  if (ISO_639_2_TO_1[token]) return ISO_639_2_TO_1[token];
  if (/^[a-z]{2}$/.test(token)) return token;
  return null;
}

function validatedHttpsUrl(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;
  try {
    const parsed = new URL(trimmed);
    if (parsed.protocol !== "https:") return null;
    return parsed.toString();
  } catch {
    return null;
  }
}

function encodeShowPath(showId: string): string | null {
  const trimmed = showId.trim();
  if (!trimmed) return null;
  const parts = trimmed.split("/");
  if (parts.some((p) => !p || p === "." || p === "..")) return null;
  return parts.map(encodeURIComponent).join("/");
}

export function createMotnClient(options: MotnClientOptions): MotnClient {
  const apiKey = options.apiKey;
  const fetchImpl = options.fetchImpl ?? globalThis.fetch.bind(globalThis);
  const sleep = options.sleep ?? ((ms: number) => new Promise((resolve) => setTimeout(resolve, ms)));
  const now = options.now ?? Date.now;
  const minIntervalMs = Math.max(0, options.minIntervalMs ?? 350);
  const timeoutMs = Math.max(1000, options.timeoutMs ?? 25_000);
  const maxBytes = Math.max(4096, options.maxBytes ?? 4 * 1024 * 1024);

  let nextAllowedAt = 0;
  let quotaLimit: number | null = null;
  let quotaRemaining: number | null = null;

  function parseNonNegativeHeaderInt(value: string | null): number | null {
    if (!value) return null;
    const parsed = Number.parseInt(value.trim(), 10);
    return Number.isFinite(parsed) && parsed >= 0 ? parsed : null;
  }

  function recordQuotaHeaders(headers: Headers) {
    const limit = parseNonNegativeHeaderInt(headers.get("x-ratelimit-api-request-limit"));
    const remaining = parseNonNegativeHeaderInt(headers.get("x-ratelimit-api-request-remaining"));
    if (limit !== null) quotaLimit = limit;
    if (remaining !== null) quotaRemaining = remaining;
  }

  async function requestJson(
    url: string,
    deadlineMs?: number,
  ): Promise<
    | { kind: "ok"; data: unknown }
    | { kind: "not_found" }
    | { kind: "rate_limited"; retryAfterMs: number }
    | { kind: "auth_error"; status: number }
    | { kind: "error"; status: number | null; message: string }
  > {
    const nowMs = now();
    const waitMs = Math.max(0, nextAllowedAt - nowMs);
    if (deadlineMs !== undefined && nowMs + waitMs >= deadlineMs) {
      return { kind: "error", status: null, message: "time budget exceeded" };
    }
    if (waitMs > 0) {
      await sleep(waitMs);
    }
    nextAllowedAt = now() + minIntervalMs;

    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
      const response = await fetchImpl(url, {
        method: "GET",
        headers: {
          "X-RapidAPI-Key": apiKey,
          "X-RapidAPI-Host": MOTN_RAPIDAPI_HOST,
          "Accept": "application/json",
          "User-Agent": "Kuro-Anime-Tracker/1.0",
        },
        signal: controller.signal,
      });

      recordQuotaHeaders(response.headers);

      if (response.status === 401 || response.status === 403) {
        await response.body?.cancel().catch(() => {});
        return { kind: "auth_error", status: response.status };
      }
      if (response.status === 404) {
        await response.body?.cancel().catch(() => {});
        return { kind: "not_found" };
      }
      if (response.status === 429) {
        const retryAfterMs = parseRetryAfter(response.headers.get("retry-after"), now()) ?? 60_000;
        await response.body?.cancel().catch(() => {});
        return { kind: "rate_limited", retryAfterMs };
      }

      const bodyText = await readBounded(response, maxBytes);
      if (response.status < 200 || response.status >= 300) {
        return {
          kind: "error",
          status: response.status,
          message: sanitizeSecret(`HTTP ${response.status}: ${bodyText}`, apiKey),
        };
      }
      try {
        return { kind: "ok", data: JSON.parse(bodyText) };
      } catch (err) {
        return {
          kind: "error",
          status: response.status,
          message: sanitizeSecret(`invalid JSON response: ${err instanceof Error ? err.message : String(err)}`, apiKey),
        };
      }
    } catch (err) {
      return {
        kind: "error",
        status: null,
        message: sanitizeSecret(err instanceof Error ? err.message : String(err), apiKey),
      };
    } finally {
      clearTimeout(timer);
    }
  }

  return {
    async fetchShowById(showId: string, countryCode?: string | null, deadlineMs?: number): Promise<MotnLookupResult> {
      const encodedPath = encodeShowPath(showId);
      const trimmedCountry = countryCode?.trim().toLowerCase() ?? "";
      if (!encodedPath || (trimmedCountry.length > 0 && !/^[a-z]{2}$/.test(trimmedCountry))) {
        return { kind: "error", status: null, message: "invalid showId or countryCode" };
      }
      const query = trimmedCountry
        ? `country=${trimmedCountry}&series_granularity=show`
        : "series_granularity=show";
      const url = `${MOTN_BASE_URL}/shows/${encodedPath}?${query}`;
      const res = await requestJson(url, deadlineMs);
      if (res.kind !== "ok") return res;
      if (!res.data || typeof res.data !== "object" || typeof (res.data as { id?: unknown }).id !== "string") {
        return { kind: "error", status: 200, message: "malformed show payload" };
      }
      return { kind: "ok", show: res.data as MotnShow };
    },

    async searchShowsByTitle(
      title: string,
      countryCode: string,
      showType: "series" | "movie" | null,
      deadlineMs?: number,
    ): Promise<MotnSearchResult> {
      const cleanTitle = title.trim();
      const cc = countryCode.trim().toLowerCase();
      if (!cleanTitle || !/^[a-z]{2}$/.test(cc)) {
        return { kind: "error", status: null, message: "invalid search title or countryCode" };
      }
      const params = new URLSearchParams({
        title: cleanTitle,
        country: cc,
        series_granularity: "show",
      });
      if (showType) params.set("show_type", showType);
      const url = `${MOTN_BASE_URL}/shows/search/title?${params.toString()}`;
      const res = await requestJson(url, deadlineMs);
      if (res.kind === "not_found") return { kind: "ok", shows: [] };
      if (res.kind !== "ok") return res;
      if (!Array.isArray(res.data)) {
        return { kind: "error", status: 200, message: "malformed search payload" };
      }
      const shows = res.data.filter((item): item is MotnShow =>
        Boolean(item && typeof item === "object" && typeof (item as { id?: unknown }).id === "string")
      );
      return { kind: "ok", shows };
    },

    getQuota(): MotnQuota {
      return { limit: quotaLimit, remaining: quotaRemaining };
    },
  };
}

function readStringValues(raw: unknown): string[] {
  if (typeof raw === "string") return [raw];
  if (Array.isArray(raw)) return raw.filter((v): v is string => typeof v === "string");
  return [];
}

/** Extracts prioritized TMDB show IDs (`tv/<id>`, `movie/<id>`) from a raw Wikidata source record payload. */
export function extractWikidataTmdbCandidates(payload: unknown, format: string | null | undefined): string[] {
  if (!payload || typeof payload !== "object") return [];
  const props = (payload as { props?: Record<string, unknown> }).props;
  if (!props || typeof props !== "object") return [];

  const tvIds = readStringValues(props.P4983)
    .map((v) => v.trim())
    .filter((v) => /^\d+$/.test(v))
    .map((v) => `tv/${v}`);
  const movieIds = readStringValues(props.P4947)
    .map((v) => v.trim())
    .filter((v) => /^\d+$/.test(v))
    .map((v) => `movie/${v}`);

  const ordered = format?.trim().toUpperCase() === "MOVIE"
    ? [...movieIds, ...tvIds]
    : [...tvIds, ...movieIds];

  return Array.from(new Set(ordered));
}

function normalizeTitle(raw: string | null | undefined): string {
  if (!raw) return "";
  return raw
    .normalize("NFKD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, " ")
    .trim();
}

function tokenJaccard(a: string, b: string): number {
  const setA = new Set(a.split(" ").filter(Boolean));
  const setB = new Set(b.split(" ").filter(Boolean));
  if (setA.size === 0 || setB.size === 0) return 0;
  let inter = 0;
  for (const t of setA) if (setB.has(t)) inter += 1;
  const union = setA.size + setB.size - inter;
  return union === 0 ? 0 : inter / union;
}

export function expectedMotnShowType(format: string | null | undefined): "series" | "movie" | null {
  const f = format?.trim().toUpperCase() ?? "";
  if (!f) return null;
  if (f === "MOVIE") return "movie";
  if (f === "TV" || f === "TV_SHORT" || f === "ONA" || f === "OVA" || f === "SPECIAL") return "series";
  return null;
}

export function selectBestMotnMatch(
  seed: AnimeMetadataSeed,
  candidates: MotnShow[],
): { show: MotnShow; confidence: number } | null {
  const eng = normalizeTitle(seed.title_english);
  const rom = normalizeTitle(seed.title_romaji);
  const nat = normalizeTitle(seed.title_native);
  const seedTitles = Array.from(new Set([eng, rom, nat].filter(Boolean)));
  if (seedTitles.length === 0) return null;

  const expectedType = expectedMotnShowType(seed.format);
  const seedYear = typeof seed.season_year === "number"
    ? seed.season_year
    : (typeof seed.start_date_year === "number" ? seed.start_date_year : null);

  let best: { show: MotnShow; confidence: number } | null = null;

  for (const show of candidates) {
    const candTitles = Array.from(
      new Set([normalizeTitle(show.title), normalizeTitle(show.originalTitle)].filter(Boolean)),
    );
    if (candTitles.length === 0) continue;

    const exactNative = Boolean(nat && candTitles.includes(nat));
    let titleScore = 0;
    if (exactNative) {
      titleScore = 1.0;
    } else if ((eng && candTitles.includes(eng)) || (rom && candTitles.includes(rom))) {
      titleScore = 0.98;
    } else {
      for (const s of seedTitles) {
        for (const c of candTitles) {
          const jac = tokenJaccard(s, c);
          if (jac >= 0.8) titleScore = Math.max(titleScore, 0.85 + (jac - 0.8) * 0.5);
        }
      }
    }

    if (titleScore < 0.85) continue;

    const showType = show.showType?.trim().toLowerCase() ?? "";
    const typeKnown = Boolean(expectedType && (showType === "series" || showType === "movie"));
    const typeMatches = !typeKnown || showType === expectedType;
    if (typeKnown && !typeMatches) {
      titleScore -= 0.25;
    } else if (typeKnown && typeMatches) {
      titleScore = Math.min(1.0, titleScore + 0.01);
    }

    const candYear = (showType === "movie" ? show.releaseYear : show.firstAirYear) ??
      show.releaseYear ??
      show.firstAirYear ??
      null;
    if (seedYear !== null && typeof candYear === "number" && Number.isFinite(candYear)) {
      const diff = Math.abs(seedYear - candYear);
      if (diff > 2 && !(exactNative && typeMatches)) continue;
      if (diff === 0) titleScore = Math.min(1.0, titleScore + 0.02);
      else if (diff === 2) titleScore -= 0.05;
    }

    const confidence = Math.max(0, Math.min(1, Number(titleScore.toFixed(3))));
    if (confidence < 0.85) continue;
    if (!best || confidence > best.confidence) {
      best = { show, confidence };
    }
  }

  return best;
}

export function mapMotnServiceSlug(
  option: MotnStreamingOption,
  activeSlugs: ReadonlySet<string>,
): string | null {
  const resolveAlias = (rawId: string | null | undefined, stripCountrySuffix = false): string | null => {
    const clean = rawId?.trim().toLowerCase().replace(/[^a-z0-9_-]/g, "") ?? "";
    if (!clean) return null;
    const mapped = SERVICE_ALIASES[clean] ?? clean;
    if (activeSlugs.has(mapped)) return mapped;
    if (stripCountrySuffix && clean.length > 4 && /[a-z]{2}$/.test(clean)) {
      const base = clean.slice(0, -2);
      const baseMapped = SERVICE_ALIASES[base] ?? base;
      if (activeSlugs.has(baseMapped)) return baseMapped;
    }
    return null;
  };

  // Resolve primary platform first so e.g. Prime Video add-on URLs (`amazon.de` + addon `crunchyrollde`)
  // stay under `"amazon"` (`availability_type: "addon"`) instead of colliding with direct `"crunchyroll"`.
  const serviceSlug = resolveAlias(option.service?.id, false);
  if (serviceSlug) return serviceSlug;

  if (option.type?.trim().toLowerCase() === "addon") {
    return resolveAlias(option.addon?.id, true);
  }
  return null;
}

/** Maps all valid 2-letter countries present in `show.streamingOptions` into DB upsert rows. */
export function mapAllCountriesStreamingOptionsToRows(params: {
  mediaType: "ANIME" | "MANGA";
  mediaId: number;
  show: MotnShow;
  activeSlugs: ReadonlySet<string>;
  seenAtIso: string;
}): { rows: ProviderAvailabilityUpsertRow[]; countries: string[] } {
  const optionsMap = params.show.streamingOptions ?? {};
  const seenCountries = new Set<string>();
  const rows: ProviderAvailabilityUpsertRow[] = [];

  for (const rawKey of Object.keys(optionsMap)) {
    const ccUpper = rawKey.trim().toUpperCase();
    if (!/^[A-Z]{2}$/.test(ccUpper) || seenCountries.has(ccUpper)) continue;
    seenCountries.add(ccUpper);

    const countryRows = mapStreamingOptionsToRows({
      mediaType: params.mediaType,
      mediaId: params.mediaId,
      countryCode: ccUpper,
      show: params.show,
      activeSlugs: params.activeSlugs,
      seenAtIso: params.seenAtIso,
    });
    if (countryRows.length > 0) {
      rows.push(...countryRows);
    }
  }

  const coveredCountries = Array.from(new Set(rows.map((r) => r.country_code))).sort();
  return { rows, countries: coveredCountries };
}

export function mapStreamingOptionsToRows(params: {
  mediaType: "ANIME" | "MANGA";
  mediaId: number;
  countryCode: string;
  show: MotnShow;
  activeSlugs: ReadonlySet<string>;
  seenAtIso: string;
}): ProviderAvailabilityUpsertRow[] {
  const ccUpper = params.countryCode.trim().toUpperCase();
  const ccLower = ccUpper.toLowerCase();
  const optionsMap = params.show.streamingOptions ?? {};
  const rawOptions = optionsMap[ccLower] ?? optionsMap[ccUpper] ?? [];
  if (!Array.isArray(rawOptions) || rawOptions.length === 0) return [];

  const merged = new Map<
    string,
    {
      providerSlug: string;
      availabilityType: string;
      audios: Set<string>;
      subtitles: Set<string>;
      webUrl: string;
      deepLinkUrl: string | null;
      offerId: string | null;
    }
  >();

  for (const option of rawOptions) {
    if (!option || typeof option !== "object") continue;
    const availType = option.type?.trim().toLowerCase() ?? "subscription";
    if (!ALLOWED_AVAILABILITY_TYPES.has(availType)) continue;

    const slug = mapMotnServiceSlug(option, params.activeSlugs);
    if (!slug) continue;

    const linkUrl = validatedHttpsUrl(option.link);
    const videoUrl = validatedHttpsUrl(option.videoLink);
    const webUrl = linkUrl ?? videoUrl;
    if (!webUrl) continue;
    const deepLinkUrl = videoUrl ?? webUrl;

    const key = `${slug}::${availType}`;
    const entry = merged.get(key) ?? {
      providerSlug: slug,
      availabilityType: availType,
      audios: new Set<string>(),
      subtitles: new Set<string>(),
      webUrl,
      deepLinkUrl,
      offerId: `${params.show.id}:${ccUpper}:${slug}:${availType}`,
    };

    for (const audio of option.audios ?? []) {
      const code = normalizeMotnLanguage(audio?.language ?? audio?.locale?.language);
      if (code) entry.audios.add(code);
    }
    for (const sub of option.subtitles ?? []) {
      const code = normalizeMotnLanguage(sub?.locale?.language ?? sub?.language);
      if (code) entry.subtitles.add(code);
    }

    merged.set(key, entry);
  }

  return Array.from(merged.values()).map((entry) => ({
    media_type: params.mediaType,
    media_id: params.mediaId,
    provider_slug: entry.providerSlug,
    country_code: ccUpper,
    availability_type: entry.availabilityType,
    audio_langs: Array.from(entry.audios).sort(),
    subtitle_langs: Array.from(entry.subtitles).sort(),
    deep_link_url: entry.deepLinkUrl,
    web_url: entry.webUrl,
    source_name: MOTN_SOURCE_NAME,
    source_offer_id: entry.offerId,
    last_seen_at: params.seenAtIso,
    updated_at: params.seenAtIso,
  }));
}
