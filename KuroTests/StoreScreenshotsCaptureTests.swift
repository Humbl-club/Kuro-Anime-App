import KuroCore
import KuroLibrary
import SwiftUI
import Testing
import UIKit
@testable import Kuro

/// App Store Connect screenshot generator in the Japanese Dentoshoku palette.
///
/// Guarded by `KURO_CAPTURE_STORE_SHOTS=1` (`TEST_RUNNER_KURO_CAPTURE_STORE_SHOTS=1` in xcodebuild)
/// so ordinary `KuroTests` runs skip in ~1 ms without touching disk or spawning UI windows.
/// No network: every graph uses `StubServer` + `FakeLibraryBackend` + in-memory `URLCache` artwork.
@Suite(
    "App Store screenshot capture",
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["KURO_CAPTURE_STORE_SHOTS"] == "1"),
    .timeLimit(.minutes(10))
)
@MainActor
struct StoreScreenshotsCaptureTests {
    private static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static let outDir: URL = repo
        .appendingPathComponent(".codex-artifacts/screenshots-2026-12-08", isDirectory: true)

    private struct DeviceSpec: Sendable {
        let slug: String
        let pointSize: CGSize
        let scale: CGFloat
        let sizeClass: UserInterfaceSizeClass

        var pixelWidth: Int { Int((pointSize.width * scale).rounded()) }
        var pixelHeight: Int { Int((pointSize.height * scale).rounded()) }
    }

    private struct LocaleSpec: Sendable {
        let code: String
        let appleLanguage: String
        let appleLocale: String
        let regionCode: String
    }

    private static let devices: [DeviceSpec] = [
        DeviceSpec(slug: "iphone-6.9", pointSize: CGSize(width: 430, height: 932), scale: 3, sizeClass: .compact),
        DeviceSpec(slug: "ipad-13", pointSize: CGSize(width: 1024, height: 1366), scale: 2, sizeClass: .regular)
    ]

    private static let locales: [LocaleSpec] = [
        LocaleSpec(code: "en-GB", appleLanguage: "en-GB", appleLocale: "en_GB", regionCode: "GB"),
        LocaleSpec(code: "de-DE", appleLanguage: "de-DE", appleLocale: "de_DE", regionCode: "DE")
    ]

    private static let launchFlags: [String] = [
        "--ff-on=taste_deck_v1",
        "--ff-on=series_foundation_v1",
        "--ff-on=series_home_native_v1",
        "--ff-on=streaming_availability_v1",
        "--ff-on=library_organise_v1",
        "--ff-on=discover_realm_rails_v1",
        "--ff-on=personalized_new_to_you_v1",
        "--ff-on=social_activity_v1",
        "--ff-on=clubs_interaction_v2"
    ]

    @Test("Render 6 Dentoshoku store screenshots for en-GB and de-DE across iPhone 6.9 and iPad 13")
    func captureAll() async throws {
        await Self.seedArtwork()

        for locale in Self.locales {
            let switched = try await withLocale(locale) {
                for device in Self.devices {
                    let targetDir = Self.outDir
                        .appendingPathComponent(locale.code, isDirectory: true)
                        .appendingPathComponent(device.slug, isDirectory: true)
                    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

                    try await captureHome(locale: locale, device: device, outDir: targetDir)
                    try await captureDiscover(locale: locale, device: device, outDir: targetDir)
                    try await captureDetail(locale: locale, device: device, outDir: targetDir)
                    try await captureCollection(locale: locale, device: device, outDir: targetDir)
                    try await captureTaste(locale: locale, device: device, outDir: targetDir)
                    try await captureClubs(locale: locale, device: device, outDir: targetDir)
                }
            }
            #expect(switched, "Locale override failed for \(locale.code)")
        }
    }

    // MARK: - 01 Home

    private func captureHome(locale: LocaleSpec, device: DeviceSpec, outDir: URL) async throws {
        let harness = try StoreHarness(responder: { _ in .emptyArray }, flags: Self.launchFlags)
        await harness.signIn(entries: Self.collectionLibraryEntries())
        harness.graph.home.seedForVisualQA(anime: Self.homeAnimeBundle(), manga: Self.homeMangaBundle(), medium: "anime")
        harness.graph.clubs.myClubs = Self.clubListRows()

        let view = VStack(spacing: 0) {
            Self.masthead(section: .home, width: device.pointSize.width)
            HomeView(skipNetworkLoad: true)
        }
        .background(Color.kuroCanvasPage.ignoresSafeArea())

        let window = Self.makeWindow(
            Self.inject(view, graph: harness.graph, device: device, locale: locale),
            device: device
        )
        try? await Task.sleep(for: .milliseconds(1_200))
        Self.writePNG(window, device: device, to: outDir.appendingPathComponent("01_Home.png"))
        Self.closeWindow(window)
        await harness.tearDown()
    }

