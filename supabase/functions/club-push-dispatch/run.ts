import {
  buildClubPushPayload,
  type ClubPushEventType,
  type PushTarget,
  sendApnsPush,
} from "./apns.ts";

export interface ClubPushDispatchDeps {
  dispatchSecret: string | null;
  fetchTargets: (clubId: string, actorUserId: string) => Promise<PushTarget[]>;
  makeJwt: () => Promise<string | null>;
  pruneTokens: (tokens: string[]) => Promise<number>;
  fetchImpl?: typeof fetch;
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ALLOWED_EVENTS = new Set<ClubPushEventType>(["rail_item", "poll", "vote", "note"]);
const CONCURRENCY = 10;

function jsonResponse(status: number, body: Record<string, unknown>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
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

function extractDispatchToken(req: Request): string {
  const headerToken = req.headers.get("x-kuro-dispatch-secret")?.trim() ?? "";
  if (headerToken) return headerToken;
  const auth = req.headers.get("authorization")?.trim() ?? "";
  if (auth.toLowerCase().startsWith("bearer ")) {
    return auth.slice(7).trim();
  }
  return "";
}

export async function handleClubPushDispatch(
  req: Request,
  deps: ClubPushDispatchDeps,
): Promise<Response> {
  if (req.method !== "POST") {
    return jsonResponse(405, { error: "METHOD_NOT_ALLOWED" });
  }

  const expectedSecret = deps.dispatchSecret?.trim() ?? "";
  if (!expectedSecret) {
    return jsonResponse(500, { error: "DISPATCH_NOT_CONFIGURED" });
  }

  const presentedSecret = extractDispatchToken(req);
  if (!presentedSecret || !timingSafeEqual(presentedSecret, expectedSecret)) {
    return jsonResponse(401, { error: "UNAUTHORIZED" });
  }

  let body: Record<string, unknown>;
  try {
    const parsed = await req.json();
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return jsonResponse(400, { error: "INVALID_PAYLOAD" });
    }
    body = parsed as Record<string, unknown>;
  } catch {
    return jsonResponse(400, { error: "INVALID_JSON" });
  }

  const clubId = typeof body.club_id === "string" ? body.club_id.trim() : "";
  const actorUserId = typeof body.actor_user_id === "string" ? body.actor_user_id.trim() : "";
  const eventType = typeof body.event_type === "string"
    ? body.event_type.trim() as ClubPushEventType
    : "" as ClubPushEventType;
  const title = typeof body.title === "string" ? body.title.trim() : "";
  const message = typeof body.body === "string" ? body.body.trim() : "";

  if (
    !UUID_RE.test(clubId) ||
    !UUID_RE.test(actorUserId) ||
    !ALLOWED_EVENTS.has(eventType) ||
    title.length === 0 ||
    title.length > 120 ||
    message.length === 0 ||
    message.length > 240
  ) {
    return jsonResponse(400, { error: "INVALID_FIELDS" });
  }

  const rawTargets = await deps.fetchTargets(clubId, actorUserId);
  const actorLower = actorUserId.toLowerCase();
  const targets = rawTargets.filter((t) => t.user_id.toLowerCase() !== actorLower);

  if (targets.length === 0) {
    return jsonResponse(200, { sent: 0, failed: 0, pruned: 0 });
  }

  const jwt = await deps.makeJwt();
  if (!jwt) {
    return jsonResponse(503, { error: "APNS_NOT_CONFIGURED" });
  }

  const payload = buildClubPushPayload({
    clubId,
    title,
    body: message,
    eventType,
  });
  const fetchImpl = deps.fetchImpl ?? fetch;

  let sent = 0;
  let failed = 0;
  const deadTokens = new Set<string>();

  for (let i = 0; i < targets.length; i += CONCURRENCY) {
    const batch = targets.slice(i, i + CONCURRENCY);
    const results = await Promise.all(
      batch.map((target) => sendApnsPush(target, payload, jwt, fetchImpl)),
    );
    for (const res of results) {
      if (res.ok) {
        sent += 1;
      } else {
        failed += 1;
        if (res.deadToken) {
          deadTokens.add(res.deadToken);
        }
      }
    }
  }

  let pruned = 0;
  if (deadTokens.size > 0) {
    pruned = await deps.pruneTokens(Array.from(deadTokens));
  }

  return jsonResponse(200, { sent, failed, pruned });
}
