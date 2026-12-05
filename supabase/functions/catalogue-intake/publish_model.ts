// TEST SUPPORT ONLY. Never imported by index.ts or handler.ts.
// A small in-memory model of the Task 15 SQL contract (catalogue_publish_batch_v1 /
// catalogue_restore_batch_v1 in 20261112100150_catalogue_publish_v1.sql) so publish.ts, restore.ts and the
// handler run end to end offline. The SQL is the authority and is tested against PostgreSQL in
// supabase/tests/rls/124_catalogue_publish_lists.sql; this model covers main-row columns, anime_staff and
// media_relations only, and records each call.
import type { Row } from "./fake_supabase.ts";

type Result = { data: unknown; error: { message: string } | null };
const ok = (data: unknown): Result => ({ data, error: null });
const fail = (message: string): Result => ({ data: null, error: { message } });

export const SNAPSHOT_TABLE = "catalogue_rollback_snapshots";

export function publishModel(log: { name: string; args: Row }[] = []) {
  return {
    catalogue_publish_batch_v1(args: Row, tables: Record<string, Row[]>): Result {
      log.push({ name: "catalogue_publish_batch_v1", args });
      const medium = String(args.p_medium);
      const group = String(args.p_group);
      const mode = (tables.catalogue_cutover ?? []).find((r) => r.field_group === group)?.mode;
      if (mode !== "new") return fail(`group ${group} is ${mode}, not new`);
      const cols = [...((args.p_columns as string[]) ?? []), ...(args.p_with_data_sources ? ["data_sources"] : [])];
      const rows = (tables[medium] ??= []);
      const snaps = (tables[SNAPSHOT_TABLE] ??= []);
      const shadow = (tables.catalogue_shadow_values ??= []);
      let snapshotted = 0;
      let updated = 0;
      for (const id of args.p_media_ids as number[]) {
        const row = rows.find((r) => r.id === id);
        if (!row) continue;
        let snap = snaps.find((s) => s.field_group === group && s.medium === medium && s.media_id === id);
        if (!snap) {
          snap = { field_group: group, medium, media_id: id, payload: { columns: Object.fromEntries(cols.map((c) => [c, row[c] ?? null])), tables: {} } };
          snaps.push(snap);
          snapshotted++;
        }
        const payload = snap.payload as { columns: Row; tables: Record<string, Row[]> };
        for (const c of cols) {
          const sv = shadow.find((s) => s.medium === medium && s.media_id === id && s.field === c);
          if (!sv || sv.value === null || sv.value === undefined) continue; // never blank
          if (c === "is_adult" && row.is_adult === true && sv.value !== true) continue;
          if (JSON.stringify(row[c]) !== JSON.stringify(sv.value)) {
            row[c] = sv.value;
            updated++;
          }
        }
        if (group === "credits") {
          const sv = shadow.find((s) => s.medium === medium && s.media_id === id && s.field === "credits:staff");
          if (sv && Array.isArray(sv.value)) {
            const staff = (tables.anime_staff ??= []);
            if (!("anime_staff" in payload.tables)) payload.tables.anime_staff = staff.filter((r) => r.anime_id === id).map((r) => ({ ...r }));
            tables.anime_staff = staff.filter((r) => r.anime_id !== id);
            let n = 900_000 + tables.anime_staff.length;
            for (const c of sv.value as { kuro_id: number; role: string | null }[]) tables.anime_staff.push({ id: n++, anime_id: id, staff_id: c.kuro_id, role: c.role });
          }
        }
        if (group === "relations") {
          const sv = shadow.find((s) => s.medium === medium && s.media_id === id && s.field === "relations");
          if (sv && Array.isArray(sv.value)) {
            const rel = (tables.media_relations ??= []);
            if (!("media_relations" in payload.tables)) payload.tables.media_relations = rel.filter((r) => r.from_media_id === id && r.source === "kuro").map((r) => ({ ...r }));
            tables.media_relations = rel.filter((r) => !(r.from_media_id === id && r.source === "kuro"));
            for (const c of sv.value as { type: string; kind: string; target_id: number; status?: string }[]) {
              if ((c.status ?? "accepted") === "accepted") tables.media_relations.push({ from_media_id: id, relation_type: c.type, to_media_id: c.target_id, source: "kuro" });
            }
          }
        }
      }
      return ok({ titles: (args.p_media_ids as number[]).length, snapshotted, columns_updated: updated, tables_replaced: 0 });
    },

    catalogue_restore_batch_v1(args: Row, tables: Record<string, Row[]>): Result {
      log.push({ name: "catalogue_restore_batch_v1", args });
      const medium = String(args.p_medium);
      const group = String(args.p_group);
      const mode = (tables.catalogue_cutover ?? []).find((r) => r.field_group === group)?.mode;
      if (mode === "new") return fail(`group ${group} is still new`);
      const snaps = (tables[SNAPSHOT_TABLE] ??= []);
      const mine = snaps.filter((s) => s.field_group === group && s.medium === medium).sort((a, b) => Number(a.media_id) - Number(b.media_id)).slice(0, Number(args.p_limit ?? 500));
      for (const s of mine) {
        const payload = s.payload as { columns: Row; tables: Record<string, Row[]> };
        const row = (tables[medium] ?? []).find((r) => r.id === s.media_id);
        if (row) for (const [k, v] of Object.entries(payload.columns)) row[k] = v;
        for (const [t, rows] of Object.entries(payload.tables)) {
          const mine2 = (tables[t] ??= []);
          const isRel = t === "media_relations";
          tables[t] = mine2.filter((r) => !(isRel ? r.from_media_id === s.media_id && r.source === "kuro" : r.anime_id === s.media_id));
          tables[t].push(...rows.map((r) => ({ ...r })));
        }
        tables[SNAPSHOT_TABLE] = (tables[SNAPSHOT_TABLE] ?? []).filter((x) => x !== s);
      }
      return ok({ restored: mine.length, remaining: (tables[SNAPSHOT_TABLE] ?? []).filter((s) => s.field_group === group && s.medium === medium).length });
    },

    catalogue_fill_empty_batch_v1(args: Row, tables: Record<string, Row[]>): Result {
      log.push({ name: "catalogue_fill_empty_batch_v1", args });
      const medium = String(args.p_medium);
      const groups = (args.p_groups as string[] | undefined) ?? ["titles", "facts", "credits", "relations"];
      const withDataSources = args.p_with_data_sources !== false;
      const rows = (tables[medium] ??= []);
      const shadow = (tables.catalogue_shadow_values ??= []);
      const mediaIds = (args.p_media_ids as number[]) ?? [];
      let columnsUpdated = 0;
      let tablesFilled = 0;
      const byTable: Record<string, number> = {};
      const incTable = (tbl: string) => {
        byTable[tbl] = (byTable[tbl] ?? 0) + 1;
        tablesFilled++;
      };

      for (const id of mediaIds) {
        const row = rows.find((r) => r.id === id);
        if (!row) continue;
        const getShadow = (f: string) => shadow.find((s) => s.medium === medium && s.media_id === id && s.field === f)?.value;

        if (groups.includes("titles")) {
          for (const c of ["title_english", "title_romaji", "title_native"]) {
            const v = getShadow(c);
            const cur = typeof row[c] === "string" ? String(row[c]).trim() : "";
            if (!cur && typeof v === "string" && v.trim()) {
              row[c] = v.trim();
              columnsUpdated++;
            }
          }
          const syn = getShadow("title_synonyms");
          const curSyn = Array.isArray(row.title_synonyms) ? (row.title_synonyms as unknown[]) : [];
          if (curSyn.length === 0 && Array.isArray(syn) && syn.length > 0) {
            row.title_synonyms = syn;
            columnsUpdated++;
          }
        }

        if (groups.includes("facts")) {
          const textCols = medium === "anime" ? ["format", "season", "country_of_origin"] : ["format", "country_of_origin"];
          const numCols = medium === "anime"
            ? ["episodes", "duration", "season_year", "start_date_year", "end_date_year"]
            : ["chapters", "volumes", "start_date_year", "end_date_year"];
          for (const c of textCols) {
            const v = getShadow(c);
            const cur = typeof row[c] === "string" ? String(row[c]).trim() : "";
            if (!cur && typeof v === "string" && v.trim()) {
              row[c] = v.trim();
              columnsUpdated++;
            }
          }
          for (const c of numCols) {
            const v = getShadow(c);
            if ((row[c] === null || row[c] === undefined) && typeof v === "number") {
              row[c] = v;
              columnsUpdated++;
            }
          }
          const st = getShadow("status");
          const curSt = typeof row.status === "string" ? String(row.status).trim() : "";
          if (typeof st === "string" && st.trim() && (!curSt || (curSt === "NOT_YET_RELEASED" && (st === "RELEASING" || st === "FINISHED"))) && curSt !== st.trim()) {
            row.status = st.trim();
            columnsUpdated++;
          }
          for (const c of ["start_date_month", "start_date_day", "end_date_month", "end_date_day"]) {
            const prefix = c.replace(/_(month|day)$/, "");
            const sv = getShadow(c);
            const sy = getShadow(`${prefix}_year`);
            if ((row[c] === null || row[c] === undefined) && typeof row[`${prefix}_year`] === "number" && row[`${prefix}_year`] === sy && typeof sv === "number") {
              row[c] = sv;
              columnsUpdated++;
            }
          }
        }

        if (withDataSources) {
          const ds = getShadow("data_sources");
          const curDs = Array.isArray(row.data_sources) ? (row.data_sources as unknown[]) : [];
          if (curDs.length === 0 && Array.isArray(ds) && ds.length > 0) {
            row.data_sources = ds;
            columnsUpdated++;
          }
        }

        if (groups.includes("credits")) {
          const specs = medium === "anime"
            ? [
                { tbl: "anime_staff", titleCol: "anime_id", entityCol: "staff_id", field: "credits:staff" },
                { tbl: "anime_studios", titleCol: "anime_id", entityCol: "studio_id", field: "credits:studios" },
                { tbl: "anime_characters", titleCol: "anime_id", entityCol: "character_id", field: "credits:characters" },
              ]
            : [{ tbl: "manga_authors", titleCol: "manga_id", entityCol: "author_id", field: "credits:authors" }];
          for (const sp of specs) {
            const cur = (tables[sp.tbl] ??= []);
            if (cur.some((r) => r[sp.titleCol] === id)) continue;
            const sv = getShadow(sp.field);
            if (!Array.isArray(sv) || sv.length === 0) continue;
            let added = 0;
            for (const c of sv as { kuro_id?: number; role?: string | null }[]) {
              if (typeof c.kuro_id !== "number") continue;
              if (!cur.some((r) => r[sp.titleCol] === id && r[sp.entityCol] === c.kuro_id)) {
                cur.push({ [sp.titleCol]: id, [sp.entityCol]: c.kuro_id, role: c.role ?? null });
                added++;
              }
            }
            if (added > 0) incTable(sp.tbl);
          }
          if (medium === "anime") {
            const vas = (tables.character_voice_actors ??= []);
            const ac = (tables.anime_characters ??= []);
            if (!vas.some((r) => r.anime_id === id)) {
              const sv = getShadow("credits:voice_actors");
              if (Array.isArray(sv) && sv.length > 0) {
                let added = 0;
                for (const c of sv as { character_id?: number; staff_id?: number; language?: string; sort_order?: number }[]) {
                  if (typeof c.character_id !== "number" || typeof c.staff_id !== "number" || !c.language) continue;
                  if (!ac.some((r) => r.anime_id === id && r.character_id === c.character_id)) continue;
                  vas.push({ anime_id: id, character_id: c.character_id, staff_id: c.staff_id, language: c.language, sort_order: c.sort_order ?? 0 });
                  added++;
                }
                if (added > 0) incTable("character_voice_actors");
              }
            }
          }
        }

        if (groups.includes("relations")) {
          const rels = (tables.media_relations ??= []);
          if (!rels.some((r) => r.from_media_id === id)) {
            const sv = getShadow("relations");
            if (Array.isArray(sv) && sv.length > 0) {
              let added = 0;
              for (const c of sv as { type: string; kind: string; target_id: number; status?: string }[]) {
                if ((c.status ?? "accepted") === "accepted" && c.target_id !== id) {
                  rels.push({ from_media_type: medium.toUpperCase(), from_media_id: id, relation_type: c.type, to_media_type: c.kind.toUpperCase(), to_media_id: c.target_id, source: "kuro" });
                  added++;
                }
              }
              if (added > 0) incTable("media_relations");
            }
          }
        }
      }

      return ok({ titles: mediaIds.length, columns_updated: columnsUpdated, tables_filled: tablesFilled, by_table: byTable });
    },
  };
}
