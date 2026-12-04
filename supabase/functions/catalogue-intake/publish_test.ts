// Offline tests for publish (catalogue Task 15). The SQL batch is modelled from its contract in
// publish_model.ts (authority: supabase/tests/rls/124_catalogue_publish_lists.sql).
// Run: cd supabase/functions/catalogue-intake && deno test --no-prompt
import { strict as assert } from "node:assert";
import { FIELD_GROUP_NAMES, type FieldGroup, type Mode } from "../_shared/catalogue/field_groups.ts";
import { fakeSupabase, type Row } from "./fake_supabase.ts";
import { fillEmpty, publish, readShadowIds, runFillEmpty, runPublish } from "./publish.ts";
import { publishModel } from "./publish_model.ts";

function cutover(over: Partial<Record<FieldGroup, Mode>>): Row[] {
  return FIELD_GROUP_NAMES.map((g) => ({ field_group: g, mode: over[g] ?? "anilist" }));
}

function setup(over: Partial<Record<FieldGroup, Mode>>, extra: Record<string, Row[]> = {}) {
  const log: { name: string; args: Row }[] = [];
  const db = fakeSupabase({
    tables: {
      catalogue_cutover: cutover(over),
      anime: [{ id: 1, title_english: "Old", format: "TV", is_adult: true, data_sources: null }],
      catalogue_shadow_values: [
        { medium: "anime", media_id: 1, field: "title_english", value: "New", source: "wikidata", computed_at: "2026-11-18T10:00:00Z" },
        { medium: "anime", media_id: 1, field: "format", value: "MOVIE", source: "ann", computed_at: "2026-11-18T10:00:00Z" },
        { medium: "anime", media_id: 1, field: "is_adult", value: false, source: "ann", computed_at: "2026-11-18T10:00:00Z" },
        { medium: "anime", media_id: 1, field: "data_sources", value: ["wikidata", "ann"], source: "composer", computed_at: "2026-11-18T10:00:00Z" },
      ],
      ...extra,
    },
    rpcHandlers: publishModel(log) as never,
  });
  return { db, log };
}

const noCompose = (_d?: unknown, _m?: unknown, ids: number[] = []) =>
  Promise.resolve({ titles: ids.length, written: 0, unchanged: 0, reviews: 0, removed: 0, composedIds: ids });

Deno.test("onlyNewGroupsWritten", async () => {
  const { db, log } = setup({ titles: "new", facts: "shadow", adult: "anilist" });
  const r = await publish({ supabase: db.client }, "anime", [1]);
  assert.deepEqual(log.map((l) => l.args.p_group), ["titles"]);
  assert.deepEqual(log[0].args.p_columns, ["title_english", "title_romaji", "title_native", "title_synonyms"]);
  assert.equal(db.tables.anime[0].title_english, "New");
  assert.equal(db.tables.anime[0].format, "TV", "a group in shadow mode is not written");
  assert.equal(db.tables.anime[0].is_adult, true, "a group in anilist mode is not written");
  assert.ok(r.skippedGroups.includes("facts") && !r.skippedGroups.includes("titles"));
});

Deno.test("dataSourcesRidesWithTheFirstNewGroupOnly", async () => {
  const { db, log } = setup({ titles: "new", facts: "new" });
  await publish({ supabase: db.client }, "anime", [1]);
  assert.deepEqual(log.map((l) => [l.args.p_group, l.args.p_with_data_sources]), [["titles", true], ["facts", false]]);
  assert.deepEqual(db.tables.anime[0].data_sources, ["wikidata", "ann"]);
});

Deno.test("adultNeverClearsThroughPublish", async () => {
  const { db } = setup({ adult: "new" });
  await publish({ supabase: db.client }, "anime", [1]);
  assert.equal(db.tables.anime[0].is_adult, true);
});

Deno.test("noNewGroupMakesNoCalls", async () => {
  const { db, log } = setup({ titles: "shadow" });
  const r = await publish({ supabase: db.client }, "anime", [1]);
  assert.equal(log.length, 0);
  assert.equal(r.skippedGroups.length, 12);
});

