import Foundation

/// Gate L5 (Wave 3): File-first library import parser supporting MAL XML (`.xml` / `.xml.gz`),
/// JSON (Kuro export JSON or generic anime/manga list JSON), and RFC 4180 CSV — completely
/// independent of MAL OAuth or AniList APIs.
public enum LibraryFileImportParser {
    public enum Format: String, Equatable, Sendable {
        case malXML
        case json
        case csv
    }

    public static let maxBytes = MALExportParser.maxBytes
    public static let maxItems = MALExportParser.maxItems

    /// Detects the file format from filename hint + leading content bytes (after optional UTF-8 BOM).
    public static func detectFormat(data: Data, filename: String? = nil) -> Format {
        // Gzip magic bytes always route to MAL XML (.xml.gz).
        if data.count >= 2, data[data.startIndex] == 0x1f, data[data.startIndex + 1] == 0x8b {
            return .malXML
        }
        let ext = filename?.split(separator: ".").last?.lowercased()
        if ext == "xml" || ext == "gz" { return .malXML }
        if ext == "json" { return .json }
        if ext == "csv" { return .csv }

        let trimmed = strippedLeadingWhitespace(data)
        if let first = trimmed.first {
            if first == UInt8(ascii: "<") { return .malXML }
            if first == UInt8(ascii: "{") || first == UInt8(ascii: "[") { return .json }
        }
        return .csv
    }

    /// Parses MAL XML/GZIP, JSON, or CSV into normalized `MALExportItem` rows ready for
    /// `LibraryImportBatch.prepareForReview`.
    public static func parse(_ rawData: Data, filename: String? = nil) throws -> [MALExportItem] {
        try Task.checkCancellation()
        if rawData.count > maxBytes { throw MALExportError.tooLarge }
        guard !rawData.isEmpty else { throw MALExportError.malformed }

        switch detectFormat(data: rawData, filename: filename) {
        case .malXML:
            return try MALExportParser.parse(rawData)
        case .json:
            return try parseJSON(rawData)
        case .csv:
            return try parseCSV(rawData)
        }
    }

    // MARK: - JSON

    private static func parseJSON(_ rawData: Data) throws -> [MALExportItem] {
        let data = stripUTF8BOM(rawData)
        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) else {
            throw MALExportError.malformed
        }

        var rows: [(dict: [String: Any], fallbackMedium: String?)] = []
        if let array = root as? [[String: Any]] {
            rows = array.map { ($0, nil) }
        } else if let obj = root as? [String: Any] {
            if let entries = obj["entries"] as? [[String: Any]] {
                rows.append(contentsOf: entries.map { ($0, nil) })
            }
            if let items = obj["items"] as? [[String: Any]] {
                rows.append(contentsOf: items.map { ($0, nil) })
            }
            if let anime = obj["anime"] as? [[String: Any]] {
                rows.append(contentsOf: anime.map { ($0, "anime") })
            }
            if let manga = obj["manga"] as? [[String: Any]] {
                rows.append(contentsOf: manga.map { ($0, "manga") })
            }
            if rows.isEmpty { throw MALExportError.malformed }
        } else {
            throw MALExportError.malformed
        }

        if rows.count > maxItems { throw MALExportError.tooManyItems }

