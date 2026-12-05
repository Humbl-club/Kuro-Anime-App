// publish-discover-snapshot handler: builds the public Discover bundle via
// `build_discover_public_snapshot_v1(30, 24)` and writes it to Supabase Storage CDN.
// STATUS: PREPARED, NOT DEPLOYED. Deployment requires explicit owner authorization
// plus provisioning public Storage bucket `public-snapshots`.
import { timingSafeEqual } from "../_shared/secret_auth.ts";

export const SNAPSHOT_BUCKET = "public-snapshots";
export const SNAPSHOT_PATH = "discover/v1/bundle.json";
export const SNAPSHOT_CACHE_CONTROL = "300";

export interface PublishSnapshotUploadOptions {
  contentType: string;
  cacheControl: string;
  upsert: boolean;
}

export interface PublishSnapshotDeps {
  env(name: string): string | undefined;
  buildSnapshot(
    limit: number,
    hours: number,
  ): Promise<{ data: unknown; error: { message?: string } | null }>;
  uploadSnapshot(
    bucket: string,
    path: string,
    body: Uint8Array,
    options: PublishSnapshotUploadOptions,
  ): Promise<{ error: { message?: string } | null }>;
}

function jsonResponse(
  status: number,
  payload: Record<string, unknown>,
  extraHeaders?: Record<string, string>,
): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      ...(extraHeaders ?? {}),
    },
  });
}

function extractPresentedSecret(req: Request): string | null {
  const custom = req.headers.get("x-publish-secret") ?? req.headers.get("x-import-secret");
  if (custom && custom.trim().length > 0) {
    return custom.trim();
  }
  const auth = req.headers.get("authorization");
  if (!auth) return null;
  const match = auth.match(/^Bearer\s+(.+)$/i);
  if (!match) return null;
  const token = match[1].trim();
  return token.length > 0 ? token : null;
}

function hasValidAuth(req: Request, deps: PublishSnapshotDeps): {
  configured: boolean;
  authorized: boolean;
} {
  const publishSecret = deps.env("PUBLISH_SNAPSHOT_SECRET")?.trim() || null;
  const serviceKey = deps.env("SUPABASE_SERVICE_ROLE_KEY")?.trim() || null;
  const importSecret = deps.env("IMPORT_SECRET")?.trim() || null;
  if (!publishSecret && !serviceKey && !importSecret) {
    return { configured: false, authorized: false };
  }
  const presented = extractPresentedSecret(req);
  if (!presented) {
    return { configured: true, authorized: false };
  }
  const matchesPublish = publishSecret ? timingSafeEqual(presented, publishSecret) : false;
  const matchesService = serviceKey ? timingSafeEqual(presented, serviceKey) : false;
  const matchesImport = importSecret ? timingSafeEqual(presented, importSecret) : false;
  return { configured: true, authorized: matchesPublish || matchesService || matchesImport };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function nonEmptyRailItemsCount(group: unknown): number {
  if (!isRecord(group)) return 0;
  let total = 0;
  for (const val of Object.values(group)) {
    if (Array.isArray(val)) total += val.length;
  }
  return total;
}

async function computeSha256Etag(bytes: Uint8Array): Promise<string> {
  const digestInput = new Uint8Array(bytes.byteLength);
  digestInput.set(bytes);
  const digest = await crypto.subtle.digest("SHA-256", digestInput);
  const hex = Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
  return `"${hex}"`;
}

export async function handlePublishDiscoverSnapshot(
  req: Request,
  deps: PublishSnapshotDeps,
): Promise<Response> {
  if (req.method !== "POST") {
    return jsonResponse(
      405,
      { ok: false, error: "method_not_allowed" },
      { Allow: "POST" },
    );
  }

  const auth = hasValidAuth(req, deps);
  if (!auth.configured) {
    return jsonResponse(500, { ok: false, error: "snapshot_auth_not_configured" });
  }
  if (!auth.authorized) {
    return jsonResponse(401, { ok: false, error: "unauthorized" });
  }

  const { data, error } = await deps.buildSnapshot(30, 24);
  if (error || !isRecord(data)) {
    return jsonResponse(502, { ok: false, error: "snapshot_build_failed" });
  }

  const animeCount = nonEmptyRailItemsCount(data.anime);
  const mangaCount = nonEmptyRailItemsCount(data.manga);
  if (animeCount <= 0 || mangaCount <= 0) {
    return jsonResponse(502, { ok: false, error: "empty_snapshot_rails" });
  }

  const serialized = JSON.stringify(data);
  const bytes = new TextEncoder().encode(serialized);
  const etag = await computeSha256Etag(bytes);

  const upload = await deps.uploadSnapshot(SNAPSHOT_BUCKET, SNAPSHOT_PATH, bytes, {
    contentType: "application/json; charset=utf-8",
    cacheControl: SNAPSHOT_CACHE_CONTROL,
    upsert: true,
  });
  if (upload.error) {
    return jsonResponse(502, { ok: false, error: "snapshot_upload_failed" });
  }

  const railDay = typeof data.rail_day === "string" ? data.rail_day : null;
  return jsonResponse(200, {
    ok: true,
    bucket: SNAPSHOT_BUCKET,
    path: SNAPSHOT_PATH,
    etag,
    bytes: bytes.byteLength,
    rail_day: railDay,
  });
}
