// concierge-recommend production handler (handler.ts + catalog_repository.ts + rail_policy.ts +
// narration.ts + router.ts) against a controlled client, fetch and clock. One test per boundary
// outcome: limiter denial, limiter failure, mode-cache outcome, narration failure keeping the
// deterministic recommendations, and budget reservation accounting on every narration path.
import { assertEquals } from "jsr:@std/assert@1";
import { type FakeOptions, queryFake, type RpcReply } from "../_shared/test_query_fake.ts";
import { limiterIpBucket } from "../_shared/limiter_ip.ts";
import { handleRecommend } from "./handler.ts";
import { groqNarrate, narrateWithBudget, supabaseNarrationBudget } from "./narration.ts";

const USER = "6f1c1b0e-0000-4000-8000-000000000002";
const NOW = Date.UTC(2026, 9, 5, 12, 0, 0);
const DAY = 86_400_000;
const PROMPT = "cozy anime for a rainy day"; // strong genre -> cozy_comfort; > 5 words, so no bare-title search

// deno-lint-ignore no-explicit-any
type Json = any;

const GENRES = [["Slice of Life", "Comedy"], ["Drama", "Romance"], ["Action"], ["Mystery", "Thriller"], ["Slice of Life"], ["Fantasy", "Adventure"]];
const ANIME = Array.from({ length: 36 }, (_, i) => ({
  id: 100 + i,
  title_english: `Anime ${100 + i}`,
  average_score: 72 + (i % 20),
  popularity: 3_000 + i * 1_000,
  start_date_year: 1995 + (i % 28),
  format: "TV",
  status: "FINISHED",
  is_adult: false,
  genres: GENRES[i % GENRES.length],
  episodes: 12,
}));

function world(over: { rpc?: Record<string, RpcReply>; tables?: FakeOptions["tables"] } = {}) {
  return queryFake({
    user: { id: USER },
    tables: { anime: ANIME, ...over.tables },
    rpc: {
      check_concierge_rate_limit: { data: { allowed: true }, error: null },
      get_concierge_config: { data: { router_llm: { cache_ttl_days: 30 } }, error: null }, // modes: defaultModes()
      recommend_ids_premium: (a) => ({
        data: a.p_media_type === "ANIME" ? ANIME.map((m) => ({ media_id: m.id, match_count: 1, score: m.average_score / 100 })) : [],
        error: null,
      }),
      is_flag_enabled: { data: true, error: null },
      llm_budget_reserve: { data: { allowed: true }, error: null },
      llm_global_budget_reserve: { data: { allowed: true }, error: null },
      ...over.rpc,
    },
  });
}

type Net = { urls: string[]; fetch: (url: string, init: RequestInit) => Promise<Response> };
function groq(outcome: "ok" | "fail"): Net {
  const urls: string[] = [];
  return {
    urls,
    fetch(url, init) {
      urls.push(url);
      if (outcome === "fail") return Promise.resolve(new Response(JSON.stringify({ error: "overloaded" }), { status: 503 }));
      const ids = [...String(JSON.parse(String(init.body)).messages[1].content).matchAll(/- ((?:ANIME|MANGA)\|\d+):/g)].map((m) => m[1]);
      const blurbs = Object.fromEntries(ids.map((id) => [id, `A quiet pick for ${id}.`]));
      return Promise.resolve(
        new Response(JSON.stringify({ choices: [{ message: { content: JSON.stringify({ blurbs }) } }], usage: { total_tokens: 321 } }), { status: 200 }),
      );
    },
  };
}

async function recommend(fake: ReturnType<typeof queryFake>, body: Record<string, unknown>, net: Net = groq("ok")) {
  const env: Record<string, string> = { SUPABASE_URL: "https://project.supabase.co", GROQ_API_KEY: "test-key" };
  const res = await handleRecommend(
    new Request("http://local/concierge-recommend", {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: "Bearer test", "x-forwarded-for": "203.0.113.9" },
      body: JSON.stringify(body),
    }),
    { client: () => fake.client, globalBudgetClient: () => fake.client, limiterIpSecret: () => "test-secret", env: (k) => env[k], fetch: net.fetch, now: () => NOW },
  );
  return { res, body: (await res.json()) as Json };
}

const onlyLimiterCalled = (fake: ReturnType<typeof queryFake>) =>
  assertEquals(fake.calls.filter((c) => c.kind !== "rpc" || c.name !== "check_concierge_rate_limit"), []);

