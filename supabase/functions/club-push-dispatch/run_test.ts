import { assertEquals, assert } from "jsr:@std/assert@1";
import { buildApnsJwt, type PushTarget } from "./apns.ts";
import { handleClubPushDispatch } from "./run.ts";

const CLUB_ID = "11111111-1111-4111-8111-111111111111";
const ACTOR_ID = "22222222-2222-4222-8222-222222222222";
const USER_B = "33333333-3333-4333-8333-333333333333";
const USER_C = "44444444-4444-4444-8444-444444444444";

function b64UrlToBytes(input: string): Uint8Array<ArrayBuffer> {
  const padded = input.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((input.length + 3) % 4);
  const bin = atob(padded);
  const out = new Uint8Array(new ArrayBuffer(bin.length));
  for (let i = 0; i < bin.length; i += 1) {
    out[i] = bin.charCodeAt(i);
  }
  return out;
}

function baseRequest(body: unknown, secret = "top-secret"): Request {
  return new Request("https://example.invalid/functions/v1/club-push-dispatch", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "Authorization": `Bearer ${secret}`,
    },
    body: JSON.stringify(body),
  });
}

Deno.test("buildApnsJwt signs a verifiable ES256 token with kid, iss and iat", async () => {
  const kp = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  );
  const pkcs8 = new Uint8Array(await crypto.subtle.exportKey("pkcs8", kp.privateKey));
  let bin = "";
  for (let i = 0; i < pkcs8.length; i += 1) bin += String.fromCharCode(pkcs8[i]);
  const pem = `-----BEGIN PRIVATE KEY-----\n${btoa(bin)}\n-----END PRIVATE KEY-----`;

  const jwt = await buildApnsJwt({
    keyId: "ABC123DEF4",
    teamId: "YLG68JL5Y7",
    privateKeyPem: pem,
    nowSeconds: 1_800_000_000,
  });

  const parts = jwt.split(".");
  assertEquals(parts.length, 3);
  const header = JSON.parse(new TextDecoder().decode(b64UrlToBytes(parts[0])));
  const claims = JSON.parse(new TextDecoder().decode(b64UrlToBytes(parts[1])));
  assertEquals(header, { alg: "ES256", kid: "ABC123DEF4" });
  assertEquals(claims, { iss: "YLG68JL5Y7", iat: 1_800_000_000 });

  const verified = await crypto.subtle.verify(
    { name: "ECDSA", hash: "SHA-256" },
    kp.publicKey,
    b64UrlToBytes(parts[2]),
    new TextEncoder().encode(`${parts[0]}.${parts[1]}`),
  );
  assert(verified, "WebCrypto ECDSA signature should verify cleanly");
});

Deno.test("dispatcher rejects non-POST, missing secret, bad secret, and invalid fields", async () => {
  const getReq = new Request("https://example.invalid/functions/v1/club-push-dispatch", { method: "GET" });
  const getRes = await handleClubPushDispatch(getReq, {
    dispatchSecret: "top-secret",
    fetchTargets: async () => [],
    makeJwt: async () => "jwt",
    pruneTokens: async () => 0,
  });
  assertEquals(getRes.status, 405);

  const missingCfg = await handleClubPushDispatch(baseRequest({}), {
    dispatchSecret: null,
    fetchTargets: async () => [],
    makeJwt: async () => "jwt",
    pruneTokens: async () => 0,
  });
  assertEquals(missingCfg.status, 500);

  const badAuth = await handleClubPushDispatch(baseRequest({}, "wrong"), {
    dispatchSecret: "top-secret",
    fetchTargets: async () => [],
    makeJwt: async () => "jwt",
    pruneTokens: async () => 0,
  });
  assertEquals(badAuth.status, 401);

  const badFields = await handleClubPushDispatch(
    baseRequest({ club_id: "not-uuid", actor_user_id: ACTOR_ID, event_type: "poll", title: "Hi", body: "There" }),
    {
      dispatchSecret: "top-secret",
      fetchTargets: async () => [],
      makeJwt: async () => "jwt",
      pruneTokens: async () => 0,
    },
  );
  assertEquals(badFields.status, 400);
});

Deno.test("dispatcher excludes actor, delivers club payload, and prunes dead APNs tokens", async () => {
  const targets: PushTarget[] = [
    { user_id: ACTOR_ID, token: "0".repeat(64), environment: "production", bundle_id: "com.Kuro.app" },
    { user_id: USER_B, token: "b".repeat(64), environment: "production", bundle_id: "com.Kuro.app" },
    { user_id: USER_C, token: "c".repeat(64), environment: "sandbox", bundle_id: "com.Kuro.app" },
  ];

  const sentRequests: Array<{ url: string; topic: string | null; body: Record<string, unknown> }> = [];
  let prunedList: string[] = [];

  const mockFetch: typeof fetch = async (input, init) => {
    const url = typeof input === "string" ? input : input.toString();
    const headers = new Headers(init?.headers);
    const body = JSON.parse(String(init?.body ?? "{}"));
    sentRequests.push({ url, topic: headers.get("apns-topic"), body });
    if (url.includes("api.sandbox.push.apple.com")) {
      return new Response(JSON.stringify({ reason: "BadDeviceToken" }), { status: 400 });
    }
    return new Response(null, { status: 200 });
  };

  const res = await handleClubPushDispatch(
    baseRequest({
      club_id: CLUB_ID,
      actor_user_id: ACTOR_ID,
      event_type: "poll",
      title: "Sunday Club",
      body: "New poll: Next seasonal watch?",
    }),
    {
      dispatchSecret: "top-secret",
      fetchTargets: async () => targets,
      makeJwt: async () => "signed.jwt.token",
      pruneTokens: async (tokens) => {
        prunedList = tokens;
        return tokens.length;
      },
      fetchImpl: mockFetch,
    },
  );

  assertEquals(res.status, 200);
  const summary = await res.json();
  assertEquals(summary, { sent: 1, failed: 1, pruned: 1 });
  assertEquals(sentRequests.length, 2, "actor must never be pushed");
  assertEquals(sentRequests[0].topic, "com.Kuro.app");
  assertEquals(sentRequests[0].body.kuro_link, `kuro://club/${CLUB_ID}`);
  assertEquals(prunedList, ["c".repeat(64)]);
});

Deno.test("dispatcher fails closed 503 when targets exist but APNs credentials are missing", async () => {
  const res = await handleClubPushDispatch(
    baseRequest({
      club_id: CLUB_ID,
      actor_user_id: ACTOR_ID,
      event_type: "rail_item",
      title: "Sunday Club",
      body: "Frieren added",
    }),
    {
      dispatchSecret: "top-secret",
      fetchTargets: async () => [
        { user_id: USER_B, token: "b".repeat(64), environment: "production", bundle_id: "com.Kuro.app" },
      ],
      makeJwt: async () => null,
      pruneTokens: async () => 0,
    },
  );
  assertEquals(res.status, 503);
});
