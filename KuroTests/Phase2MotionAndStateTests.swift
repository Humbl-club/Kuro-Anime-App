import Foundation
import KuroCore
import KuroLibrary
import Synchronization
import Testing
@testable import Kuro

@MainActor
@Suite("Phase 2 motion guards, CDN ETag cache, disclosure hints & instant search", .timeLimit(.minutes(1)))
struct Phase2MotionAndStateTests {
    private static func makeStubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    private nonisolated static let sampleBundleJSON = """
    {
      "schema_version": 1,
      "generated_at": "2026-12-03T15:00:00.123456+00:00",
      "rail_day": "2026-12-03",
      "anime": {
        "essentials": [{"id": 101, "title_english": "Cowboy Bebop", "popularity": 95000, "created_at": "2026-12-01T12:00:00+00:00"}],
        "classics": [],
        "new_to_you": [],
        "trending": [],
        "top_rated": [],
        "newly_added": [],
        "airing_today": [],
        "current_season": []
      },
      "manga": {
        "essentials": [{"id": 201, "title_english": "Monster", "popularity": 85000, "created_at": "2026-12-01T12:00:00+00:00"}],
        "classics": [],
        "new_to_you": [],
        "trending": [],
        "top_rated": [],
        "newly_added": []
      }
    }
    """

    @Test("Public CDN snapshot uses conditional If-None-Match (200 -> 304) with zero discover_bundle RPC calls")
    func cdnSnapshotConditionalETagAndZeroRPC() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kuro-cdn-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cdnCallCount = Mutex(0)
        let server = StubServer()
        defer { server.shutDown() }
        let snapshotPath = "/storage/v1/object/public/public-snapshots/discover/v1/bundle.json"
        server.respond { req in
            guard req.path == snapshotPath else { return .emptyArray }
            let n = cdnCallCount.withLock { $0 += 1; return $0 }
            if n == 1 {
                return StubResponse(
                    status: 200,
                    body: Data(Self.sampleBundleJSON.utf8),
                    headers: ["Content-Type": "application/json", "ETag": "\"sha-abc-1\""]
                )
            }
            #expect(req.header("If-None-Match") == "\"sha-abc-1\"")
            return StubResponse(
                status: 304,
                body: Data(),
                headers: ["ETag": "\"sha-abc-1\""]
            )
        }

        let harness = try PublicDataHarness()
        let library = harness.service.library
        let accounts = AccountSessionCoordinator()
        let diskCache = KuroPublicDiscoverCache(directory: tempDir)
        let discovery = DiscoveryStore(
            client: StubSupabase.makeClient(server: server),
            accountSession: accounts,
            library: library,
            publicSnapshotURL: server.baseURL.appendingPathComponent(String(snapshotPath.dropFirst())),
            urlSession: Self.makeStubSession(),
            publicDiscoverCache: diskCache
        )

        let first = try #require(await discovery.fetchDiscoverBundle(limit: 30, hours: 24, force: true))
        #expect(first.anime.essentials.map(\.id) == [101])
        #expect(first.manga.essentials.map(\.id) == [201])
        #expect(diskCache.load()?.etag == "\"sha-abc-1\"")
        #expect(diskCache.load()?.railDay == "2026-12-03")
        #expect(server.requests.filter { $0.resource == "rpc/discover_bundle" }.isEmpty)

