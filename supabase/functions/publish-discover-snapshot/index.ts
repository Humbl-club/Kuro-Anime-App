// publish-discover-snapshot: thin entrypoint for generating & publishing the CDN
// public Discover bundle JSON (`discover/v1/bundle.json`).
// STATUS: PREPARED, NOT DEPLOYED. Requires explicit authorization, prepared migration
// 20261203150000_phase2_public_discover_snapshot_v1.sql, and public Storage bucket `public-snapshots`.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { handlePublishDiscoverSnapshot } from "./handler.ts";

Deno.serve((req) => {
  const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const admin = supabaseUrl && serviceKey
    ? createClient(supabaseUrl, serviceKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    })
    : null;

  return handlePublishDiscoverSnapshot(req, {
    env: (name) => Deno.env.get(name),
    async buildSnapshot(limit, hours) {
      if (!admin) return { data: null, error: { message: "missing_service_client" } };
      return await admin.rpc("build_discover_public_snapshot_v1", {
        p_limit: limit,
        p_hours: hours,
      });
    },
    async uploadSnapshot(bucket, path, body, options) {
      if (!admin) return { error: { message: "missing_service_client" } };
      const res = await admin.storage.from(bucket).upload(path, body, options);
      return { error: res.error ? { message: res.error.message } : null };
    },
  });
});
