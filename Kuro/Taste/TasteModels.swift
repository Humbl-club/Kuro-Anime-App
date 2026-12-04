import Foundation

// MARK: - Taste models
// Wire shapes and value types of the Taste Deck and the taste profile, moved verbatim from
// `SupabaseService+Taste.swift`. Owner: `TasteStore`.
//
// MARK: - Taste Deck (deck signals + taste profile)
// Backend contract (ADR 2026-07-31 — Taste learning + representation):
//   fetch_taste_deck_batch(p_limit)              -> rows of deck cards
//   record_taste_deck_signal(type, id, action)   -> jsonb (fire-and-forget)
//   fetch_my_taste_profile()                     -> zero or one profile row
//   fetch_personalized_new_to_you(p_limit, type) -> same row shape as deck batch

enum TasteDeckAction: String, Codable, Sendable {
    case love
    case known
    case skip
    case pass
    case retract
}

struct TasteDeckCard: Identifiable, Codable, Sendable {
    let mediaType: String // "ANIME" | "MANGA"
    let mediaId: Int
    let title: String
    let coverImageLarge: String?
    let coverImageMedium: String?
    let coverImageColor: String?
    let genres: [String]?
    let averageScore: Int?
    let format: String?
    let year: Int?
    let synopsis: String?
    // Deck v1.1 meta strip (all optional: absent on rows from older RPC shapes).
    let episodes: Int?
    let chapters: Int?
    let volumes: Int?
    let seasonsCount: Int?
    /// Tri-state: true/false from availability rows, nil when unknown. Unknown ≠ false.
    let hasDub: Bool?
    let hasSub: Bool?
    // Deck v3 metadata (optional: absent on v1/v2 RPC payloads).
    let cluster: String?
    let stratum: String?
    let franchiseId: Int?
    let topTags: [String]?
    let slot: String?
    let rankScore: Double?

    enum CodingKeys: String, CodingKey {
        case mediaType = "media_type"
        case mediaId = "media_id"
        case title
        case coverImageLarge = "cover_image_large"
        case coverImageMedium = "cover_image_medium"
        case coverImageColor = "cover_image_color"
        case genres
        case averageScore = "average_score"
        case format
        case year
        case synopsis
        case episodes
        case chapters
        case volumes
        case seasonsCount = "seasons_count"
        case hasDub = "has_dub"
        case hasSub = "has_sub"
        case cluster
        case stratum
        case franchiseId = "franchise_id"
        case topTags = "top_tags"
        case slot
        case rankScore = "rank_score"
    }

