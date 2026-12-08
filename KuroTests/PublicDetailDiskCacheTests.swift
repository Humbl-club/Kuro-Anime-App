import Foundation
import KuroCore
import Synchronization
import Testing
@testable import Kuro

@MainActor
@Suite("Public detail disk cache & library_realtime_v1 gating", .timeLimit(.minutes(1)))
struct PublicDetailDiskCacheTests {
    private final class TestClock: @unchecked Sendable {
        private let current: Mutex<Date>

        init(_ initial: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
            self.current = Mutex(initial)
        }

        func now() -> Date {
            current.withLock { $0 }
        }

        func advance(by seconds: TimeInterval) {
            current.withLock { $0 = $0.addingTimeInterval(seconds) }
        }
    }

    private func makeTempDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("kuro-detail-cache-tests-\(UUID().uuidString)", isDirectory: true)
    }

    private func makeAnime(id: Int, title: String = "Test Anime", status: String? = "FINISHED") throws -> Anime {
        let statusJSON = status.map { #""status":"\#($0)","# } ?? ""
        let json = """
        {
          "id": \(id),
          "title_english": "\(title)",
          \(statusJSON)
          "is_adult": false,
          "genres": ["Action"],
          "created_at": "2026-01-01T00:00:00Z",
          "updated_at": "2026-01-01T00:00:00Z"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Anime.self, from: Data(json.utf8))
    }

    private func makeManga(id: Int, title: String = "Test Manga", status: String? = "FINISHED") throws -> Manga {
        let statusJSON = status.map { #""status":"\#($0)","# } ?? ""
        let json = """
        {
          "id": \(id),
          "title_english": "\(title)",
          \(statusJSON)
          "is_adult": false,
          "genres": ["Drama"],
          "created_at": "2026-01-01T00:00:00Z",
          "updated_at": "2026-01-01T00:00:00Z"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Manga.self, from: Data(json.utf8))
    }

    private func makeProviders() -> [ProviderAvailabilityProvider] {
        [
            ProviderAvailabilityProvider(
                slug: "crunchyroll",
                displayName: "Crunchyroll",
                url: "https://www.crunchyroll.com/series/123",
                languages: ["de", "ja"],
                audioLanguages: ["de", "ja"],
                subtitleLanguages: ["de"],
                countriesByAudioLang: ["de": ["AT", "CH", "DE"]],
                countriesBySubtitleLang: ["de": ["AT", "DE"]],
                isStale: false
            )
        ]
    }

    // MARK: - Round-trip serialization

    @Test("Round-trip JSON save/load for Anime, Manga, and [ProviderAvailabilityProvider]")
    func roundTripModels() async throws {
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = TestClock()
        let cache = KuroPublicDetailDiskCache(directory: dir, maxEntries: 10, now: { clock.now() })

        let anime = try makeAnime(id: 101, title: "Cowboy Bebop", status: "FINISHED")
        let manga = try makeManga(id: 202, title: "Monster", status: "FINISHED")
        let providers = makeProviders()

        await cache.write(key: "anime_detail_101", value: anime, ttlSeconds: KuroPublicDetailDiskCache.staticTTL)
        await cache.write(key: "manga_detail_202", value: manga, ttlSeconds: KuroPublicDetailDiskCache.staticTTL)
        await cache.write(key: "watch_global_ANIME_101", value: providers, ttlSeconds: KuroPublicDetailDiskCache.watchGlobalTTL)

        let loadedAnime = await cache.read(key: "anime_detail_101", as: Anime.self)
        let loadedManga = await cache.read(key: "manga_detail_202", as: Manga.self)
        let loadedProviders = await cache.read(key: "watch_global_ANIME_101", as: [ProviderAvailabilityProvider].self)

        #expect(loadedAnime?.id == 101)
        #expect(loadedAnime?.titleEnglish == "Cowboy Bebop")
        #expect(loadedAnime?.status == "FINISHED")
        #expect(loadedManga?.id == 202)
        #expect(loadedManga?.titleEnglish == "Monster")
        #expect(loadedProviders == providers)
    }

    // MARK: - TTL enforcement

    @Test("TTL enforcement: 2h for RELEASING vs 12h for FINISHED")
    func ttlEnforcement() async throws {
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = TestClock()
        let cache = KuroPublicDetailDiskCache(directory: dir, maxEntries: 10, now: { clock.now() })

        let releasingTTL = KuroPublicDetailDiskCache.ttl(forMediaStatus: "RELEASING")
        let finishedTTL = KuroPublicDetailDiskCache.ttl(forMediaStatus: "FINISHED")
        #expect(releasingTTL == 2 * 3600)
        #expect(finishedTTL == 12 * 3600)
        #expect(KuroPublicDetailDiskCache.watchGlobalTTL == 6 * 3600)

        let releasing = try makeAnime(id: 1, title: "Airing", status: "RELEASING")
        let finished = try makeAnime(id: 2, title: "Done", status: "FINISHED")

        await cache.write(key: "anime_detail_1", value: releasing, ttlSeconds: releasingTTL)
        await cache.write(key: "anime_detail_2", value: finished, ttlSeconds: finishedTTL)

        // Just before 2h: both remain fresh.
        clock.advance(by: 2 * 3600 - 1)
        #expect(await cache.read(key: "anime_detail_1", as: Anime.self)?.id == 1)
        #expect(await cache.read(key: "anime_detail_2", as: Anime.self)?.id == 2)

        // At 2h: RELEASING expires, FINISHED stays fresh.
        clock.advance(by: 1)
        #expect(await cache.read(key: "anime_detail_1", as: Anime.self) == nil)
        #expect(await cache.read(key: "anime_detail_2", as: Anime.self)?.id == 2)

        // Just before 12h: FINISHED still fresh; at 12h: FINISHED expires.
        clock.advance(by: 10 * 3600 - 1)
        #expect(await cache.read(key: "anime_detail_2", as: Anime.self)?.id == 2)
        clock.advance(by: 1)
        #expect(await cache.read(key: "anime_detail_2", as: Anime.self) == nil)
    }

    // MARK: - LRU eviction

    @Test("LRU eviction keeps touched entry 1 alive while evicting entry 2 when maxEntries is 3")
    func lruEviction() async throws {
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = TestClock()
        let cache = KuroPublicDetailDiskCache(directory: dir, maxEntries: 3, now: { clock.now() })

        await cache.write(key: "anime_detail_1", value: try makeAnime(id: 1), ttlSeconds: KuroPublicDetailDiskCache.staticTTL)
        clock.advance(by: 10)
        await cache.write(key: "anime_detail_2", value: try makeAnime(id: 2), ttlSeconds: KuroPublicDetailDiskCache.staticTTL)
        clock.advance(by: 10)
        await cache.write(key: "anime_detail_3", value: try makeAnime(id: 3), ttlSeconds: KuroPublicDetailDiskCache.staticTTL)

        // Touch entry 1 so entry 2 becomes least recently used.
        clock.advance(by: 10)
        #expect(await cache.read(key: "anime_detail_1", as: Anime.self)?.id == 1)

        // Writing entry 4 evicts entry 2.
        clock.advance(by: 10)
        await cache.write(key: "anime_detail_4", value: try makeAnime(id: 4), ttlSeconds: KuroPublicDetailDiskCache.staticTTL)

        #expect(await cache.entryCount() == 3)
        #expect(await cache.read(key: "anime_detail_1", as: Anime.self)?.id == 1)
        #expect(await cache.read(key: "anime_detail_2", as: Anime.self) == nil)
        #expect(await cache.read(key: "anime_detail_3", as: Anime.self)?.id == 3)
        #expect(await cache.read(key: "anime_detail_4", as: Anime.self)?.id == 4)
    }

    // MARK: - Corrupt JSON cleanup

    @Test("Corrupt JSON returns nil gracefully and removes the corrupt cache file")
    func corruptFileCleanup() async throws {
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let corruptURL = dir.appendingPathComponent("anime_detail_999.json", isDirectory: false)
        try Data("{not valid json".utf8).write(to: corruptURL, options: .atomic)
        #expect(FileManager.default.fileExists(atPath: corruptURL.path))

        let cache = KuroPublicDetailDiskCache(directory: dir, maxEntries: 10)
        let decoded = await cache.read(key: "anime_detail_999", as: Anime.self)
        #expect(decoded == nil)
        #expect(!FileManager.default.fileExists(atPath: corruptURL.path))

        // Valid envelope containing corrupt inner payload is also cleaned up silently.
        await cache.writeData(key: "anime_detail_998", data: Data("corrupt_payload".utf8), ttlSeconds: 3600)
        let innerCorruptURL = dir.appendingPathComponent("anime_detail_998.json", isDirectory: false)
        #expect(FileManager.default.fileExists(atPath: innerCorruptURL.path))
        #expect(await cache.read(key: "anime_detail_998", as: Anime.self) == nil)
        #expect(!FileManager.default.fileExists(atPath: innerCorruptURL.path))
    }

    // MARK: - Store wiring (CatalogStore & ProviderAvailabilityStore)

    @Test("CatalogStore and ProviderAvailabilityStore serve fresh disk cache without hitting network")
    func storeWiringUsesDiskCacheWithoutNetwork() async throws {
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = TestClock()
        let diskCache = KuroPublicDetailDiskCache(directory: dir, maxEntries: 10, now: { clock.now() })

        let server = StubServer()
        defer { server.shutDown() }
        server.respond { request in
            switch request.resource {
            case "anime":
                return .json(#"[{"id":42,"title_english":"Disk Cached Anime","status":"RELEASING","is_adult":false,"genres":["Action"],"created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z"}]"#)
            case "manga":
                return .json(#"[{"id":77,"title_english":"Disk Cached Manga","status":"FINISHED","is_adult":false,"genres":["Drama"],"created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z"}]"#)
            case "rpc/batch_provider_availability_for_media_v3":
                return .json("""
                    [{"media_type":"ANIME","media_id":42,"providers":[
                      {"slug":"crunchyroll","display_name":"Crunchyroll","url":"https://www.crunchyroll.com/series/42",
                       "languages":["de","ja"],"audio_languages":["de","ja"],"subtitle_languages":["de"],
                       "countries_by_audio_lang":{"de":["DE"]},"countries_by_sub_lang":{"de":["DE"]},"is_stale":false}
                    ]}]
                    """)
            default:
                return .emptyArray
            }
        }

        let suite = "kuro.tests.disk-cache-wiring.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let client = StubSupabase.makeClient(server: server)
        let accounts = AccountSessionCoordinator()
        let flags = FeatureFlags(
            userDefaults: defaults,
            launchArguments: ["--ff-on=streaming_availability_country_v3"]
        )

        // First store cold-fetches from network and writes to disk cache.
        let catalog1 = CatalogStore(client: client, accountSession: accounts, detailDiskCache: diskCache)
        let availability1 = ProviderAvailabilityStore(
            client: client,
            accountSession: accounts,
            catalog: catalog1,
            flags: flags,
            userDefaults: defaults,
            detailDiskCache: diskCache
        )

        #expect(try await catalog1.fetchAnimeById(42)?.titleEnglish == "Disk Cached Anime")
        #expect(try await catalog1.fetchMangaById(77)?.titleEnglish == "Disk Cached Manga")
        let firstProviders = await availability1.fetchGlobalProviderAvailability(mediaType: "ANIME", mediaId: 42)
        #expect(firstProviders.map(\.slug) == ["crunchyroll"])
        #expect(server.requests.count == 3)

        // Second store has empty RAM cache and nil Supabase client: must serve directly from disk cache.
        let catalog2 = CatalogStore(client: nil, accountSession: accounts, detailDiskCache: diskCache)
        let availability2 = ProviderAvailabilityStore(
            client: nil,
            accountSession: accounts,
            catalog: catalog2,
            flags: flags,
            userDefaults: defaults,
            detailDiskCache: diskCache
        )

        #expect(try await catalog2.fetchAnimeById(42)?.titleEnglish == "Disk Cached Anime")
        #expect(try await catalog2.fetchMangaById(77)?.titleEnglish == "Disk Cached Manga")
        let cachedProviders = await availability2.fetchGlobalProviderAvailability(mediaType: "ANIME", mediaId: 42)
        #expect(cachedProviders == firstProviders)
        #expect(server.requests.count == 3)
    }

    // MARK: - FeatureFlags & SessionController gating

    @Test("FeatureFlags.isLibraryRealtimeV1Enabled defaults to false and honors enabled flag")
    func libraryRealtimeFlagDefaultsToFalseAndHonorsTrue() async throws {
        let suite = "kuro.tests.library-realtime-flag.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let offFlags = FeatureFlags(userDefaults: defaults, launchArguments: [])
        #expect(offFlags.isLibraryRealtimeV1Enabled == false)

        let onFlags = FeatureFlags(
            userDefaults: defaults,
            launchArguments: ["--ff-on=library_realtime_v1"]
        )
        #expect(onFlags.isLibraryRealtimeV1Enabled == true)

        let server = StubServer()
        defer { server.shutDown() }
        server.respond { request in
            if request.resource == "feature_flags" {
                return .json(#"[{"flag_name":"library_realtime_v1","enabled":true,"rollout_percentage":100,"target_markets":[],"description":null}]"#)
            }
            return .emptyArray
        }
        let serverFlags = FeatureFlags(userDefaults: defaults, launchArguments: [])
        await serverFlags.refresh(client: StubSupabase.makeClient(server: server), userId: nil)
        #expect(serverFlags.isLibraryRealtimeV1Enabled == true)
    }

    @Test("SessionController gates libraryRealtime on library_realtime_v1 while keeping clubs separate", arguments: [false, true])
    func sessionControllerGatesLibraryRealtime(enabled: Bool) async throws {
        let suite = "kuro.tests.session-realtime-gate.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let server = StubServer()
        defer { server.shutDown() }
        server.respond { request in
            if request.resource == "feature_flags" {
                let row = #"{"flag_name":"library_realtime_v1","enabled":\#(enabled),"rollout_percentage":100,"target_markets":[],"description":null}"#
                return .json("[\(row)]")
            }
            return .emptyArray
        }

        let channels = FakeUserListChannels()
        let graph = AppComposition.testingGraph(
            testingUserDefaults: defaults,
            notificationCenter: FakeNotificationCenter(),
            client: StubSupabase.makeClient(server: server),
            libraryBackend: FakeLibraryBackend(),
            userListChannels: channels,
            libraryRealtimeDebounce: .zero
        )

        await graph.session.handleAuthEvent(
            .initialSession,
            sessionUserId: LifecycleFixtures.userA,
            email: "a@example.com",
            storedSessionUserId: LifecycleFixtures.userA
        )

        // Allow fire-and-forget `libraryRealtime.subscribe()` Task (if started) to run.
        for _ in 0..<20 where channels.made.isEmpty {
            await Task.yield()
        }

        #expect(channels.made.count == (enabled ? 1 : 0))
        await graph.session.endSession()
    }
}
