import Foundation
import Testing
@testable import Kuro

@MainActor
@Suite("Wave 5: Physical Manga Commerce (Thalia DE/AT + Amazon DE + UWG § 5a)")
struct MangaCommerceTests {
    @Test("Fallback payload orders Thalia primary and Amazon secondary for DE/AT/CH and rejects non-DACH markets")
    func fallbackOrderingAndMarkets() throws {
        let de = try #require(MangaCommerceURLBuilder.fallbackPayload(mangaId: 9001, title: "Frieren", market: "de"))
        #expect(de.market == "DE")
        #expect(de.disclosure.text(german: true) == "Anzeige · Affiliate")
        #expect(de.disclosure.text(german: false) == "Ad · Affiliate")
        #expect(de.offers.map(\.merchantSlug) == ["thalia_de", "amazon_de"])
        #expect(de.offers[0].isPrimary)
        #expect(!de.offers[1].isPrimary)
        #expect(de.offers[0].url.hasPrefix("https://www.thalia.de/suche?sq="))
        #expect(de.offers[1].url.hasPrefix("https://www.amazon.de/s?k="))

        let at = try #require(MangaCommerceURLBuilder.fallbackPayload(mangaId: 9001, title: "Frieren", market: "AT", volumeNumber: 1))
        #expect(at.market == "AT")
        #expect(at.offers.map(\.merchantSlug) == ["thalia_at", "amazon_de"])
        #expect(at.offers[0].url.hasPrefix("https://www.thalia.at/suche?sq="))
        #expect(at.offers[0].url.contains("Band%201"))

        #expect(MangaCommerceURLBuilder.fallbackPayload(mangaId: 9001, title: "Frieren", market: "US") == nil)
        #expect(MangaCommerceURLBuilder.fallbackPayload(mangaId: 0, title: "Frieren", market: "DE") == nil)

        // Reserved query characters (&, =, +) must be percent-encoded so merchant query parameters stay intact.
        let special = try #require(MangaCommerceURLBuilder.fallbackPayload(mangaId: 9002, title: "Spy & Family + More = 1", market: "DE"))
        #expect(special.offers[0].url.contains("%26"))
        #expect(special.offers[0].url.contains("%2B"))
        #expect(special.offers[0].url.contains("%3D"))
        #expect(!special.offers[0].url.contains("Spy &"))
        #expect(special.offers[1].url.hasSuffix("&i=stripbooks"))
    }

    @Test("URL allowlist strictly permits only HTTPS Thalia, Amazon DE, and Awin hosts")
    func urlAllowlistValidation() {
        #expect(MangaCommerceURLBuilder.validatedURL("https://www.thalia.de/suche?sq=9783753907345") != nil)
        #expect(MangaCommerceURLBuilder.validatedURL("https://www.thalia.at/suche?sq=9783753907345") != nil)
        #expect(MangaCommerceURLBuilder.validatedURL("https://www.amazon.de/s?k=9783753907345&i=stripbooks&tag=kuro-21") != nil)
        #expect(MangaCommerceURLBuilder.validatedURL("https://www.awin1.com/cread.php?awinmid=14394&awinaffid=123&ued=https%3A%2F%2Fwww.thalia.de") != nil)
        // Reject HTTP, javascript, and non-allowlisted hosts.
        #expect(MangaCommerceURLBuilder.validatedURL("http://www.thalia.de/suche?sq=1") == nil)
        #expect(MangaCommerceURLBuilder.validatedURL("https://evil.example/thalia.de") == nil)
        #expect(MangaCommerceURLBuilder.validatedURL("javascript:alert(1)") == nil)
    }

    @Test("Edition summary formats German ISBN-13 and volume metadata cleanly")
    func editionFormatting() {
        let edition = MangaPrintEdition(
            isbn13: "9783753907345",
            dnbIdn: "1245678901",
            volumeNumber: 1,
            editionTitle: "Frieren - Nach dem Ende der Reise 01",
            publisher: "altraverse",
            publicationYear: 2022,
            format: "paperback"
        )
        #expect(edition.formattedISBN == "ISBN 978-3-7539-0734-5")
        #expect(edition.summaryLine(german: true) == "Band 1 · altraverse · ISBN 978-3-7539-0734-5")
        #expect(edition.summaryLine(german: false) == "Vol. 1 · altraverse · ISBN 978-3-7539-0734-5")
    }