Deno.test("global accounting uses only the trusted client; missing service credentials fail closed", async () => {
  const caller = world();
  const trusted = queryFake({ rpc: {
    llm_global_budget_reserve: { data: { allowed: true }, error: null },
  } });
  const budget = supabaseNarrationBudget(caller.client, trusted.client);
  assertEquals(await budget.reserveGlobal(10, 1000, 100), true);
  await budget.finalizeGlobal(10, 5);
  assertEquals(caller.calls, []);
  assertEquals(trusted.calls.map((c) => c.kind === "rpc" ? c.name : "unexpected"),
    ["llm_global_budget_reserve", "llm_global_budget_finalize"]);
  assertEquals(await supabaseNarrationBudget(caller.client, null).reserveGlobal(10, 1000, 100), false);
  assertEquals(caller.calls, []);
});

Deno.test("actual narration transport bounds held headers and body, then releases only its two reservations", async () => {
  for (const phase of ["headers", "body"] as const) {
    const fake = world();
    let signal: AbortSignal | null | undefined;
    let release!: () => void;
    const held = new Promise<void>((resolve) => { release = resolve; });
    const fetchImpl = async (_url: string, init: RequestInit) => {
      signal = init.signal;
      if (phase === "headers") await held;
      const response = Response.json({});
      if (phase === "body") response.json = async () => { await held; return {}; };
      return response;
    };
    try {
      const result = await narrateWithBudget({
        requested: true, debug: true, apiKey: "test", model: "test", lang: "en", userText: PROMPT, globalBudgetConfig: {},
      }, [{ id: "ANIME|7", title: "Fixture", signals: [] }], supabaseNarrationBudget(fake.client, fake.client),
        (opts) => groqNarrate({ ...opts, fetch: fetchImpl, timeoutMs: 10 }));
      assertEquals(result.narrated, true);
      assertEquals(result.blurbs, {});
      assertEquals(result.error, "Groq narration timed out");
      assertEquals(signal?.aborted, true);
      const finalizers = fake.calls.flatMap((c) => c.kind === "rpc" && c.name.endsWith("_finalize") ? [c] : []);
      assertEquals(finalizers.map((c) => c.name), ["llm_budget_finalize", "llm_global_budget_finalize"]);
      assertEquals(finalizers.map((c) => c.args.p_actual_tokens), [0, 0]);
    } finally {
      release();
    }
    await new Promise((resolve) => setTimeout(resolve, 0));
    assertEquals(fake.calls.filter((c) => c.kind === "rpc" && c.name.endsWith("_finalize")).length, 2);
  }
});

Deno.test("the limiter gets the keyed IP bucket, never the raw client address", async () => {
  const fake = world();
  await recommend(fake, { text: PROMPT });
  const sent = String(fake.rpcCalls("check_concierge_rate_limit")[0].p_ip);
  assertEquals(sent, await limiterIpBucket("203.0.113.9", "test-secret"));
  assertEquals(sent.includes("203.0.113.9"), false);
});

Deno.test("explicit rate denial is 429 with Retry-After and no catalog, cache or narration work", async () => {
  const fake = world({ rpc: { check_concierge_rate_limit: { data: { allowed: false, retry_after_s: 7 }, error: null } } });
  const net = groq("ok");
  const { res, body } = await recommend(fake, { text: PROMPT, narrate: true }, net);
  assertEquals([res.status, res.headers.get("Retry-After"), body], [429, "7", { error: "Rate limited", retry_after_s: 7 }]);
  onlyLimiterCalled(fake);
  assertEquals(net.urls, []);
});

Deno.test("F32: a limiter error fails closed as a retryable 503 with no catalog, search or paid narration call", async () => {
  const fake = world({ rpc: { check_concierge_rate_limit: { data: null, error: { message: "rate_limit_hit failed" } } } });
  const net = groq("ok");
  const { res, body } = await recommend(fake, { text: "something like Attack on Titan", narrate: true }, net);
  assertEquals([res.status, res.headers.get("Retry-After"), body], [503, "30", { error: "Rate limiter unavailable", retry_after_s: 30 }]);
  onlyLimiterCalled(fake);
  assertEquals(net.urls, []);
});