        // Force refresh on second load sends If-None-Match and reuses cached bundle on 304.
        let second = try #require(await discovery.fetchDiscoverBundle(limit: 30, hours: 24, force: true))
        #expect(second.anime.essentials.map(\.id) == [101])
        #expect(cdnCallCount.withLock { $0 } == 2)
        #expect(server.requests.filter { $0.resource == "rpc/discover_bundle" }.isEmpty)
        await harness.tearDown()
    }

    @Test("Public CDN 404 falls back transparently to discover_bundle RPC")
    func cdnSnapshot404FallsBackToRPC() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kuro-cdn-fallback-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let server = StubServer()
        defer { server.shutDown() }
        let snapshotPath = "/storage/v1/object/public/public-snapshots/discover/v1/bundle.json"
        server.respond { req in
            if req.path == snapshotPath {
                return StubResponse.json(#"{"error":"not_found"}"#, status: 404)
            }
            if req.resource == "rpc/discover_bundle" {
                return PublicRowJSON.bundle(newToYou: [505])
            }
            return .emptyArray
        }

        let harness = try PublicDataHarness()
        let discovery = DiscoveryStore(
            client: StubSupabase.makeClient(server: server),
            accountSession: AccountSessionCoordinator(),
            library: harness.service.library,
            publicSnapshotURL: server.baseURL.appendingPathComponent(String(snapshotPath.dropFirst())),
            urlSession: Self.makeStubSession(),
            publicDiscoverCache: KuroPublicDiscoverCache(directory: tempDir)
        )

        let bundle = try #require(await discovery.fetchDiscoverBundle(limit: 30, hours: 24, force: true))
        #expect(bundle.anime.newToYou.map(\.id) == [505])
        #expect(server.requests.filter { $0.resource == "rpc/discover_bundle" }.count == 1)

        // Within 300s backoff, a second forced fetch goes straight to RPC without hitting the 404 CDN URL again.
        _ = await discovery.fetchDiscoverBundle(limit: 30, hours: 24, force: true)
        #expect(server.requests.filter { $0.path == snapshotPath }.count == 1)
        #expect(server.requests.filter { $0.resource == "rpc/discover_bundle" }.count == 2)
        await harness.tearDown()
    }

    @Test("ClubsStore.applyHomeDisclosureHint gates unread badge on version changes & 24h staleness, and invalidates bundle cache")
    func clubsDisclosureHintGating() async throws {
        let suite = "kuro.tests.disclosure.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let server = StubServer()
        defer { server.shutDown() }
        server.respond { req in
            if req.resource == "rpc/fetch_club_bundle" {
                return .json(ClubJSON.bundle(clubId: "club-1"))
            }
            return .emptyArray
        }

        let accounts = AccountSessionCoordinator()
        _ = accounts.begin(userId: "user-1")
        let flags = FeatureFlags(userDefaults: defaults, launchArguments: [])
        let catalog = CatalogStore(client: nil, accountSession: accounts)
        let clubs = ClubsStore(
            client: StubSupabase.makeClient(server: server),
            accountSession: accounts,
            userDefaults: defaults,
            social: SocialActivityStore(client: nil, accountSession: accounts),
            availability: ProviderAvailabilityStore(client: nil, accountSession: accounts, catalog: catalog, flags: flags, userDefaults: defaults),
            flags: flags,
            channels: FakeClubChannels()
        )

        // Hydrate cache with 1 RPC call.
        _ = try await clubs.fetchClubBundle(clubId: "club-1")
        #expect(server.requests.filter { $0.resource == "rpc/fetch_club_bundle" }.count == 1)

        // Initial baseline sets disclosure version without dirtying cache.
        clubs.applyHomeDisclosureHint(version: 10, unreadCount: 1)
        #expect(clubs.hasUnseenClubActivity)
        clubs.clearClubNotificationBadge()
        #expect(!clubs.hasUnseenClubActivity)

        // Same version does NOT re-activate badge after dismissal or invalidate cached club bundle.
        clubs.applyHomeDisclosureHint(version: 10, unreadCount: 1)
        #expect(!clubs.hasUnseenClubActivity)
        _ = try await clubs.fetchClubBundle(clubId: "club-1")
        #expect(server.requests.filter { $0.resource == "rpc/fetch_club_bundle" }.count == 1)

        // Version bump invalidates cached bundle and sets unseen badge again.
        clubs.applyHomeDisclosureHint(version: 11, unreadCount: 2)
        #expect(clubs.hasUnseenClubActivity)
        _ = try await clubs.fetchClubBundle(clubId: "club-1")
        #expect(server.requests.filter { $0.resource == "rpc/fetch_club_bundle" }.count == 2)
    }

    @Test("TasteDeckTouchZones preserves scroll-hosted downward guard while allowing explicit downward deck swipe")
    func downwardSwipeGesturePolicy() {
        let downwardTranslation = CGPoint(x: 4, y: 42)
        let downwardVelocity = CGPoint(x: 20, y: 400)
        // Default (scroll-hosted / 5-arg legacy behavior) yields downward drags to scroll container.
        #expect(!TasteDeckTouchZones.shouldBeginCardPan(
            startLocalX: 160,
            cardWidth: 320,
            compactContainer: true,
            translation: downwardTranslation,
            velocity: downwardVelocity
        ))
        // Explicit Deck pan overlay enables swipe-down NOT FOR ME.
        #expect(TasteDeckTouchZones.shouldBeginCardPan(
            startLocalX: 160,
            cardWidth: 320,
            compactContainer: true,
            translation: downwardTranslation,
            velocity: downwardVelocity,
            allowDownwardSwipe: true
        ))
    }

    @Test("SearchStore 4-layer cache reuses .all slices, short-circuits exhaustive prefixes, and matches local previews")
    func searchStoreFourLayerCachingAndPreview() async throws {
        let server = StubServer()
        defer { server.shutDown() }
        let rpcCount = Mutex(0)
        server.respond { req in
            guard req.resource == "rpc/search_media_page_v1" else { return .emptyArray }
            rpcCount.withLock { $0 += 1 }
            return .json("""
            {
              "anime_items": [
                {"id": 10, "title_english": "Frieren: Beyond Journey's End", "popularity": 95000, "rank": 500.0},
                {"id": 11, "title_english": "Fullmetal Alchemist", "popularity": 99000, "rank": 400.0}
              ],
              "manga_items": [
                {"id": 20, "title_english": "Frieren Manga", "popularity": 80000, "rank": 450.0}
              ],
              "hidden_adult_anime": 0,
              "hidden_adult_manga": 0,
              "has_more_anime": false,
              "has_more_manga": false,
              "exhaustive_prefix_safe": true
            }
            """)
        }

        let search = SearchStore(client: StubSupabase.makeClient(server: server))
        await search.executeInstantSearch(query: "Fri", mode: .combined, filters: nil)
        #expect(rpcCount.withLock { $0 } == 1)
        #expect(search.searchAnimeItems.count == 2)
        #expect(search.searchMangaItems.count == 1)

        // Switching combined -> anime reuses `.all` slice synchronously (0 network calls).
        let sliceOutcome = search.prepareInstantSearch(query: "Fri", mode: .anime, filters: nil)
        #expect(sliceOutcome == .cacheHit)
        #expect(search.searchAnimeItems.count == 2)
        #expect(search.searchMangaItems.isEmpty)
        #expect(rpcCount.withLock { $0 } == 1)

        // Extending exhaustive prefix ("Fri" -> "Frier") short-circuits without hitting DB.
        let prefixOutcome = search.prepareInstantSearch(query: "Frier", mode: .anime, filters: nil)
        #expect(prefixOutcome == .shortCircuited)
        #expect(search.searchAnimeItems.map(\.id) == [10])
        #expect(rpcCount.withLock { $0 } == 1)

        // Local preview filters cached pool from 1 character onward.
        let preview = EditorialSearchView.localPreviewMatches(
            query: "Frieren",
            scope: .all,
            anime: search.searchAnimeItems,
            manga: [try JSONDecoder().decode(MangaCard.self, from: Data(#"{"id":20,"title_english":"Frieren Manga","popularity":80000}"#.utf8))]
        )
        #expect(preview.count == 2)
    }
}
