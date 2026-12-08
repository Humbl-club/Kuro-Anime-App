import Foundation

/// Bounded, TTL-aware LRU disk cache for strictly public catalog detail payloads.
/// Stored under `Library/Caches/KuroDetailCache-v1` (non-user-scoped; survives sign-out).
actor KuroPublicDetailDiskCache {
    static let shared = KuroPublicDetailDiskCache()

    nonisolated static let folderName = "KuroDetailCache-v1"
    nonisolated static let defaultMaxEntries = 150
    nonisolated static let releasingTTL: TimeInterval = 2 * 3600    // 7_200s
    nonisolated static let staticTTL: TimeInterval = 12 * 3600      // 43_200s
    nonisolated static let watchGlobalTTL: TimeInterval = 6 * 3600  // 21_600s

    nonisolated static func ttl(forMediaStatus status: String?) -> TimeInterval {
        let normalized = status?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return normalized == "RELEASING" ? releasingTTL : staticTTL
    }

    private nonisolated struct CacheEnvelope: Codable, Sendable {
        let fetchedAt: Date
        let ttlSeconds: TimeInterval
        let payload: Data
    }

    private let directory: URL
    private let maxEntries: Int
    private let now: @Sendable () -> Date
    private var lruCounter: UInt64 = 0
    private var lruOrder: [String: (date: Date, sequence: UInt64)] = [:]

    init(
        directory: URL? = nil,
        maxEntries: Int = KuroPublicDetailDiskCache.defaultMaxEntries,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        if let directory {
            self.directory = directory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = caches.appendingPathComponent(Self.folderName, isDirectory: true)
        }
        self.maxEntries = max(0, maxEntries)
        self.now = now
    }

    // MARK: - Typed access

    func read<T: Decodable>(key: String, as type: T.Type) -> T? {
        guard let payload = readData(key: key) else { return nil }
        do {
            return try Self.makePayloadDecoder().decode(T.self, from: payload)
        } catch {
            remove(key: key)
            return nil
        }
    }

    func write<T: Encodable>(key: String, value: T, ttlSeconds: TimeInterval) {
        guard ttlSeconds > 0, maxEntries > 0 else { return }
        guard let payload = try? Self.makePayloadEncoder().encode(value) else { return }
        writeData(key: key, data: payload, ttlSeconds: ttlSeconds)
    }

    // MARK: - Raw envelope I/O & LRU

    func readData(key: String) -> Data? {
        let filename = Self.safeFilename(for: key)
        let url = directory.appendingPathComponent(filename, isDirectory: false)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }

        guard let raw = try? Data(contentsOf: url),
              let envelope = try? JSONDecoder().decode(CacheEnvelope.self, from: raw) else {
            try? fm.removeItem(at: url)
            lruOrder[filename] = nil
            return nil
        }

        let currentTime = now()
        let age = currentTime.timeIntervalSince(envelope.fetchedAt)
        guard envelope.ttlSeconds > 0, age >= 0, age < envelope.ttlSeconds else {
            try? fm.removeItem(at: url)
            lruOrder[filename] = nil
            return nil
        }

        touchFile(at: url, filename: filename, at: currentTime)
        return envelope.payload
    }

    func writeData(key: String, data: Data, ttlSeconds: TimeInterval) {
        guard ttlSeconds > 0, maxEntries > 0 else { return }
        let fm = FileManager.default
        let filename = Self.safeFilename(for: key)
        let url = directory.appendingPathComponent(filename, isDirectory: false)
        let currentTime = now()
        let envelope = CacheEnvelope(fetchedAt: currentTime, ttlSeconds: ttlSeconds, payload: data)

        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoded = try JSONEncoder().encode(envelope)
            try encoded.write(to: url, options: [.atomic])
            touchFile(at: url, filename: filename, at: currentTime)
            evictIfNeeded()
        } catch {
            // Best-effort cache; ignore failures.
        }
    }

    func remove(key: String) {
        let filename = Self.safeFilename(for: key)
        let url = directory.appendingPathComponent(filename, isDirectory: false)
        try? FileManager.default.removeItem(at: url)
        lruOrder[filename] = nil
    }

    func clearAll() {
        try? FileManager.default.removeItem(at: directory)
        lruOrder.removeAll()
        lruCounter = 0
    }

    func entryCount() -> Int {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        return items.filter { $0.pathExtension == "json" }.count
    }

    // MARK: - Helpers

    private func touchFile(at url: URL, filename: String, at date: Date) {
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        lruCounter &+= 1
        lruOrder[filename] = (date: date, sequence: lruCounter)
    }

    private func evictIfNeeded() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let entries = items.filter { $0.pathExtension == "json" }
        guard entries.count > maxEntries else { return }

        let sorted = entries.sorted { lhs, rhs in
            let lhsRank = accessRank(for: lhs)
            let rhsRank = accessRank(for: rhs)
            if lhsRank.date != rhsRank.date {
                return lhsRank.date < rhsRank.date
            }
            return lhsRank.sequence < rhsRank.sequence
        }

        let removeCount = entries.count - maxEntries
        for url in sorted.prefix(removeCount) {
            try? fm.removeItem(at: url)
            lruOrder[url.lastPathComponent] = nil
        }
    }

    private func accessRank(for url: URL) -> (date: Date, sequence: UInt64) {
        let filename = url.lastPathComponent
        if let tracked = lruOrder[filename] {
            return tracked
        }
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? .distantPast
        return (date: mtime, sequence: 0)
    }

    nonisolated static func safeFilename(for key: String) -> String {
        let sanitized = key.unicodeScalars.map { scalar -> String in
            let v = scalar.value
            let isSafe = (v >= 48 && v <= 57)   // 0-9
                || (v >= 65 && v <= 90)         // A-Z
                || (v >= 97 && v <= 122)        // a-z
                || v == 95                      // _
                || v == 45                      // -
            if isSafe {
                return String(scalar)
            }
            return String(format: "_%02x", v)
        }.joined()
        let base = sanitized.isEmpty ? "empty" : sanitized
        return "\(base).json"
    }

    nonisolated private static func makePayloadEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    nonisolated private static func makePayloadDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let raw = try? container.decode(String.self) {
                let fractional = ISO8601DateFormatter()
                fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let date = fractional.date(from: raw) { return date }
                let standard = ISO8601DateFormatter()
                standard.formatOptions = [.withInternetDateTime]
                if let date = standard.date(from: raw) { return date }
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid ISO-8601 timestamp: \(raw)"
                )
            }
            let seconds = try container.decode(Double.self)
            return Date(timeIntervalSince1970: seconds)
        }
        return decoder
    }
}