Deno.test("batchesAreAtMost500Titles", async () => {
  const { db, log } = setup({ titles: "new" });
  await publish({ supabase: db.client }, "anime", Array.from({ length: 1201 }, (_, i) => i + 1));
  assert.deepEqual(log.map((l) => (l.args.p_media_ids as number[]).length), [500, 500, 201]);
});

Deno.test("firstPublishSnapshotsThenReplacesLinkedRows", async () => {
  const { db } = setup({ credits: "new" }, {
    anime_staff: [{ id: 7, anime_id: 1, staff_id: 100, role: "Old" }],
    catalogue_shadow_values: [{ medium: "anime", media_id: 1, field: "credits:staff", value: [{ kuro_id: 200, role: "Director" }], source: "ann", computed_at: "x" }],
  });
  const composed: number[][] = [];
  await publish({
    supabase: db.client,
    compose: (d, _m, ids) => {
      assert.equal(d.allowCreate, true);
      composed.push(ids);
      return noCompose(d, _m, ids);
    },
  }, "anime", [1]);
  assert.deepEqual(composed, [[1]], "credits creation runs through the composer with allowCreate before the SQL batch");
  assert.deepEqual(db.tables.anime_staff.map((r) => [r.staff_id, r.role]), [[200, "Director"]]);
  const snap = db.tables.catalogue_rollback_snapshots[0].payload as { tables: Record<string, Row[]> };
  assert.deepEqual(snap.tables.anime_staff.map((r) => r.id), [7], "the snapshot holds the pre-switch rows");
});

Deno.test("composerIsNotRunUnlessCreditsIsNew", async () => {
  const { db } = setup({ titles: "new" });
  await publish({ supabase: db.client, compose: () => { throw new Error("must not compose"); } }, "anime", [1]);
});

Deno.test("relationsKeepAniListRowsAndAddKuroRows", async () => {
  const { db } = setup({ relations: "new" }, {
    media_relations: [{ from_media_id: 1, relation_type: "SEQUEL", to_media_id: 2, source: "anilist" }],
    catalogue_shadow_values: [{
      medium: "anime", media_id: 1, field: "relations", source: "wikidata", computed_at: "x",
      value: [{ type: "SEQUEL", kind: "anime", target_id: 3, status: "accepted" }, { type: "PREQUEL", kind: "anime", target_id: 4, status: "proposed" }],
    }],
  });
  await publish({ supabase: db.client }, "anime", [1]);
  assert.deepEqual(db.tables.media_relations.map((r) => `${r.source}:${r.to_media_id}`).sort(), ["anilist:2", "kuro:3"]);
});

Deno.test("aFailedBatchThrows", async () => {
  const failing = fakeSupabase({
    tables: { catalogue_cutover: cutover({ titles: "new" }) },
    rpcHandlers: { catalogue_publish_batch_v1: () => ({ data: null, error: { message: "boom" } }) },
  });
  await assert.rejects(() => publish({ supabase: failing.client }, "anime", [1]), /boom/);
});

Deno.test("unreadableCutoverFailsClosed", async () => {
  const db = fakeSupabase({ tables: {} });
  await assert.rejects(() => publish({ supabase: db.client }, "anime", [1]), /catalogue_cutover/);
});

Deno.test("shadowIdsPagePastTheThousandRowCap", async () => {
  // Shadow rows are 3 per title over 700 titles = 2,100 rows. The fake does not cap, so cap pages here.
  const rows: Row[] = [];
  for (let id = 1; id <= 700; id++) for (const f of ["a", "b", "c"]) rows.push({ medium: "anime", media_id: id, field: f, computed_at: "2026-11-18T10:00:00Z" });
  const db = fakeSupabase({ tables: { catalogue_shadow_values: rows } });
  const ids = await readShadowIds(db.client, "anime", 0, null, 5000);
  assert.equal(ids.length, 700);
  assert.equal(new Set(ids).size, 700);
  assert.ok(db.reads.filter((r) => r.table === "catalogue_shadow_values").length >= 2, "more than one page was read");
});