    init(
        mediaType: String,
        mediaId: Int,
        title: String,
        coverImageLarge: String? = nil,
        coverImageMedium: String? = nil,
        coverImageColor: String? = nil,
        genres: [String]? = nil,
        averageScore: Int? = nil,
        format: String? = nil,
        year: Int? = nil,
        synopsis: String? = nil,
        episodes: Int? = nil,
        chapters: Int? = nil,
        volumes: Int? = nil,
        seasonsCount: Int? = nil,
        hasDub: Bool? = nil,
        hasSub: Bool? = nil,
        cluster: String? = nil,
        stratum: String? = nil,
        franchiseId: Int? = nil,
        topTags: [String]? = nil,
        slot: String? = nil,
        rankScore: Double? = nil
    ) {
        self.mediaType = mediaType
        self.mediaId = mediaId
        self.title = title
        self.coverImageLarge = coverImageLarge
        self.coverImageMedium = coverImageMedium
        self.coverImageColor = coverImageColor
        self.genres = genres
        self.averageScore = averageScore
        self.format = format
        self.year = year
        self.synopsis = synopsis
        self.episodes = episodes
        self.chapters = chapters
        self.volumes = volumes
        self.seasonsCount = seasonsCount
        self.hasDub = hasDub
        self.hasSub = hasSub
        self.cluster = cluster
        self.stratum = stratum
        self.franchiseId = franchiseId
        self.topTags = topTags
        self.slot = slot
        self.rankScore = rankScore
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mediaType = try c.decode(String.self, forKey: .mediaType)
        mediaId = try c.decode(Int.self, forKey: .mediaId)
        title = try c.decode(String.self, forKey: .title)
        coverImageLarge = try c.decodeIfPresent(String.self, forKey: .coverImageLarge)
        coverImageMedium = try c.decodeIfPresent(String.self, forKey: .coverImageMedium)
        coverImageColor = try c.decodeIfPresent(String.self, forKey: .coverImageColor)
        genres = try c.decodeIfPresent([String].self, forKey: .genres)
        averageScore = try c.decodeIfPresent(Int.self, forKey: .averageScore)
        format = try c.decodeIfPresent(String.self, forKey: .format)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        synopsis = try c.decodeIfPresent(String.self, forKey: .synopsis)
        episodes = try c.decodeIfPresent(Int.self, forKey: .episodes)
        chapters = try c.decodeIfPresent(Int.self, forKey: .chapters)
        volumes = try c.decodeIfPresent(Int.self, forKey: .volumes)
        seasonsCount = try c.decodeIfPresent(Int.self, forKey: .seasonsCount)
        hasDub = try c.decodeIfPresent(Bool.self, forKey: .hasDub)
        hasSub = try c.decodeIfPresent(Bool.self, forKey: .hasSub)
        cluster = try c.decodeIfPresent(String.self, forKey: .cluster)
        stratum = try c.decodeIfPresent(String.self, forKey: .stratum)
        franchiseId = try c.decodeIfPresent(Int.self, forKey: .franchiseId)
        topTags = try c.decodeIfPresent([String].self, forKey: .topTags)
        slot = try c.decodeIfPresent(String.self, forKey: .slot)
        rankScore = try c.decodeIfPresent(Double.self, forKey: .rankScore)
    }

    var id: String { stableKey }

    /// Stable identity across mixed feeds, MediaDisplayable-style ("anime-123").
    var stableKey: String { "\(mediaType.lowercased())-\(mediaId)" }

    var imageURL: URL? {
        guard let raw = coverImageLarge ?? coverImageMedium, !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    /// One quiet caption line: "Drama · Sci-Fi · 2019 · TV".
    var captionLine: String {
        var parts: [String] = []
        if let genres, !genres.isEmpty {
            parts.append(genres.prefix(2).joined(separator: " · "))
        }
        if let year { parts.append(String(year)) }
        if let format, !format.isEmpty { parts.append(format) }
        return parts.joined(separator: " · ")
    }

    /// Modern meta strip on the deck image — the only chrome the art carries:
    /// the medium first ("ANIME" / "MANGA" — unmistakable in the unified deck),
    /// then length/format capsules, then one language capsule on positive
    /// knowledge only ("DUB" wins over "SUB"; nothing when availability is unknown).
    var metaChips: [String] {
        var chips: [String] = [mediaType.uppercased() == "MANGA" ? "MANGA" : "ANIME"]
        guard mediaType.uppercased() == "ANIME" else {
            if let volumes, volumes > 0 {
                chips.append("VOL \(volumes)")
            } else if let chapters, chapters > 0 {
                chips.append(chapters == 1 ? "1 CH" : "\(chapters) CH")
            }
            return chips
        }
        if format?.uppercased() == "MOVIE" {
            chips.append("FILM")
        } else {
            if let episodes, episodes > 0 {
                chips.append(episodes == 1 ? "1 EP" : "\(episodes) EP")
            }
            if format?.uppercased() == "TV", let seasonsCount, seasonsCount > 0 {
                chips.append(seasonsCount == 1 ? "1 SEASON" : "\(seasonsCount) SEASONS")
            }
        }
        if hasDub == true {
            chips.append("DUB")
        } else if hasSub == true {
            chips.append("SUB")
        }
        return chips
    }

    var cleanSynopsis: String? {
        guard let synopsis else { return nil }
        guard let cleaned = TextNormalization.sanitizeMediaDescription(synopsis), !cleaned.isEmpty else { return nil }
        return cleaned
    }
}

/// One entry of the profile's `realms` array (Realm Graph, server keeps top 6,
/// stored highest-weight first): {"realm":"quiet-melancholy","family":"emotional-core","weight":0.42}.
struct TasteRealm: Decodable, Sendable {
    let realm: String
    let family: String
    let weight: Double

