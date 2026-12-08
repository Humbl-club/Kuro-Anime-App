// Offline tests for legal MangaUpdates chapter release enrichment (`upsert_manga_chapter_release_v1`).
// Covers valid chapter upsert, ignoring missing/invalid chapter numbers, zero destructive overwrite,
// best-effort RPC failure isolation, and dryRun suppression. No network, no database.
import { strict as assert } from "node:assert";
import { AniListLimiter, createAniListClient } from "../_shared/anilist_client.ts";
import { FIELD_GROUP_NAMES } from "../_shared/catalogue/field_groups.ts";
import { createPoliteClient, PoliteLimiter } from "../_shared/polite_fetch.ts";
import { queryFake as baseQueryFake, type FakeOptions } from "../_shared/test_query_fake.ts";
import { run } from "./handler.ts";
import { extractChapterReleasesForUpsert, sanitizeChapterTitle } from "./manga.ts";

const NOW = Date.parse("2026-11-01T10:00:00Z");
const OFFICIAL_GROUP = 101;
const SERIES_ID = 55099564912;

const SERIES = {
  series_id: SERIES_ID,
  title: "One Piece",
  url: "https://www.mangaupdates.com/series/pb8uwds/one-piece",
  latest_chapter: 1196,
  status: "115 Volumes (Ongoing)",
  completed: false,
};

function cutoverRows(modes: Record<string, string> = {}) {
  return FIELD_GROUP_NAMES.map((g) => ({ field_group: g, mode: modes[g] ?? "anilist" }));
}

function queryFake(opts: FakeOptions & { modes?: Record<string, string> } = {}) {
  const { modes, ...rest } = opts;
  return baseQueryFake({
    ...rest,
    tables: { catalogue_cutover: cutoverRows(modes), ...(rest.tables ?? {}) },
  });
}

function lockRpc(state: { held: Set<string> }) {
  return {
    acquire_import_lock: (args: Record<string, unknown>) => {
      const key = String(args.p_key);
      if (state.held.has(key)) return { data: false, error: null };
      state.held.add(key);
      return { data: true, error: null };
    },
    release_import_lock: (args: Record<string, unknown>) => {
      state.held.delete(String(args.p_key));
      return { data: null, error: null };
    },
  };
}

function clients(muBodies: unknown[]) {
  let clock = NOW;
  const queue = [...muBodies];
  return {
    anilist: createAniListClient({
      limiter: new AniListLimiter(0),
      sleep: () => Promise.resolve(),
      now: () => clock,
      random: () => 0,
      fetch: () => Promise.reject(new Error("unexpected anilist call")),
    }),
    mangaUpdates: createPoliteClient({
      limiter: new PoliteLimiter(1_000),
      sleep: (ms) => {
        clock += ms;
        return Promise.resolve();
      },
      now: () => clock,
      random: () => 0,
      fetch: () => {
        const body = queue.shift();
        if (!body) return Promise.reject(new Error("unexpected mu call"));
        return Promise.resolve(new Response(JSON.stringify(body), {
          status: 200,
          headers: { "Content-Type": "application/json" },
        }));
      },
    }),
    now: () => NOW,
  };
}

Deno.test("manga chapter enrichment: calls upsert_manga_chapter_release_v1 for mapped integer chapters with dates and real titles", async () => {
  const locks = { held: new Set<string>() };
  const fake = queryFake({
    tables: {
      manga: [{ id: 5, status: "RELEASING", popularity: 100, chapters: null, volumes: 114, latest_chapter: 1190 }],
      catalogue_id_links: [
        { kind: "manga", kuro_id: 5, source: "mangaupdates", source_key: String(SERIES_ID), status: "accepted" },
      ],
    },
    rpc: lockRpc(locks),
  });
  const releases = {
    results: [
      {
        record: {
          chapter: "1196",
          release_date: "2026-10-25",
          chapter_title: "Elbaph's Sun",
          groups: [{ group_id: OFFICIAL_GROUP }],
        },
        metadata: { series: { series_id: SERIES_ID } },
      },
      {
        record: {
          chapter: "1195",
          release_date: "2026-10-18",
          title: "One Piece",
          groups: [{ group_id: OFFICIAL_GROUP }],
        },
        metadata: { series: { series_id: SERIES_ID } },
      },
    ],
  };

  const res = await run(
    { mode: "manga" },
    {
      supabase: fake.client,
      ...clients([SERIES, releases]),
      muOfficialGroupIds: [OFFICIAL_GROUP],
      readMangaDexLinks: () => Promise.resolve(null),
    },
  );
  const out = await res.json();
  assert.equal(res.status, 200, JSON.stringify(out));
  assert.equal(out.results.chaptersUpserted, 2);

  const calls = fake.rpcCalls("upsert_manga_chapter_release_v1");
  assert.deepEqual(calls, [
    { p_manga_id: 5, p_chapter_number: 1196, p_release_date: "2026-10-25", p_title: "Elbaph's Sun" },
    { p_manga_id: 5, p_chapter_number: 1195, p_release_date: "2026-10-18", p_title: null },
  ]);
  assert.equal(locks.held.size, 0);
});