Deno.test("mode cache: a fresh entry decides the primary rail; a stale one is re-routed and overwritten", async () => {
  const cacheRow = (ageDays: number) => ({
    concierge_mode_cache: [{
      user_id: USER,
      prompt_norm: PROMPT,
      primary_mode_id: "hidden_gems",
      secondary_mode_id: "premium_picks",
      used_llm: false,
      updated_at: new Date(NOW - ageDays * DAY).toISOString(),
    }],
  });

  const fresh = world({ tables: cacheRow(2) });
  const hit = await recommend(fresh, { text: PROMPT });
  assertEquals([hit.res.status, hit.body.modes[0].id, hit.body.modes[0].reason], [200, "hidden_gems", "cache"]);
  assertEquals(hit.body.sets[0].items.length, 8);

  const stale = world({ tables: cacheRow(40) });
  const miss = await recommend(stale, { text: PROMPT });
  assertEquals([miss.body.modes[0].id, miss.body.modes[0].reason], ["cozy_comfort", "strong genre signal"]);
  assertEquals(stale.tables.concierge_mode_cache[0].primary_mode_id, "cozy_comfort");
  // Every primary item passes the cozy rail's genre gate (Slice of Life first).
  assertEquals(miss.body.sets[0].items.every((it: Json) => it.genres.includes("Slice of Life")), true);
});

Deno.test("F73: each rail is built once: the primary plus each secondary candidate, no duplicate fallback build", async () => {
  const fake = world();
  const { res } = await recommend(fake, { text: PROMPT });
  assertEquals(res.status, 200);
  const telemetry = fake.rpcCalls("log_concierge_run").find((a) => a.p_kind === "recommend_router_v2");
  const candidates = JSON.parse(String(telemetry?.p_error)).secondary_candidates_count;
  assertEquals(candidates > 0, true);
  // Hydration is still independent per rail; shared candidate reads must not hide an extra build.
  assertEquals(fake.reads("anime"), 1 + candidates);
  const queries = fake.rpcCalls("recommend_ids_premium");
  assertEquals(queries.length > 0 && queries.length <= 1 + candidates, true);
  assertEquals(new Set(queries.map((args) => JSON.stringify(args))).size, queries.length);
});

Deno.test("F76: a non-numeric limit falls back to the default 8; a numeric one is still clamped and honored", async () => {
  const bad = await recommend(world(), { text: PROMPT, limit: "lots" });
  assertEquals([bad.res.status, bad.body.sets[0].items.length], [200, 8]);
  const five = await recommend(world(), { text: PROMPT, limit: 5 });
  assertEquals(five.body.sets[0].items.length, 5);
});

Deno.test("narration failure keeps the deterministic recommendations unchanged (no blurbs, error only under debug)", async () => {
  const plain = await recommend(world(), { text: PROMPT, narrate: false });
  const failed = await recommend(world(), { text: PROMPT, narrate: true, debugNarration: true }, groq("fail"));
  assertEquals(failed.res.status, 200);
  assertEquals(failed.body.sets, plain.body.sets);
  assertEquals(failed.body.items, plain.body.items);
  assertEquals(failed.body.items.some((it: Json) => "blurb" in it), false);
  assertEquals([failed.body.narrated, String(failed.body.narrationError).startsWith("Groq error: 503")], [true, true]);

  const narrated = await recommend(world(), { text: PROMPT, narrate: true });
  assertEquals(narrated.body.sets.map((s: Json) => s.items.map((it: Json) => it.mediaId)), plain.body.sets.map((s: Json) => s.items.map((it: Json) => it.mediaId)));
  assertEquals(narrated.body.items.filter((it: Json) => it.blurb).length, 8);
  assertEquals("narrationError" in narrated.body, false);
});

Deno.test("budget accounting: a held reservation is released exactly once, with 0 tokens when the provider fails", async () => {
  for (const [outcome, actual] of [["fail", 0], ["ok", 321]] as const) {
    const fake = world();
    await recommend(fake, { text: PROMPT, narrate: true }, groq(outcome));
    const [reserved] = fake.rpcCalls("llm_budget_reserve");
    const tokens = reserved.p_reserved_tokens;
    assertEquals(fake.rpcCalls("llm_budget_finalize"), [{ p_reserved_tokens: tokens, p_actual_tokens: actual, p_model: "openai/gpt-oss-20b" }], outcome);
    assertEquals(fake.rpcCalls("llm_global_budget_finalize"), [{ p_reserved_tokens: tokens, p_actual_tokens: actual }], outcome);
  }
});