    /// "quiet-melancholy" -> "Quiet Melancholy". Realm/family keys are stable
    /// lowercase-hyphenated slugs; used when realm_meta display copy is absent.
    /// Small connector words stay lowercase except in first position
    /// ("coming-of-age" -> "Coming of Age", matching the editorial display names).
    static func humanize(_ key: String) -> String {
        let smallWords: Set<String> = ["of", "and", "the", "in", "a", "to"]
        return key.split(separator: "-")
            .enumerated()
            .map { index, word in
                if index > 0 && smallWords.contains(word.lowercased()) { return String(word) }
                return word.prefix(1).uppercased() + word.dropFirst()
            }
            .joined(separator: " ")
    }

    var humanizedRealm: String { Self.humanize(realm) }
    var humanizedFamily: String { Self.humanize(family) }
}

/// Display copy for one realm from the public-read `realm_meta` table.
struct RealmMeta: Decodable, Sendable {
    let realm: String
    let family: String
    let displayName: String
    let blurb: String
    let sort: Int

    enum CodingKeys: String, CodingKey {
        case realm
        case family
        case displayName = "display_name"
        case blurb
        case sort
    }
}

/// Decoded form of the `vector` jsonb column returned by `fetch_my_taste_profile`.
/// Tolerant of missing fields so a partially-computed profile never breaks decoding.
struct TasteProfileVector: Decodable, Sendable {
    var genres: [String: Double]
    var tags: [String: Double]
    var avoidedTags: [String]
    var realms: [TasteRealm]
    var confidence: Double
    var evidence: Double
    var eventCount: Int
    var computedAt: Date?

    enum CodingKeys: String, CodingKey {
        case genres
        case tags
        case vector
        case avoidedTags = "avoided_tags"
        case realms
        case confidence
        case evidence
        case eventCount = "event_count"
        case computedAt = "computed_at"
    }

    init(
        genres: [String: Double] = [:],
        tags: [String: Double] = [:],
        avoidedTags: [String] = [],
        realms: [TasteRealm] = [],
        confidence: Double = 0,
        evidence: Double = 0,
        eventCount: Int = 0,
        computedAt: Date? = nil
    ) {
        self.genres = genres
        self.tags = tags
        self.avoidedTags = avoidedTags
        self.realms = realms
        self.confidence = confidence
        self.evidence = evidence
        self.eventCount = eventCount
        self.computedAt = computedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var decodedGenres = (try? container.decodeIfPresent([String: Double].self, forKey: .genres)) ?? [:]
        var decodedTags = (try? container.decodeIfPresent([String: Double].self, forKey: .tags)) ?? [:]
        let rawVector = (try? container.decodeIfPresent([String: Double].self, forKey: .vector)) ?? [:]

        if !rawVector.isEmpty {
            let needsGenres = decodedGenres.isEmpty
            let needsTags = decodedTags.isEmpty
            for (rawKey, weight) in rawVector where weight > 0 {
                if rawKey.lowercased().hasPrefix("genre:") {
                    if needsGenres {
                        let name = Self.humanizeTagKey(rawKey)
                        decodedGenres[name] = max(decodedGenres[name] ?? 0, weight)
                    }
                } else if needsTags {
                    let name = Self.humanizeTagKey(rawKey)
                    decodedTags[name] = max(decodedTags[name] ?? 0, weight)
                }
            }
        }

        genres = decodedGenres
        tags = decodedTags
        avoidedTags = (try? container.decodeIfPresent([String].self, forKey: .avoidedTags)) ?? []
        realms = (try? container.decodeIfPresent([TasteRealm].self, forKey: .realms)) ?? []
        confidence = (try? container.decodeIfPresent(Double.self, forKey: .confidence)) ?? 0
        evidence = (try? container.decodeIfPresent(Double.self, forKey: .evidence)) ?? 0
        eventCount = (try? container.decodeIfPresent(Int.self, forKey: .eventCount)) ?? 0
        computedAt = try? container.decodeIfPresent(Date.self, forKey: .computedAt)
    }