    @Test("MangaCommerceStore respects affiliate_links_v1 flag, decodes RPC ISBN offers, and works in Guest Mode")
    func storeFetchesAndCachesRPCOffers() async throws {
        let suite = "kuro.test.commerce.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let rpcPayload = """
        {
          "manga_id": 9001,
          "market": "DE",
          "flag_enabled": true,
          "disclosure": { "de": "Anzeige · Affiliate", "en": "Ad · Affiliate" },
          "editions_count": 2,
          "edition": {
            "isbn13": "9783753907345",
            "dnb_idn": "1245678901",
            "volume_number": 1,
            "edition_title": "Frieren - Nach dem Ende der Reise 01",
            "publisher": "altraverse",
            "publication_year": 2022,
            "format": "paperback"
          },
          "offers": [
            {
              "merchant_slug": "thalia_de",
              "display_name": "Thalia",
              "role": "primary",
              "url": "https://www.thalia.de/suche?sq=9783753907345",
              "match_kind": "isbn",
              "is_affiliate": false,
              "isbn13": "9783753907345"
            },
            {
              "merchant_slug": "amazon_de",
              "display_name": "Amazon",
              "role": "secondary",
              "url": "https://www.amazon.de/s?k=9783753907345&i=stripbooks",
              "match_kind": "isbn",
              "is_affiliate": false,
              "isbn13": "9783753907345"
            }
          ]
        }
        """

        let harness = try PublicDataHarness(responder: { request in
            if request.resource == "rpc/manga_commerce_links_v1" {
                return .json(rpcPayload)
            }
            return .emptyArray
        })
        defer { Task { await harness.tearDown() } }

        // Flag OFF -> nil without making any RPC request.
        let flagsOff = FeatureFlags(userDefaults: defaults, launchArguments: ["--ff-off=affiliate_links_v1"])
        let storeOff = MangaCommerceStore(client: StubSupabase.makeClient(server: harness.server), flags: flagsOff)
        let denied = await storeOff.fetchCommerceLinks(mangaId: 9001, title: "Frieren", market: "DE")
        #expect(denied == nil)
        #expect(harness.requests(to: "rpc/manga_commerce_links_v1").isEmpty)

        // Flag ON -> calls manga_commerce_links_v1 once, caches result, and allows Guest Mode.
        let flagsOn = FeatureFlags(userDefaults: defaults, launchArguments: ["--ff-on=affiliate_links_v1"])
        let storeOn = MangaCommerceStore(client: StubSupabase.makeClient(server: harness.server), flags: flagsOn)
        let first = try #require(await storeOn.fetchCommerceLinks(mangaId: 9001, title: "Frieren", market: "DE"))
        let second = try #require(await storeOn.fetchCommerceLinks(mangaId: 9001, title: "Frieren", market: "DE"))
        #expect(first == second)
        #expect(first.edition?.isbn13 == "9783753907345")
        #expect(first.offers.map(\.merchantSlug) == ["thalia_de", "amazon_de"])
        #expect(harness.requests(to: "rpc/manga_commerce_links_v1").count == 1)
        #expect(GuestReadAllowlist.permits(resource: "rpc/manga_commerce_links_v1"))
        #expect(OutboundLinkTelemetry.allowedLinkKinds.contains("buy_print"))
    }

    @Test("MangaCommerceStore honors server kill-switch (flag_enabled=false or empty offers) instead of returning fallback")
    func storeHonorsServerKillSwitch() async throws {
        let suite = "kuro.test.commerce.kill.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let emptyPayload = """
        {
          "manga_id": 9001,
          "market": "DE",
          "flag_enabled": true,
          "disclosure": { "de": "Anzeige · Affiliate", "en": "Ad · Affiliate" },
          "editions_count": 0,
          "edition": null,
          "offers": []
        }
        """
        let disabledPayload = """
        {
          "manga_id": 9002,
          "market": "DE",
          "flag_enabled": false,
          "disclosure": { "de": "Anzeige · Affiliate", "en": "Ad · Affiliate" },
          "editions_count": 0,
          "edition": null,
          "offers": [
            {
              "merchant_slug": "thalia_de",
              "display_name": "Thalia",
              "role": "primary",
              "url": "https://www.thalia.de/suche?sq=Frieren",
              "match_kind": "title_search",
              "is_affiliate": false,
              "isbn13": null
            }
          ]
        }
        """

        let harness = try PublicDataHarness(responder: { request in
            guard request.resource == "rpc/manga_commerce_links_v1" else { return .emptyArray }
            if let body = request.canonicalBody, body.contains("9002") {
                return .json(disabledPayload)
            }
            return .json(emptyPayload)
        })
        defer { Task { await harness.tearDown() } }

        let flagsOn = FeatureFlags(userDefaults: defaults, launchArguments: ["--ff-on=affiliate_links_v1"])
        let store = MangaCommerceStore(client: StubSupabase.makeClient(server: harness.server), flags: flagsOn)
        #expect(await store.fetchCommerceLinks(mangaId: 9001, title: "Frieren", market: "DE") == nil)
        #expect(await store.fetchCommerceLinks(mangaId: 9002, title: "Frieren", market: "DE") == nil)
    }
}
