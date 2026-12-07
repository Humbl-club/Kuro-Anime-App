//
//  DetailProviderLinksTests.swift
//  KuroTests
//
//  The detail pages' watch/read link resolution, owned by ProviderAvailabilityStore
//  (ProviderAvailabilityStore+DetailLinks.swift) since the E5 detail-page decomposition: the real owner
//  over the real supabase-swift client answered in-process (StubPostgREST, no network), with
//  `streaming_availability_v1` on or off through the injected flags. Covers the verified-vs-catalog
//  fallback, the flag-off path, the refresh-requested server write, the progress-keyed primary, the
//  superseded (cancelled) resolution and the single outbound-URL scheme allowlist. The pure item
//  builders keep their own tests (DetailTruthfulnessTests, KuroTests.swift).
//

import Testing
import Foundation
import KuroCore
import Synchronization
@testable import Kuro

/// The user-facing link copy the owner publishes, as the same EN/DE pairs (the host may read German).
@MainActor
private enum DetailLinkCopy {
    static var animeCatalogSubtitle: String {
        KuroLocale.text("From the provider's catalogue. Availability may vary by region.", "Aus dem Katalog des Anbieters. Die Verfügbarkeit kann je nach Region abweichen.")
    }
    static var mangaCatalogSubtitle: String {
        KuroLocale.text("From the provider's catalogue. Reading rights may vary by region and publisher.", "Aus dem Katalog des Anbieters. Leserechte können je nach Region und Verlag abweichen.")
    }
    static var watchRegionNote: String {
        KuroLocale.text("Availability, audio and subtitles may vary by region.", "Verfügbarkeit, Ton und Untertitel können je nach Region abweichen.")
    }
    static var readRegionNote: String {
        KuroLocale.text("Reading availability may vary by region and publisher.", "Die Verfügbarkeit zum Lesen kann je nach Region und Verlag abweichen.")
    }
    static var catalogWhileChecking: String {
        KuroLocale.text("Provider catalogue links for now. Still checking this title.", "Vorerst Links aus Anbieterkatalogen. Dieser Titel wird noch geprüft.")
    }
    static var checkingNow: String {
        KuroLocale.text("Checking where to find it now.", "Wir sehen gerade nach, wo es verfügbar ist.")
    }
    static var lastCheckedPrefix: String { KuroLocale.text("Last checked ", "Zuletzt geprüft ") }
    static var checkedPrefix: String { KuroLocale.text("Checked ", "Geprüft ") }

    /// Every string of a snapshot a reader sees or hears: note, caption, subtitles, badges, labels.
    static func visibleStrings(of snapshot: ProviderLinkSnapshot) -> [String] {
        [snapshot.note, snapshot.statusCaption].compactMap { $0 }
            + snapshot.all.flatMap { [$0.subtitle ?? "", $0.badgeText, $0.accessibilityLabel] }
    }
}

/// A graph whose SDK client talks to a stub server, with `streaming_availability_v1` forced on or off.
@MainActor
private struct DetailLinksHarness {
    let server: StubServer
    let service: AppGraph
    let defaults: TestDefaults

    init(
        streamingAvailability: Bool,
        countryV3: Bool = false,
        responder: @escaping StubServer.Responder
    ) throws {
        defaults = try TestDefaults()
        server = StubServer()
        server.respond(with: responder)
        let flag = "streaming_availability_v1"
        let countryFlag = "streaming_availability_country_v3"
        let flags = FeatureFlags(
            userDefaults: defaults.defaults,
            launchArguments: [
                streamingAvailability ? "--ff-on=\(flag)" : "--ff-off=\(flag)",
                countryV3 ? "--ff-on=\(countryFlag)" : "--ff-off=\(countryFlag)",
            ]
        )
        service = AppComposition.testingGraph(
            testingUserDefaults: defaults.defaults,
            notificationCenter: FakeNotificationCenter(),
            client: StubSupabase.makeClient(server: server),
            flags: flags
        )
    }

    var availability: ProviderAvailabilityStore { service.availability }

    func requests(to resource: String) -> [RecordedRequest] {
        server.requests.filter { $0.resource == resource }
    }

    /// Requests to the availability RPCs (status, provider v2, refresh enqueue).
    var availabilityRPCs: [RecordedRequest] {
        server.requests.filter { ($0.resource ?? "").hasPrefix("rpc/") }
    }

    func tearDown() async {
        await service.session.endSession()
        defaults.tearDown()
        server.shutDown()
    }
}

@MainActor
@Suite("Detail pages: provider links (ProviderAvailability owner)", .timeLimit(.minutes(1)))
struct DetailProviderLinksTests {
    nonisolated static let animeId = 42
    nonisolated static let mangaId = 77
    nonisolated static let crunchyrollURL = "https://www.crunchyroll.com/series/test"
    nonisolated static let netflixURL = "https://www.netflix.com/title/1"

    // MARK: Fixtures

    nonisolated static func externalLinks(_ links: [(id: Int, site: String, url: String)], mediaType: String, mediaId: Int) -> StubResponse {
        let rows: [[String: Any]] = links.enumerated().map { index, link in
            [
                "id": link.id, "media_type": mediaType, "media_id": mediaId, "site": link.site, "url": link.url,
                "language": "en", "color": NSNull(), "priority": index + 1, "is_disabled": false,
                "created_at": ListRowJSON.createdAt, "updated_at": ListRowJSON.updatedAt,
            ]
        }
        return ListRowJSON.response(rows)
    }

    nonisolated static func providerBatch(mediaType: String, mediaId: Int, url: String?, isStale: Bool) -> StubResponse {
        let urlJSON = url.map { "\"\($0)\"" } ?? "null"
        return .json("""
            [{"media_type":"\(mediaType)","media_id":\(mediaId),"providers":[{"slug":"crunchyroll","display_name":"Crunchyroll",
              "url":\(urlJSON),"languages":["ja","en"],"audio_languages":["ja","en"],"subtitle_languages":["en","de"],
              "countries_by_audio_lang":{"en":["US"]},"countries_by_sub_lang":{"de":["DE"]},"is_stale":\(isStale)}]}]
            """)
    }

