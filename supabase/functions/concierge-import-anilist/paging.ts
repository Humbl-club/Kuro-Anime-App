// AniList list paging. Fetch is injected; this module does not call the network itself.
// The query still asks for POINT_10 scores, list status, and seasonYear.
import type { AniListEntry, AniListMediaType, AniListStatus } from "./lines.ts";

const ANILIST_URL = "https://graphql.anilist.co";

export type AniListFetch = typeof fetch;

export type AniListErrorCode = "not_found" | "private_user" | "rate_limited" | "upstream";

export class AniListUpstreamError extends Error {
  readonly status: number;
  readonly code: AniListErrorCode;
  readonly retryAfterSeconds?: number;

  constructor(status: number, code: AniListErrorCode, message: string, retryAfterSeconds?: number) {
    super(message);
    this.name = "AniListUpstreamError";
    this.status = status;
    this.code = code;
    this.retryAfterSeconds = retryAfterSeconds;
  }
}

export type AniListMediaListSettings = {
  sectionOrder?: string[] | null;
  customLists?: string[] | null;
  splitCompletedSectionByFormat?: boolean | null;
  advancedScoring?: string[] | null;
  advancedScoringEnabled?: boolean | null;
};

export type AniListUserOptions = {
  scoreFormat?: string | null;
  rowOrder?: string | null;
  animeList?: AniListMediaListSettings | null;
  mangaList?: AniListMediaListSettings | null;
} | null;

export type FetchAniListPageOptions = {
  cachedUserOptions?: AniListUserOptions;
  includeUserOptions?: boolean;
  sleep?: (ms: number) => Promise<void>;
};

const defaultSleep = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));

function classifyGraphQLError(msg: string): AniListUpstreamError {
  const lower = msg.toLowerCase();
  if (lower.includes("not found") || lower.includes("invalid user")) {
    return new AniListUpstreamError(404, "not_found", "AniList user not found.");
  }
  if (lower.includes("private")) {
    return new AniListUpstreamError(403, "private_user", "This AniList profile or list is private.");
  }
  return new AniListUpstreamError(502, "upstream", `AniList GraphQL: ${msg}`);
}

export async function fetchAniListPage(
  fetchImpl: AniListFetch,
  username: string,
  type: AniListMediaType,
  statuses: AniListStatus[],
  page: number,
  perPage: number,
  sort: "MEDIA_ID" | "UPDATED_TIME_DESC" = "UPDATED_TIME_DESC",
  fetchOptions: FetchAniListPageOptions = {},
): Promise<{ entries: AniListEntry[]; hasNextPage: boolean; userOptions: AniListUserOptions }> {
  const includeUser = fetchOptions.includeUserOptions ?? (page === 1 && !fetchOptions.cachedUserOptions);
  const sleep = fetchOptions.sleep ?? defaultSleep;
  const userSelection = includeUser
    ? "\n      User(name: $username) { mediaListOptions { scoreFormat rowOrder animeList { sectionOrder customLists splitCompletedSectionByFormat advancedScoring advancedScoringEnabled } mangaList { sectionOrder customLists splitCompletedSectionByFormat advancedScoring advancedScoringEnabled } } }"
    : "";
  const query = `
    query($username: String, $type: MediaType, $page: Int, $perPage: Int, $statuses: [MediaListStatus]) {${userSelection}
      Page(page: $page, perPage: $perPage) {
        pageInfo { hasNextPage }
        mediaList(userName: $username, type: $type, status_in: $statuses, sort: ${sort}) {
          status
          progress
          progressVolumes
          repeat
          notes
          private
          hiddenFromStatusLists
          customLists(asArray: false)
          startedAt { year month day }
          completedAt { year month day }
          score(format: POINT_10)
          scoreRaw: score(format: POINT_100)
          original3: score(format: POINT_3)
          original5: score(format: POINT_5)
          original10: score(format: POINT_10)
          originalDecimal: score(format: POINT_10_DECIMAL)
          updatedAt
          media {
            id
            seasonYear
            startDate { year }
            format
            title { english romaji native }
          }
        }
      }
    }
  `;

  const body = JSON.stringify({
    query,
    variables: { username, type, page, perPage, statuses },
  });

  let res: Response | null = null;
  for (let attempt = 0; attempt < 3; attempt++) {
    res = await fetchImpl(ANILIST_URL, {
      method: "POST",
      headers: { "Content-Type": "application/json", "Accept": "application/json" },
      body,
    });
    if (res.status === 429) {
      const headerRetry = Number(res.headers.get("retry-after") ?? "2");
      const retrySeconds = Number.isFinite(headerRetry) && headerRetry > 0 ? Math.min(30, Math.ceil(headerRetry)) : 2;
      if (attempt < 2) {
        await res.body?.cancel?.().catch(() => {});
        await sleep(Math.min(5000, retrySeconds * 1000));
        continue;
      }
      await res.body?.cancel?.().catch(() => {});
      throw new AniListUpstreamError(
        429,
        "rate_limited",
        "AniList rate limit reached. Try again in a moment.",
        retrySeconds,
      );
    }
    break;
  }

  if (!res) {
    throw new AniListUpstreamError(502, "upstream", "AniList did not return a response.");
  }

  if (!res.ok) {
    const snippet = await res.text().catch(() => "");
    if (res.status === 404) {
      throw new AniListUpstreamError(404, "not_found", "AniList user not found.");
    }
    if (res.status === 403) {
      throw new AniListUpstreamError(403, "private_user", "This AniList profile or list is private.");
    }
    throw new AniListUpstreamError(502, "upstream", `AniList error ${res.status}: ${snippet.slice(0, 280)}`);
  }

  const jsonRes = await res.json();
  if (jsonRes?.errors?.length) {
    const msg = String(jsonRes.errors?.[0]?.message ?? "Unknown AniList error");
    throw classifyGraphQLError(msg);
  }

  const pageObj = jsonRes?.data?.Page;
  const options = (jsonRes?.data?.User?.mediaListOptions as AniListUserOptions | undefined) ??
    fetchOptions.cachedUserOptions ?? null;
  const entryOptions = type === "ANIME" ? options?.animeList : options?.mangaList;
  const entries = ((pageObj?.mediaList ?? []) as AniListEntry[]).map((entry) => {
    const rawByFormat: Record<string, number | null | undefined> = {
      POINT_3: entry.original3, POINT_5: entry.original5, POINT_10: entry.original10,
      POINT_10_DECIMAL: entry.originalDecimal, POINT_100: entry.scoreRaw,
    };
    const format = String(options?.scoreFormat ?? "");
    return {
      ...entry,
      scoreRaw: format in rawByFormat ? rawByFormat[format] ?? null : entry.scoreRaw,
      scoreFormat: format in rawByFormat ? format : undefined,
      customListOrder: entryOptions?.customLists ?? undefined,
      sourceListOptions: options
        ? JSON.stringify({ scoreFormat: options.scoreFormat, rowOrder: options.rowOrder, ...entryOptions })
        : undefined,
    };
  });
  const hasNextPage = Boolean(pageObj?.pageInfo?.hasNextPage);
  return { entries, hasNextPage, userOptions: options };
}