Deno.test("budget denial or error never calls the provider and releases only the reservation actually taken", async () => {
  const denied = { data: { allowed: false, reason: "daily_limit" }, error: null };
  const failed = { data: null, error: { message: "llm_daily_usage locked" } };
  const cases: Array<{ name: string; rpc: Record<string, RpcReply>; userReleases: number; globalReserves: number }> = [
    { name: "kill switch unreadable", rpc: { is_flag_enabled: failed }, userReleases: 0, globalReserves: 0 },
    { name: "kill switch off", rpc: { is_flag_enabled: { data: false, error: null } }, userReleases: 0, globalReserves: 0 },
    { name: "user budget denied", rpc: { llm_budget_reserve: denied }, userReleases: 0, globalReserves: 0 },
    { name: "user budget error", rpc: { llm_budget_reserve: failed }, userReleases: 0, globalReserves: 0 },
    { name: "global budget denied", rpc: { llm_global_budget_reserve: denied }, userReleases: 1, globalReserves: 1 },
    { name: "global budget error", rpc: { llm_global_budget_reserve: failed }, userReleases: 1, globalReserves: 1 },
  ];
  for (const c of cases) {
    const fake = world({ rpc: c.rpc });
    const net = groq("ok");
    const { res, body } = await recommend(fake, { text: PROMPT, narrate: true }, net);
    assertEquals([res.status, body.narrated, net.urls.length], [200, false, 0], c.name);
    assertEquals(fake.rpcCalls("llm_global_budget_reserve").length, c.globalReserves, c.name);
    assertEquals(fake.rpcCalls("llm_budget_finalize").map((a) => a.p_actual_tokens), Array(c.userReleases).fill(0), c.name);
    assertEquals(fake.rpcCalls("llm_global_budget_finalize").length, 0, c.name);
    assertEquals(body.items.length > 0, true, c.name);
  }
});

// --- Step 1d: best-effort writes (mode cache, run logs) leave the response critical path -------------------
function gate() {
  let open!: () => void;
  const opened = new Promise<void>((r) => (open = r));
  return { opened, open };
}

function recommendRaw(fake: ReturnType<typeof queryFake>, waitUntil?: (p: Promise<unknown>) => void, text = PROMPT) {
  const env: Record<string, string> = { SUPABASE_URL: "https://project.supabase.co", GROQ_API_KEY: "test-key" };
  return handleRecommend(
    new Request("http://local/concierge-recommend", {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: "Bearer test", "x-forwarded-for": "203.0.113.9" },
      body: JSON.stringify({ text }),
    }),
    { client: () => fake.client, globalBudgetClient: () => fake.client, limiterIpSecret: () => "test-secret", env: (k) => env[k], fetch: groq("ok").fetch, now: () => NOW, waitUntil },
  );
}

const settled = async (p: Promise<unknown>, ms = 200) => {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([p.then(() => "done", () => "rejected"), new Promise((r) => (timer = setTimeout(() => r("pending"), ms)))]);
  } finally {
    clearTimeout(timer);
  }
};

Deno.test("waitUntil: the response resolves while the run log is pending; the one handed promise issues the same log calls", async () => {
  const baseline = world();
  await recommend(baseline, { text: PROMPT });
  const expected = baseline.rpcCalls("log_concierge_run");
  assertEquals(expected.length, 2);

  const g = gate();
  const fake = world({ rpc: { log_concierge_run: async () => { await g.opened; return { data: null, error: null }; } } });
  const handed: Promise<unknown>[] = [];
  const res = await recommendRaw(fake, (p) => handed.push(p));
  assertEquals(res.status, 200);
  assertEquals(handed.length, 1);
  assertEquals(await settled(handed[0]), "pending");
  assertEquals(fake.rpcCalls("log_concierge_run").length, 1); // second log waits behind the first on the serial chain
  g.open();
  await handed[0];
  assertEquals(fake.rpcCalls("log_concierge_run"), expected);
});

