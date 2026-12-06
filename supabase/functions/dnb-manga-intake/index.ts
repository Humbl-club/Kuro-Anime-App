// dnb-manga-intake (Wave 5): Deutsche Nationalbibliothek SRU German manga ISBN/volume intake (CC0 1.0).
// Auth is the shared IMPORT_SECRET header; zero scraping, polite 1.1 s request spacing.
import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { INTAKE_USER_AGENT } from "../_shared/anilist_client.ts";
import { PoliteLimiter } from "../_shared/polite_fetch.ts";
import { hasValidImportSecret } from "../_shared/secret_auth.ts";
import { runDnbMangaIntake } from "./handler.ts";

const dnbLimiter = new PoliteLimiter(1_100);

async function politeDnbFetch(url: string, deadlineMs: number): Promise<Response> {
  const nowMs = Date.now();
  const waitMs = Math.max(0, Math.max(dnbLimiter.nextAllowedAt, dnbLimiter.pausedUntil) - nowMs);
  if (nowMs + waitMs >= deadlineMs) {
    return new Response("budget_exhausted", { status: 499 });
  }
  if (waitMs > 0) {
    await new Promise((resolve) => setTimeout(resolve, waitMs));
  }
  dnbLimiter.nextAllowedAt = Date.now() + dnbLimiter.minIntervalMs;

  return globalThis.fetch(url, {
    headers: {
      "Accept": "application/xml, text/xml",
      "User-Agent": INTAKE_USER_AGENT,
    },
    signal: AbortSignal.timeout(15_000),
  });
}

serve(async (req) => {
  const importSecret = Deno.env.get("IMPORT_SECRET");
  if (!importSecret) return json({ error: "Server misconfigured" }, 500);
  if (!hasValidImportSecret(req, importSecret)) return json({ error: "Unauthorized" }, 401);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) return json({ error: "Server misconfigured" }, 500);

  const supabase = createClient(supabaseUrl, serviceRoleKey);
  const payload = await req.json().catch(() => ({}));
  const budgetMs = Number(payload?.timeBudgetMs) > 0 ? Number(payload.timeBudgetMs) : 45_000;
  const deadlineMs = Date.now() + Math.min(55_000, budgetMs);

  return runDnbMangaIntake(payload, {
    supabase,
    fetchDnb: (url) => politeDnbFetch(url, deadlineMs),
  });
});

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}