    /// Refreshed recently: no refresh is enqueued.
    nonisolated static let freshStatus = StubResponse.json(
        #"[{"has_rows":true,"status":"ready","last_refreshed_at":"\#(ListRowJSON.createdAt)","next_refresh_at":null,"stale_days":1}]"#)
    /// Rows 40 days old, status still 'ok': a refresh is enqueued and the status does not turn pending
    /// in this stub (it never changes).
    nonisolated static let staleStatus = StubResponse.json(
        #"[{"has_rows":true,"status":"ok","last_refreshed_at":"\#(ListRowJSON.createdAt)","next_refresh_at":null,"stale_days":40}]"#)
    /// Never refreshed: a refresh is enqueued.
    nonisolated static let missingStatus = StubResponse.json(
        #"[{"has_rows":false,"status":"missing","last_refreshed_at":null,"next_refresh_at":null,"stale_days":null}]"#)

    nonisolated static func episode(number: Int, site: String, url: String) -> StubResponse {
        .json("""
            [{"id":9,"anime_id":\(animeId),"number":\(number),"title":null,"title_romaji":null,"description":null,
              "air_date":null,"air_at":null,"thumbnail":null,"duration":null,"is_filler":false,"is_recap":false,
              "is_mixed":false,"filler_source":null,"stream_url":"\(url)","stream_site":"\(site)",
              "created_at":"\(ListRowJSON.createdAt)","updated_at":"\(ListRowJSON.updatedAt)"}]
            """)
    }

    nonisolated static let animeCatalog = externalLinks(
        [(id: 1, site: "Crunchyroll", url: crunchyrollURL), (id: 2, site: "Netflix", url: netflixURL)],
        mediaType: "ANIME", mediaId: animeId)

    // MARK: Verified vs catalog fallback

    @Test("Verified providers replace the catalog list; with no fresh verified provider the catalog list is the fallback", arguments: [false, true])
    func verifiedVersusCatalogFallback(verifiedIsStale: Bool) async throws {
        let harness = try DetailLinksHarness(streamingAvailability: true) { request in
            switch request.resource {
            case "external_links": return Self.animeCatalog
            case "rpc/get_media_availability_status": return Self.freshStatus
            case "rpc/batch_provider_availability_for_media_v2":
                // No provider URL: the verified item resolves its link from the matching catalog link.
                return Self.providerBatch(mediaType: "ANIME", mediaId: Self.animeId, url: nil, isStale: verifiedIsStale)
            default: return .emptyArray
            }
        }
        _ = harness.service.accountSession.begin(userId: "Test-User-Verified")
        let snapshot = try #require(await harness.availability.resolveWatchLinks(
            animeId: Self.animeId, originalLanguage: "ja", progress: nil, locale: "en_US"))

        if verifiedIsStale {
            #expect(snapshot.all.map(\.title) == ["Crunchyroll", "Netflix"])
            #expect(snapshot.all.allSatisfy { !$0.isVerified })
            #expect(snapshot.all.map(\.subtitle) == Array(repeating: DetailLinkCopy.animeCatalogSubtitle, count: 2))
            #expect(snapshot.note == DetailLinkCopy.catalogWhileChecking)
            #expect(snapshot.statusCaption?.hasPrefix(DetailLinkCopy.lastCheckedPrefix) == true, "\(String(describing: snapshot.statusCaption))")
        } else {
            #expect(snapshot.all.map(\.title) == ["Crunchyroll"])
            #expect(snapshot.all.allSatisfy { $0.isVerified })
            #expect(snapshot.all.first?.url == Self.crunchyrollURL)
            let typedNote = harness.availability.bestProviderAvailabilityNote(
                mediaId: Self.animeId, mediaType: "ANIME", preferredAudioLang: "en",
                preferredSubtitleLang: "en", originalLanguage: "ja")?.displayText
            #expect(typedNote != nil)
            #expect(snapshot.note == typedNote)
            #expect(snapshot.statusCaption?.hasPrefix(DetailLinkCopy.checkedPrefix) == true, "\(String(describing: snapshot.statusCaption))")
        }
        #expect(snapshot.primary == snapshot.all.first)
        // Rulebook §9: no internal word ("verified") reaches the reader, in either branch.
        #expect(DetailLinkCopy.visibleStrings(of: snapshot).allSatisfy { !$0.lowercased().contains("verif") },
                "\(DetailLinkCopy.visibleStrings(of: snapshot))")
        // Fresh status: no refresh was enqueued.
        #expect(harness.requests(to: "rpc/enqueue_media_availability_refresh").isEmpty)
        await harness.tearDown()
    }

    // MARK: Flag off