    // MARK: - 02 Discover

    private func captureDiscover(locale: LocaleSpec, device: DeviceSpec, outDir: URL) async throws {
        let harness = try StoreHarness(
            responder: { request in
                switch request.resource ?? "" {
                case "rpc/discover_bundle":
                    return .json(DUFixture.bundleJSON())
                case "rpc/fetch_daily_feature":
                    return .json(DUFixture.dailyFeatureJSON())
                case "rpc/fetch_personalized_new_to_you":
                    return .json("[]")
                case "rpc/fetch_discover_realm_shelves":
                    return .json("[]")
                case "rpc/fetch_discover_because_you":
                    return .json("[]")
                default:
                    return .emptyArray
                }
            },
            flags: Self.launchFlags
        )
        await harness.signIn(entries: Self.collectionLibraryEntries())

        let visitsSuite = "kuro.store-shots.visits.\(UUID().uuidString)"
        let visits = try #require(UserDefaults(suiteName: visitsSuite))
        defer { visits.removePersistentDomain(forName: visitsSuite) }

        var ledger = DiscoverVisitLedger()
        let past = Date().addingTimeInterval(-2 * 86_400)
        ledger.commit(seen: [
            "animeNewToYou": [15, 20, 23, 25, 26].map { MediaKey(kind: .anime, id: $0) },
            "animeTrending": [4, 42, 17, 27, 6, 29, 44, 40, 39].map { MediaKey(kind: .anime, id: $0) },
            "animeEssentials": [1, 10, 9, 11, 7].map { MediaKey(kind: .anime, id: $0) }
        ], at: past)
        ledger.save(defaults: visits, userId: LifecycleFixtures.userA)

        let view = VStack(spacing: 0) {
            Self.masthead(section: .discover, width: device.pointSize.width)
            EditorialDiscoverView(issue: .constant(.all), onOpenSearch: {})
        }
        .background(Color.kuroCanvasHome.ignoresSafeArea())

        let window = Self.makeWindow(
            Self.inject(view, graph: harness.graph, device: device, locale: locale, visits: visits),
            device: device
        )
        try? await Task.sleep(for: .milliseconds(2_200))
        Self.writePNG(window, device: device, to: outDir.appendingPathComponent("02_Discover.png"))
        Self.closeWindow(window)
        await harness.tearDown()
    }

    // MARK: - 03 Detail + Watchboard

    private func captureDetail(locale: LocaleSpec, device: DeviceSpec, outDir: URL) async throws {
        let harness = try StoreHarness(responder: { _ in .emptyArray }, flags: Self.launchFlags)
        await harness.signIn(entries: [
            FakeLibraryBackend.entry(.anime, 2, rowId: 2, status: .current, progress: 12)
        ])
        harness.graph.availability.userStreamingRegionOverride = locale.regionCode
        harness.graph.clubs.myClubs = Self.clubListRows()

        let anime = try Self.detailAnime()
        let detailContent = try Self.detailContent()
        let page = AnimeDetailPage(anime: anime, preview: detailContent)
            .background(Color.kuroCanvasPage.ignoresSafeArea())

        let window = Self.makeWindow(
            Self.inject(page, graph: harness.graph, device: device, locale: locale),
            device: device
        )
        try? await Task.sleep(for: .milliseconds(1_600))
        if device.sizeClass == .compact {
            Self.scroll(window, to: 185)
            try? await Task.sleep(for: .milliseconds(500))
        }
        Self.writePNG(window, device: device, to: outDir.appendingPathComponent("03_Detail.png"))
        Self.closeWindow(window)
        await harness.tearDown()
    }

    // MARK: - 04 Collection + Custom Lists