    /// Formats stored tag keys such as `"genre:sci-fi"` or `"psychological_thriller"` for UI display.
    nonisolated static func humanizeTagKey(_ raw: String) -> String {
        var key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.lowercased().hasPrefix("genre:") {
            key = String(key.dropFirst(6))
        }
        let lower = key.lowercased()
        if lower == "sci-fi" || lower == "sci_fi" || lower == "sci fi" {
            return "Sci-Fi"
        }
        let smallWords: Set<String> = ["of", "and", "the", "in", "a", "to", "on", "for", "with"]
        let parts = lower
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
        guard !parts.isEmpty else { return key }
        return parts.enumerated().map { index, part in
            let s = String(part)
            if index > 0 && smallWords.contains(s) { return s }
            return s.prefix(1).uppercased() + s.dropFirst()
        }.joined(separator: " ")
    }
}

struct TasteProfile: Sendable {
    var genres: [String: Double]
    var tags: [String: Double]
    var avoidedTags: [String]
    var realms: [TasteRealm]
    var confidence: Double
    var evidence: Double
    var eventCount: Int
    var computedAt: Date?
    var updatedAt: Date?

    init(vector: TasteProfileVector?, updatedAt: Date?) {
        genres = vector?.genres ?? [:]
        tags = vector?.tags ?? [:]
        avoidedTags = vector?.avoidedTags ?? []
        realms = vector?.realms ?? []
        confidence = vector?.confidence ?? 0
        evidence = vector?.evidence ?? 0
        eventCount = vector?.eventCount ?? 0
        computedAt = vector?.computedAt ?? nil
        self.updatedAt = updatedAt
    }

    /// Strong-signal tiers from the contract end at 0.15+ (15+ strong events).
    var confidenceWord: String { confidence >= 0.15 ? "confident" : "emerging" }

    var topGenres: [(name: String, weight: Double)] {
        genres.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
    }

    var topTags: [(name: String, weight: Double)] {
        tags.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
    }

    /// Server stores top 6 highest-weight first; sorted defensively in case a
    /// hand-edited vector ever arrives out of order.
    var topRealms: [TasteRealm] {
        realms.sorted { $0.weight > $1.weight }
    }
}

/// One row of `fetch_my_taste_profile` (read by `TasteStore`).
struct TasteProfileRow: Decodable {
    let vector: TasteProfileVector?
    let updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case vector
        case updatedAt = "updated_at"
    }
}

// MARK: - RPC params

struct RPCFetchTasteDeckBatchParams: Encodable, Sendable {
    let p_limit: Int
}

struct RPCFetchTasteDeckBatchV3Params: Encodable, Sendable {
    let p_medium: String
    let p_limit: Int
    let p_exclude_ids: [Int]

    enum CodingKeys: String, CodingKey {
        case p_medium
        case p_limit
        case p_exclude_ids
    }

    nonisolated func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(p_medium, forKey: .p_medium)
        try c.encode(p_limit, forKey: .p_limit)
        try c.encode(p_exclude_ids, forKey: .p_exclude_ids)
    }
}

struct RPCRecordTasteDeckSignalParams: Encodable, Sendable {
    let p_media_type: String
    let p_media_id: Int
    let p_action: String
}

struct RPCFetchPersonalizedNewToYouParams: Encodable, Sendable {
    let p_limit: Int
    let p_media_type: String
}