Deno.test("waitUntil: the two mode-cache upserts reach the store in original order even when the first is slow", async () => {
  // One genre per title so the rails differ and the chosen secondary is not the routed one: two saves.
  const SPREAD = [["Slice of Life"], ["Sports"], ["Sci-Fi"], ["Horror", "Supernatural"], ["Drama"], ["Action"], ["Mystery"], ["Fantasy"]];
  const fake = world({ tables: { anime: ANIME.map((m, i) => ({ ...m, genres: SPREAD[i % SPREAD.length] })) } });
  const g = gate();
  const origFrom = fake.client.from;
  let n = 0;
  fake.client.from = (table: string) => {
    const b = origFrom(table);
    if (table !== "concierge_mode_cache") return b;
    const up = b.upsert.bind(b);
    b.upsert = async (body: Json, o: Json) => {
      if (n++ === 0) await g.opened;
      return up(body, o);
    };
    return b;
  };
  const handed: Promise<unknown>[] = [];
  const res = await recommendRaw(fake, (p) => handed.push(p), "hidden gems anime");
  assertEquals(res.status, 200);
  assertEquals(handed.length, 1);
  assertEquals(await settled(handed[0]), "pending");
  assertEquals(fake.calls.filter((c) => c.kind === "upsert").length, 0); // slow first save still in flight
  g.open();
  await handed[0];
  const upserts = fake.calls.filter((c) => c.kind === "upsert").map((c) => (c as Json).body.secondary_mode_id);
  assertEquals(upserts, ["gateway_start_here", "sports"]);
  assertEquals(fake.tables.concierge_mode_cache[0].secondary_mode_id, "sports"); // the later save wins
});

Deno.test("without waitUntil every best-effort write has completed when the handler returns", async () => {
  const g = gate();
  const fake = world({ rpc: { log_concierge_run: async () => { await g.opened; return { data: null, error: null }; } } });
  let returned = false;
  const run = recommendRaw(fake).then((r) => { returned = true; return r; });
  assertEquals(await settled(run), "pending");
  assertEquals(returned, false);
  g.open();
  const res = await run;
  assertEquals(res.status, 200);
  assertEquals(fake.rpcCalls("log_concierge_run").length, 2);
  assertEquals(fake.calls.some((c) => c.kind === "upsert"), true);
});

Deno.test("waitUntil: failing store writes (swallowed by the repository) neither fail the response nor reject the handed promise", async () => {
  const fake = world({ rpc: { log_concierge_run: () => { throw new Error("log down"); } } });
  const origFrom = fake.client.from;
  fake.client.from = (table: string) => {
    const b = origFrom(table);
    if (table === "concierge_mode_cache") b.upsert = () => Promise.reject(new Error("cache down"));
    return b;
  };
  const handed: Promise<unknown>[] = [];
  const res = await recommendRaw(fake, (p) => handed.push(p));
  assertEquals(res.status, 200);
  assertEquals(handed.length, 1);
  assertEquals(await settled(handed[0]), "done");
});

Deno.test("gimmick focus: an isekai prompt focuses Kuro tag 350 directly and never reads tags.anilist_id", async () => {
  // inferGimmickTagIds returns Kuro tag ids (350 Isekai, 1023 Reincarnation, 358/9154/18064 harem; live tags
  // read-only 2026-11-18). They were looked up as AniList ids, which matched nothing, so the focus was always empty.
  const fake = world();
  const { res } = await recommend(fake, { text: `${PROMPT} isekai` });
  assertEquals(res.status, 200);
  const focus = fake.rpcCalls("recommend_ids_premium").map((a) => a.p_focus_tag_ids);
  assertEquals(focus.length > 0, true);
  assertEquals(focus.every((f) => JSON.stringify(f) === JSON.stringify([350])), true);
  assertEquals(fake.reads("tags"), 0, "tags.anilist_id is no longer read (catalogue Task 15d revokes it)");
});

Deno.test("taste profile PK read skips user_lists fan-out, filters skipped titles, and preserves constraints", async () => {
  const skippedAnimeId = 100;
  const fake = world({
    tables: {
      user_taste_profiles: [{
        user_id: USER,
        vector: {
          vector: { "genre:slice of life": 0.45, "genre:drama": 0.25 },
          avoided_tags: ["genre:horror"],
          evidence: 12,
        },
        skipped_anime_ids: [skippedAnimeId],
        skipped_manga_ids: [],
      }],
    },
  });
  const { res, body } = await recommend(fake, { text: PROMPT });
  assertEquals(res.status, 200);
  assertEquals(fake.reads("user_taste_profiles"), 1);
  assertEquals(fake.reads("user_lists"), 0, "profile top genres eliminate the 3-query user_lists fan-out");
  const returnedIds = (body.items as Json[]).map((it) => Number(it.mediaId));
  assertEquals(returnedIds.includes(skippedAnimeId), false, "explicitly skipped titles are excluded");
  assertEquals(
    (body.sets[0].items as Json[]).every((it) => Array.isArray(it.genres) && it.genres.includes("Slice of Life")),
    true,
    "taste affinity never overrides primary rail genre constraint",
  );
});