    private func captureCollection(locale: LocaleSpec, device: DeviceSpec, outDir: URL) async throws {
        let feedJSON = Self.collectionFeedJSON()
        let listsJSON = Self.customListsJSON(german: locale.code.hasPrefix("de"))
        let airingJSON = Self.userAiringNextJSON()
        let harness = try StoreHarness(
            responder: { request in
                switch request.resource ?? "" {
                case "rpc/collection_feed_page":
                    return .json(feedJSON)
                case "rpc/custom_lists_v1":
                    return .json(listsJSON)
                case "rpc/library_tag_index_v1":
                    return .json(#"[{"medium":"anime","media_id":401,"tags":["comfort"]},{"medium":"anime","media_id":402,"tags":["atmospheric"]}]"#)
                case "rpc/user_airing_next":
                    return .json(airingJSON)
                default:
                    return .emptyArray
                }
            },
            flags: Self.launchFlags
        )
        await harness.signIn(entries: Self.collectionLibraryEntries())

        let previousMedium = UserDefaults.standard.string(forKey: "kuro.folio.medium")
        let previousDensity = UserDefaults.standard.string(forKey: "kuro.folio.density.anime.v2")
        UserDefaults.standard.set("anime", forKey: "kuro.folio.medium")
        UserDefaults.standard.set("shelf", forKey: "kuro.folio.density.anime.v2")
        defer {
            if let previousMedium {
                UserDefaults.standard.set(previousMedium, forKey: "kuro.folio.medium")
            } else {
                UserDefaults.standard.removeObject(forKey: "kuro.folio.medium")
            }
            if let previousDensity {
                UserDefaults.standard.set(previousDensity, forKey: "kuro.folio.density.anime.v2")
            } else {
                UserDefaults.standard.removeObject(forKey: "kuro.folio.density.anime.v2")
            }
        }

        let view = VStack(spacing: 0) {
            Self.masthead(section: .collection, width: device.pointSize.width)
            EditorialCollectionView(onOpenBrowsePage: {})
        }
        .background(Color.kuroCanvasPage.ignoresSafeArea())

        let window = Self.makeWindow(
            Self.inject(view, graph: harness.graph, device: device, locale: locale),
            device: device
        )
        try? await Task.sleep(for: .milliseconds(1_800))
        Self.writePNG(window, device: device, to: outDir.appendingPathComponent("04_Collection.png"))
        Self.closeWindow(window)
        await harness.tearDown()
    }

    // MARK: - 05 Taste Deck

    private func captureTaste(locale: LocaleSpec, device: DeviceSpec, outDir: URL) async throws {
        let deckJSON = Self.tasteDeckJSON()
        let harness = try StoreHarness(
            responder: { request in
                switch request.resource ?? "" {
                case "rpc/fetch_taste_deck_batch", "rpc/fetch_taste_deck_batch_v3":
                    return .json(deckJSON)
                case "rpc/fetch_my_taste_profile":
                    return .json(#"[{"vector":{"genres":{"Drama":0.92,"Fantasy":0.84,"Mystery":0.76},"confidence":0.82,"event_count":42},"updated_at":"2026-12-07T18:00:00Z"}]"#)
                default:
                    return .emptyArray
                }
            },
            flags: Self.launchFlags
        )
        await harness.signIn(entries: Self.collectionLibraryEntries())

        let view = VStack(spacing: 0) {
            Self.masthead(section: .taste, width: device.pointSize.width)
            TastePicksView(medium: .constant(.anime))
        }
        .background(Color.kuroCanvasPage.ignoresSafeArea())

        let window = Self.makeWindow(
            Self.inject(view, graph: harness.graph, device: device, locale: locale),
            device: device
        )
        try? await Task.sleep(for: .milliseconds(1_800))
        Self.writePNG(window, device: device, to: outDir.appendingPathComponent("05_Taste.png"))
        Self.closeWindow(window)
        await harness.tearDown()
    }

    // MARK: - 06 Clubs (Tetsukon Room + Watchlist + Polls)

    private func captureClubs(locale: LocaleSpec, device: DeviceSpec, outDir: URL) async throws {
        let bundleJSON = ClubsAfterSnapshotTests.richClubBundleJSON(role: "owner")
        let harness = try StoreHarness(
            responder: { request in
                switch request.resource ?? "" {
                case "rpc/fetch_club_bundle":
                    return .json(bundleJSON)
                default:
                    return .emptyArray
                }
            },
            flags: Self.launchFlags
        )
        await harness.signIn(entries: Self.collectionLibraryEntries())

        let host = JourneyHost(navigator: JourneyNavigator(root: .club(id: "c1")))
        let window = Self.makeWindow(
            Self.inject(host, graph: harness.graph, device: device, locale: locale, withRoutes: false),
            device: device
        )
        try? await Task.sleep(for: .milliseconds(2_000))
        Self.writePNG(window, device: device, to: outDir.appendingPathComponent("06_Clubs.png"))
        Self.closeWindow(window)
        await harness.tearDown()
    }

    // MARK: - Rendering & Environment

    private static func masthead(section: KuroMainView.Section, width: CGFloat) -> some View {
        KuroHeaderNew(
            selection: .constant(section),
            showProfileSheet: .constant(false),
            showSearchSheet: .constant(false),
            onPicture: false,
            tasteMedium: .anime,
            discoverIssue: .all,
            pagerWidth: width
        )
    }

    private static func inject<V: View>(
        _ view: V,
        graph: AppGraph,
        device: DeviceSpec,
        locale: LocaleSpec,
        visits: UserDefaults? = nil,
        withRoutes: Bool = true
    ) -> AnyView {
        var base = AnyView(
            view
                .environment(graph.identity)
                .environment(graph.guest)
                .environment(graph.auth)
                .environment(graph.session)
                .environment(graph.library)
                .environment(graph.libraryActions)
                .environment(graph.home)
                .environment(graph.catalog)
                .environment(graph.search)
                .environment(graph.discovery)
                .environment(graph.recommendations)
                .environment(graph.releases)
                .environment(graph.social)
                .environment(graph.availability)
                .environment(graph.commerce)
                .environment(graph.clubs)
                .environment(graph.collection)
                .environment(graph.upNext)
                .environment(graph.libraryTags)
                .environment(graph.customLists)
                .environment(graph.imports)
                .environment(graph.taste)
                .environment(graph.support)
                .environment(graph.banner)
                .environment(graph.flags)
                .environment(graph.interactionTelemetry)
                .environment(graph.outboundLinks)
                .environment(graph.artworkMaterials)
                .environment(graph.songPreview)
                .environment(graph.freshness)
                .environment(NetworkMonitor())
                .environment(\.horizontalSizeClass, device.sizeClass)
                .environment(\.locale, Locale(identifier: locale.appleLocale))
                .environment(\.scenePhase, .active)
                .environment(\.kuroIsCurrentPagerSection, true)
                .environment(\.kuroFoldMemory, KuroFoldMemory())
        )
        if let visits {
            base = AnyView(base.environment(\.discoverVisitDefaults, visits))
        }
        if withRoutes {
            base = AnyView(base.environment(\.kuroRoutes, KuroRoutes.unhandled))
        }
        return base
    }

    private static func makeWindow(_ view: AnyView, device: DeviceSpec) -> UIWindow {
        let size = device.pointSize
        let host = UIHostingController(rootView: view.frame(width: size.width, height: size.height))
        host.safeAreaRegions = []
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = host
        window.isHidden = false
        window.makeKey()
        host.view.bounds = CGRect(origin: .zero, size: size)
        host.view.backgroundColor = UIColor(Color.kuroCanvasPage)
        host.view.layoutIfNeeded()
        return window
    }

    private static func closeWindow(_ window: UIWindow) {
        window.rootViewController?.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
    }

    private static func scroll(_ window: UIWindow, to y: CGFloat) {
        var stack: [UIView] = [window]
        var best: UIScrollView?
        while let view = stack.popLast() {
            if let scroll = view as? UIScrollView, scroll.window != nil, !scroll.isHidden,
               scroll.bounds.width >= window.bounds.width * 0.5,
               scroll.contentSize.height > scroll.bounds.height {
                if best == nil || scroll.contentSize.height > (best?.contentSize.height ?? 0) {
                    best = scroll
                }
            }
            stack.append(contentsOf: view.subviews)
        }
        guard let target = best else { return }
        let maxY = max(0, target.contentSize.height - target.bounds.height)
        target.setContentOffset(CGPoint(x: 0, y: min(y, maxY)), animated: false)
        window.layoutIfNeeded()
    }

    private static func writePNG(_ window: UIWindow, device: DeviceSpec, to url: URL) {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = device.scale
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: device.pointSize, format: format).image { context in
            if !window.drawHierarchy(in: CGRect(origin: .zero, size: device.pointSize), afterScreenUpdates: true) {
                window.layer.render(in: context.cgContext)
            }
        }
        if let cg = image.cgImage {
            #expect(cg.width == device.pixelWidth, "\(url.lastPathComponent) expected width \(device.pixelWidth), got \(cg.width)")
            #expect(cg.height == device.pixelHeight, "\(url.lastPathComponent) expected height \(device.pixelHeight), got \(cg.height)")
        }
        guard let data = image.pngData() else {
            Issue.record("PNG encode failed for \(url.path)")
            return
        }
        do {
            try data.write(to: url)
            #expect(FileManager.default.fileExists(atPath: url.path))
        } catch {
            Issue.record("PNG write failed for \(url.path): \(error)")
        }
    }

    private func withLocale(_ spec: LocaleSpec, _ body: () async throws -> Void) async throws -> Bool {
        let defaults = UserDefaults.standard
        let previous = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var override = previous
        override["AppleLanguages"] = [spec.appleLanguage]
        override["AppleLocale"] = spec.appleLocale
        defaults.setVolatileDomain(override, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(previous, forName: UserDefaults.argumentDomain) }

        let wantsGerman = spec.code.hasPrefix("de")
        guard KuroLocale.isGerman == wantsGerman else { return false }
        try await body()
        return true
    }

    // MARK: - Offline Artwork & Fixtures

    private static let artFiles: [String] = [
        "anime0.jpg", "anime1.jpg", "anime2.jpg", "anime3.jpg",
        "anime0-banner.jpg", "anime1-banner.jpg", "anime3-banner.jpg",
        "manga0.jpg", "manga1.jpg", "manga2.jpg", "manga3.jpg",
        "manga0-banner.jpg", "manga1-banner.jpg", "manga3-banner.jpg",
        "journal-anime-12-cover.jpg", "journal-anime-16-cover.jpg", "journal-anime-22-cover.jpg",
        "journal-anime-15-banner.jpg", "journal-anime-22-banner.jpg",
        "journal-manga-13-cover.jpg", "journal-manga-16-cover.jpg", "journal-manga-23-cover.jpg",
        "detail-character-21.png", "detail-character-22.png", "detail-character-23.png", "detail-character-24.png"
    ]

    private static func art(_ file: String) -> String { "https://visual-fixture.invalid/" + file }

    private static func seedArtwork() async {
        for file in artFiles {
            guard let data = try? Data(contentsOf: repo.appendingPathComponent("tools/design-directions/assets/" + file)),
                  let url = URL(string: art(file)),
                  let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": file.hasSuffix("png") ? "image/png" : "image/jpeg"]
                  ) else { continue }
            URLCache.shared.storeCachedResponse(
                CachedURLResponse(response: response, data: data, storagePolicy: .allowedInMemoryOnly),
                for: URLRequest(url: url)
            )
        }
    }

