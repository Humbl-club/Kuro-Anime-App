import { assertEquals, assert } from "jsr:@std/assert@1";
import {
  buildDnbSruUrl,
  buildSearchCandidates,
  extractGermanVolumeNumber,
  isValidIsbn13,
  normalizeIsbn13,
  parseDnbSruMarcXml,
} from "./dnb_sru.ts";
import { runDnbMangaIntake } from "./handler.ts";

const SAMPLE_MARC_XML = `<?xml version="1.0" encoding="UTF-8"?>
<searchRetrieveResponse xmlns="http://www.loc.gov/zing/srw/">
  <records>
    <record>
      <recordData>
        <record xmlns="http://www.loc.gov/MARC21/slim">
          <controlfield tag="001">1245678901</controlfield>
          <datafield tag="020" ind1=" " ind2=" ">
            <subfield code="a">978-3-7539-0734-5</subfield>
            <subfield code="q">Broschur</subfield>
          </datafield>
          <datafield tag="245" ind1="0" ind2="0">
            <subfield code="a">Frieren - Nach dem Ende der Reise</subfield>
            <subfield code="n">Band 01</subfield>
          </datafield>
          <datafield tag="264" ind1=" " ind2="1">
            <subfield code="b">altraverse</subfield>
            <subfield code="c">2022</subfield>
          </datafield>
          <datafield tag="655" ind1=" " ind2="7">
            <subfield code="a">Manga</subfield>
          </datafield>
        </record>
      </recordData>
    </record>
    <record>
      <recordData>
        <record xmlns="http://www.loc.gov/MARC21/slim">
          <controlfield tag="001">1245678999</controlfield>
          <datafield tag="020" ind1=" " ind2=" ">
            <subfield code="a">978-3-7539-0735-2</subfield>
            <subfield code="q">E-Book</subfield>
          </datafield>
          <datafield tag="245" ind1="0" ind2="0">
            <subfield code="a">Frieren - Nach dem Ende der Reise</subfield>
            <subfield code="n">Band 02</subfield>
          </datafield>
          <datafield tag="264" ind1=" " ind2="1">
            <subfield code="b">altraverse</subfield>
            <subfield code="c">2022</subfield>
          </datafield>
        </record>
      </recordData>
    </record>
    <record>
      <recordData>
        <record xmlns="http://www.loc.gov/MARC21/slim">
          <controlfield tag="001">9999999999</controlfield>
          <datafield tag="020" ind1=" " ind2=" ">
            <subfield code="a">978-3-551-79321-8</subfield>
          </datafield>
          <datafield tag="245" ind1="0" ind2="0">
            <subfield code="a">Frieren Kochbuch</subfield>
          </datafield>
          <datafield tag="264" ind1=" " ind2="1">
            <subfield code="b">Unbekannter Kochverlag</subfield>
            <subfield code="c">2023</subfield>
          </datafield>
        </record>
      </recordData>
    </record>
  </records>
</searchRetrieveResponse>`;

Deno.test("ISBN-13 validation and ISBN-10 conversion handle valid and invalid inputs", () => {
  assert(isValidIsbn13("9783753907345"));
  assert(!isValidIsbn13("9783753907340"));
  assertEquals(normalizeIsbn13("978-3-7539-0734-5"), "9783753907345");
  assertEquals(normalizeIsbn13("3-551-74581-1"), "9783551745811");
  assertEquals(normalizeIsbn13("not-an-isbn"), null);
});

Deno.test("German volume number extraction parses Band/Bd./Vol./trailing numbers and ignores years", () => {
  assertEquals(extractGermanVolumeNumber("Frieren Band 01"), 1);
  assertEquals(extractGermanVolumeNumber("Vagabond Bd. 14"), 14);
  assertEquals(extractGermanVolumeNumber("Berserk Vol. 42"), 42);
  assertEquals(extractGermanVolumeNumber("One Piece 105"), 105);
  assertEquals(extractGermanVolumeNumber("Akira 2024"), null);
});

Deno.test("buildDnbSruUrl produces clean CQL query for German books", () => {
  const url = buildDnbSruUrl("Frieren: Beyond Journey's End", 12);
  assert(url.startsWith("https://services.dnb.de/sru/dnb?"));
  assert(url.includes("recordSchema=MARC21-xml"));
  assert(url.includes("maximumRecords=12"));
  assert(url.includes("spr%3Dger"));
});

Deno.test("parseDnbSruMarcXml matches real English/Romaji DB titles against localized German titles and rejects noise", () => {
  const editions = parseDnbSruMarcXml(SAMPLE_MARC_XML, [
    "Frieren: Beyond Journey's End",
    "Sousou no Frieren",
  ]);
  assertEquals(editions.length, 1);
  assertEquals(editions[0].isbn13, "9783753907345");
  assertEquals(editions[0].dnb_idn, "1245678901");
  assertEquals(editions[0].volume_number, 1);
  assertEquals(editions[0].publisher, "altraverse");
  assertEquals(editions[0].publication_year, 2022);
  assertEquals(editions[0].format, "paperback");
});

