export type ApnsEnvironment = "sandbox" | "production";
export type ClubPushEventType = "rail_item" | "poll" | "vote" | "note";

export interface PushTarget {
  user_id: string;
  token: string;
  environment: ApnsEnvironment;
  bundle_id: string;
}

export interface ApnsJwtConfig {
  keyId: string;
  teamId: string;
  privateKeyPem: string;
  nowSeconds?: number;
}

export interface ClubPushPayloadInput {
  clubId: string;
  title: string;
  body: string;
  eventType: ClubPushEventType;
}

export interface ApnsSendResult {
  ok: boolean;
  status: number;
  reason: string | null;
  deadToken: string | null;
}

const PERMANENT_FAILURE_REASONS = new Set([
  "BadDeviceToken",
  "Unregistered",
  "DeviceTokenNotForTopic",
]);

function encodeBase64Url(bytes: Uint8Array): string {
  let binary = "";
  for (let i = 0; i < bytes.length; i += 1) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function encodeJsonBase64Url(obj: unknown): string {
  const bytes = new TextEncoder().encode(JSON.stringify(obj));
  return encodeBase64Url(bytes);
}

export function decodePkcs8Pem(pem: string): ArrayBuffer {
  const cleaned = pem
    .replace(/-----BEGIN PRIVATE KEY-----/g, "")
    .replace(/-----END PRIVATE KEY-----/g, "")
    .replace(/\s+/g, "");
  if (!cleaned) {
    throw new Error("EMPTY_APNS_PRIVATE_KEY");
  }
  const binary = atob(cleaned);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes.buffer;
}

export async function buildApnsJwt(config: ApnsJwtConfig): Promise<string> {
  const keyId = config.keyId.trim();
  const teamId = config.teamId.trim();
  if (!keyId || !teamId) {
    throw new Error("MISSING_APNS_CREDENTIALS");
  }
  const pkcs8 = decodePkcs8Pem(config.privateKeyPem);
  const signingKey = await crypto.subtle.importKey(
    "pkcs8",
    pkcs8,
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
  const headerB64 = encodeJsonBase64Url({ alg: "ES256", kid: keyId });
  const iat = Math.floor(config.nowSeconds ?? Date.now() / 1000);
  const claimsB64 = encodeJsonBase64Url({ iss: teamId, iat });
  const signingInput = `${headerB64}.${claimsB64}`;
  const sig = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    signingKey,
    new TextEncoder().encode(signingInput),
  );
  const sigB64 = encodeBase64Url(new Uint8Array(sig));
  return `${signingInput}.${sigB64}`;
}

export function apnsEndpoint(environment: ApnsEnvironment, token: string): string {
  const host = environment === "sandbox"
    ? "api.sandbox.push.apple.com"
    : "api.push.apple.com";
  return `https://${host}/3/device/${token}`;
}

export function buildClubPushPayload(input: ClubPushPayloadInput): Record<string, unknown> {
  return {
    aps: {
      alert: {
        title: input.title,
        body: input.body,
      },
      sound: "default",
      "thread-id": `club-${input.clubId}`,
    },
    kuro_link: `kuro://club/${input.clubId}`,
    event_type: input.eventType,
  };
}

export function isPermanentTokenFailure(status: number, reason?: string | null): boolean {
  if (status === 410) return true;
  if (reason && PERMANENT_FAILURE_REASONS.has(reason)) return true;
  return false;
}

export async function sendApnsPush(
  target: PushTarget,
  payload: Record<string, unknown>,
  jwt: string,
  fetchImpl: typeof fetch = fetch,
): Promise<ApnsSendResult> {
  const url = apnsEndpoint(target.environment, target.token);
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 5_000);
  try {
    const res = await fetchImpl(url, {
      method: "POST",
      headers: {
        authorization: `bearer ${jwt}`,
        "apns-topic": target.bundle_id,
        "apns-push-type": "alert",
        "apns-priority": "10",
        "content-type": "application/json",
      },
      body: JSON.stringify(payload),
      signal: controller.signal,
    });
    if (res.ok) {
      await res.body?.cancel();
      return { ok: true, status: res.status, reason: null, deadToken: null };
    }
    let reason: string | null = null;
    try {
      const parsed = await res.json() as { reason?: unknown };
      if (typeof parsed?.reason === "string" && parsed.reason.trim()) {
        reason = parsed.reason.trim();
      }
    } catch {
      // Ignore malformed error body from APNs.
    }
    const dead = isPermanentTokenFailure(res.status, reason) ? target.token : null;
    return { ok: false, status: res.status, reason, deadToken: dead };
  } catch {
    return { ok: false, status: 0, reason: "transport_error", deadToken: null };
  } finally {
    clearTimeout(timer);
  }
}
