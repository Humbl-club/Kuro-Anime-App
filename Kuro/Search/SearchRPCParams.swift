import Foundation

// Capability-owned contract. Declaration bodies and wire names are preserved from the shared collection.
// Keyset-paged full-text search (rank, popularity, id cursor).
struct RPCSearchAnimePageParams: Encodable, Sendable {
    let p_query: String
    let p_limit: Int
    let p_cursor_rank: Double?
    let p_cursor_popularity: Int?
    let p_cursor_id: Int?
    let p_trending: Bool
    let p_new_season: Bool
    let p_classics: Bool
    let p_hidden_gems: Bool
    let p_airing_only: Bool
    let p_season: String?
    let p_season_year: Int?

    enum CodingKeys: String, CodingKey {
        case p_query
        case p_limit
        case p_cursor_rank
        case p_cursor_popularity
        case p_cursor_id
        case p_trending
        case p_new_season
        case p_classics
        case p_hidden_gems
        case p_airing_only
        case p_season
        case p_season_year
    }

    nonisolated func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(p_query, forKey: .p_query)
        try c.encode(p_limit, forKey: .p_limit)
        try c.encodeIfPresent(p_cursor_rank, forKey: .p_cursor_rank)
        try c.encodeIfPresent(p_cursor_popularity, forKey: .p_cursor_popularity)
        try c.encodeIfPresent(p_cursor_id, forKey: .p_cursor_id)
        try c.encode(p_trending, forKey: .p_trending)
        try c.encode(p_new_season, forKey: .p_new_season)
        try c.encode(p_classics, forKey: .p_classics)
        try c.encode(p_hidden_gems, forKey: .p_hidden_gems)
        try c.encode(p_airing_only, forKey: .p_airing_only)
        try c.encodeIfPresent(p_season, forKey: .p_season)
        try c.encodeIfPresent(p_season_year, forKey: .p_season_year)
    }
}

struct RPCSearchMangaPageParams: Encodable, Sendable {
    let p_query: String
    let p_limit: Int
    let p_cursor_rank: Double?
    let p_cursor_popularity: Int?
    let p_cursor_id: Int?
    let p_trending: Bool
    let p_new_season: Bool
    let p_classics: Bool
    let p_hidden_gems: Bool

    enum CodingKeys: String, CodingKey {
        case p_query
        case p_limit
        case p_cursor_rank
        case p_cursor_popularity
        case p_cursor_id
        case p_trending
        case p_new_season
        case p_classics
        case p_hidden_gems
    }

    nonisolated func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(p_query, forKey: .p_query)
        try c.encode(p_limit, forKey: .p_limit)
        try c.encodeIfPresent(p_cursor_rank, forKey: .p_cursor_rank)
        try c.encodeIfPresent(p_cursor_popularity, forKey: .p_cursor_popularity)
        try c.encodeIfPresent(p_cursor_id, forKey: .p_cursor_id)
        try c.encode(p_trending, forKey: .p_trending)
        try c.encode(p_new_season, forKey: .p_new_season)
        try c.encode(p_classics, forKey: .p_classics)
        try c.encode(p_hidden_gems, forKey: .p_hidden_gems)
    }
}

/// `search_<medium>_page_v2`: the v1 rows in v1 order plus the bounded count of 18+ titles the
/// query matched but Search never lists (`null` on page 2+, filters-only and 1-character queries).
struct SearchPageV2<Card: Decodable>: Decodable {
    let items: [Card]
    let hiddenAdult: Int?

    enum CodingKeys: String, CodingKey {
        case items
        case hiddenAdult = "hidden_adult"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decode([Card].self, forKey: .items)
        hiddenAdult = try c.decodeIfPresent(Int.self, forKey: .hiddenAdult)
    }
}

struct RPCSearchMediaPageV1Params: Encodable, Sendable {
    let p_query: String
    let p_scope: String
    let p_limit: Int
    let p_cursor_anime_rank: Double?
    let p_cursor_anime_popularity: Int?
    let p_cursor_anime_id: Int?
    let p_cursor_manga_rank: Double?
    let p_cursor_manga_popularity: Int?
    let p_cursor_manga_id: Int?
    let p_trending: Bool
    let p_new_season: Bool
    let p_classics: Bool
    let p_hidden_gems: Bool
    let p_airing_only: Bool
    let p_season: String?
    let p_season_year: Int?

    enum CodingKeys: String, CodingKey {
        case p_query, p_scope, p_limit
        case p_cursor_anime_rank, p_cursor_anime_popularity, p_cursor_anime_id
        case p_cursor_manga_rank, p_cursor_manga_popularity, p_cursor_manga_id
        case p_trending, p_new_season, p_classics, p_hidden_gems, p_airing_only
        case p_season, p_season_year
    }

    nonisolated func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(p_query, forKey: .p_query)
        try c.encode(p_scope, forKey: .p_scope)
        try c.encode(p_limit, forKey: .p_limit)
        try c.encodeIfPresent(p_cursor_anime_rank, forKey: .p_cursor_anime_rank)
        try c.encodeIfPresent(p_cursor_anime_popularity, forKey: .p_cursor_anime_popularity)
        try c.encodeIfPresent(p_cursor_anime_id, forKey: .p_cursor_anime_id)
        try c.encodeIfPresent(p_cursor_manga_rank, forKey: .p_cursor_manga_rank)
        try c.encodeIfPresent(p_cursor_manga_popularity, forKey: .p_cursor_manga_popularity)
        try c.encodeIfPresent(p_cursor_manga_id, forKey: .p_cursor_manga_id)
        try c.encode(p_trending, forKey: .p_trending)
        try c.encode(p_new_season, forKey: .p_new_season)
        try c.encode(p_classics, forKey: .p_classics)
        try c.encode(p_hidden_gems, forKey: .p_hidden_gems)
        try c.encode(p_airing_only, forKey: .p_airing_only)
        try c.encodeIfPresent(p_season, forKey: .p_season)
        try c.encodeIfPresent(p_season_year, forKey: .p_season_year)
    }
}

struct SearchMediaPageV1Response: Decodable, Sendable {
    let animeItems: [AnimeCard]
    let mangaItems: [MangaCard]
    let hiddenAdultAnime: Int?
    let hiddenAdultManga: Int?
    let hasMoreAnime: Bool
    let hasMoreManga: Bool
    let exhaustivePrefixSafe: Bool

    enum CodingKeys: String, CodingKey {
        case animeItems = "anime_items"
        case mangaItems = "manga_items"
        case hiddenAdultAnime = "hidden_adult_anime"
        case hiddenAdultManga = "hidden_adult_manga"
        case hasMoreAnime = "has_more_anime"
        case hasMoreManga = "has_more_manga"
        case exhaustivePrefixSafe = "exhaustive_prefix_safe"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        animeItems = (try? c.decodeIfPresent([AnimeCard].self, forKey: .animeItems)) ?? []
        mangaItems = (try? c.decodeIfPresent([MangaCard].self, forKey: .mangaItems)) ?? []
        hiddenAdultAnime = try c.decodeIfPresent(Int.self, forKey: .hiddenAdultAnime)
        hiddenAdultManga = try c.decodeIfPresent(Int.self, forKey: .hiddenAdultManga)
        hasMoreAnime = (try? c.decodeIfPresent(Bool.self, forKey: .hasMoreAnime)) ?? false
        hasMoreManga = (try? c.decodeIfPresent(Bool.self, forKey: .hasMoreManga)) ?? false
        exhaustivePrefixSafe = (try? c.decodeIfPresent(Bool.self, forKey: .exhaustivePrefixSafe)) ?? false
    }
}
