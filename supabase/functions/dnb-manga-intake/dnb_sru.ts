// Deutsche Nationalbibliothek (DNB) SRU MARC21-XML parser & ISBN-13 validator (CC0 1.0).
// Pure module: zero network or Deno runtime side effects.

export interface DnbPrintEdition {
  isbn13: string;
  dnb_idn: string | null;
  volume_number: number | null;
  edition_title: string;
  publisher: string | null;
  language_code: "de";
  market_code: "DE";
  publication_year: number | null;
  format: "paperback" | "hardcover" | "box_set" | "omnibus" | "digital";
  source: "dnb_sru";
}

export const GERMAN_MANGA_PUBLISHERS: readonly string[] = [
  "carlsen",
  "altraverse",
  "manga cult",
  "cross cult",
  "egmont",
  "tokyopop",
  "panini",
  "crunchyroll",
  "kazé",
  "kaze",
  "hayabusa",
  "loewe manga",
  "papertoons",
  "dokico",
  "manlin",
  "c lines",
  "dani books",
  "reprodukt",
  "schreiber & leser",
  "pyramond",
  "chinabooks",
  "planet manga",
];

/** Builds a polite, bounded DNB SRU MARC21-XML search URL for a manga title. */
export function buildDnbSruUrl(title: string, maxRecords = 15): string {
  const cleaned = sanitizeQueryTitle(title);
  const clampedMax = Math.max(1, Math.min(30, Math.floor(maxRecords)));
  // DNB CQL: title match, German language (ger), book material (mat=books).
  const cql = `tit="${cleaned}" and spr=ger and mat=books`;
  const params = new URLSearchParams({
    version: "1.1",
    operation: "searchRetrieve",
    recordSchema: "MARC21-xml",
    maximumRecords: String(clampedMax),
    query: cql,
  });
  return `https://services.dnb.de/sru/dnb?${params.toString()}`;
}

