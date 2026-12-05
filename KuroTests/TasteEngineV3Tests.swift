import Foundation
import KuroCore
import Synchronization
import Testing
@testable import Kuro

@MainActor
@Suite("Taste Engine v3 profile decoding, MMR diversity, signals & delta", .timeLimit(.minutes(1)))
struct TasteEngineV3Tests {
    private static func makeDeckCard(
        id: Int,
        cluster: String,
        franchiseId: Int? = nil,
        topTags: [String] = [],
        rankScore: Double
    ) -> TasteDeckCard {
        TasteDeckCard(
            mediaType: "ANIME",
            mediaId: id,
            title: "Title \(id)",
            cluster: cluster,
            franchiseId: franchiseId,
            topTags: topTags,
            slot: "exploit",
            rankScore: rankScore
        )
    }

    @Test("TasteProfileVector decodes backend vector object, humanizes genre:* and tags, and captures evidence")
    func profileVectorDecodingAndHumanization() throws {
        let json = """
        {
          "vector": {
            "genre:drama": 0.42,
            "genre:sci-fi": 0.35,
            "found_family": 0.31,
            "psychological_thriller": 0.25,
            "negative_tag": -0.30
          },
          "avoided_tags": ["slapstick_humor"],
          "realms": [
            {"realm": "quiet-melancholy", "family": "emotional-core", "weight": 0.44}
          ],
          "confidence": 0.62,
          "evidence": 18.5,
          "event_count": 20
        }
        """
        let decoded = try JSONDecoder().decode(TasteProfileVector.self, from: Data(json.utf8))
        #expect(decoded.genres["Drama"] == 0.42)
        #expect(decoded.genres["Sci-Fi"] == 0.35)
        #expect(decoded.tags["Found Family"] == 0.31)
        #expect(decoded.tags["Psychological Thriller"] == 0.25)
        #expect(decoded.tags["Negative Tag"] == nil)
        #expect(decoded.evidence == 18.5)
        #expect(decoded.avoidedTags == ["slapstick_humor"])
        #expect(TasteProfileVector.humanizeTagKey("genre:slice_of_life") == "Slice of Life")
    }

    @Test("TasteDeckMMR enforces per-12 cluster cap, franchise deduplication, and tag novelty")
    func mmrDiversityAndFranchiseCaps() {
        var candidates: [TasteDeckCard] = []
        // 8 dominant "action" titles with identical tags & high rankScore
        for i in 1...8 {
            candidates.append(Self.makeDeckCard(
                id: i,
                cluster: "action",
                franchiseId: i == 1 || i == 2 ? 777 : i,
                topTags: ["shonen", "swordplay"],
                rankScore: 1.0 - Double(i) * 0.01
            ))
        }
        // 4 distinct clusters with distinct tags
        candidates.append(Self.makeDeckCard(id: 20, cluster: "drama", franchiseId: 20, topTags: ["coming_of_age"], rankScore: 0.78))
        candidates.append(Self.makeDeckCard(id: 21, cluster: "drama", franchiseId: 21, topTags: ["family"], rankScore: 0.77))
        candidates.append(Self.makeDeckCard(id: 22, cluster: "scifi", franchiseId: 22, topTags: ["cyberpunk"], rankScore: 0.76))
        candidates.append(Self.makeDeckCard(id: 23, cluster: "scifi", franchiseId: 23, topTags: ["space_opera"], rankScore: 0.75))
        candidates.append(Self.makeDeckCard(id: 24, cluster: "mystery", franchiseId: 24, topTags: ["detective"], rankScore: 0.74))
        candidates.append(Self.makeDeckCard(id: 25, cluster: "comedy", franchiseId: 25, topTags: ["iyashikei"], rankScore: 0.73))

        let reranked = TasteDeckMMR.rerank(candidates, limit: 12, clusterCapPerTwelve: 4, franchiseCap: 1)
        #expect(reranked.count == 12)

        // Action cluster capped at 4 in a 12-card batch unless backfill is required; here we have 4 action + 6 other = 10 -> 2 backfilled = max 6 action, first 10 obey strict cap 4.
        let strictPrefixClusters = reranked.prefix(10).compactMap(\.cluster)
        #expect(strictPrefixClusters.filter { $0 == "action" }.count <= 4)

        // Franchise 777 appears at most once in the 10-card capped window (and before backfill).
        let franchise777Indices = reranked.enumerated().compactMap { idx, card in
            card.franchiseId == 777 ? idx : nil
        }
        #expect(franchise777Indices == [0])
    }