    private static func collectionLibraryEntries() -> [LibraryEntry] {
        [
            FakeLibraryBackend.entry(.anime, 401, rowId: 1001, status: .current, progress: 12),
            FakeLibraryBackend.entry(.anime, 402, rowId: 1002, status: .current, progress: 7),
            FakeLibraryBackend.entry(.anime, 403, rowId: 1003, status: .current, progress: 18),
            FakeLibraryBackend.entry(.anime, 405, rowId: 1004, status: .current, progress: 6),
            FakeLibraryBackend.entry(.anime, 406, rowId: 1005, status: .completed, progress: 26, verdict: .masterpiece),
            FakeLibraryBackend.entry(.anime, 407, rowId: 1006, status: .planning, progress: 0),
            FakeLibraryBackend.entry(.manga, 501, rowId: 2001, status: .current, progress: 61),
            FakeLibraryBackend.entry(.manga, 504, rowId: 2002, status: .current, progress: 140)
        ]
    }

    private static func homeAnimeBundle() -> HomeBundle {
        let data = Data("""
        {
          "medium":"anime","window_days":7,"home_revision":1,
          "active":[
            {"media_id":401,"list_type":"WATCHING","progress":12,"server_revision":2,
             "lifecycle_id":"11111111-1111-4111-8111-111111111111","title":"Frieren: Beyond Journey's End",
             "cover_image":"\(art("anime2.jpg"))","cover_image_large":"\(art("anime2.jpg"))","banner_image":"\(art("anime0-banner.jpg"))",
             "format":"TV","episodes":28,"section_ordinal":1,"section_kind":"season","section_name":"Season 1"},
            {"media_id":402,"list_type":"WATCHING","progress":7,"server_revision":3,
             "lifecycle_id":"22222222-2222-4222-8222-222222222222","title":"Mushishi",
             "cover_image":"\(art("journal-anime-12-cover.jpg"))","cover_image_large":"\(art("journal-anime-12-cover.jpg"))","banner_image":"\(art("journal-anime-22-banner.jpg"))",
             "format":"TV","episodes":26,"section_ordinal":1,"section_kind":"season","section_name":"Season 1"},
            {"media_id":405,"list_type":"WATCHING","progress":6,"server_revision":1,
             "lifecycle_id":"33333333-3333-4333-8333-333333333333","title":"Mob Psycho 100",
             "cover_image":"\(art("anime3.jpg"))","cover_image_large":"\(art("anime3.jpg"))","banner_image":"\(art("anime3-banner.jpg"))",
             "format":"TV","episodes":12,"section_ordinal":1,"section_kind":"season","section_name":"Season 1"}
          ],
          "upcoming":[
            {"event_id":"anime-day-1","media_id":407,"title":"Dandadan","precision":"day","source_local_date":"2026-12-09","unit_label":"Episode 8"},
            {"event_id":"anime-day-2","media_id":401,"title":"Frieren: Beyond Journey's End","precision":"day","source_local_date":"2026-12-11","unit_label":"Episode 13"}
          ],
          "pending":[],
          "schedule_state":"ok","next_cursor":null,
          "club":{"state":"ready","label":"Sunday Club","items":[
            {"comment_id":"c1","media_id":401,"media_type":"ANIME","text":"Episode 10 is the one. Watch it with the lights off.",
             "display_name":"Mina","spoiler_scope":"none","created_at":"2026-12-07T20:00:00Z"}
          ]}
        }
        """.utf8)
        return try! JSONDecoder().decode(HomeBundle.self, from: data)
    }

