// provider-availability-sync: scheduled/internal global & country-scoped streaming availability worker
// backed by Movie of the Night (Streaming Availability API v4 on RapidAPI).
//
// Required secrets when deployed:
//   STREAMING_AVAILABILITY_API_KEY
//   PROVIDER_AVAILABILITY_SYNC_SECRET (or shared IMPORT_SECRET)
//
// Deploy flag: `--no-verify-jwt` (service authenticates callers via x-import-secret or Authorization Bearer).

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { createSupabaseSyncRepo, handleProviderAvailabilitySync } from "./run.ts";

Deno.serve((req) => {
  const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const syncSecret = Deno.env.get("PROVIDER_AVAILABILITY_SYNC_SECRET") ??
    Deno.env.get("IMPORT_SECRET") ??
    null;
  const apiKey = Deno.env.get("STREAMING_AVAILABILITY_API_KEY")?.trim() || null;

  if (!supabaseUrl || !serviceKey) {
    return new Response(JSON.stringify({ error: "Server misconfigured" }), {
      status: 500,
      headers: { "Content-Type": "application/json" },
    });
  }

  const supabase = createClient(supabaseUrl, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  return handleProviderAvailabilitySync(req, {
    syncSecret,
    apiKey,
    repo: createSupabaseSyncRepo(supabase),
  });
});
