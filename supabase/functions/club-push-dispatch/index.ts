// club-push-dispatch: internal webhook / service-only APNs push dispatcher for Clubs.
// PREPARED ONLY — NOT DEPLOYED (requires APNs .p8 key + secrets + owner approval to deploy).
//
// Required secrets when deployed:
//   CLUB_PUSH_DISPATCH_SECRET
//   APNS_KEY_ID
//   APNS_TEAM_ID
//   APNS_PRIVATE_KEY_P8
//
// Deploy flag: `--no-verify-jwt` (service authenticates callers via CLUB_PUSH_DISPATCH_SECRET).

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { buildApnsJwt, type PushTarget } from "./apns.ts";
import { handleClubPushDispatch } from "./run.ts";

Deno.serve((req) => {
  const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const dispatchSecret = Deno.env.get("CLUB_PUSH_DISPATCH_SECRET") ?? null;
  const keyId = Deno.env.get("APNS_KEY_ID") ?? "";
  const teamId = Deno.env.get("APNS_TEAM_ID") ?? "";
  const privateKeyPem = (Deno.env.get("APNS_PRIVATE_KEY_P8") ?? "").replace(/\\n/g, "\n");

  const service = (supabaseUrl && serviceKey)
    ? createClient(supabaseUrl, serviceKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    })
    : null;

  return handleClubPushDispatch(req, {
    dispatchSecret,
    async fetchTargets(clubId, actorUserId) {
      if (!service) return [];
      const { data, error } = await service.rpc("fetch_club_push_targets_v1", {
        p_club_id: clubId,
        p_actor_user_id: actorUserId,
      });
      if (error || !Array.isArray(data)) return [];
      return data as PushTarget[];
    },
    async makeJwt() {
      if (!keyId || !teamId || !privateKeyPem) return null;
      return await buildApnsJwt({ keyId, teamId, privateKeyPem });
    },
    async pruneTokens(tokens) {
      if (!service || tokens.length === 0) return 0;
      const { data, error } = await service.rpc("prune_invalid_push_tokens_v1", {
        p_tokens: tokens,
      });
      if (error || typeof data !== "number") return 0;
      return data;
    },
  });
});