function ctxFor(db: ReturnType<typeof fakeSupabase>, nowIso: string) {
  return { supabase: db.client, clients: {} as never, medium: "anime" as const, limit: undefined, deadlineMs: Number.MAX_SAFE_INTEGER, now: () => Date.parse(nowIso) };
}

Deno.test("runPublishKeepsAWatermarkPerGroupAndSkipsUnchangedTitles", async () => {
  const { db, log } = setup({ titles: "new" });
  const first = await runPublish(ctxFor(db, "2026-11-18T12:00:00Z"));
  assert.equal(first.results.titles, 1);
  assert.equal(log.length, 1);
  const second = await runPublish(ctxFor(db, "2026-11-18T12:30:00Z"));
  assert.equal(second.results.titles, 0, "nothing computed since the last completed pass");
  assert.equal(log.length, 1);
  for (const r of db.tables.catalogue_shadow_values) r.computed_at = "2026-11-18T13:00:00Z";
  const third = await runPublish(ctxFor(db, "2026-11-18T14:00:00Z"));
  assert.equal(third.results.titles, 1);
});

Deno.test("aGroupSwitchedBackLosesItsWatermark", async () => {
  const { db } = setup({ titles: "new" });
  await runPublish(ctxFor(db, "2026-11-18T12:00:00Z"));
  const titles = db.tables.catalogue_cutover.find((r) => r.field_group === "titles")!;
  titles.mode = "anilist";
  await runPublish(ctxFor(db, "2026-11-18T12:10:00Z"));
  titles.mode = "new";
  const again = await runPublish(ctxFor(db, "2026-11-18T12:20:00Z"));
  assert.equal(again.results.titles, 1, "a re-switched group starts from the beginning");
});

// ---- Task 15b: list_only visibility follows the identity group ----

function visibilityDb(identity: Mode, changed: number[]) {
  const calls: Row[] = [];
  const db = fakeSupabase({
    tables: { catalogue_cutover: cutover({ identity }), catalogue_shadow_values: [] },
    rpcHandlers: {
      catalogue_apply_visibility_v1: (args: Row) => {
        calls.push(args);
        return { data: changed.shift() ?? 0, error: null };
      },
    },
  });
  return { db, calls };
}

Deno.test("visibilityAppliedWhileIdentityIsNew: runPublish applies list_only in batches until nothing changes", async () => {
  const { db, calls } = visibilityDb("new", [5000, 3, 0]);
  const out = await runPublish(ctxFor(db, "2026-11-18T12:00:00Z"));
  assert.equal(calls.length, 3);
  assert.deepEqual(calls.map((c) => c.p_medium), ["anime", "anime", "anime"]);
  assert.equal(out.results.visibilityChanged, 5003);
});

Deno.test("visibilityAppliedWhileIdentityIsNew: not called while identity is not new", async () => {
  const { db, calls } = visibilityDb("shadow", [10]);
  await runPublish(ctxFor(db, "2026-11-18T12:00:00Z"));
  assert.equal(calls.length, 0);
});

Deno.test("visibilityAppliedWhileIdentityIsNew: a failing apply fails the run", async () => {
  const db = fakeSupabase({
    tables: { catalogue_cutover: cutover({ identity: "new" }), catalogue_shadow_values: [] },
    rpcHandlers: { catalogue_apply_visibility_v1: () => ({ data: null, error: { message: "boom" } }) },
  });
  await assert.rejects(() => runPublish(ctxFor(db, "2026-11-18T12:00:00Z")), /boom/);
});

Deno.test("creditsPublishOnlyComposedTitlesAndStopAtComposeBudget", async () => {
  const { db, log } = setup({ credits: "new" });
  const r = await publish({
    supabase: db.client,
    compose: (_d, _m, ids) => Promise.resolve({ titles: ids.length, written: 0, unchanged: 0, reviews: 0, removed: 0, composedIds: ids.slice(0, 2), stoppedEarly: "budget" }),
  }, "anime", [1, 2, 3, 4]);
  assert.deepEqual(log.map((l) => l.args.p_media_ids), [[1, 2]], "only titles the composer finished are published");
  assert.equal(r.stoppedEarly, "budget");
});

