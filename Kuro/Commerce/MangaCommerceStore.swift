import Foundation
import KuroCore
import Observation

#if canImport(Supabase)
import Supabase
#endif

// MARK: - Physical Manga Commerce (Wave 5: Thalia DE/AT + Amazon DE + DNB SRU Editions)
// Public, account-agnostic capability owner (CC0 1.0 DNB metadata + server-configured merchant links).
// Zero tracking cookies, zero StoreKit 2, strictly UWG § 5a labelled ("Anzeige · Affiliate").

nonisolated struct MangaCommerceDisclosure: Decodable, Equatable, Sendable {
    let de: String
    let en: String

    static let standard = MangaCommerceDisclosure(de: "Anzeige · Affiliate", en: "Ad · Affiliate")

    func text(german: Bool) -> String { german ? de : en }
}

nonisolated struct MangaPrintEdition: Decodable, Equatable, Sendable {
    let isbn13: String
    let dnbIdn: String?
    let volumeNumber: Int?
    let editionTitle: String
    let publisher: String?
    let publicationYear: Int?
    let format: String

    enum CodingKeys: String, CodingKey {
        case isbn13
        case dnbIdn = "dnb_idn"
        case volumeNumber = "volume_number"
        case editionTitle = "edition_title"
        case publisher
        case publicationYear = "publication_year"
        case format
    }

    /// Formats `9783753907345` as `ISBN 978-3-7539-0734-5` (or compact fallback).
    var formattedISBN: String {
        let digits = isbn13.filter(\.isNumber)
        guard digits.count == 13 else { return "ISBN \(isbn13)" }
        let a = digits.prefix(3)
        let rest = digits.dropFirst(3)
        let b = rest.prefix(1)
        let c = rest.dropFirst(1).prefix(4)
        let d = rest.dropFirst(5).prefix(4)
        let e = rest.dropFirst(9)
        return "ISBN \(a)-\(b)-\(c)-\(d)-\(e)"
    }

    func summaryLine(german: Bool) -> String {
        var parts: [String] = []
        if let volumeNumber, volumeNumber > 0 {
            parts.append(german ? "Band \(volumeNumber)" : "Vol. \(volumeNumber)")
        }
        if let publisher = publisher?.trimmingCharacters(in: .whitespacesAndNewlines), !publisher.isEmpty {
            parts.append(publisher)
        }
        parts.append(formattedISBN)
        return parts.joined(separator: " · ")
    }
}

nonisolated struct MangaCommerceOffer: Decodable, Identifiable, Equatable, Sendable {
    let merchantSlug: String
    let displayName: String
    let role: String
    let url: String
    let matchKind: String
    let isAffiliate: Bool
    let isbn13: String?

    var id: String { merchantSlug }
    var isPrimary: Bool { role == "primary" }
    var isISBNMatch: Bool { matchKind == "isbn" }

    enum CodingKeys: String, CodingKey {
        case merchantSlug = "merchant_slug"
        case displayName = "display_name"
        case role
        case url
        case matchKind = "match_kind"
        case isAffiliate = "is_affiliate"
        case isbn13
    }
}

nonisolated struct MangaCommercePayload: Decodable, Equatable, Sendable {
    let mangaId: Int
    let market: String
    let flagEnabled: Bool
    let disclosure: MangaCommerceDisclosure
    let editionsCount: Int
    let edition: MangaPrintEdition?
    let offers: [MangaCommerceOffer]

    enum CodingKeys: String, CodingKey {
        case mangaId = "manga_id"
        case market
        case flagEnabled = "flag_enabled"
        case disclosure
        case editionsCount = "editions_count"
        case edition
        case offers
    }
}

/// Pure URL validation & client-side fallback builder for physical manga commerce (Thalia DE/AT + Amazon DE).
nonisolated enum MangaCommerceURLBuilder {
    static let supportedMarkets: Set<String> = ["DE", "AT", "CH"]

    static let allowedHosts: Set<String> = [
        "thalia.de", "www.thalia.de",
        "thalia.at", "www.thalia.at",
        "amazon.de", "www.amazon.de",
        "awin1.com", "www.awin1.com",
    ]

    static func normalizedMarket(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return supportedMarkets.contains(code) ? code : nil
    }

    /// Strict HTTPS-only allowlist validation for commerce outbound links.
    static func validatedURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              allowedHosts.contains(host) else {
            return nil
        }
        return url
    }

    /// Strict RFC 3986 unreserved character set for query parameter values (encodes `&`, `=`, `+`, `?`, `/`, `#`).
    private static let queryValueAllowed: CharacterSet = {
        var set = CharacterSet()
        set.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return set
    }()

    /// Pure fallback payload when the RPC has not yet been deployed or threw a transport error:
    /// Thalia primary (`thalia.de` for DE/CH, `thalia.at` for AT) + Amazon secondary (`amazon.de`).
    static func fallbackPayload(
        mangaId: Int,
        title: String,
        market: String,
        volumeNumber: Int? = nil
    ) -> MangaCommercePayload? {
        guard mangaId > 0, let normalized = normalizedMarket(market) else { return nil }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }

        var rawQuery = "\(trimmedTitle) Manga"
        if let volumeNumber, volumeNumber > 0 {
            rawQuery += " Band \(volumeNumber)"
        }
        guard let encoded = rawQuery.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) else {
            return nil
        }

        let isAustria = normalized == "AT"
        let thaliaSlug = isAustria ? "thalia_at" : "thalia_de"
        let thaliaHost = isAustria ? "www.thalia.at" : "www.thalia.de"

        let offers: [MangaCommerceOffer] = [
            MangaCommerceOffer(
                merchantSlug: thaliaSlug,
                displayName: "Thalia",
                role: "primary",
                url: "https://\(thaliaHost)/suche?sq=\(encoded)",
                matchKind: "title_search",
                isAffiliate: false,
                isbn13: nil
            ),
            MangaCommerceOffer(
                merchantSlug: "amazon_de",
                displayName: "Amazon",
                role: "secondary",
                url: "https://www.amazon.de/s?k=\(encoded)&i=stripbooks",
                matchKind: "title_search",
                isAffiliate: false,
                isbn13: nil
            ),
        ]

        return MangaCommercePayload(
            mangaId: mangaId,
            market: normalized,
            flagEnabled: true,
            disclosure: .standard,
            editionsCount: 0,
            edition: nil,
            offers: offers
        )
    }
}