struct RPCDiscoverPersonalDeltaParams: Encodable, Sendable {
    let p_anime_limit: Int
    let p_manga_limit: Int
    let p_because_limit: Int

    enum CodingKeys: String, CodingKey {
        case p_anime_limit
        case p_manga_limit
        case p_because_limit
    }

    nonisolated func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(p_anime_limit, forKey: .p_anime_limit)
        try c.encode(p_manga_limit, forKey: .p_manga_limit)
        try c.encode(p_because_limit, forKey: .p_because_limit)
    }
}

struct DiscoverPersonalDeltaAnimeCard: Decodable, Sendable {
    let id: Int
    let titleEnglish: String?
    let titleRomaji: String?
    let titleNative: String?
    let coverImageLarge: String?
    let coverImageMedium: String?
    let bannerImage: String?
    let format: String?
    let status: String?
    let episodeCount: Int?
    let seasonYear: Int?
    let startDateYear: Int?
    let averageScore: Int?
    let popularity: Int?
    let trending: Int?
    let favourites: Int?
    let genres: [String]?
    let createdAt: Date?
    let coverImageColor: String?
    let synopsis: String?

    enum CodingKeys: String, CodingKey {
        case id
        case titleEnglish = "title_english"
        case titleRomaji = "title_romaji"
        case titleNative = "title_native"
        case coverImageLarge = "cover_image_large"
        case coverImageMedium = "cover_image_medium"
        case bannerImage = "banner_image"
        case format, status
        case episodeCount = "episode_count"
        case seasonYear = "season_year"
        case startDateYear = "start_date_year"
        case averageScore = "average_score"
        case popularity, trending, favourites, genres
        case createdAt = "created_at"
        case coverImageColor = "cover_image_color"
        case synopsis
    }

    func toAnimeCard() -> AnimeCard {
        AnimeCard(
            id: id,
            titleEnglish: titleEnglish,
            titleRomaji: titleRomaji,
            titleNative: titleNative,
            coverImageLarge: coverImageLarge,
            coverImageMedium: coverImageMedium,
            bannerImage: bannerImage,
            format: format,
            status: status,
            episodeCount: episodeCount,
            seasonYear: seasonYear,
            startDateYear: startDateYear,
            averageScore: averageScore,
            popularity: popularity,
            trending: trending,
            favourites: favourites,
            genreList: genres,
            createdAt: createdAt,
            rank: nil,
            coverImageColor: coverImageColor
        )
    }
}

struct DiscoverPersonalDeltaMangaCard: Decodable, Sendable {
    let id: Int
    let titleEnglish: String?
    let titleRomaji: String?
    let titleNative: String?
    let coverImageLarge: String?
    let coverImageMedium: String?
    let bannerImage: String?
    let format: String?
    let status: String?
    let chapterCount: Int?
    let volumes: Int?
    let startDateYear: Int?
    let averageScore: Int?
    let popularity: Int?
    let trending: Int?
    let favourites: Int?
    let genres: [String]?
    let createdAt: Date?
    let coverImageColor: String?
    let synopsis: String?

    enum CodingKeys: String, CodingKey {
        case id
        case titleEnglish = "title_english"
        case titleRomaji = "title_romaji"
        case titleNative = "title_native"
        case coverImageLarge = "cover_image_large"
        case coverImageMedium = "cover_image_medium"
        case bannerImage = "banner_image"
        case format, status
        case chapterCount = "chapter_count"
        case volumes
        case startDateYear = "start_date_year"
        case averageScore = "average_score"
        case popularity, trending, favourites, genres
        case createdAt = "created_at"
        case coverImageColor = "cover_image_color"
        case synopsis
    }