    @Test("streaming_availability_v1 off: no availability request, catalog links only, the page's region note, no caption (watch and read)")
    func flagOffUsesCatalogOnly() async throws {
        let harness = try DetailLinksHarness(streamingAvailability: false) { request in
            guard request.resource == "external_links" else { return .emptyArray }
            if request.query("media_type") == "eq.MANGA" {
                return Self.externalLinks(
                    [(id: 3, site: "VIZ", url: "https://www.viz.com/x"), (id: 4, site: "MANGA Plus", url: "https://mangaplus.shueisha.co.jp/x")],
                    mediaType: "MANGA", mediaId: Self.mangaId)
            }
            return Self.animeCatalog
        }
        let watch = try #require(await harness.availability.resolveWatchLinks(
            animeId: Self.animeId, originalLanguage: "ja", progress: 2, locale: "en_US"))
        let read = try #require(await harness.availability.resolveReadLinks(mangaId: Self.mangaId, locale: "en_US"))

        #expect(harness.availabilityRPCs.isEmpty, "\(harness.availabilityRPCs)")
        #expect(watch.all.map(\.title) == ["Crunchyroll", "Netflix"])
        #expect(watch.all.allSatisfy { !$0.isVerified })
        #expect(watch.note == DetailLinkCopy.watchRegionNote)
        #expect(watch.statusCaption == nil)
        // Manga ranking: MANGA Plus before VIZ; the primary is the first item.
        #expect(read.all.map(\.title) == ["MANGA Plus", "VIZ"])
        #expect(read.all.allSatisfy { !$0.isVerified })
        #expect(read.all.first?.subtitle == DetailLinkCopy.mangaCatalogSubtitle)
        #expect(read.primary == read.all.first)
        #expect(read.note == DetailLinkCopy.readRegionNote)
        #expect(read.statusCaption == nil)
        await harness.tearDown()
    }

    // MARK: Refresh requested

    @Test("Refresh requested: the enqueue server write happens once, decided from the one status read (caption says refreshing); a second resolution inside the cooldown writes and reads nothing")
    func refreshRequestedWritesOnce() async throws {
        let harness = try DetailLinksHarness(streamingAvailability: true) { request in
            switch request.resource {
            case "external_links":
                return Self.externalLinks([(id: 3, site: "VIZ", url: "https://www.viz.com/x")], mediaType: "MANGA", mediaId: Self.mangaId)
            case "rpc/get_media_availability_status": return Self.missingStatus
            case "rpc/enqueue_media_availability_refresh": return .json("true")
            default: return .emptyArray
            }
        }
        _ = harness.service.accountSession.begin(userId: "Test-User-Refresh")
        let first = try #require(await harness.availability.resolveReadLinks(mangaId: Self.mangaId, locale: "en_US"))

        let writes = harness.requests(to: "rpc/enqueue_media_availability_refresh")
        #expect(writes.count == 1, "\(writes)")
        let write = try #require(writes.first)
        #expect(write.jsonObject?["p_media_type"] as? String == "MANGA")
        #expect(write.jsonObject?["p_media_id"] as? Int == Self.mangaId)
        #expect(write.jsonObject?["p_reason"] as? String == "detail_open")
        // One status read: the enqueue decision reuses it, and a requested refresh is reported by the
        // caption without re-reading the status (it used to be read three times per resolution).
        #expect(harness.requests(to: "rpc/get_media_availability_status").count == 1)
        #expect(harness.requests(to: "rpc/batch_provider_availability_for_media_v2").count == 1)
        #expect(first.statusCaption == DetailLinkCopy.checkingNow)
        #expect(first.note == DetailLinkCopy.catalogWhileChecking)
        #expect(first.all.map(\.title) == ["VIZ"])
        #expect(DetailLinkCopy.visibleStrings(of: first).allSatisfy { !$0.lowercased().contains("verif") },
                "\(DetailLinkCopy.visibleStrings(of: first))")

        // Inside the 10-minute cooldown: no second write, and the caption still says refreshing (the
        // cached status predates the enqueue and still looks stale, so the refresh is still pending).
        let second = try #require(await harness.availability.resolveReadLinks(mangaId: Self.mangaId, locale: "en_US"))
        #expect(harness.requests(to: "rpc/enqueue_media_availability_refresh").count == 1)
        #expect(second.statusCaption == DetailLinkCopy.checkingNow)
        // Same page life: the status, provider v2 answer and external links are reused.
        #expect(harness.requests(to: "rpc/get_media_availability_status").count == 1)
        #expect(harness.requests(to: "rpc/batch_provider_availability_for_media_v2").count == 1)
        #expect(harness.requests(to: "external_links").count == 1)
        await harness.tearDown()
    }

    @Test("A stale title keeps the refreshing caption through the cooldown: rows 40 days old, status 'ok' (no flip to 'Last checked')")
    func staleRowsKeepRefreshingCaption() async throws {
        let harness = try DetailLinksHarness(streamingAvailability: true) { request in
            switch request.resource {
            case "external_links":
                return Self.externalLinks([(id: 3, site: "VIZ", url: "https://www.viz.com/x")], mediaType: "MANGA", mediaId: Self.mangaId)
            case "rpc/get_media_availability_status": return Self.staleStatus
            case "rpc/enqueue_media_availability_refresh": return .json("true")
            default: return .emptyArray
            }
        }
        _ = harness.service.accountSession.begin(userId: "Test-User-Refresh")
        let first = try #require(await harness.availability.resolveReadLinks(mangaId: Self.mangaId, locale: "en_US"))
        let second = try #require(await harness.availability.resolveReadLinks(mangaId: Self.mangaId, locale: "en_US"))

        #expect(harness.requests(to: "rpc/enqueue_media_availability_refresh").count == 1)
        #expect(first.statusCaption == DetailLinkCopy.checkingNow)
        #expect(second.statusCaption == DetailLinkCopy.checkingNow)
        await harness.tearDown()
    }

    @Test("A fresh title never says refreshing: no enqueue, no cooldown, the caption is the status date")
    func freshRowsNeverSayRefreshing() async throws {
        let harness = try DetailLinksHarness(streamingAvailability: true) { request in
            switch request.resource {
            case "external_links":
                return Self.externalLinks([(id: 3, site: "VIZ", url: "https://www.viz.com/x")], mediaType: "MANGA", mediaId: Self.mangaId)
            case "rpc/get_media_availability_status": return Self.freshStatus
            default: return .emptyArray
            }
        }
        _ = harness.service.accountSession.begin(userId: "Test-User-Fresh")
        let snapshot = try #require(await harness.availability.resolveReadLinks(mangaId: Self.mangaId, locale: "en_US"))
        #expect(harness.requests(to: "rpc/enqueue_media_availability_refresh").isEmpty)
        #expect(snapshot.statusCaption != DetailLinkCopy.checkingNow)
        #expect(snapshot.statusCaption?.hasPrefix(DetailLinkCopy.lastCheckedPrefix) == true)
        await harness.tearDown()
    }

    @Test("A progress change re-resolves the anime links with one new request: the next episode's two-column stream link (links, status and provider v2 are reused)")
    func progressChangeReusesCachedLinks() async throws {
        let harness = try DetailLinksHarness(streamingAvailability: true) { request in
            switch request.resource {
            case "external_links": return Self.animeCatalog
            case "rpc/get_media_availability_status": return Self.freshStatus
            case "rpc/batch_provider_availability_for_media_v2":
                return Self.providerBatch(mediaType: "ANIME", mediaId: Self.animeId, url: nil, isStale: false)
            case "episodes":
                return request.query("number") == "eq.4"
                    ? Self.episode(number: 4, site: "Crunchyroll", url: Self.crunchyrollURL)
                    : .emptyArray
            default: return .emptyArray
            }
        }
        _ = harness.service.accountSession.begin(userId: "Test-User-Progress")
        _ = try #require(await harness.availability.resolveWatchLinks(
            animeId: Self.animeId, originalLanguage: "ja", progress: 2, locale: "en_US"))
        let atThree = try #require(await harness.availability.resolveWatchLinks(
            animeId: Self.animeId, originalLanguage: "ja", progress: 3, locale: "en_US"))
        // Back to an earlier progress: its stream link is cached too.
        _ = try #require(await harness.availability.resolveWatchLinks(
            animeId: Self.animeId, originalLanguage: "ja", progress: 2, locale: "en_US"))

        #expect(atThree.primary?.title == "Crunchyroll")
        #expect(harness.requests(to: "episodes").map { $0.query("number") } == ["eq.3", "eq.4"])
        #expect(harness.requests(to: "episodes").allSatisfy { $0.query("select") == "stream_url,stream_site" })
        #expect(harness.requests(to: "external_links").count == 1)
        #expect(harness.requests(to: "rpc/get_media_availability_status").count == 1)
        #expect(harness.requests(to: "rpc/batch_provider_availability_for_media_v2").count == 1)
        #expect(harness.requests(to: "rpc/enqueue_media_availability_refresh").isEmpty)
        await harness.tearDown()
    }

    // MARK: Keys

    @Test("Anime is keyed on progress: the primary is the provider of episode progress + 1, not the first item")
    func primaryFollowsNextEpisodeSite() async throws {
        let harness = try DetailLinksHarness(streamingAvailability: false) { request in
            switch request.resource {
            case "external_links": return Self.animeCatalog
            case "episodes":
                return request.query("number") == "eq.4"
                    ? Self.episode(number: 4, site: "Netflix", url: Self.netflixURL)
                    : .emptyArray
            default: return .emptyArray
            }
        }
        let atThree = try #require(await harness.availability.resolveWatchLinks(
            animeId: Self.animeId, originalLanguage: nil, progress: 3, locale: "en_US"))
        #expect(atThree.all.map(\.title) == ["Crunchyroll", "Netflix"])
        #expect(atThree.primary?.title == "Netflix")

        let unwatched = try #require(await harness.availability.resolveWatchLinks(
            animeId: Self.animeId, originalLanguage: nil, progress: nil, locale: "en_US"))
        #expect(unwatched.primary?.title == "Crunchyroll")
        #expect(harness.requests(to: "episodes").map { $0.query("number") } == ["eq.4", "eq.1"])
        await harness.tearDown()
    }

    // MARK: Supersession

    @Test("A superseded (cancelled) resolution returns nil, so the page never publishes it over the newer run's links")
    func supersededResolutionDoesNotPublish() async throws {
        let slow = StubGate()
        let episodeReads = Mutex(0)
        let harness = try DetailLinksHarness(streamingAvailability: false) { request in
            switch request.resource {
            case "episodes":
                // The first run's first request is held: that run is still in flight when it is superseded.
                let call = episodeReads.withLock { count in
                    count += 1
                    return count
                }
                return call == 1 ? StubResponse.emptyArray.held(by: slow) : .emptyArray
            case "external_links": return Self.animeCatalog
            default: return .emptyArray
            }
        }
        let availability = harness.availability
        let superseded = Task { @MainActor in
            await availability.resolveWatchLinks(animeId: Self.animeId, originalLanguage: nil, progress: 1, locale: "en_US")
        }
        _ = await harness.server.waitForRequest { $0.resource == "episodes" }
        // `.task(id: progress)` moved on: SwiftUI cancels the old run and starts a new one.
        superseded.cancel()
        _ = await harness.server.waitForStop { $0.resource == "episodes" }
        let current = try #require(await availability.resolveWatchLinks(
            animeId: Self.animeId, originalLanguage: nil, progress: 2, locale: "en_US"))
        #expect(current.all.map(\.title) == ["Crunchyroll", "Netflix"])

        slow.open()
        #expect(await superseded.value == nil)
        await harness.tearDown()
    }

    // MARK: Outbound URL allowlist

    /// Hostile, odd and legitimate inputs for the outbound-URL guarantee.
    nonisolated static let outboundCorpus: [String?] = [
        nil, "", "   ",
        // Other schemes, mixed case, scheme-relative and port tricks.
        "javascript:alert(1)", "JavaScript:alert(document.cookie)", "JAVASCRIPT:alert(1)", "javascript:1",
        " javascript:alert(1)", "javascript://%0aalert(1)", "data:text/html,<script>alert(1)</script>", "data:,x",
        "file:///etc/passwd", "FILE:///etc/passwd", "file:/etc/passwd", "kuro://anime/1", "Kuro://anime/1", "kuro:1",
        "itms-services://?action=download", "intent://x#Intent;end", "tel:123", "mailto:a@b.c", "ftp://x.com/a", "ws://x.com",
        // Empty host and malformed hosts.
        "http://", "https://", "HTTP://", "https:// ", "//evil.com/x", "/relative/path", "?q=1", "#frag",
        "https://\\evil.com", "https://exa[mple.com", "https://ex%ample.com", "https://example.com\u{0000}.evil.com",
        "https://x.com\nhttps://y.com",
        // Credentials in the URL.
        "https://user:pass@evil.com/x", "https://example.com@evil.com", "javascript:alert(1)@evil.com",
        // Legitimate: mixed-case schemes, scheme-less hosts, spaces, non-ASCII.
        "http://example.com/a", "HTTPS://Example.com/A", "hTtP://x.com", " https://www.crunchyroll.com/series/x y ",
        "www.netflix.com/title/1", "netflix.com", "https://例え.jp/パス", "例え.jp/パス",
        "https://www.crunchyroll.com/シリーズ/進撃", "https://ＥＸＡＭＰＬＥ.com",
    ]

    @Test("Outbound-URL guarantee: any non-nil result is http/https with a non-empty host (hostile, malformed and credential inputs)")
    func outboundURLGuarantee() {
        for input in Self.outboundCorpus {
            guard let url = ProviderAvailabilityStore.validatedOutboundURL(input) else { continue }
            let scheme = url.scheme?.lowercased()
            #expect(scheme == "http" || scheme == "https", "\(String(reflecting: input)) -> \(url.absoluteString)")
            #expect(!(url.host() ?? "").isEmpty, "\(String(reflecting: input)) -> \(url.absoluteString)")
        }
    }

    @Test("One outbound-URL validator: other schemes, empty hosts and malformed hosts are rejected; legitimate links are kept")
    func outboundURLSchemeAllowlist() {
        let validate = ProviderAvailabilityStore.validatedOutboundURL
        let rejected: [String?] = [
            nil, "   ", "javascript:alert(1)", "JavaScript:alert(document.cookie)", "file:///etc/passwd", "FILE:///etc/passwd",
            "data:text/html,<script>alert(1)</script>", "kuro://anime/1", "Kuro://anime/1", "intent://x#Intent;end",
            "mailto:a@b.c", "tel:123", "javascript:443", "javascript:alert(1)@evil.com",
            "netflix.com:443/title/1",
            // Empty host.
            "http://", "https://", "HTTP://", "//evil.com/x", "/relative/path", "?q=1", "#frag",
            // Malformed hosts (rejected, not percent-encoded into a dead link).
            "https://\\evil.com", "https://exa[mple.com", "https://ex%ample.com", "https://example.com\u{0000}.evil.com",
            "https://x.com\nhttps://y.com",
        ]
        for input in rejected {
            #expect(validate(input) == nil, "\(String(reflecting: input))")
        }
        let accepted: [(input: String, url: String)] = [
            ("  https://www.crunchyroll.com/series/x y ", "https://www.crunchyroll.com/series/x%20y"),
            ("www.netflix.com/title/1", "https://www.netflix.com/title/1"),
            ("netflix.com", "https://netflix.com"),
            ("http://example.com/a", "http://example.com/a"),
            ("https://example.com:443/a", "https://example.com:443/a"),
            ("HTTPS://Example.com/A", "HTTPS://Example.com/A"),
            ("https://例え.jp/パス", "https://xn--r8jz45g.jp/%E3%83%91%E3%82%B9"),
            ("例え.jp/パス", "https://xn--r8jz45g.jp/%E3%83%91%E3%82%B9"),
            ("https://www.crunchyroll.com/シリーズ/進撃", "https://www.crunchyroll.com/%E3%82%B7%E3%83%AA%E3%83%BC%E3%82%BA/%E9%80%B2%E6%92%83"),
            ("https://ＥＸＡＭＰＬＥ.com", "https://example.com"),
        ]
        for (input, url) in accepted {
            #expect(validate(input)?.absoluteString == url, "\(input)")
        }
        // Credentials stay in the URL; the host that opens is the real one.
        #expect(validate("https://user:pass@evil.com/x")?.host() == "evil.com")
        #expect(ProviderAvailabilityStore.isValidHttpURL(" HTTPS://example.com "))
        #expect(!ProviderAvailabilityStore.isValidHttpURL("javascript:alert(1)"))
    }

    @Test("The snapshot never carries a non-http link: a verified provider with a javascript: URL is dropped and the catalog fallback is shown")
    func snapshotDropsNonHTTPLinks() async throws {
        let harness = try DetailLinksHarness(streamingAvailability: true) { request in
            switch request.resource {
            case "external_links":
                return Self.externalLinks(
                    [(id: 1, site: "Crunchyroll", url: Self.crunchyrollURL), (id: 5, site: "Netflix", url: "file:///etc/passwd")],
                    mediaType: "ANIME", mediaId: Self.animeId)
            case "rpc/get_media_availability_status": return Self.freshStatus
            case "rpc/batch_provider_availability_for_media_v2":
                return Self.providerBatch(mediaType: "ANIME", mediaId: Self.animeId, url: "javascript:alert(1)", isStale: false)
            default: return .emptyArray
            }
        }
        _ = harness.service.accountSession.begin(userId: "Test-User-Verified")
        let snapshot = try #require(await harness.availability.resolveWatchLinks(
            animeId: Self.animeId, originalLanguage: nil, progress: nil, locale: "en_US"))
        #expect(snapshot.all.map(\.url) == [Self.crunchyrollURL])
        #expect(snapshot.all.allSatisfy { !$0.isVerified })
        #expect(snapshot.note == DetailLinkCopy.catalogWhileChecking)
        await harness.tearDown()
    }

    @Test("Account-scoped sub/dub watch preference sets preferred audio language to original language for sub and locale for dub")
    func accountScopedSubDubWatchLinks() async throws {
        let harness = try DetailLinksHarness(streamingAvailability: true) { request in
            switch request.resource {
            case "external_links":
                return Self.animeCatalog
            case "rpc/get_media_availability_status":
                return Self.freshStatus
            case "rpc/batch_provider_availability_for_media_v2":
                return Self.providerBatch(mediaType: "ANIME", mediaId: Self.animeId, url: Self.crunchyrollURL, isStale: false)
            default:
                return .emptyArray
            }
        }

        _ = harness.service.accountSession.begin(userId: "User-Sub-1")
        harness.defaults.defaults.set("sub", forKey: "com.kuro.releaseNotifications.audioVariant.user-sub-1")
        _ = try #require(await harness.availability.resolveWatchLinks(
            animeId: Self.animeId,
            originalLanguage: "JP",
            progress: nil,
            locale: "en_US"
        ))

        let firstCall = try #require(harness.requests(to: "rpc/batch_provider_availability_for_media_v2").first)
        #expect(firstCall.jsonObject?["p_audio_lang"] as? String == "ja")

        _ = harness.service.accountSession.begin(userId: "User-Dub-2")
        harness.defaults.defaults.set("dub", forKey: "com.kuro.releaseNotifications.audioVariant.user-dub-2")
        _ = try #require(await harness.availability.resolveWatchLinks(
            animeId: Self.animeId,
            originalLanguage: "JP",
            progress: nil,
            locale: "de_DE"
        ))

        let calls = harness.requests(to: "rpc/batch_provider_availability_for_media_v2")
        #expect(calls.count == 2)
        #expect(calls.last?.jsonObject?["p_audio_lang"] as? String == "de")
        await harness.tearDown()
    }

    @Test("Country-scoped streaming availability v3 calls v3/v2 RPCs with resolved region, filters foreign providers, and invalidates on region switch")
    func countryScopedStreamingAvailabilityV3() async throws {
        let harness = try DetailLinksHarness(streamingAvailability: true, countryV3: true) { request in
            switch request.resource {
            case "external_links":
                return Self.animeCatalog
            case "rpc/get_media_availability_status_v2":
                return Self.missingStatus
            case "rpc/save_user_streaming_region":
                return .json(#"{"success":true}"#)
            case "rpc/enqueue_media_availability_refresh_v2":
                return .json(#"{"success":true,"queued":true}"#)
            case "rpc/batch_provider_availability_for_media_v3":
                // Intentionally return one DE offer and one US-only offer to verify client belt-and-suspenders filtering.
                return .json("""
                    [{"media_type":"ANIME","media_id":\(Self.animeId),"providers":[
                      {"slug":"crunchyroll","display_name":"Crunchyroll","url":"\(Self.crunchyrollURL)",
                       "languages":["ja","de"],"audio_languages":["ja","de"],"subtitle_languages":["de"],
                       "countries_by_audio_lang":{"de":["DE"]},"countries_by_sub_lang":{"de":["DE"]},"is_stale":false},
                      {"slug":"netflix","display_name":"Netflix","url":"\(Self.netflixURL)",
                       "languages":["en"],"audio_languages":["en"],"subtitle_languages":["en"],
                       "countries_by_audio_lang":{"en":["US"]},"countries_by_sub_lang":{"en":["US"]},"is_stale":false}
                    ]}]
                    """)
            default:
                return .emptyArray
            }
        }

        _ = harness.service.accountSession.begin(userId: "Region-User-1")
        let ctx1 = try #require(harness.service.accountSession.current)
        #expect(await harness.availability.saveUserStreamingRegion("de") == true)
        let deSnapshot = try #require(await harness.availability.resolveWatchLinks(
            animeId: Self.animeId,
            originalLanguage: "ja",
            progress: nil,
            locale: "de_DE"
        ))
        // Foreign US-only Netflix offer must never appear when active region is DE.
        #expect(deSnapshot.all.map(\.title) == ["Crunchyroll"])
        let v3Calls1 = harness.requests(to: "rpc/batch_provider_availability_for_media_v3")
        #expect(v3Calls1.count == 1)
        #expect(v3Calls1.last?.jsonObject?["p_country_code"] as? String == "DE")
        let statusCalls1 = harness.requests(to: "rpc/get_media_availability_status_v2")
        #expect(statusCalls1.last?.jsonObject?["p_country_code"] as? String == "DE")
        let enqueueCalls1 = harness.requests(to: "rpc/enqueue_media_availability_refresh_v2")
        #expect(enqueueCalls1.last?.jsonObject?["p_country_code"] as? String == "DE")

        // Switching region to FR clears region-scoped caches and re-queries for FR.
        #expect(await harness.availability.saveUserStreamingRegion("FR") == true)
        #expect(harness.requests(to: "rpc/save_user_streaming_region").last?.jsonObject?["p_country_code"] as? String == "FR")
        let frSnapshot = try #require(await harness.availability.resolveWatchLinks(
            animeId: Self.animeId,
            originalLanguage: "ja",
            progress: nil,
            locale: "de_DE"
        ))
        #expect(harness.requests(to: "rpc/batch_provider_availability_for_media_v3").last?.jsonObject?["p_country_code"] as? String == "FR")
        #expect(frSnapshot.all.allSatisfy { !$0.isVerified }) // neither DE nor US matches FR -> safe catalog fallback

        // Account switch clears private region override, and re-hydrating restores user 1's FR override.
        harness.availability.clearPrivateState()
        #expect(harness.availability.userStreamingRegionOverride == nil)
        harness.availability.hydrateLocalStreamingRegion(for: ctx1)
        #expect(harness.availability.userStreamingRegionOverride == "FR")

        await harness.tearDown()
    }

    @Test("fetchGlobalProviderAvailability queries batch v3 with no country/audio filters, caches within TTL, and isolates region cache")
    func fetchGlobalProviderAvailabilityBehavior() async throws {
        let harness = try DetailLinksHarness(streamingAvailability: true, countryV3: true) { request in
            switch request.resource {
            case "rpc/batch_provider_availability_for_media_v3":
                return .json("""
                    [{"media_type":"ANIME","media_id":\(Self.animeId),"providers":[
                      {"slug":"crunchyroll","display_name":"Crunchyroll","url":"\(Self.crunchyrollURL)",
                       "languages":["de","ja"],"audio_languages":["de","ja"],"subtitle_languages":["de"],
                       "countries_by_audio_lang":{"de":["AT","CH","DE"]},"countries_by_sub_lang":{"de":["AT","DE"]},"is_stale":false},
                      {"slug":"old","display_name":"Old","url":"https://old.example.com",
                       "languages":["en"],"audio_languages":["en"],"subtitle_languages":[],
                       "countries_by_audio_lang":{"en":["US"]},"countries_by_sub_lang":{},"is_stale":true}
                    ]}]
                    """)
            default:
                return .emptyArray
            }
        }

        let first = await harness.availability.fetchGlobalProviderAvailability(mediaType: "ANIME", mediaId: Self.animeId)
        #expect(first.map(\.slug) == ["crunchyroll"])
        #expect(first.first?.countriesByAudioLang["de"] == ["AT", "CH", "DE"])
        // Region-scoped availability cache must stay untouched by global lookups.
        #expect(harness.availability.providerAvailabilityCache.isEmpty)

        let v3Calls = harness.requests(to: "rpc/batch_provider_availability_for_media_v3")
        #expect(v3Calls.count == 1)
        let reqBody = try #require(v3Calls.first?.jsonObject)
        #expect(reqBody["p_country_code"] == nil)
        #expect(reqBody["p_audio_lang"] == nil)
        #expect(reqBody["p_sub_lang"] == nil)
        #expect(reqBody["p_include_unknown"] as? Bool == true)

        // Second call inside 10-minute TTL returns cached data with 0 extra RPC calls.
        let second = await harness.availability.fetchGlobalProviderAvailability(mediaType: "ANIME", mediaId: Self.animeId)
        #expect(second == first)
        #expect(harness.requests(to: "rpc/batch_provider_availability_for_media_v3").count == 1)

        await harness.tearDown()
    }

    @Test("Default watch resolution sends nil p_audio_lang so sub-only region offers (e.g. JA audio + DE sub) are preserved")
    func defaultWatchLinksDoNotDropSubOnlyRegionOffers() async throws {
        let harness = try DetailLinksHarness(streamingAvailability: true, countryV3: true) { request in
            switch request.resource {
            case "external_links":
                return Self.animeCatalog
            case "rpc/get_media_availability_status_v2":
                return Self.freshStatus
            case "rpc/batch_provider_availability_for_media_v3":
                return .json("""
                    [{"media_type":"ANIME","media_id":\(Self.animeId),"providers":[
                      {"slug":"netflix","display_name":"Netflix","url":"\(Self.netflixURL)",
                       "languages":["ja","de","en"],"audio_languages":["ja"],"subtitle_languages":["de","en"],
                       "countries_by_audio_lang":{"ja":["DE"]},"countries_by_sub_lang":{"de":["DE"],"en":["DE"]},"is_stale":false}
                    ]}]
                    """)
            default:
                return .emptyArray
            }
        }

        _ = harness.service.accountSession.begin(userId: "Default-SubOnly-User")
        #expect(await harness.availability.saveUserStreamingRegion("de") == true)

        let snapshot = try #require(await harness.availability.resolveWatchLinks(
            animeId: Self.animeId,
            originalLanguage: "ja",
            progress: nil,
            locale: "de_DE"
        ))
        let v3Req = try #require(harness.requests(to: "rpc/batch_provider_availability_for_media_v3").first?.jsonObject)
        #expect(v3Req["p_audio_lang"] == nil)
        #expect(snapshot.all.map(\.title) == ["Netflix"])
        #expect(snapshot.all.allSatisfy { $0.isVerified })

        await harness.tearDown()
    }

    @Test("Decodes realistic batch_provider_availability_for_media_v3 payload including unknown track keys and compactDetailLine")
    func decodesLiveV3PayloadWithUnknownLanguageMaps() throws {
        let json = """
        [{"media_type":"ANIME","media_id":4,"providers":[
          {"slug":"netflix","display_name":"Netflix","url":"https://www.netflix.com/title/70204970",
           "languages":["ja","de","en","unknown"],
           "audio_languages":["ja","en","unknown"],
           "subtitle_languages":["de","en","unknown"],
           "countries_by_audio_lang":{"ja":["DE","FR","JP"],"en":["US","GB"],"unknown":["AT"]},
           "countries_by_sub_lang":{"de":["DE"],"en":["DE","US","GB"],"unknown":["AT"]},
           "is_stale":false}
        ]}]
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode([ProviderAvailabilityBatchItem].self, from: json)
        #expect(decoded.count == 1)
        let provider = try #require(decoded.first?.providers.first)
        #expect(provider.slug == "netflix")
        #expect(provider.countriesByAudioLang["unknown"] == ["AT"])

        let matches = ProviderAvailabilityLanguageFilter.matches(
            providers: [provider],
            scope: .region("DE"),
            languageCode: "de",
            originalLanguage: "ja",
            ranking: ["crunchyroll", "netflix"]
        )
        #expect(matches.count == 1)
        let match = try #require(matches.first)
        let line = match.compactDetailLine(
            languageCode: "de",
            scope: .region("DE"),
            preferredRegion: "DE",
            locale: Locale(identifier: "en_US")
        )
        #expect(line == "DE subtitles · Germany")
    }

    @Test("Watchboard language helpers: defaultLanguage, languageSummary, and Dub/Sub partitionMatches")
    func watchboardLanguageHelpers() throws {
        let crunchy = ProviderAvailabilityProvider(
            slug: "crunchyroll",
            displayName: "Crunchyroll",
            url: "https://www.crunchyroll.com/series/test",
            languages: ["ja", "de"],
            audioLanguages: ["ja"],
            subtitleLanguages: ["de"],
            countriesByAudioLang: ["ja": ["DE", "US"]],
            countriesBySubtitleLang: ["de": ["DE", "AT"]],
            isStale: false
        )
        let disney = ProviderAvailabilityProvider(
            slug: "disney",
            displayName: "Disney+",
            url: "https://www.disneyplus.com/series/test",
            languages: ["de", "en", "ja"],
            audioLanguages: ["de", "en", "ja"],
            subtitleLanguages: ["de", "en"],
            countriesByAudioLang: ["de": ["DE", "AT"], "en": ["US"], "ja": ["DE"]],
            countriesBySubtitleLang: ["de": ["DE", "AT"], "en": ["US"]],
            isStale: false
        )
        let enLocale = Locale(identifier: "en_US")
        let providers = [crunchy, disney]

        // Apple device locale drives default country (with US fallback when regionless)
        #expect(KuroStreamingRegion.deviceCountryCode(locale: Locale(identifier: "en_US")) == "US")
        #expect(KuroStreamingRegion.deviceCountryCode(locale: Locale(identifier: "en_GB")) == "GB")
        #expect(KuroStreamingRegion.deviceCountryCode(locale: Locale(identifier: "de_DE")) == "DE")
        #expect(KuroStreamingRegion.deviceCountryCode(locale: Locale(identifier: "en")) == "US")

        // Automatic country resolution prioritizes device time zone, then App Store storefront alpha-3,
        // then Locale region (so an en_GB iPhone in Germany defaults to "DE", not "GB").
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let london = try #require(TimeZone(identifier: "Europe/London"))
        let utc = try #require(TimeZone(identifier: "UTC"))
        #expect(KuroStreamingRegion.countryCode(forTimeZone: berlin) == "DE")
        #expect(KuroStreamingRegion.countryCode(forTimeZone: london) == "GB")
        #expect(KuroStreamingRegion.countryCode(forTimeZone: utc) == nil)
        #expect(KuroStreamingRegion.countryCode(forStorefrontAlpha3: "DEU") == "DE")
        #expect(KuroStreamingRegion.countryCode(forStorefrontAlpha3: "GBR") == "GB")
        #expect(KuroStreamingRegion.countryCode(forStorefrontAlpha3: "USA") == "US")
        #expect(KuroStreamingRegion.countryCode(forStorefrontAlpha3: "de") == "DE")
        #expect(KuroStreamingRegion.automaticCountryCode(timeZone: berlin, storefrontCountryCode: "GBR", locale: Locale(identifier: "en_GB")) == "DE")
        #expect(KuroStreamingRegion.automaticCountryCode(timeZone: london, storefrontCountryCode: "DEU", locale: Locale(identifier: "de_DE")) == "GB")
        #expect(KuroStreamingRegion.automaticCountryCode(timeZone: utc, storefrontCountryCode: "DEU", locale: Locale(identifier: "en_GB")) == "DE")
        #expect(KuroStreamingRegion.automaticCountryCode(timeZone: utc, storefrontCountryCode: nil, locale: Locale(identifier: "en_GB")) == "GB")
        #expect(KuroStreamingRegion.resolve(override: "FR", timeZone: berlin, storefrontCountryCode: "DEU", locale: Locale(identifier: "en_GB")) == "FR")

        // Region-inferred language: DE -> "de", US/IE -> "en", JP -> "ja", fallback to available.first when absent
        #expect(ProviderAvailabilityLanguageFilter.defaultLanguage(from: providers, activeRegion: "DE", locale: enLocale) == "de")
        #expect(ProviderAvailabilityLanguageFilter.defaultLanguage(from: providers, activeRegion: "US", locale: enLocale) == "en")
        #expect(ProviderAvailabilityLanguageFilter.defaultLanguage(from: providers, activeRegion: "IE", locale: enLocale) == "en")
        #expect(ProviderAvailabilityLanguageFilter.defaultLanguage(from: providers, activeRegion: "JP", locale: enLocale) == "ja")
        #expect(ProviderAvailabilityLanguageFilter.defaultLanguage(from: [crunchy], activeRegion: "FR", locale: Locale(identifier: "fr_FR")) == "de")
        let jaOnly = ProviderAvailabilityProvider(
            slug: "wakanim",
            displayName: "Wakanim",
            url: "https://www.wakanim.tv/test",
            languages: ["ja"],
            audioLanguages: ["ja"],
            subtitleLanguages: [],
            countriesByAudioLang: ["ja": ["JP", "FR"]],
            countriesBySubtitleLang: [:],
            isStale: false
        )
        #expect(ProviderAvailabilityLanguageFilter.defaultLanguage(from: [jaOnly], activeRegion: "FR", locale: Locale(identifier: "fr_FR")) == "ja")

        // Inline 5-language cap places the user's region/device language first across core languages
        let rich = ProviderAvailabilityProvider(
            slug: "netflix",
            displayName: "Netflix",
            url: "https://www.netflix.com/title/test",
            languages: ["en", "de", "es", "fr", "ja", "it", "pt"],
            audioLanguages: ["en", "de", "ja"],
            subtitleLanguages: ["en", "de", "es", "fr", "ja", "it", "pt"],
            countriesByAudioLang: ["en": ["US"], "de": ["DE"], "ja": ["JP"]],
            countriesBySubtitleLang: ["en": ["US"], "de": ["DE"], "es": ["ES"], "fr": ["FR"], "ja": ["JP"], "it": ["IT"], "pt": ["BR"]],
            isStale: false
        )
        let inlineUS = ProviderAvailabilityLanguageFilter.inlineLanguages(from: [rich], activeRegion: "US", originalLanguage: "ja", locale: enLocale)
        #expect(inlineUS == ["en", "de", "es", "fr", "ja"])
        let inlineDE = ProviderAvailabilityLanguageFilter.inlineLanguages(from: [rich], activeRegion: "DE", originalLanguage: "ja", locale: Locale(identifier: "de_DE"))
        #expect(inlineDE == ["de", "en", "es", "fr", "ja"])

        // Language summary separates original audio ("ja") from dub languages ("de") in DE
        let summaryDE = ProviderAvailabilityLanguageFilter.languageSummary(
            providers: providers,
            scope: .region("DE"),
            originalLanguage: "ja",
            locale: enLocale
        )
        #expect(summaryDE.dubLanguages == ["de"])
        #expect(summaryDE.hasOriginalAudio == true)
        #expect(summaryDE.subtitleLanguages == ["de"])

        // Partition matches in DE for "de": Disney+ has DE Dub & Sub (in audioMatches once); Crunchyroll has DE Sub only (in subtitleOnlyMatches)
        let matchesDE = ProviderAvailabilityLanguageFilter.matches(
            providers: providers,
            scope: .region("DE"),
            languageCode: "de",
            originalLanguage: "ja",
            ranking: ["crunchyroll", "disney"]
        )
        let partitioned = ProviderAvailabilityLanguageFilter.partitionMatches(matchesDE, languageCode: "de")
        #expect(partitioned.audioMatches.map(\.provider.slug) == ["disney"])
        #expect(partitioned.subtitleOnlyMatches.map(\.provider.slug) == ["crunchyroll"])
    }

    @Test("Signed-out guest Watchboard uses v3 RPC only (no auth status/enqueue), honors rtlplus, and exposes Browse language catalog")
    func guestWatchboardAndBrowseLanguageCatalog() async throws {
        let rtlURL = "https://plus.rtl.de/video-tv/serien/attack-on-titan-1"
        let harness = try DetailLinksHarness(streamingAvailability: true, countryV3: true) { request in
            let country = KuroStreamingRegion.automaticCountryCode()
            switch request.resource {
            case "rpc/batch_provider_availability_for_media_v3":
                return .json("""
                    [{"media_type":"ANIME","media_id":\(Self.animeId),"providers":[
                      {"slug":"rtlplus","display_name":"RTL+","url":"\(rtlURL)",
                       "languages":["ja","de"],"audio_languages":["de"],"subtitle_languages":["de"],
                       "countries_by_audio_lang":{"de":["\(country)"]},"countries_by_sub_lang":{"de":["\(country)"]},"is_stale":false}
                    ]}]
                    """)
            default:
                return .emptyArray
            }
        }
        #expect(harness.availability.effectiveStreamingCountryCode == KuroStreamingRegion.automaticCountryCode())

        // Confirm signed-out guest state (`accountSession.current == nil`).
        #expect(harness.service.accountSession.current == nil)
        let snap = try #require(await harness.availability.resolveWatchLinks(
            animeId: Self.animeId,
            originalLanguage: "ja",
            progress: nil,
            locale: "en_US"
        ))
        let global = await harness.availability.fetchGlobalProviderAvailability(
            mediaType: "ANIME",
            mediaId: Self.animeId
        )

        // Guests must read batch_provider_availability_for_media_v3 only and never touch auth-only status/enqueue RPCs.
        #expect(harness.requests(to: "rpc/batch_provider_availability_for_media_v3").count == 2)
        #expect(harness.requests(to: "rpc/get_media_availability_status_v2").isEmpty)
        #expect(harness.requests(to: "rpc/enqueue_media_availability_refresh_v2").isEmpty)
        #expect(snap.all.map(\.title) == ["RTL+"])
        #expect(global.map(\.slug) == ["rtlplus"])

        // Browse watch language catalog order (Wave 6: focused core + original languages) & RTL+ allowlist/ranking
        #expect(KuroStreamingLanguage.browseCoreLanguages == ["en", "de", "fr", "es"])
        #expect(KuroStreamingLanguage.browseAllLanguages == ["en", "de", "fr", "es", "ja"])
        #expect(KuroStreamingLanguage.browseAllLanguages.last == "ja")
        #expect(harness.availability.animeProviderRanking.contains("rtlplus"))
        #expect(harness.availability.animeLegalProviderAllowlist.contains("rtl+"))
        #expect(GuestReadAllowlist.permits(resource: "rpc/batch_provider_availability_for_media_v3"))
        #expect(GuestReadAllowlist.permits(resource: "rpc/browse_anime_page_v2"))

        await harness.tearDown()
    }

    @Test("Watchboard auto-detects Luxembourg/EU/major libraries via time zone, storefront, and language fallback with curated dropdown groups")
    func watchboardCountryAutoDetectionAndPickerGroups() {
        let unknownTZ = TimeZone(secondsFromGMT: 0) ?? .gmt
        let luxTZ = TimeZone(identifier: "Europe/Luxembourg") ?? .gmt
        let berlinTZ = TimeZone(identifier: "Europe/Berlin") ?? .gmt

        // Physical time zone wins for travelers / residents in Luxembourg or Germany.
        #expect(KuroStreamingRegion.automaticCountryCode(
            timeZone: luxTZ,
            storefrontCountryCode: nil,
            locale: Locale(identifier: "de_DE")
        ) == "LU")
        #expect(KuroStreamingRegion.automaticCountryCode(
            timeZone: berlinTZ,
            storefrontCountryCode: nil,
            locale: Locale(identifier: "en_US")
        ) == "DE")

        // When time zone & explicit region are absent, language maps to default EU/major country.
        #expect(KuroStreamingRegion.automaticCountryCode(
            timeZone: unknownTZ,
            storefrontCountryCode: nil,
            locale: Locale(identifier: "de")
        ) == "DE")
        #expect(KuroStreamingRegion.automaticCountryCode(
            timeZone: unknownTZ,
            storefrontCountryCode: nil,
            locale: Locale(identifier: "fr")
        ) == "FR")
        #expect(KuroStreamingRegion.automaticCountryCode(
            timeZone: unknownTZ,
            storefrontCountryCode: nil,
            locale: Locale(identifier: "lb")
        ) == "LU")
        #expect(KuroStreamingRegion.automaticCountryCode(
            timeZone: unknownTZ,
            storefrontCountryCode: nil,
            locale: Locale(identifier: "en_GB")
        ) == "GB")

        let providers = [
            ProviderAvailabilityProvider(
                slug: "crunchyroll",
                displayName: "Crunchyroll",
                url: "https://www.crunchyroll.com",
                languages: ["ja", "en", "pt"],
                audioLanguages: ["ja", "en"],
                subtitleLanguages: ["pt", "en"],
                countriesByAudioLang: ["ja": ["US", "DE", "LU", "BR"], "en": ["US", "GB"]],
                countriesBySubtitleLang: ["pt": ["BR", "PT"], "en": ["LU", "SG"]],
                isStale: false
            ),
        ]
        let groups = KuroStreamingRegion.pickerGroups(
            activeCountry: "lu",
            providers: providers,
            locale: Locale(identifier: "en_US")
        )
        #expect(groups.detectedCountry == "LU")
        #expect(groups.majorLibraries == ["US", "GB", "DE", "FR", "JP", "CA", "AU", "KR"])
        #expect(groups.europe.contains("NL"))
        #expect(groups.europe.contains("BE"))
        #expect(groups.europe.contains("CH"))
        #expect(groups.europe.contains("NO"))
        #expect(!groups.europe.contains("LU"))
        #expect(!groups.europe.contains("DE"))
        #expect(groups.worldwideExtras == ["BR", "SG"])
    }
}
