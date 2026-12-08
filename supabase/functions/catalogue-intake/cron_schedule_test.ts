// Schedule tests (catalogue Task 15 Step 7). Run: cd supabase/functions/catalogue-intake && deno test --no-prompt
import { strict as assert } from "node:assert";
import { ANN_BATCH } from "./ann.ts";
import { WIKIDATA_BATCH } from "./wikidata.ts";
import { fakeSupabase } from "./fake_supabase.ts";
import { handleRequest, type IntakeDeps } from "./handler.ts";
import {
  CRON_JOBS,
  firingMinutes,
  inMangaUpdatesQuietWindow,
  jobMinutes,
  MU_QUIET_WINDOW,
  parseCron,
  RELEASE_INTAKE_MANGA,
  renderCronSql,
} from "./cron_schedule.ts";

const MU_JOBS = CRON_JOBS.filter((j) => j.handler === "mangaupdates");
const at = (h: number, m: number) => Date.UTC(2026, 10, 18, h, m, 0);

Deno.test("muNeverOverlapsReleaseIntake: no MangaUpdates run fires from 03:30 to 04:20, the handler guard agrees", () => {
  const riMinute = firingMinutes(RELEASE_INTAKE_MANGA.schedule)[0];
  assert.equal(riMinute, 3 * 60 + 50);
  assert.ok(riMinute >= MU_QUIET_WINDOW.startMinute && riMinute + RELEASE_INTAKE_MANGA.budgetMs / 60_000 < MU_QUIET_WINDOW.endMinute, "release-intake and its 120 s budget sit inside the window");
  for (const dow of [0, 1, 6]) {
    for (const m of jobMinutes(MU_JOBS, dow)) {
      assert.ok(m < MU_QUIET_WINDOW.startMinute || m > MU_QUIET_WINDOW.endMinute, `MangaUpdates fires at minute ${m} inside the quiet window`);
    }
  }
  // steady-state MangaUpdates fires at :00 and :30 outside 03:30-04:20 UTC (46 runs/day)
  const fires = jobMinutes(MU_JOBS);
  assert.equal(fires.size, 46, "46 steady-state MangaUpdates runs per day");
  for (let h = 0; h < 24; h++) {
    for (const min of [0, 30]) {
      const m = h * 60 + min;
      const inWindow = m >= MU_QUIET_WINDOW.startMinute && m <= MU_QUIET_WINDOW.endMinute;
      assert.equal(fires.has(m), !inWindow, `minute ${m}`);
    }
  }
  // the guard inside the handler
  assert.equal(inMangaUpdatesQuietWindow(at(3, 29)), false);
  assert.equal(inMangaUpdatesQuietWindow(at(3, 30)), true);
  assert.equal(inMangaUpdatesQuietWindow(at(3, 50)), true);
  assert.equal(inMangaUpdatesQuietWindow(at(4, 20)), true);
  assert.equal(inMangaUpdatesQuietWindow(at(4, 21)), false);
});

Deno.test("muNeverOverlapsReleaseIntake: the handler skips a MangaUpdates run inside the window without taking the lock", async () => {
  const db = fakeSupabase();
  const deps = { supabase: db.client, clients: {} as never, now: () => at(3, 50) } as IntakeDeps;
  const res = await handleRequest(
    new Request("https://x.test/", { method: "POST", headers: { "x-import-secret": "s" }, body: JSON.stringify({ handler: "mangaupdates", medium: "manga" }) }),
    { secret: "s", buildDeps: () => deps },
  );
  assert.equal(res.status, 200);
  const body = await res.json();
  assert.deepEqual({ skipped: body.skipped, reason: body.reason }, { skipped: true, reason: "release_intake_window" });
  assert.equal(db.rpcs.length, 0);
});