    @Test("TasteStore pass does not bump tasteProfileEpoch; love/skip bump it; unsent retract cancels locally")
    func tasteStoreSignalPolarityEpochAndZeroWasteRetract() async throws {
        let server = StubServer()
        defer { server.shutDown() }
        let rpcGate = StubGate()
        let hits = Mutex<[String]>([])
        server.respond { req in
            if req.resource == "rpc/record_taste_deck_signal" {
                let body = req.canonicalBody ?? ""
                hits.withLock { $0.append(body) }
                return StubResponse.json(#"{"ok":true}"#).held(by: rpcGate)
            }
            return .emptyArray
        }

        let accounts = AccountSessionCoordinator()
        _ = accounts.begin(userId: "user-epoch")
        let taste = TasteStore(
            client: StubSupabase.makeClient(server: server),
            accountSession: accounts,
            libraryHook: LibraryRefreshHook()
        )

        #expect(taste.tasteProfileEpoch == 0)
        // Neutral pass keeps profile epoch untouched.
        let t1 = taste.submitSignal(mediaType: "ANIME", mediaId: 100, action: .pass)
        #expect(taste.tasteProfileEpoch == 0)

        // Card 101 queued behind in-flight Card 100, then retracted BEFORE any network attempt leaves device.
        _ = taste.submitSignal(mediaType: "ANIME", mediaId: 101, action: .love)
        #expect(taste.tasteProfileEpoch == 1)
        _ = taste.submitSignal(mediaType: "ANIME", mediaId: 101, action: .retract)
        #expect(taste.tasteProfileEpoch == 2)
        #expect(!taste.pendingSignals.contains(where: { $0.card.id == 101 }))

        rpcGate.open()
        await t1?.value
        // Only Card 100's pass ever hit the server; Card 101 cancelled zero-waste locally.
        #expect(hits.withLock { $0.count } == 1)
    }

    @Test("DiscoverPersonalDelta decodes anime, manga, becauseYou synopsis + banner_image, and hidden_keys")
    func personalDeltaDecoding() throws {
        let json = """
        {
          "anime_new_to_you": [{"id": 10, "title_english": "Vinland Saga", "synopsis": "Epic saga", "banner_image": "https://cdn/10b.jpg"}],
          "manga_new_to_you": [{"id": 20, "title_english": "Vagabond", "synopsis": "Samurai", "banner_image": "https://cdn/20b.jpg"}],
          "because_you": [{
            "media_type": "ANIME",
            "media_id": 30,
            "title": "Monster",
            "cover_image_large": "https://cdn/30.jpg",
            "banner_image": "https://cdn/30b.jpg",
            "genres": ["Drama", "Mystery"],
            "average_score": 89,
            "format": "TV",
            "year": 2004,
            "synopsis": "A brilliant surgeon saves a young boy's life.",
            "episodes": 74,
            "reason_title": "Pluto"
          }],
          "hidden_keys": ["anime-99"],
          "profile_updated_at": "2026-12-03T15:00:00Z"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let delta = try decoder.decode(DiscoverPersonalDelta.self, from: Data(json.utf8))
        #expect(delta.animeNewToYou.map(\.id) == [10])
        #expect(delta.mangaNewToYou.map(\.id) == [20])
        #expect(delta.becauseYou.first?.bannerImage == "https://cdn/30b.jpg")
        #expect(delta.becauseYou.first?.synopsis == "A brilliant surgeon saves a young boy's life.")
        #expect(delta.hiddenKeys == ["anime-99"])
    }
}