Deno.test("manga chapter enrichment: ignores missing, fractional, zero, future, and non-official chapter numbers", async () => {
  const locks = { held: new Set<string>() };
  const fake = queryFake({
    tables: {
      manga: [{ id: 5, status: "RELEASING", popularity: 100, chapters: null, volumes: 114 }],
      catalogue_id_links: [
        { kind: "manga", kuro_id: 5, source: "mangaupdates", source_key: String(SERIES_ID), status: "accepted" },
      ],
    },
    rpc: lockRpc(locks),
  });
  const releases = {
    results: [
      { record: { chapter: null, release_date: "2026-10-25", groups: [{ group_id: OFFICIAL_GROUP }] }, metadata: { series: { series_id: SERIES_ID } } },
      { record: { chapter: "", release_date: "2026-10-25", groups: [{ group_id: OFFICIAL_GROUP }] }, metadata: { series: { series_id: SERIES_ID } } },
      { record: { chapter: "Oneshot", release_date: "2026-10-25", groups: [{ group_id: OFFICIAL_GROUP }] }, metadata: { series: { series_id: SERIES_ID } } },
      { record: { chapter: "0", release_date: "2026-10-25", groups: [{ group_id: OFFICIAL_GROUP }] }, metadata: { series: { series_id: SERIES_ID } } },
      { record: { chapter: "10.5", release_date: "2026-10-25", groups: [{ group_id: OFFICIAL_GROUP }] }, metadata: { series: { series_id: SERIES_ID } } },
      { record: { chapter: "12", release_date: "2026-11-15", groups: [{ group_id: OFFICIAL_GROUP }] }, metadata: { series: { series_id: SERIES_ID } } },
      { record: { chapter: "11", release_date: "2026-10-20", groups: [{ group_id: 999 }] }, metadata: { series: { series_id: SERIES_ID } } },
    ],
  };

  assert.deepEqual(
    extractChapterReleasesForUpsert(releases.results, SERIES_ID, new Set([OFFICIAL_GROUP]), "2026-11-01", "One Piece"),
    [],
  );

  const res = await run(
    { mode: "manga" },
    {
      supabase: fake.client,
      ...clients([SERIES, releases]),
      muOfficialGroupIds: [OFFICIAL_GROUP],
      readMangaDexLinks: () => Promise.resolve(null),
    },
  );
  const out = await res.json();
  assert.equal(res.status, 200, JSON.stringify(out));
  assert.equal(out.results.chaptersUpserted, 0);
  assert.equal(fake.rpcCalls("upsert_manga_chapter_release_v1").length, 0);
});