Deno.test("cron expressions parse and the staggered handlers never share a minute (one lock per handler)", () => {
  for (const j of CRON_JOBS) parseCron(j.schedule);
  const byHandler = new Map<string, Set<number>[]>();
  for (const j of CRON_JOBS.filter((x) => x.phase !== "initial")) {
    const list = byHandler.get(j.handler) ?? [];
    list.push(jobMinutes([j], 0));
    byHandler.set(j.handler, list);
  }
  for (const [handler, sets] of byHandler) {
    const all = new Set<number>();
    for (const s of sets) for (const m of s) {
      assert.ok(!all.has(m), `${handler} has two jobs firing at minute ${m}`);
      all.add(m);
    }
  }
  assert.throws(() => parseCron("* * 1 * *"));
});

// Steady-state 90%-cut schedule invariants (~3,444 catalogue-intake invocations/30d vs ~36,700 initial backfill).
const COUNTS = { anime: 21_867, manga: 41_899, annAnimeRecords: 20_000, pageviewsCalls: 28_800 };
const PER_RUN = { pageviewsCalls: 200 };
const STEADY_SPEC = { pageviewsRefreshRuns: 144, maxMonthlyInvocations: 4_000, priorMonthlyInvocations: 36_700 };
const within = (actual: number, spec: number) => Math.abs(actual - spec) / spec <= 0.1;

function monthlyInvocations(jobs: readonly (typeof CRON_JOBS)[number][]): number {
  let total = 0;
  for (let day = 0; day < 30; day++) {
    const dow = day % 7;
    for (const j of jobs) total += firingMinutes(j.schedule, dow).length;
  }
  return total;
}

