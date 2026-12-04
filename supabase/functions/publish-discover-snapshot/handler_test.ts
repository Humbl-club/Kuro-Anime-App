import { assertEquals, assertMatch } from "https://deno.land/std@0.168.0/testing/asserts.ts";
import { handlePublishDiscoverSnapshot, type PublishSnapshotDeps } from "./handler.ts";

function makeValidPayload() {
  return {
    schema_version: 1,
    generated_at: "2026-12-03T15:00:00Z",
    rail_day: "2026-12-03",
    anime: {
      essentials: [{ id: 1, title_romaji: "Cowboy Bebop" }],
      classics: [],
      new_to_you: [],
      trending: [{ id: 2, title_romaji: "Frieren" }],
      top_rated: [],
      newly_added: [],
      airing_today: [],
      current_season: [],
    },
    manga: {
      essentials: [{ id: 10, title_romaji: "Berserk" }],
      classics: [],
      new_to_you: [],
      trending: [],
      top_rated: [],
      newly_added: [],
    },
  };
}

function makeDeps(overrides: Partial<PublishSnapshotDeps> = {}): PublishSnapshotDeps {
  const envMap: Record<string, string | undefined> = {
    PUBLISH_SNAPSHOT_SECRET: "snap-secret-123",
    SUPABASE_SERVICE_ROLE_KEY: "srv-key-456",
  };
  return {
    env: (name) => envMap[name],
    buildSnapshot: async () => ({ data: makeValidPayload(), error: null }),
    uploadSnapshot: async () => ({ error: null }),
    ...overrides,
  };
}

Deno.test("rejects non-POST requests with 405 and Allow: POST", async () => {
  const res = await handlePublishDiscoverSnapshot(
    new Request("https://example.supabase.co/functions/v1/publish-discover-snapshot", { method: "GET" }),
    makeDeps(),
  );
  assertEquals(res.status, 405);
  assertEquals(res.headers.get("allow"), "POST");
});

Deno.test("fails closed with 500 when no server secret is configured", async () => {
  let calledBuild = false;
  const res = await handlePublishDiscoverSnapshot(
    new Request("https://example.supabase.co/functions/v1/publish-discover-snapshot", {
      method: "POST",
      headers: { "x-import-secret": "anything" },
    }),
    makeDeps({
      env: () => undefined,
      buildSnapshot: async () => {
        calledBuild = true;
        return { data: makeValidPayload(), error: null };
      },
    }),
  );
  assertEquals(res.status, 500);
  assertEquals(calledBuild, false);
});

Deno.test("rejects missing or invalid secret with 401 before building snapshot", async () => {
  let calledBuild = false;
  const res = await handlePublishDiscoverSnapshot(
    new Request("https://example.supabase.co/functions/v1/publish-discover-snapshot", {
      method: "POST",
      headers: { "authorization": "Bearer wrong-secret" },
    }),
    makeDeps({
      buildSnapshot: async () => {
        calledBuild = true;
        return { data: makeValidPayload(), error: null };
      },
    }),
  );
  assertEquals(res.status, 401);
  assertEquals(calledBuild, false);
});

Deno.test("returns 502 and skips upload when anime or manga rails are empty", async () => {
  let uploaded = false;
  const res = await handlePublishDiscoverSnapshot(
    new Request("https://example.supabase.co/functions/v1/publish-discover-snapshot", {
      method: "POST",
      headers: { "x-import-secret": "snap-secret-123" },
    }),
    makeDeps({
      buildSnapshot: async () => ({
        data: {
          rail_day: "2026-12-03",
          anime: { essentials: [] },
          manga: { essentials: [{ id: 1 }] },
        },
        error: null,
      }),
      uploadSnapshot: async () => {
        uploaded = true;
        return { error: null };
      },
    }),
  );
  assertEquals(res.status, 502);
  assertEquals(uploaded, false);
  const json = await res.json();
  assertEquals(json.error, "empty_snapshot_rails");
});

Deno.test("builds snapshot, computes sha256 ETag, uploads with 300s cacheControl, returns metadata", async () => {
  let capturedBucket = "";
  let capturedPath = "";
  let capturedCacheControl = "";
  let capturedUpsert = false;
  let capturedBytes = 0;

  const res = await handlePublishDiscoverSnapshot(
    new Request("https://example.supabase.co/functions/v1/publish-discover-snapshot", {
      method: "POST",
      headers: { "authorization": "Bearer srv-key-456" },
    }),
    makeDeps({
      uploadSnapshot: async (bucket, path, body, options) => {
        capturedBucket = bucket;
        capturedPath = path;
        capturedCacheControl = options.cacheControl;
        capturedUpsert = options.upsert;
        capturedBytes = body.byteLength;
        return { error: null };
      },
    }),
  );

  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals(body.ok, true);
  assertEquals(body.bucket, "public-snapshots");
  assertEquals(body.path, "discover/v1/bundle.json");
  assertEquals(body.rail_day, "2026-12-03");
  assertMatch(body.etag, /^"[0-9a-f]{64}"$/);
  assertEquals(body.bytes, capturedBytes);
  assertEquals(capturedBucket, "public-snapshots");
  assertEquals(capturedPath, "discover/v1/bundle.json");
  assertEquals(capturedCacheControl, "300");
  assertEquals(capturedUpsert, true);
});

Deno.test("accepts IMPORT_SECRET via x-import-secret for pg_cron http_post compatibility", async () => {
  const res = await handlePublishDiscoverSnapshot(
    new Request("https://example.supabase.co/functions/v1/publish-discover-snapshot", {
      method: "POST",
      headers: {
        "authorization": "Bearer wrong-bearer-anon-jwt",
        "x-import-secret": "cron-import-secret-789",
      },
    }),
    makeDeps({
      env: (name) => {
        if (name === "IMPORT_SECRET") return "cron-import-secret-789";
        if (name === "SUPABASE_SERVICE_ROLE_KEY") return "srv-key-456";
        return undefined;
      },
    }),
  );
  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals(body.ok, true);
});