Deno.test("fillEmptyWorksWhileAllCutoverModesAreAnilist", async () => {
  const { db, log } = setup({}, {
    anime: [{ id: 135336, title_english: null, format: "ONA", status: "NOT_YET_RELEASED", episodes: null, is_adult: false, data_sources: null }],
    catalogue_shadow_values: [
      { medium: "anime", media_id: 135336, field: "title_english", value: "Fool Night", source: "ann", computed_at: "2026-12-03T10:00:00Z" },
      { medium: "anime", media_id: 135336, field: "episodes", value: 12, source: "ann", computed_at: "2026-12-03T10:00:00Z" },
      { medium: "anime", media_id: 135336, field: "status", value: "RELEASING", source: "ann", computed_at: "2026-12-03T10:00:00Z" },
      { medium: "anime", media_id: 135336, field: "data_sources", value: ["ann"], source: "composer", computed_at: "2026-12-03T10:00:00Z" },
      { medium: "anime", media_id: 135336, field: "credits:staff", value: [{ kuro_id: 201, role: "Director" }], source: "ann", computed_at: "2026-12-03T10:00:00Z" },
      { medium: "anime", media_id: 135336, field: "credits:studios", value: [{ kuro_id: 301, role: "Animation Production" }], source: "ann", computed_at: "2026-12-03T10:00:00Z" },
      { medium: "anime", media_id: 135336, field: "credits:characters", value: [{ kuro_id: 401, role: "MAIN" }], source: "ann", computed_at: "2026-12-03T10:00:00Z" },
      { medium: "anime", media_id: 135336, field: "credits:voice_actors", value: [{ character_id: 401, staff_id: 202, language: "JAPANESE", sort_order: 0 }], source: "ann", computed_at: "2026-12-03T10:00:00Z" },
      { medium: "anime", media_id: 135336, field: "relations", value: [{ type: "SOURCE", kind: "manga", target_id: 1394, status: "accepted" }], source: "ann", computed_at: "2026-12-03T10:00:00Z" },
    ],
  });
  const res = await fillEmpty({ supabase: db.client, compose: noCompose }, "anime", [135336]);
  assert.equal(log.length, 1);
  assert.equal(log[0].name, "catalogue_fill_empty_batch_v1");
  assert.equal(res.columnsUpdated, 4);
  assert.equal(res.tablesFilled, 5);
  assert.equal(db.tables.anime[0].title_english, "Fool Night");
  assert.equal(db.tables.anime[0].episodes, 12);
  assert.equal(db.tables.anime[0].status, "RELEASING");
  assert.equal(db.tables.character_voice_actors.length, 1);
  assert.equal(db.tables.media_relations[0].source, "kuro");
});

Deno.test("fillEmptySkipsAllowCreateComposeForAlreadyPopulatedCreditTitles", async () => {
  const { db } = setup({}, {
    anime: [{ id: 1 }, { id: 2 }],
    anime_staff: [{ anime_id: 1, staff_id: 10 }, { anime_id: 2, staff_id: 20 }],
    anime_studios: [{ anime_id: 1, studio_id: 10 }, { anime_id: 2, studio_id: 20 }],
    anime_characters: [{ anime_id: 1, character_id: 10 }, { anime_id: 2, character_id: 20 }],
    // Title 1 already has character_voice_actors; title 2 is missing character_voice_actors.
    character_voice_actors: [{ anime_id: 1, character_id: 10, staff_id: 10, language: "JAPANESE" }],
  });
  const composedArgs: number[][] = [];
  await fillEmpty({
    supabase: db.client,
    compose: (d, _m, ids) => {
      assert.equal(d.allowCreate, true);
      composedArgs.push(ids);
      return noCompose(d, _m, ids);
    },
  }, "anime", [1, 2]);
  assert.deepEqual(composedArgs, [[2]], "only titles missing at least one credit table invoke allowCreate compose");
});