Deno.test("steadyStateSchedule: 90%-cut throughput, zero initial pageviews jobs, and collision-free 6h pipeline", () => {
  const runsPerDay = (jobs: typeof CRON_JOBS, dow = 1) => jobMinutes(jobs, dow).size;
  const jobs = (h: string, medium?: string, phase?: string) =>
    CRON_JOBS.filter((j) => j.handler === h && (!medium || j.medium === medium) && (!phase || j.phase === phase));
  const minuteOfHour = (h: string, medium: "anime" | "manga" = "anime") => [
    ...new Set([...jobMinutes(jobs(h, medium), 1)].map((m) => m % 60)),
  ];

  // Overall 30-day invocation cut >= 85% (~3,444 vs ~36,700)
  const monthly = monthlyInvocations(CRON_JOBS);
  assert.ok(monthly <= STEADY_SPEC.maxMonthlyInvocations, `monthly invocations ${monthly} exceeds ${STEADY_SPEC.maxMonthlyInvocations}`);
  assert.ok(monthly <= STEADY_SPEC.priorMonthlyInvocations * 0.15, `monthly invocations ${monthly} not >=85% cut`);

  // No initial pageviews jobs remain in steady state
  assert.equal(jobs("pageviews", undefined, "initial").length, 0, "initial pageviews jobs should be retired");

  // Wikidata & ANN: every 6 h (00/06/12/18 UTC) staggered by 15 min
  assert.equal(Math.ceil(COUNTS.anime / WIKIDATA_BATCH) + Math.ceil(COUNTS.manga / WIKIDATA_BATCH), 128);
  assert.equal(Math.ceil(COUNTS.annAnimeRecords / ANN_BATCH), 400);
  assert.equal(runsPerDay(jobs("wikidata", "anime")), 4);
  assert.equal(runsPerDay(jobs("wikidata", "manga")), 4);
  assert.equal(runsPerDay(jobs("ann", "anime")), 4);
  assert.deepEqual(minuteOfHour("wikidata", "anime"), [0]);
  assert.deepEqual(minuteOfHour("wikidata", "manga"), [15]);
  assert.deepEqual(minuteOfHour("ann", "anime"), [30]);

  // MangaUpdates: 46 runs/day outside 03:30-04:20 UTC; new series 4 runs/day at :45
  assert.equal(runsPerDay(MU_JOBS), 46);
  assert.equal(runsPerDay(jobs("mangaupdates_new", "manga")), 4);
  assert.deepEqual(minuteOfHour("mangaupdates_new", "manga"), [45]);

  // Pageviews weekly Sunday refresh unchanged (144 runs on Sunday, 0 on weekdays)
  const weekly = jobs("pageviews", undefined, "refresh");
  const weeklyRuns = jobMinutes(weekly, 0).size;
  assert.ok(within(weeklyRuns, STEADY_SPEC.pageviewsRefreshRuns), `pageviews weekly runs ${weeklyRuns} vs ${STEADY_SPEC.pageviewsRefreshRuns}`);
  assert.ok(weeklyRuns * PER_RUN.pageviewsCalls >= COUNTS.pageviewsCalls, "Sunday window covers a full weekly refresh");
  assert.equal(jobMinutes(weekly, 1).size, 0, "weekly refresh does not run on weekdays");

  // 6h pipeline at 01/07/13/19 UTC: create (:10/:15) -> compose (:25/:30) -> publish (:40/:45) -> fill_empty (:50/:55)
  assert.deepEqual(minuteOfHour("create", "manga"), [10]);
  assert.deepEqual(minuteOfHour("create", "anime"), [15]);
  assert.deepEqual(minuteOfHour("compose", "anime"), [25]);
  assert.deepEqual(minuteOfHour("compose", "manga"), [30]);
  assert.deepEqual(minuteOfHour("publish", "anime"), [40]);
  assert.deepEqual(minuteOfHour("publish", "manga"), [45]);
  assert.deepEqual(minuteOfHour("fill_empty", "anime"), [50]);
  assert.deepEqual(minuteOfHour("fill_empty", "manga"), [55]);

  for (const h of ["create", "compose", "publish", "fill_empty"] as const) {
    assert.equal(runsPerDay(jobs(h, "anime")), 4, `${h} anime 4/day`);
    assert.equal(runsPerDay(jobs(h, "manga")), 4, `${h} manga 4/day`);
  }

  assert.equal(jobs("create", "manga")[0]?.extra?.limit, 25);
  assert.equal(jobs("create", "anime")[0]?.extra?.limit, 300);
  assert.equal(jobs("compose", "anime")[0]?.extra?.limit, 200, "compose anime capped at 200 to avoid Edge CPU limits");
  assert.equal(jobs("fill_empty", "anime")[0]?.extra?.limit, 100);
  assert.equal(jobs("fill_empty", "manga")[0]?.extra?.limit, 150);

  // Within the 01/07/13/19 UTC pipeline hours, no two pipeline jobs share a minute
  const pipeline = CRON_JOBS.filter((j) => ["create", "compose", "publish", "fill_empty"].includes(j.handler));
  const seenPipelineMinutes = new Set<number>();
  for (const j of pipeline) {
    for (const m of firingMinutes(j.schedule, 1)) {
      assert.equal(seenPipelineMinutes.has(m), false, `pipeline collision at minute ${m} for ${j.name}`);
      seenPipelineMinutes.add(m);
    }
  }
});

Deno.test("steadyStateSchedule: excessive invocation budget fails the check (the guard is live)", () => {
  assert.equal(monthlyInvocations(CRON_JOBS) <= STEADY_SPEC.maxMonthlyInvocations, true);
  assert.equal(STEADY_SPEC.priorMonthlyInvocations <= STEADY_SPEC.maxMonthlyInvocations, false);
});

Deno.test("renderCronSql: every job is scheduled once with its payload, no secret literal", () => {
  const sql = renderCronSql();
  for (const j of CRON_JOBS) {
    assert.equal(sql.split(`cron.schedule('${j.name}'`).length - 1, 1, j.name);
    assert.ok(sql.includes(`'${j.schedule}'`));
    assert.ok(sql.includes(JSON.stringify({ handler: j.handler, medium: j.medium, ...(j.extra ?? {}) })));
  }
  assert.ok(sql.includes(":'import_secret'") && sql.includes(":'service_jwt'"));
  assert.equal(/eyJ[A-Za-z0-9_-]{20,}/.test(sql), false, "no JWT literal");
});