Deno.test("manga chapter enrichment: zero destructive overwrite on titles/dates and dryRun skips RPC", async () => {
  assert.equal(sanitizeChapterTitle("Chapter 5", "One Piece"), null);
  assert.equal(sanitizeChapterTitle("ch. 12", "One Piece"), null);
  assert.equal(sanitizeChapterTitle("One Piece", "One Piece"), null);
  assert.equal(sanitizeChapterTitle("   ", "One Piece"), null);
  assert.equal(sanitizeChapterTitle("Romance Dawn", "One Piece"), "Romance Dawn");

  const chapterStore = new Map<string, { title: string | null; release_date: string | null }>([
    ["5:1", { title: "Romance Dawn", release_date: "1997-07-22" }],
    ["5:2", { title: "Chapter 2", release_date: null }],
  ]);

  const locks = { held: new Set<string>() };
  const fake = queryFake({
    tables: {
      manga: [{ id: 5, status: "RELEASING", popularity: 100, chapters: null, volumes: 114 }],
      catalogue_id_links: [
        { kind: "manga", kuro_id: 5, source: "mangaupdates", source_key: String(SERIES_ID), status: "accepted" },
      ],
    },
    rpc: {
      ...lockRpc(locks),
      upsert_manga_chapter_release_v1: (args: Record<string, unknown>) => {
        const key = `${args.p_manga_id}:${args.p_chapter_number}`;
        const existing = chapterStore.get(key);
        const incomingTitle = typeof args.p_title === "string" && args.p_title.trim() ? args.p_title.trim() : null;
        const incomingDate = String(args.p_release_date);
        if (!existing) {
          chapterStore.set(key, {
            title: incomingTitle ?? `Chapter ${args.p_chapter_number}`,
            release_date: incomingDate,
          });
        } else {
          const isPlaceholder = existing.title == null || existing.title.trim() === "" || /^chapter\s*\d+$/i.test(existing.title);
          chapterStore.set(key, {
            title: incomingTitle && !/^chapter\s*\d+$/i.test(incomingTitle) && isPlaceholder ? incomingTitle : existing.title,
            release_date: existing.release_date ?? incomingDate,
          });
        }
        return { data: { upserted: true }, error: null };
      },
    },
  });

  const releases = {
    results: [
      {
        record: {
          chapter: "1",
          release_date: "2026-10-01",
          chapter_title: "Different Title",
          groups: [{ group_id: OFFICIAL_GROUP }],
        },
        metadata: { series: { series_id: SERIES_ID } },
      },
      {
        record: {
          chapter: "2",
          release_date: "2026-10-08",
          chapter_title: "They Call Him Straw Hat Luffy",
          groups: [{ group_id: OFFICIAL_GROUP }],
        },
        metadata: { series: { series_id: SERIES_ID } },
      },
      {
        record: {
          chapter: "3",
          release_date: "2026-10-15",
          chapter_title: "Chapter 3",
          groups: [{ group_id: OFFICIAL_GROUP }],
        },
        metadata: { series: { series_id: SERIES_ID } },
      },
    ],
  };

  // dryRun must write nothing
  const dryRes = await run(
    { mode: "manga", dryRun: true },
    {
      supabase: fake.client,
      ...clients([SERIES, releases]),
      muOfficialGroupIds: [OFFICIAL_GROUP],
      readMangaDexLinks: () => Promise.resolve(null),
    },
  );
  assert.equal(dryRes.status, 200);
  assert.equal(fake.rpcCalls("upsert_manga_chapter_release_v1").length, 0);

  // Live run preserves ch 1's existing title/date, upgrades ch 2's placeholder/null date, and inserts ch 3 with default label
  const liveRes = await run(
    { mode: "manga" },
    {
      supabase: fake.client,
      ...clients([SERIES, releases]),
      muOfficialGroupIds: [OFFICIAL_GROUP],
      readMangaDexLinks: () => Promise.resolve(null),
    },
  );
  const out = await liveRes.json();
  assert.equal(liveRes.status, 200, JSON.stringify(out));
  assert.equal(out.results.chaptersUpserted, 3);
  assert.deepEqual(chapterStore.get("5:1"), { title: "Romance Dawn", release_date: "1997-07-22" });
  assert.deepEqual(chapterStore.get("5:2"), { title: "They Call Him Straw Hat Luffy", release_date: "2026-10-08" });
  assert.deepEqual(chapterStore.get("5:3"), { title: "Chapter 3", release_date: "2026-10-15" });
});

Deno.test("manga chapter enrichment: RPC error is non-blocking and does not fail release-intake", async () => {
  const locks = { held: new Set<string>() };
  const fake = queryFake({
    tables: {
      manga: [{ id: 5, status: "RELEASING", popularity: 100, chapters: null, volumes: 114 }],
      catalogue_id_links: [
        { kind: "manga", kuro_id: 5, source: "mangaupdates", source_key: String(SERIES_ID), status: "accepted" },
      ],
    },
    rpc: {
      ...lockRpc(locks),
      upsert_manga_chapter_release_v1: { data: null, error: { message: "temporary error", code: "42883" } },
    },
  });
  const releases = {
    results: [
      {
        record: { chapter: "10", release_date: "2026-10-25", groups: [{ group_id: OFFICIAL_GROUP }] },
        metadata: { series: { series_id: SERIES_ID } },
      },
    ],
  };

  const res = await run(
    { mode: "manga" },
    {
      supabase: fake.client,
      ...clients([SERIES, releases]),
      muOfficialGroupIds: [OFFICIAL_GROUP],
      readMangaDexLinks: () => Promise.resolve(null),
    },
  );
  const out = await res.json();
  assert.equal(res.status, 200, JSON.stringify(out));
  assert.equal(out.results.processed, 1);
  assert.equal(out.results.chaptersUpserted, 0);
  assert.equal(locks.held.size, 0);
});
