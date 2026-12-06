// Handler for dnb-manga-intake: bounded, polite DNB SRU German manga ISBN intake.
// Zero remote imports so offline Deno tests run deterministically with injected fakes.
import { buildDnbSruUrl, buildSearchCandidates, parseDnbSruMarcXml, type DnbPrintEdition } from "./dnb_sru.ts";

export interface MangaCandidate {
  id: number;
  title_english: string | null;
  title_romaji: string | null;
  popularity: number | null;
}

export interface DnbIntakeDeps {
  // deno-lint-ignore no-explicit-any
  supabase: any;
  fetchDnb: (url: string) => Promise<Response>;
  now?: () => number;
}

export interface DnbIntakePayload {
  limit?: number;
  maxRecordsPerTitle?: number;
  timeBudgetMs?: number;
  mangaIds?: number[];
  dryRun?: boolean;
}

export async function runDnbMangaIntake(
  payload: DnbIntakePayload,
  deps: DnbIntakeDeps,
): Promise<Response> {
  const now = deps.now ?? (() => Date.now());
  const startedMs = now();
  const limit = Math.max(1, Math.min(40, Number(payload.limit) || 15));
  const maxRecordsPerTitle = Math.max(1, Math.min(30, Number(payload.maxRecordsPerTitle) || 15));
  const budgetMs = Math.max(5_000, Math.min(55_000, Number(payload.timeBudgetMs) || 45_000));
  const dryRun = payload.dryRun === true;

  // 1. Load candidates: either explicit mangaIds or top popular manga lacking German DNB editions.
  let candidates: MangaCandidate[] = [];
  if (Array.isArray(payload.mangaIds) && payload.mangaIds.length > 0) {
    const cleanIds = payload.mangaIds
      .map((n) => Number(n))
      .filter((n) => Number.isInteger(n) && n > 0)
      .slice(0, limit);
    if (cleanIds.length > 0) {
      const { data, error } = await deps.supabase
        .from("manga")
        .select("id,title_english,title_romaji,popularity")
        .in("id", cleanIds)
        .order("popularity", { ascending: false, nullsFirst: false });
      if (error) {
        return json({ ok: false, error: "candidate_query_failed", detail: error.message }, 500);
      }
      candidates = (data ?? []) as MangaCandidate[];
    }
  } else {
    const { data: existingRows, error: existingErr } = await deps.supabase
      .from("manga_print_editions")
      .select("manga_id")
      .eq("language_code", "de")
      .limit(5000);
    if (existingErr) {
      return json({ ok: false, error: "editions_query_failed", detail: existingErr.message }, 500);
    }
    const covered = new Set<number>(
      ((existingRows ?? []) as Array<{ manga_id: number }>).map((r) => r.manga_id),
    );

    const { data, error } = await deps.supabase
      .from("manga")
      .select("id,title_english,title_romaji,popularity")
      .eq("is_adult", false)
      .order("popularity", { ascending: false, nullsFirst: false })
      .limit(Math.min(500, limit * 8));
    if (error) {
      return json({ ok: false, error: "candidate_query_failed", detail: error.message }, 500);
    }
    candidates = ((data ?? []) as MangaCandidate[])
      .filter((row) => !covered.has(row.id))
      .slice(0, limit);
  }

  const rowsToUpsert: Array<DnbPrintEdition & { manga_id: number }> = [];
  let titlesQueried = 0;
  let titlesMatched = 0;
  let rateLimited = false;
  let budgetExhausted = false;
  const errors: Array<{ manga_id: number; status?: number; message: string }> = [];

  for (const manga of candidates) {
    if (now() - startedMs >= budgetMs) {
      budgetExhausted = true;
      break;
    }

    const rawTitles = [manga.title_english, manga.title_romaji]
      .map((t) => (t ?? "").trim())
      .filter((t, idx, arr) => t.length >= 2 && arr.indexOf(t) === idx);
    const queryCandidates = buildSearchCandidates(manga.title_english, manga.title_romaji);
    if (rawTitles.length === 0 || queryCandidates.length === 0) continue;

    let matched = false;
    for (const queryTitle of queryCandidates.slice(0, 3)) {
      if (now() - startedMs >= budgetMs) {
        budgetExhausted = true;
        break;
      }

      const url = buildDnbSruUrl(queryTitle, maxRecordsPerTitle);
      titlesQueried += 1;

      try {
        const res = await deps.fetchDnb(url);
        if (res.status === 499) {
          budgetExhausted = true;
          break;
        }
        if (res.status === 429 || res.status === 503) {
          rateLimited = true;
          errors.push({ manga_id: manga.id, status: res.status, message: "dnb_rate_limited" });
          break;
        }
        if (!res.ok) {
          errors.push({ manga_id: manga.id, status: res.status, message: `dnb_http_${res.status}` });
          continue;
        }
        const xml = await res.text();
        const editions = parseDnbSruMarcXml(xml, rawTitles);
        if (editions.length > 0) {
          titlesMatched += 1;
          matched = true;
          for (const ed of editions) {
            rowsToUpsert.push({ manga_id: manga.id, ...ed });
          }
          break;
        }
      } catch (err) {
        errors.push({
          manga_id: manga.id,
          message: err instanceof Error ? err.message : String(err),
        });
      }
    }

    if (rateLimited || budgetExhausted) break;
    void matched;
  }

  let upserted = 0;
  let skipped = 0;
  if (!dryRun && rowsToUpsert.length > 0) {
    // Batch <= 500 rows per RPC call.
    for (let i = 0; i < rowsToUpsert.length; i += 250) {
      const slice = rowsToUpsert.slice(i, i + 250);
      const { data, error } = await deps.supabase.rpc("upsert_manga_print_editions_v1", {
        p_rows: slice,
      });
      if (error) {
        return json({ ok: false, error: "upsert_failed", detail: error.message }, 500);
      }
      upserted += Number(data?.upserted ?? 0);
      skipped += Number(data?.skipped ?? 0);
    }
  }

  return json({
    ok: !rateLimited,
    dry_run: dryRun,
    candidates_considered: candidates.length,
    titles_queried: titlesQueried,
    titles_matched: titlesMatched,
    editions_found: rowsToUpsert.length,
    upserted,
    skipped,
    rate_limited: rateLimited,
    budget_exhausted: budgetExhausted,
    errors,
    sample: dryRun ? rowsToUpsert.slice(0, 10) : undefined,
  });
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}