    func toMangaCard() -> MangaCard {
        MangaCard(
            id: id,
            titleEnglish: titleEnglish,
            titleRomaji: titleRomaji,
            titleNative: titleNative,
            coverImageLarge: coverImageLarge,
            coverImageMedium: coverImageMedium,
            format: format,
            status: status,
            chapterCount: chapterCount,
            startDateYear: startDateYear,
            averageScore: averageScore,
            popularity: popularity,
            trending: trending,
            favourites: favourites,
            genreList: genres,
            createdAt: createdAt,
            rank: nil,
            coverImageColor: coverImageColor
        )
    }
}

struct DiscoverPersonalDeltaBecauseCard: Decodable, Sendable {
    let mediaType: String
    let mediaId: Int
    let title: String
    let coverImageLarge: String?
    let coverImageMedium: String?
    let coverImageColor: String?
    let bannerImage: String?
    let genres: [String]?
    let averageScore: Int?
    let format: String?
    let year: Int?
    let synopsis: String?
    let episodes: Int?
    let chapters: Int?
    let volumes: Int?
    let reasonTitle: String?

    enum CodingKeys: String, CodingKey {
        case mediaType = "media_type"
        case mediaId = "media_id"
        case title
        case coverImageLarge = "cover_image_large"
        case coverImageMedium = "cover_image_medium"
        case coverImageColor = "cover_image_color"
        case bannerImage = "banner_image"
        case genres
        case averageScore = "average_score"
        case format, year, synopsis, episodes, chapters, volumes
        case reasonTitle = "reason_title"
    }

    func toBecauseYouCard() -> BecauseYouCard {
        BecauseYouCard(
            mediaType: mediaType,
            mediaId: mediaId,
            title: title,
            coverImageLarge: coverImageLarge,
            coverImageMedium: coverImageMedium,
            coverImageColor: coverImageColor,
            genres: genres,
            averageScore: averageScore,
            format: format,
            year: year,
            synopsis: synopsis,
            episodes: episodes,
            chapters: chapters,
            volumes: volumes,
            reasonTitle: reasonTitle
        )
    }
}

struct DiscoverPersonalDelta: Decodable, Sendable {
    let animeNewToYou: [DiscoverPersonalDeltaAnimeCard]
    let mangaNewToYou: [DiscoverPersonalDeltaMangaCard]
    let becauseYou: [DiscoverPersonalDeltaBecauseCard]
    let hiddenKeys: [String]
    let profileUpdatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case animeNewToYou = "anime_new_to_you"
        case mangaNewToYou = "manga_new_to_you"
        case becauseYou = "because_you"
        case hiddenKeys = "hidden_keys"
        case profileUpdatedAt = "profile_updated_at"
    }
}

// MARK: - Adapters

extension TasteDeckCard {
    /// Maps a personalized row onto the anime card model the Discover rails render.
    func toAnimeCard() -> AnimeCard {
        AnimeCard(
            id: mediaId,
            titleEnglish: title,
            titleRomaji: nil,
            titleNative: nil,
            coverImageLarge: coverImageLarge,
            coverImageMedium: coverImageMedium,
            bannerImage: nil,
            format: format,
            status: nil,
            episodeCount: episodes,
            seasonYear: year,
            startDateYear: nil,
            averageScore: averageScore,
            popularity: nil,
            trending: nil,
            favourites: nil,
            genreList: genres,
            createdAt: nil,
            rank: nil,
            coverImageColor: coverImageColor
        )
    }

    /// Maps a personalized row onto the manga card model the Discover rails render.
    func toMangaCard() -> MangaCard {
        MangaCard(
            id: mediaId,
            titleEnglish: title,
            titleRomaji: nil,
            titleNative: nil,
            coverImageLarge: coverImageLarge,
            coverImageMedium: coverImageMedium,
            format: format,
            status: nil,
            chapterCount: chapters,
            startDateYear: year,
            averageScore: averageScore,
            popularity: nil,
            trending: nil,
            favourites: nil,
            genreList: genres,
            createdAt: nil,
            rank: nil,
            coverImageColor: coverImageColor
        )
    }
}