Deno.test("parseDnbSruMarcXml handles namespaced MARC21 XML, multi-020 e-book+print fields, and 240 original titles", () => {
  const namespacedXml = `<?xml version="1.0" encoding="UTF-8"?>
  <srw:searchRetrieveResponse xmlns:srw="http://www.loc.gov/zing/srw/">
    <srw:records>
      <srw:record>
        <srw:recordData>
          <marc:record xmlns:marc="http://www.loc.gov/MARC21/slim">
            <marc:controlfield tag="001">1300000001</marc:controlfield>
            <marc:datafield tag="020" ind1=" " ind2=" ">
              <marc:subfield code="a">978-3-7539-0735-2</marc:subfield>
              <marc:subfield code="q">E-Book</marc:subfield>
            </marc:datafield>
            <marc:datafield tag="020" ind1=" " ind2=" ">
              <marc:subfield code="a">978-3-7539-0734-5</marc:subfield>
              <marc:subfield code="q">Broschur</marc:subfield>
            </marc:datafield>
            <marc:datafield tag="240" ind1="1" ind2="0">
              <marc:subfield code="a">Meitantei Conan</marc:subfield>
            </marc:datafield>
            <marc:datafield tag="245" ind1="0" ind2="0">
              <marc:subfield code="a">Detektiv Conan</marc:subfield>
              <marc:subfield code="n">Band 01</marc:subfield>
            </marc:datafield>
            <marc:datafield tag="264" ind1=" " ind2="1">
              <marc:subfield code="b">Egmont Manga</marc:subfield>
              <marc:subfield code="c">2001</marc:subfield>
            </marc:datafield>
          </marc:record>
        </srw:recordData>
      </srw:record>
    </srw:records>
  </srw:searchRetrieveResponse>`;

  const editions = parseDnbSruMarcXml(namespacedXml, ["Case Closed", "Meitantei Conan"]);
  assertEquals(editions.length, 1);
  assertEquals(editions[0].isbn13, "9783753907345");
  assertEquals(editions[0].edition_title, "Detektiv Conan Band 01");
  assertEquals(editions[0].volume_number, 1);
  assertEquals(editions[0].publisher, "Egmont Manga");
});

Deno.test("buildSearchCandidates derives franchise prefix and romaji fallbacks without duplicates", () => {
  assertEquals(
    buildSearchCandidates("Frieren: Beyond Journey's End", "Sousou no Frieren"),
    ["Frieren Beyond Journey's End", "Frieren", "Sousou no Frieren"],
  );
});

Deno.test("runDnbMangaIntake falls back to franchise prefix when full English title misses, and distinguishes 499 budget vs 429 rate limit", async () => {
  const seenUrls: string[] = [];
  const rpcCalls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const fakeSupabase = {
    from(table: string) {
      if (table === "manga") {
        return {
          select() { return this; },
          in() { return this; },
          order() {
            return Promise.resolve({
              data: [
                { id: 9001, title_english: "Frieren: Beyond Journey's End", title_romaji: "Sousou no Frieren", popularity: 1000 },
                { id: 9002, title_english: "Berserk", title_romaji: "Berserk", popularity: 900 },
              ],
              error: null,
            });
          },
        };
      }
      throw new Error(`unexpected table ${table}`);
    },
    rpc(fn: string, args: Record<string, unknown>) {
      rpcCalls.push({ fn, args });
      const rows = (args.p_rows as unknown[]) ?? [];
      return Promise.resolve({ data: { upserted: rows.length, skipped: 0 }, error: null });
    },
  };

  const res = await runDnbMangaIntake(
    { mangaIds: [9001, 9002] },
    {
      supabase: fakeSupabase,
      fetchDnb: async (url) => {
        seenUrls.push(url);
        if (url.includes("Beyond")) {
          // Full English subtitle yields 0 records on DNB -> must fall back to "Frieren".
          return new Response("<searchRetrieveResponse><records/></searchRetrieveResponse>", { status: 200 });
        }
        if (url.includes("Frieren")) {
          return new Response(SAMPLE_MARC_XML, { status: 200 });
        }
        // Local time budget exhaustion returns 499 (not upstream 429).
        return new Response("budget_exhausted", { status: 499 });
      },
    },
  );

  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals(body.ok, true);
  assertEquals(body.rate_limited, false);
  assertEquals(body.budget_exhausted, true);
  assertEquals(seenUrls.length, 3);
  assertEquals(body.titles_matched, 1);
  assertEquals(body.upserted, 1);
  assertEquals(rpcCalls.length, 1);
});

Deno.test("runDnbMangaIntake upserts matched editions via RPC and stops cleanly on 429", async () => {
  const rpcCalls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const fakeSupabase = {
    from(table: string) {
      if (table === "manga") {
        return {
          select() { return this; },
          in() { return this; },
          order() {
            return Promise.resolve({
              data: [
                { id: 9001, title_english: "Frieren", title_romaji: "Sousou no Frieren", popularity: 1000 },
                { id: 9002, title_english: "Berserk", title_romaji: "Berserk", popularity: 900 },
              ],
              error: null,
            });
          },
        };
      }
      throw new Error(`unexpected table ${table}`);
    },
    rpc(fn: string, args: Record<string, unknown>) {
      rpcCalls.push({ fn, args });
      const rows = (args.p_rows as unknown[]) ?? [];
      return Promise.resolve({ data: { upserted: rows.length, skipped: 0 }, error: null });
    },
  };

  let callCount = 0;
  const res = await runDnbMangaIntake(
    { mangaIds: [9001, 9002] },
    {
      supabase: fakeSupabase,
      fetchDnb: async () => {
        callCount += 1;
        if (callCount === 1) {
          return new Response(SAMPLE_MARC_XML, { status: 200 });
        }
        return new Response("Too Many Requests", { status: 429 });
      },
    },
  );

  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals(body.ok, false);
  assertEquals(body.rate_limited, true);
  assertEquals(body.titles_queried, 2);
  assertEquals(body.titles_matched, 1);
  assertEquals(body.editions_found, 1);
  assertEquals(body.upserted, 1);
  assertEquals(rpcCalls.length, 1);
  assertEquals(rpcCalls[0].fn, "upsert_manga_print_editions_v1");
});