Deno.test("fillEmptyNeverOverwritesExistingFieldsOrCredits", async () => {
  const { db } = setup({}, {
    anime: [{ id: 1, title_english: "Keep English", format: "TV", status: "FINISHED", episodes: 24, data_sources: ["anilist"] }],
    anime_staff: [{ anime_id: 1, staff_id: 100, role: "Old" }],
    anime_studios: [{ anime_id: 1, studio_id: 100 }],
    anime_characters: [{ anime_id: 1, character_id: 100 }],
    character_voice_actors: [{ anime_id: 1, character_id: 100, staff_id: 100, language: "JAPANESE", sort_order: 0 }],
    media_relations: [{ from_media_id: 1, relation_type: "SEQUEL", to_media_id: 2, source: "anilist" }],
    catalogue_shadow_values: [
      { medium: "anime", media_id: 1, field: "title_english", value: "Overwrite Attempt", source: "wikidata", computed_at: "x" },
      { medium: "anime", media_id: 1, field: "status", value: "CANCELLED", source: "ann", computed_at: "x" },
      { medium: "anime", media_id: 1, field: "episodes", value: 99, source: "ann", computed_at: "x" },
      { medium: "anime", media_id: 1, field: "credits:staff", value: [{ kuro_id: 200, role: "New" }], source: "ann", computed_at: "x" },
      { medium: "anime", media_id: 1, field: "relations", value: [{ type: "SEQUEL", kind: "anime", target_id: 3, status: "accepted" }], source: "ann", computed_at: "x" },
    ],
  });
  const res = await fillEmpty({ supabase: db.client, compose: () => { throw new Error("must not compose"); } }, "anime", [1]);
  assert.equal(res.columnsUpdated, 0);
  assert.equal(res.tablesFilled, 0);
  assert.equal(db.tables.anime[0].title_english, "Keep English");
  assert.equal(db.tables.anime[0].episodes, 24);
  assert.deepEqual(db.tables.anime_staff.map((r) => r.staff_id), [100]);
  assert.deepEqual(db.tables.media_relations.map((r) => r.source), ["anilist"]);
});

Deno.test("runFillEmptyTargetedDoesNotMoveCursorAndSweepAdvancesIt", async () => {
  const { db } = setup({}, {
    anime: [{ id: 1, title_english: null }, { id: 2, title_english: null }],
    anime_staff: [{ anime_id: 1, staff_id: 1 }, { anime_id: 2, staff_id: 1 }],
    anime_studios: [{ anime_id: 1, studio_id: 1 }, { anime_id: 2, studio_id: 1 }],
    anime_characters: [{ anime_id: 1, character_id: 1 }, { anime_id: 2, character_id: 1 }],
    character_voice_actors: [{ anime_id: 1, character_id: 1, staff_id: 1, language: "JAPANESE" }, { anime_id: 2, character_id: 1, staff_id: 1, language: "JAPANESE" }],
    catalogue_shadow_values: [
      { medium: "anime", media_id: 1, field: "title_english", value: "One", source: "ann", computed_at: "2026-12-03T10:00:00Z" },
      { medium: "anime", media_id: 2, field: "title_english", value: "Two", source: "ann", computed_at: "2026-12-03T10:00:00Z" },
    ],
  });
  const targeted = await runFillEmpty(ctxFor(db, "2026-12-03T12:00:00Z"), { mediaIds: [2], groups: ["titles"] });
  assert.equal(targeted.results.targeted, true);
  assert.equal((db.tables.import_track_state ?? []).some((r) => r.track_key === "catalogue-intake:fill_empty:anime"), false);

  const sweep = await runFillEmpty(ctxFor(db, "2026-12-03T12:05:00Z"));
  assert.equal(sweep.results.titles, 2);
  assert.equal(db.tables.anime.find((r) => r.id === 1)?.title_english, "One");
  assert.ok((db.tables.import_track_state ?? []).some((r) => r.track_key === "catalogue-intake:fill_empty:anime"));
  const second = await runFillEmpty(ctxFor(db, "2026-12-03T12:10:00Z"));
  assert.equal(second.results.titles, 0, "incremental sweep respects passStart watermark");
});