    private static func homeMangaBundle() -> HomeBundle {
        let data = Data("""
        {
          "medium":"manga","window_days":7,"home_revision":1,
          "active":[
            {"media_id":501,"list_type":"READING","progress":61,"server_revision":2,
             "lifecycle_id":"44444444-4444-4444-8444-444444444444","title":"Chainsaw Man",
             "cover_image":"\(art("manga0.jpg"))","cover_image_large":"\(art("manga0.jpg"))","banner_image":"\(art("manga0-banner.jpg"))",
             "chapters":120}
          ],
          "upcoming":[],
          "pending":[],
          "schedule_state":"ok","next_cursor":null,
          "club":{"state":"ready","label":"Sunday Club","items":[]}
        }
        """.utf8)
        return try! JSONDecoder().decode(HomeBundle.self, from: data)
    }

    private static func clubListRows() -> [ClubListRow] {
        try! JSONDecoder().decode([ClubListRow].self, from: Data(ClubsAfterSnapshotTests.clubListRowsJSON().utf8))
    }

    private static func detailAnime() throws -> Anime {
        let object: [String: Any] = [
            "id": 2,
            "is_adult": false,
            "genres": ["Adventure", "Drama", "Fantasy"],
            "created_at": 0,
            "updated_at": 0,
            "title_english": "Frieren: Beyond Journey's End",
            "title_romaji": "Sousou no Frieren",
            "cover_image_large": art("anime2.jpg"),
            "banner_image": art("anime0-banner.jpg"),
            "cover_image_color": "#4A6E8A",
            "format": "TV",
            "status": "FINISHED",
            "episodes": 28,
            "season_year": 2023,
            "average_score": 91,
            "description": "After a ten-year quest to defeat the Demon King, the elven mage Frieren begins a quiet journey northward to understand the humans she once travelled beside."
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(Anime.self, from: data)
    }

    private static func detailContent() throws -> AnimeDetailContent {
        var content = AnimeDetailContent()
        content.episodes = (10...14).map { number in
            Episode(
                id: 2_000 + number,
                animeId: 2,
                number: number,
                title: number == 13 ? "Aversion to One's Own Kind" : nil,
                titleRomaji: nil,
                description: number == 13 ? "Frieren stops at a northern village where memories linger longer than stone." : nil,
                airDate: nil,
                airAt: nil,
                thumbnail: nil,
                duration: 24,
                isFiller: false,
                isRecap: false,
                isMixed: false,
                fillerSource: nil,
                streamUrl: nil,
                streamSite: nil,
                createdAt: Date(timeIntervalSince1970: 0),
                updatedAt: Date(timeIntervalSince1970: 0)
            )
        }
        content.studios = [Studio(id: 11, name: "Madhouse", isAnimationStudio: true, siteUrl: nil, favourites: nil)]
        content.staff = [
            (staff: Staff(id: 1, nameFull: "Kanehito Yamada", nameNative: nil, imageLarge: nil, description: nil, primaryOccupations: nil), role: "Original Creator"),
            (staff: Staff(id: 2, nameFull: "Keiichiro Saito", nameNative: nil, imageLarge: nil, description: nil, primaryOccupations: nil), role: "Director")
        ]
        content.characters = [
            ("Frieren", 22),
            ("Fern", 21),
            ("Stark", 23),
            ("Himmel", 24)
        ].enumerated().map { idx, pair in
            (character: Character(id: idx + 1, nameFull: pair.0, nameNative: nil, imageLarge: art("detail-character-\(pair.1).png"), description: nil, gender: nil, age: nil), role: "MAIN")
        }
        content.globalProviders = [
            ProviderAvailabilityProvider(
                slug: "crunchyroll",
                displayName: "Crunchyroll",
                url: "https://www.crunchyroll.com/series/GG5H5XQX4",
                languages: ["de", "en", "fr", "ja"],
                audioLanguages: ["de", "en", "ja"],
                subtitleLanguages: ["de", "en", "fr"],
                countriesByAudioLang: [
                    "ja": ["DE", "AT", "CH", "GB", "FR", "US", "JP"],
                    "de": ["DE", "AT", "CH"],
                    "en": ["GB", "US", "CA", "AU"]
                ],
                countriesBySubtitleLang: [
                    "de": ["DE", "AT", "CH"],
                    "en": ["DE", "GB", "FR", "US"],
                    "fr": ["FR", "BE", "CH"]
                ],
                isStale: false
            ),
            ProviderAvailabilityProvider(
                slug: "netflix",
                displayName: "Netflix",
                url: "https://www.netflix.com/title/81726714",
                languages: ["de", "en", "ja"],
                audioLanguages: ["ja", "de", "en"],
                subtitleLanguages: ["de", "en"],
                countriesByAudioLang: [
                    "ja": ["DE", "AT", "CH", "GB", "FR", "JP"],
                    "de": ["DE", "AT", "CH"],
                    "en": ["GB"]
                ],
                countriesBySubtitleLang: [
                    "de": ["DE", "AT", "CH"],
                    "en": ["DE", "GB"]
                ],
                isStale: false
            ),
            ProviderAvailabilityProvider(
                slug: "adn",
                displayName: "ADN",
                url: "https://animationdigitalnetwork.com",
                languages: ["fr", "de", "ja"],
                audioLanguages: ["ja"],
                subtitleLanguages: ["fr", "de"],
                countriesByAudioLang: ["ja": ["FR", "DE", "BE"]],
                countriesBySubtitleLang: ["fr": ["FR", "BE"], "de": ["DE"]],
                isStale: false
            )
        ]
        return content
    }

    private static func collectionFeedJSON() -> String {
        let rows: [(Int, String, String, String, Int?, Int?, Int)] = [
            (401, "ANIME", "Frieren: Beyond Journey's End", "anime2.jpg", 28, nil, 91),
            (402, "ANIME", "Mushishi", "journal-anime-12-cover.jpg", 26, nil, 87),
            (403, "ANIME", "Attack on Titan", "anime0.jpg", 25, nil, 85),
            (405, "ANIME", "Mob Psycho 100", "anime3.jpg", 12, nil, 86),
            (501, "MANGA", "Chainsaw Man", "manga0.jpg", nil, 120, 86),
            (504, "MANGA", "Vagabond", "manga3.jpg", nil, 327, 92)
        ]
        let items = rows.enumerated().map { idx, row in
            let format = row.1 == "ANIME" ? "TV" : "MANGA"
            let episodes = row.4.map(String.init) ?? "null"
            let chapters = row.5.map(String.init) ?? "null"
            return """
            {"list_updated_at":"2026-12-07T18:0\(idx):00Z","source_rank":0,"list_row_id":\(1_001 + idx),
             "media_type":"\(row.1)","id":\(row.0),"title_english":"\(row.2)","title_romaji":null,"title_native":null,
             "cover_image_large":"\(art(row.3))","cover_image_medium":"\(art(row.3))","banner_image":null,
             "format":"\(format)","status":"FINISHED","episode_count":\(episodes),"chapter_count":\(chapters),
             "season_year":2023,"start_date_year":2023,"average_score":\(row.6),"popularity":100000,"trending":40,
             "favourites":8000,"genres":["Drama","Fantasy"]}
            """
        }
        return "[" + items.joined(separator: ",") + "]"
    }

    private static func customListsJSON(german: Bool) -> String {
        let listA = german ? "Herbst-Klassiker" : "Autumn Classics"
        let listB = german ? "Ruhige Abende" : "Quiet Evenings"
        return """
        [{"id":"11111111-aaaa-4111-8111-111111111111","name":"\(listA)","created_at":"2026-10-01T10:00:00Z","updated_at":"2026-12-01T10:00:00Z","revision":1,
          "items":[{"item_id":"aaaaaaaa-1111-4111-8111-111111111111","medium":"anime","media_id":401,"position":"1024"},
                   {"item_id":"aaaaaaaa-1111-4111-8111-111111111112","medium":"anime","media_id":402,"position":"2048"}]},
         {"id":"22222222-bbbb-4222-8222-222222222222","name":"\(listB)","created_at":"2026-10-05T10:00:00Z","updated_at":"2026-12-02T10:00:00Z","revision":1,
          "items":[{"item_id":"bbbbbbbb-2222-4222-8222-222222222221","medium":"manga","media_id":504,"position":"1024"}]}]
        """
    }

    private static func userAiringNextJSON() -> String {
        let formatter = ISO8601DateFormatter()
        let next = Date().addingTimeInterval(2 * 86_400)
        return """
        [{"id":401,"next_airing_at":"\(formatter.string(from: next))","next_episode_number":13}]
        """
    }

    private static func tasteDeckJSON() -> String {
        """
        [
          {"media_type":"ANIME","media_id":402,"title":"Mushishi",
           "cover_image_large":"\(art("journal-anime-12-cover.jpg"))","cover_image_medium":"\(art("journal-anime-12-cover.jpg"))",
           "cover_image_color":"#2A6150","genres":["Mystery","Slice of Life","Supernatural"],
           "average_score":87,"format":"TV","year":2005,
           "synopsis":"A wandering researcher walks quiet mountain roads, studying spectral life forms unseen by ordinary eyes.",
           "episodes":26,"chapters":null,"volumes":null,"seasons_count":2,"has_dub":false,"has_sub":true,
           "cluster":"quiet-folklore","stratum":"core","franchise_id":402,"top_tags":["Atmospheric","Episodic","Iyashikei"],"slot":"affinity","rank_score":0.94},
          {"media_type":"ANIME","media_id":406,"title":"Cowboy Bebop",
           "cover_image_large":"\(art("journal-anime-16-cover.jpg"))","cover_image_medium":"\(art("journal-anime-16-cover.jpg"))",
           "cover_image_color":"#1F4470","genres":["Action","Drama","Sci-Fi"],
           "average_score":88,"format":"TV","year":1998,
           "synopsis":"Drifting across the solar system in 2071, the crew of the Bebop chases bounties and outruns the past.",
           "episodes":26,"chapters":null,"volumes":null,"seasons_count":1,"has_dub":true,"has_sub":true,
           "cluster":"neo-noir","stratum":"classic","franchise_id":406,"top_tags":["Jazz","Space Western","Found Family"],"slot":"classic","rank_score":0.91},
          {"media_type":"ANIME","media_id":405,"title":"Mob Psycho 100",
           "cover_image_large":"\(art("anime3.jpg"))","cover_image_medium":"\(art("anime3.jpg"))",
           "cover_image_color":"#C9432B","genres":["Action","Comedy","Supernatural"],
           "average_score":86,"format":"TV","year":2016,
           "synopsis":"A quiet middle schooler keeps immense psychic power bottled up while learning what actually makes someone strong.",
           "episodes":12,"chapters":null,"volumes":null,"seasons_count":3,"has_dub":true,"has_sub":true,
           "cluster":"kinetic-heart","stratum":"modern","franchise_id":405,"top_tags":["Coming of Age","Animation","Heartfelt"],"slot":"stretch","rank_score":0.89}
        ]
        """
    }
}

/// Self-contained stubbed harness for store screenshot rendering (no network, isolated defaults).
@MainActor
private struct StoreHarness {
    let server: StubServer
    let graph: AppGraph
    private let suiteName: String
    private let defaults: UserDefaults
    private var backend: FakeLibraryBackend?

    init(responder: @escaping StubServer.Responder, flags launchArguments: [String]) throws {
        server = StubServer()
        server.respond(with: responder)
        suiteName = "kuro.tests.store-shots.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suiteName))
        let fakeBackend = FakeLibraryBackend()
        backend = fakeBackend
        graph = AppComposition.testingGraph(
            testingUserDefaults: defaults,
            notificationCenter: FakeNotificationCenter(),
            client: StubSupabase.makeClient(server: server),
            libraryBackend: fakeBackend,
            flags: FeatureFlags(userDefaults: defaults, launchArguments: launchArguments)
        )
    }

    func signIn(entries: [LibraryEntry]) async {
        backend?.setRows(entries, for: LifecycleFixtures.userA)
        _ = await graph.session.applySession(userId: LifecycleFixtures.userA, email: "reader@example.com")
        graph.flags.completeFoundationBootstrap(userId: LifecycleFixtures.userA)
        try? await graph.library.refresh()
    }

    func tearDown() async {
        await graph.session.endSession()
        defaults.removePersistentDomain(forName: suiteName)
        server.shutDown()
    }
}