#if canImport(Supabase)
@MainActor
@Observable
final class MangaCommerceStore: MemoryPressureTrimmable {
    @ObservationIgnored private let client: SupabaseClient?
    @ObservationIgnored private let flags: FeatureFlags
    @ObservationIgnored private var cache: [String: TimedCache<MangaCommercePayload>] = [:]
    @ObservationIgnored private var inFlight: [String: Task<MangaCommercePayload?, Never>] = [:]

    nonisolated static let cacheTTL: TimeInterval = 30 * 60

    init(client: SupabaseClient?, flags: FeatureFlags) {
        self.client = client
        self.flags = flags
    }

    func trimCachesForMemoryPressure() {
        cache.removeAll()
    }

    /// Resolves ordered print-manga commerce offers (Thalia primary, Amazon secondary) for DACH markets.
    /// Gated by `affiliate_links_v1`. Public/CC0 catalogue read: safe for both signed-in and Guest Mode.
    func fetchCommerceLinks(
        mangaId: Int,
        title: String,
        market: String,
        volumeNumber: Int? = nil
    ) async -> MangaCommercePayload? {
        guard flags.affiliateLinksV1Enabled else { return nil }
        guard mangaId > 0, let normalizedMarket = MangaCommerceURLBuilder.normalizedMarket(market) else {
            return nil
        }

        let cacheKey = "\(mangaId)|\(normalizedMarket)|\(volumeNumber ?? 0)"
        if let entry = cache[cacheKey], Date().timeIntervalSince(entry.storedAt) < Self.cacheTTL {
            return entry.value
        }

        if let existing = inFlight[cacheKey] {
            return await existing.value
        }

        let task = Task<MangaCommercePayload?, Never> { [weak self] in
            guard let self else { return nil }
            let fallback = MangaCommerceURLBuilder.fallbackPayload(
                mangaId: mangaId,
                title: title,
                market: normalizedMarket,
                volumeNumber: volumeNumber
            )
            guard let client = self.client else { return fallback }

            do {
                let params = RPCMangaCommerceLinksParams(
                    p_manga_id: mangaId,
                    p_market: normalizedMarket,
                    p_volume_number: volumeNumber
                )
                let decoded: MangaCommercePayload = try await client
                    .rpc("manga_commerce_links_v1", params: params)
                    .execute()
                    .value
                // Honor server-side kill-switch: if the RPC succeeded and reported flag disabled or
                // zero offers (e.g. all merchants disabled or unknown manga), never override with fallback.
                guard decoded.flagEnabled else { return nil }
                let validOffers = decoded.offers.filter { MangaCommerceURLBuilder.validatedURL($0.url) != nil }
                guard !validOffers.isEmpty else { return nil }
                let sanitized = MangaCommercePayload(
                    mangaId: decoded.mangaId,
                    market: decoded.market,
                    flagEnabled: decoded.flagEnabled,
                    disclosure: decoded.disclosure,
                    editionsCount: decoded.editionsCount,
                    edition: decoded.edition,
                    offers: validOffers
                )
                self.cache[cacheKey] = TimedCache(value: sanitized, storedAt: Date())
                trimTimedCache(&self.cache, maxEntries: 120)
                return sanitized
            } catch {
                #if DEBUG
                print("[Commerce] manga_commerce_links_v1 fallback for \(mangaId): \(error.localizedDescription)")
                #endif
            }

            if let fallback {
                self.cache[cacheKey] = TimedCache(value: fallback, storedAt: Date())
                trimTimedCache(&self.cache, maxEntries: 120)
            }
            return fallback
        }

        inFlight[cacheKey] = task
        let result = await task.value
        inFlight[cacheKey] = nil
        return result
    }
}

private struct RPCMangaCommerceLinksParams: Encodable, Sendable {
    let p_manga_id: Int
    let p_market: String
    let p_volume_number: Int?

    enum CodingKeys: String, CodingKey { case p_manga_id, p_market, p_volume_number }

    nonisolated func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(p_manga_id, forKey: .p_manga_id)
        try c.encode(p_market, forKey: .p_market)
        try c.encodeIfPresent(p_volume_number, forKey: .p_volume_number)
    }
}
#endif