export function sanitizeQueryTitle(title: string): string {
  return title
    .replace(/["\\]/g, " ")
    .replace(/[:;!?()[\]{}]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 100);
}

/**
 * Builds ordered DNB search candidates for a manga row:
 * full English title -> franchise prefix before `: ` / ` - ` (when distinct & >= 4 chars) -> Romaji title -> Romaji prefix.
 * Handles German localized subtitles such as "Frieren: Beyond Journey's End" -> "Frieren - Nach dem Ende der Reise".
 */
export function buildSearchCandidates(
  titleEnglish: string | null | undefined,
  titleRomaji: string | null | undefined,
): string[] {
  const out: string[] = [];
  const seen = new Set<string>();
  const push = (raw: string | null | undefined) => {
    const cleaned = sanitizeQueryTitle(raw ?? "");
    if (cleaned.length < 2) return;
    const key = cleaned.toLowerCase();
    if (seen.has(key)) return;
    seen.add(key);
    out.push(cleaned);
  };
  const extractPrefix = (raw: string | null | undefined): string | null => {
    if (!raw) return null;
    const m = raw.match(/^([^:–—-]+?)(?:\s*[:–—]\s*|\s+-\s+)/);
    if (!m) return null;
    const prefix = sanitizeQueryTitle(m[1]);
    return prefix.length >= 4 ? prefix : null;
  };

  push(titleEnglish);
  push(extractPrefix(titleEnglish));
  push(titleRomaji);
  push(extractPrefix(titleRomaji));
  return out;
}

/** Validates an ISBN-13 check digit (digits only, 978/979 prefix). */
export function isValidIsbn13(raw: string): boolean {
  const digits = raw.replace(/[^0-9]/g, "");
  if (digits.length !== 13) return false;
  if (!digits.startsWith("978") && !digits.startsWith("979")) return false;
  let sum = 0;
  for (let i = 0; i < 12; i += 1) {
    const n = digits.charCodeAt(i) - 48;
    sum += i % 2 === 0 ? n : n * 3;
  }
  const check = (10 - (sum % 10)) % 10;
  return check === digits.charCodeAt(12) - 48;
}

/** Normalizes ISBN-13 or converts valid ISBN-10 to ISBN-13. Returns null if invalid. */
export function normalizeIsbn13(raw: string | null | undefined): string | null {
  if (!raw) return null;
  const compact = raw.toUpperCase().replace(/[^0-9X]/g, "");
  if (compact.length === 13 && !compact.includes("X") && isValidIsbn13(compact)) {
    return compact;
  }
  if (compact.length === 10) {
    // Validate ISBN-10 check digit before converting.
    let sum10 = 0;
    for (let i = 0; i < 10; i += 1) {
      const ch = compact[i];
      if (ch === "X" && i !== 9) return null;
      const val = ch === "X" ? 10 : compact.charCodeAt(i) - 48;
      sum10 += val * (10 - i);
    }
    if (sum10 % 11 !== 0) return null;
    const base12 = "978" + compact.slice(0, 9);
    let sum13 = 0;
    for (let i = 0; i < 12; i += 1) {
      const n = base12.charCodeAt(i) - 48;
      sum13 += i % 2 === 0 ? n : n * 3;
    }
    const check = (10 - (sum13 % 10)) % 10;
    return `${base12}${check}`;
  }
  return null;
}

/** Extracts a positive volume number from German edition titles or series volume tags. */
export function extractGermanVolumeNumber(text: string): number | null {
  const cleaned = text.replace(/\s+/g, " ").trim();
  if (!cleaned) return null;

  // Explicit German/English volume markers first (Band 01, Bd. 2, Vol. 3, Teil 4, Nr. 5, #6).
  const explicitPatterns = [
    /\b(?:band|bd\.?|vol\.?|volume|teil|nr\.?|heft)\s*0*(\d{1,3})\b/i,
    /#0*(\d{1,3})\b/,
  ];
  for (const re of explicitPatterns) {
    const m = cleaned.match(re);
    if (m) {
      const n = Number(m[1]);
      if (Number.isInteger(n) && n >= 1 && n <= 200) return n;
    }
  }

  // Trailing standalone volume number (e.g. "Frieren - Nach dem Ende der Reise 01"), avoiding years.
  const trailing = cleaned.match(/(?:^|[\s,:;-])0*(\d{1,3})\s*$/);
  if (trailing) {
    const n = Number(trailing[1]);
    if (Number.isInteger(n) && n >= 1 && n <= 200) return n;
  }
  return null;
}

export function isGermanMangaPublisher(publisher: string | null): boolean {
  if (!publisher) return false;
  const lower = publisher.toLowerCase();
  return GERMAN_MANGA_PUBLISHERS.some((p) => lower.includes(p));
}

function decodeXmlEntities(input: string): string {
  return input
    .replace(/&amp;/g, "&")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, "\"")
    .replace(/&apos;/g, "'")
    .replace(/&#(\d+);/g, (_, dec) => String.fromCodePoint(Number(dec)))
    .replace(/&#x([0-9a-fA-F]+);/g, (_, hex) => String.fromCodePoint(parseInt(hex, 16)));
}

function extractSubfields(fieldXml: string, code: string): string[] {
  const out: string[] = [];
  const re = new RegExp(`<(?:[a-z0-9_-]+:)?subfield\\s+code=["']${code}["'][^>]*>([\\s\\S]*?)<\\/(?:[a-z0-9_-]+:)?subfield>`, "gi");
  let m: RegExpExecArray | null;
  while ((m = re.exec(fieldXml)) !== null) {
    const val = decodeXmlEntities(m[1]).replace(/\s+/g, " ").trim();
    if (val) out.push(val);
  }
  return out;
}

function extractDatafields(recordXml: string, tag: string): string[] {
  const out: string[] = [];
  const re = new RegExp(`<(?:[a-z0-9_-]+:)?datafield\\s+tag=["']${tag}["'][^>]*>([\\s\\S]*?)<\\/(?:[a-z0-9_-]+:)?datafield>`, "gi");
  let m: RegExpExecArray | null;
  while ((m = re.exec(recordXml)) !== null) {
    out.push(m[1]);
  }
  return out;
}

function extractControlfield(recordXml: string, tag: string): string | null {
  const re = new RegExp(`<(?:[a-z0-9_-]+:)?controlfield\\s+tag=["']${tag}["'][^>]*>([\\s\\S]*?)<\\/(?:[a-z0-9_-]+:)?controlfield>`, "i");
  const m = recordXml.match(re);
  return m ? decodeXmlEntities(m[1]).trim() : null;
}

function isDigitalQualifier(text: string): boolean {
  const lower = text.toLowerCase();
  return lower.includes("e-book") || lower.includes("ebook") || lower.includes("epub")
    || lower.includes("online-ressource") || lower.includes("online resource") || lower.includes("pdf");
}

function extractMarcRecords(xml: string): string[] {
  const records: string[] = [];
  // Prefer inner <recordData> blocks so outer SRU <record> wrappers never swallow nested MARC21 <record> tags.
  const dataBlockRe = /<(?:[a-z0-9_-]+:)?recordData\b[^>]*>([\s\S]*?)<\/(?:[a-z0-9_-]+:)?recordData>/gi;
  let blockMatch: RegExpExecArray | null;
  while ((blockMatch = dataBlockRe.exec(xml)) !== null) {
    const inner = blockMatch[1];
    const marcRe = /<(?:[a-z0-9_-]+:)?record\b[^>]*>([\s\S]*?)<\/(?:[a-z0-9_-]+:)?record>/i;
    const m = inner.match(marcRe);
    records.push(m ? m[1] : inner);
  }
  if (records.length > 0) return records;

  const fallbackRe = /<(?:[a-z0-9_-]+:)?record\b[^>]*>([\s\S]*?)<\/(?:[a-z0-9_-]+:)?record>/gi;
  let recMatch: RegExpExecArray | null;
  while ((recMatch = fallbackRe.exec(xml)) !== null) {
    records.push(recMatch[1]);
  }
  return records;
}

function detectFormat(title: string, qualifiers: string[]): DnbPrintEdition["format"] {
  const blob = `${title} ${qualifiers.join(" ")}`.toLowerCase();
  if (blob.includes("e-book") || blob.includes("ebook") || blob.includes("epub") || blob.includes("online-ressource")) {
    return "digital";
  }
  if (blob.includes("schuber") || blob.includes("box") || blob.includes("sammelbox") || blob.includes("starter pack")) {
    return "box_set";
  }
  if (blob.includes("sammelband") || blob.includes("omnibus") || blob.includes("massiv") || blob.includes("perfect edition") || blob.includes("deluxe")) {
    return "omnibus";
  }
  if (blob.includes("hardcover") || blob.includes("gebunden") || blob.includes("festeinband")) {
    return "hardcover";
  }
  return "paperback";
}

function extractYear(raw: string | null): number | null {
  if (!raw) return null;
  const m = raw.match(/\b(19[5-9]\d|20\d{2})\b/);
  if (!m) return null;
  const y = Number(m[1]);
  return y >= 1950 && y <= 2100 ? y : null;
}

function normalizeMatchTokens(input: string): string[] {
  return input
    .toLowerCase()
    .normalize("NFKD")
    .replace(/[\u0300-\u036f]/g, "")
    .replace(/[^a-z0-9]+/g, " ")
    .trim()
    .split(/\s+/)
    .filter((t) => t.length >= 2);
}

/** Checks that a parsed DNB record plausibly matches the target manga title and is a German manga print edition. */
export function matchesMangaRecord(
  targetTitles: string[],
  edition: DnbPrintEdition,
  recordText: string,
  alternateTitles: string[] = [],
): boolean {
  if (edition.format === "digital") return false;

  const isKnownPublisher = isGermanMangaPublisher(edition.publisher);
  const lowerBlob = `${edition.edition_title} ${recordText}`.toLowerCase();
  const hasMangaSignal = isKnownPublisher || lowerBlob.includes("manga") || lowerBlob.includes("manhwa") || lowerBlob.includes("comic");
  if (!hasMangaSignal) return false;

  const recordTitleSets = [edition.edition_title, ...alternateTitles]
    .map((t) => new Set(normalizeMatchTokens(t)))
    .filter((s) => s.size > 0);
  if (recordTitleSets.length === 0) return false;

  // Expand target titles with franchise prefixes before `:` / ` - ` (e.g. "Frieren: Beyond Journey's End" -> "Frieren").
  const expandedTargets: string[] = [];
  for (const raw of targetTitles) {
    expandedTargets.push(raw);
    const prefixMatch = raw.match(/^([^:–—-]+?)(?:\s*[:–—]\s*|\s+-\s+)/);
    if (prefixMatch && prefixMatch[1].trim().length >= 4) {
      expandedTargets.push(prefixMatch[1].trim());
    }
  }

  for (const candidate of expandedTargets) {
    const tokens = normalizeMatchTokens(candidate);
    if (tokens.length === 0) continue;
    for (const titleTokens of recordTitleSets) {
      let hits = 0;
      for (const token of tokens) {
        if (titleTokens.has(token)) hits += 1;
      }
      const ratio = hits / tokens.length;
      if ((tokens.length === 1 && hits === 1) || (tokens.length >= 2 && hits >= 2 && ratio >= 0.5)) {
        return true;
      }
    }
  }
  return false;
}

/** Parses a DNB SRU MARC21-XML response into deduplicated German print manga editions. */
export function parseDnbSruMarcXml(xml: string, targetTitles: string[]): DnbPrintEdition[] {
  if (!xml) return [];
  const rawRecords = extractMarcRecords(xml);
  if (rawRecords.length === 0) return [];
  const byIsbn = new Map<string, DnbPrintEdition>();

  for (const recordXml of rawRecords) {
    const dnbIdn = extractControlfield(recordXml, "001");

    // 020: ISBNs & binding qualifiers. Inspect all 020 fields so a digital 020 never shadows a print ISBN.
    const field020 = extractDatafields(recordXml, "020");
    let printIsbn: string | null = null;
    let printQualifiers: string[] = [];
    let fallbackIsbn: string | null = null;
    let fallbackQualifiers: string[] = [];
    for (const f of field020) {
      const aValues = extractSubfields(f, "a");
      const qValues = extractSubfields(f, "q");
      const digital = isDigitalQualifier(qValues.join(" "));
      let fieldIsbn: string | null = null;
      for (const a of aValues) {
        const candidate = normalizeIsbn13(a.split(/\s+/)[0]);
        if (candidate) {
          fieldIsbn = candidate;
          break;
        }
      }
      if (!fieldIsbn) continue;
      if (!digital && !printIsbn) {
        printIsbn = fieldIsbn;
        printQualifiers = qValues;
      } else if (!fallbackIsbn) {
        fallbackIsbn = fieldIsbn;
        fallbackQualifiers = qValues;
      }
    }
    const isbn13 = printIsbn ?? fallbackIsbn;
    const qualifiers = printIsbn ? printQualifiers : fallbackQualifiers;
    if (!isbn13) continue;

    // 245: Title statement
    const field245 = extractDatafields(recordXml, "245")[0] ?? "";
    const titleA = extractSubfields(field245, "a")[0] ?? "";
    const titleN = extractSubfields(field245, "n")[0] ?? "";
    const titleP = extractSubfields(field245, "p")[0] ?? "";
    const titleB = extractSubfields(field245, "b")[0] ?? "";
    const titleParts = [titleA, titleN, titleP].map((s) => s.replace(/\s*[:/;=]\s*$/, "").trim()).filter(Boolean);
    const editionTitle = titleParts.join(" ").trim().slice(0, 300);
    if (!editionTitle) continue;

    // 240 / 246 / 130 / 765: Uniform, variant, and original-language titles (often carry Romaji/English titles in DNB).
    const alternateTitles = [
      ...extractDatafields(recordXml, "240").flatMap((f) => extractSubfields(f, "a")),
      ...extractDatafields(recordXml, "246").flatMap((f) => extractSubfields(f, "a")),
      ...extractDatafields(recordXml, "130").flatMap((f) => extractSubfields(f, "a")),
      ...extractDatafields(recordXml, "765").flatMap((f) => extractSubfields(f, "t")),
    ];

    // 264 / 260: Publisher & Year
    const pubField = extractDatafields(recordXml, "264")[0] ?? extractDatafields(recordXml, "260")[0] ?? "";
    const publisherRaw = extractSubfields(pubField, "b")[0] ?? null;
    const publisher = publisherRaw ? publisherRaw.replace(/\s*[,;:.]\s*$/, "").trim().slice(0, 120) : null;
    const yearRaw = extractSubfields(pubField, "c")[0] ?? null;
    const publicationYear = extractYear(yearRaw);

    // 490 / 830 / 245$n: Volume number
    const seriesVols = [
      ...extractDatafields(recordXml, "490").flatMap((f) => extractSubfields(f, "v")),
      ...extractDatafields(recordXml, "830").flatMap((f) => extractSubfields(f, "v")),
      titleN,
      editionTitle,
    ];
    let volumeNumber: number | null = null;
    for (const candidate of seriesVols) {
      const extracted = extractGermanVolumeNumber(candidate);
      if (extracted !== null) {
        volumeNumber = extracted;
        break;
      }
    }

    // 300 & 655: physical description & genre signals
    const extraSignals = [
      titleB,
      ...extractDatafields(recordXml, "300").flatMap((f) => extractSubfields(f, "a")),
      ...extractDatafields(recordXml, "655").flatMap((f) => extractSubfields(f, "a")),
      ...qualifiers,
    ];
    const format = detectFormat(editionTitle, extraSignals);

    const edition: DnbPrintEdition = {
      isbn13,
      dnb_idn: dnbIdn,
      volume_number: volumeNumber,
      edition_title: editionTitle,
      publisher,
      language_code: "de",
      market_code: "DE",
      publication_year: publicationYear,
      format,
      source: "dnb_sru",
    };

    if (!matchesMangaRecord(targetTitles, edition, extraSignals.join(" "), alternateTitles)) continue;
    if (!byIsbn.has(isbn13)) {
      byIsbn.set(isbn13, edition);
    }
  }

  return Array.from(byIsbn.values()).sort((a, b) => {
    const va = a.volume_number ?? 9999;
    const vb = b.volume_number ?? 9999;
    if (va !== vb) return va - vb;
    return a.isbn13.localeCompare(b.isbn13);
  });
}