        var output: [MALExportItem] = []
        output.reserveCapacity(rows.count)
        for (index, entry) in rows.enumerated() {
            if index % 256 == 0 { try Task.checkCancellation() }
            if let parsed = mapDictionary(entry.dict, fallbackMedium: entry.fallbackMedium) {
                output.append(parsed)
            }
        }
        guard !output.isEmpty else { throw MALExportError.malformed }
        return output
    }

    private static func mapDictionary(_ dict: [String: Any], fallbackMedium: String?) -> MALExportItem? {
        let medium = normalizeMedium(
            stringValue(dict["kind"]) ?? stringValue(dict["medium"]) ?? stringValue(dict["type"]) ?? fallbackMedium
        )
        guard let medium else { return nil }

        let malId = positiveIdString(dict["mal_id"])
            ?? positiveIdString(dict["external_id"])
            ?? positiveIdString(dict["series_animedb_id"])
            ?? positiveIdString(dict["manga_mangadb_id"])
        let title = nonEmptyString(dict["title"])
            ?? nonEmptyString(dict["series_title"])
            ?? nonEmptyString(dict["manga_title"])
            ?? nonEmptyString(dict["name"])

        // Require at least a MAL external ID, a Kuro catalogue ID, or a title so every row is identifiable.
        let externalId: String
        if let malId {
            externalId = malId
        } else if let kuroId = positiveIdString(dict["kuro_id"]) {
            externalId = "kuro:\(kuroId)"
        } else if let title {
            externalId = Self.titleExternalId(title)
        } else {
            return nil
        }

        let status = normalizeStatus(
            stringValue(dict["status"]) ?? stringValue(dict["my_status"]) ?? "PLANNING",
            medium: medium
        )
        let progress = nonNegativeInt(dict["progress"])
            ?? nonNegativeInt(dict["episodes"])
            ?? nonNegativeInt(dict["chapters"])
            ?? nonNegativeInt(dict["my_watched_episodes"])
            ?? nonNegativeInt(dict["my_read_chapters"])
        let volumes = nonNegativeInt(dict["volumes_progress"])
            ?? nonNegativeInt(dict["volumes"])
            ?? nonNegativeInt(dict["my_read_volumes"])
        let scoreInt = positiveScoreInt(dict["rating"])
            ?? positiveScoreInt(dict["score"])
            ?? positiveScoreInt(dict["my_score"])
        let repeatCount = nonNegativeInt(dict["repeat_count"])
            ?? nonNegativeInt(dict["rewatches"])
            ?? nonNegativeInt(dict["rereads"])
        let startedRaw = dateString(dict["started_on"]) ?? dateString(dict["start_date"])
        let finishedRaw = dateString(dict["finished_on"]) ?? dateString(dict["finish_date"])
        let notes = nonEmptyString(dict["notes"]) ?? nonEmptyString(dict["comments"])

        var tags: [String] = []
        if let arr = dict["tags"] as? [String] {
            tags = arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        } else if let tagStr = nonEmptyString(dict["tags"]) {
            tags = splitTags(tagStr)
        }

        var unavailable: Set<String> = []
        if dict["rating"] == nil && dict["score"] == nil && dict["my_score"] == nil { unavailable.insert("score") }
        if dict["notes"] == nil && dict["comments"] == nil { unavailable.insert("notes") }
        if dict["started_on"] == nil && dict["start_date"] == nil { unavailable.insert("started_raw") }
        if dict["finished_on"] == nil && dict["finish_date"] == nil { unavailable.insert("finished_raw") }
        if medium == "manga" && dict["volumes_progress"] == nil && dict["volumes"] == nil && dict["my_read_volumes"] == nil {
            unavailable.insert("volumes_progress")
        }

        return MALExportItem(
            medium: medium,
            externalId: externalId,
            status: status,
            progress: progress,
            volumesProgress: volumes,
            scoreRaw: scoreInt.map(String.init),
            scoreScale: "MAL_10",
            notes: notes,
            repeatCount: repeatCount,
            startedRaw: startedRaw,
            finishedRaw: finishedRaw,
            sourceTitle: title,
            tags: tags,
            unavailableFields: unavailable
        )
    }

    // MARK: - CSV (RFC 4180)

    private static func parseCSV(_ rawData: Data) throws -> [MALExportItem] {
        let data = stripUTF8BOM(rawData)
        guard let text = String(data: data, encoding: .utf8) else {
            throw MALExportError.malformed
        }
        let records = try parseRFC4180Records(text)
        guard records.count >= 2 else { throw MALExportError.malformed }

        let header = records[0].map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        var colIndex: [String: Int] = [:]
        for (i, name) in header.enumerated() where !name.isEmpty {
            if colIndex[name] == nil { colIndex[name] = i }
        }

        // Must have at least a title or mal_id column to be a valid list CSV.
        let hasIdentityColumn = ["mal_id", "external_id", "title", "name", "series_title", "manga_title"]
            .contains { colIndex[$0] != nil }
        guard hasIdentityColumn else { throw MALExportError.malformed }

        let dataRows = records.dropFirst()
        if dataRows.count > maxItems { throw MALExportError.tooManyItems }

        var output: [MALExportItem] = []
        output.reserveCapacity(dataRows.count)

        for (idx, row) in dataRows.enumerated() {
            if idx % 256 == 0 { try Task.checkCancellation() }
            if row.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { continue }

            func cell(_ keys: [String]) -> String? {
                for key in keys {
                    if let pos = colIndex[key], pos < row.count {
                        let raw = row[pos].trimmingCharacters(in: .whitespacesAndNewlines)
                        if !raw.isEmpty { return raw }
                    }
                }
                return nil
            }

            let medium = normalizeMedium(cell(["kind", "medium", "type"]) ?? "anime")
            guard let medium else { continue }

            let malId = cell(["mal_id", "external_id", "series_animedb_id", "manga_mangadb_id"]).flatMap {
                Int($0).flatMap { $0 > 0 ? String($0) : nil }
            }
            let title = cell(["title", "name", "series_title", "manga_title"])
            let kuroId = cell(["kuro_id"]).flatMap { Int($0).flatMap { $0 > 0 ? String($0) : nil } }

            let externalId: String
            if let malId {
                externalId = malId
            } else if let kuroId {
                externalId = "kuro:\(kuroId)"
            } else if let title {
                externalId = Self.titleExternalId(title)
            } else {
                continue
            }

            let status = normalizeStatus(cell(["status", "my_status"]) ?? "PLANNING", medium: medium)
            let progress = cell(["progress", "episodes", "chapters", "my_watched_episodes", "my_read_chapters"])
                .flatMap(Int.init).flatMap { $0 >= 0 ? $0 : nil }
            let volumes = cell(["volumes_progress", "volumes", "my_read_volumes"])
                .flatMap(Int.init).flatMap { $0 >= 0 ? $0 : nil }
            let score = cell(["rating", "score", "my_score"])
                .flatMap(Int.init).flatMap { (1...10).contains($0) ? String($0) : nil }
            let repeatCount = cell(["repeat_count", "rewatches", "rereads"])
                .flatMap(Int.init).flatMap { $0 >= 0 ? $0 : nil }
            let startedRaw = cell(["started_on", "start_date"])
            let finishedRaw = cell(["finished_on", "finish_date"])
            let notes = cell(["notes", "comments"])
            let tags = cell(["tags"]).map(splitTags) ?? []

            var unavailable: Set<String> = []
            if !["rating", "score", "my_score"].contains(where: { colIndex[$0] != nil }) { unavailable.insert("score") }
            if !["notes", "comments"].contains(where: { colIndex[$0] != nil }) { unavailable.insert("notes") }
            if !["started_on", "start_date"].contains(where: { colIndex[$0] != nil }) { unavailable.insert("started_raw") }
            if !["finished_on", "finish_date"].contains(where: { colIndex[$0] != nil }) { unavailable.insert("finished_raw") }
            if medium == "manga", !["volumes_progress", "volumes", "my_read_volumes"].contains(where: { colIndex[$0] != nil }) {
                unavailable.insert("volumes_progress")
            }

            output.append(MALExportItem(
                medium: medium,
                externalId: externalId,
                status: status,
                progress: progress,
                volumesProgress: volumes,
                scoreRaw: score,
                scoreScale: "MAL_10",
                notes: notes,
                repeatCount: repeatCount,
                startedRaw: startedRaw,
                finishedRaw: finishedRaw,
                sourceTitle: title,
                tags: tags,
                unavailableFields: unavailable
            ))
        }

        guard !output.isEmpty else { throw MALExportError.malformed }
        return output
    }

    private static func parseRFC4180Records(_ text: String) throws -> [[String]] {
        var records: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let scalars = Array(text.unicodeScalars)
        var i = 0

        while i < scalars.count {
            let ch = scalars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < scalars.count && scalars[i + 1] == "\"" {
                        field.append("\"")
                        i += 2
                    } else {
                        inQuotes = false
                        i += 1
                    }
                } else {
                    field.unicodeScalars.append(ch)
                    i += 1
                }
            } else {
                if ch == "\"" && field.isEmpty {
                    inQuotes = true
                    i += 1
                } else if ch == "," {
                    row.append(field)
                    field = ""
                    i += 1
                } else if ch == "\r" {
                    row.append(field)
                    field = ""
                    records.append(row)
                    row = []
                    if i + 1 < scalars.count && scalars[i + 1] == "\n" {
                        i += 2
                    } else {
                        i += 1
                    }
                } else if ch == "\n" {
                    row.append(field)
                    field = ""
                    records.append(row)
                    row = []
                    i += 1
                } else {
                    field.unicodeScalars.append(ch)
                    i += 1
                }
            }
        }
        if inQuotes { throw MALExportError.malformed }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            records.append(row)
        }
        return records
    }

    // MARK: - Helpers

    private static func stripUTF8BOM(_ data: Data) -> Data {
        if data.count >= 3,
           data[data.startIndex] == 0xEF,
           data[data.startIndex + 1] == 0xBB,
           data[data.startIndex + 2] == 0xBF {
            return data.dropFirst(3)
        }
        return data
    }

    private static func strippedLeadingWhitespace(_ data: Data) -> Data {
        let noBOM = stripUTF8BOM(data)
        var idx = noBOM.startIndex
        while idx < noBOM.endIndex {
            let b = noBOM[idx]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                idx = noBOM.index(after: idx)
            } else {
                break
            }
        }
        return noBOM[idx...]
    }

    private static func normalizeMedium(_ raw: String?) -> String? {
        guard let raw else { return nil }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "anime": return "anime"
        case "manga", "manhwa", "manhua", "novel", "light_novel": return "manga"
        default: return nil
        }
    }

    private static func normalizeStatus(_ raw: String, medium: String) -> String {
        let active = medium == "anime" ? "watching" : "reading"
        let planned = medium == "anime" ? "plan_to_watch" : "plan_to_read"
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        {
        case "current", "watching", "reading", "1": return active
        case "completed", "2": return "completed"
        case "planning", "plan_to_watch", "plan_to_read", "ptw", "ptr", "6": return planned
        case "paused", "on_hold", "3": return "on_hold"
        case "dropped", "4": return "dropped"
        case "repeating", "rewatching", "rereading": return "repeating"
        default: return planned
        }
    }

    /// Bounded deterministic title key (`<= 100` chars) matching `prepare_import_chunk_v2` export ID rules.
    private static func titleExternalId(_ title: String) -> String {
        let normalized = title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return "title:" + String(normalized.prefix(94))
    }

    /// Reads either a plain date string (`"2024-05-07"`) or a Kuro JSON export date object (`{"raw": "2019-04", "precision": "month"}`).
    private static func dateString(_ value: Any?) -> String? {
        if let direct = nonEmptyString(value) { return direct }
        if let dict = value as? [String: Any] {
            return nonEmptyString(dict["raw"])
        }
        return nil
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let s = stringValue(value)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            return nil
        }
        return s
    }

    private static func positiveIdString(_ value: Any?) -> String? {
        if let i = value as? Int, i > 0 { return String(i) }
        if let s = nonEmptyString(value), let i = Int(s), i > 0 { return String(i) }
        return nil
    }

    private static func nonNegativeInt(_ value: Any?) -> Int? {
        if let i = value as? Int, i >= 0 { return i }
        if let s = nonEmptyString(value), let i = Int(s), i >= 0 { return i }
        return nil
    }

    private static func positiveScoreInt(_ value: Any?) -> Int? {
        if let i = value as? Int, (1...10).contains(i) { return i }
        if let d = value as? Double {
            let rounded = Int(d.rounded())
            if (1...10).contains(rounded) { return rounded }
        }
        if let s = nonEmptyString(value), let i = Int(s), (1...10).contains(i) { return i }
        return nil
    }

    private static func splitTags(_ raw: String) -> [String] {
        let delimiter: Character = raw.contains(";") ? ";" : ","
        return raw.split(separator: delimiter)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
