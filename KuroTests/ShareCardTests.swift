import KuroCore
import KuroLibrary
import SwiftUI
import Testing
import UIKit
@testable import Kuro

@Suite("Editorial share cards (ImageRenderer + Universal Links)")
@MainActor
struct ShareCardTests {
    private static let pngHeader: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    private func assertValidPNG(_ data: Data?) throws {
        let raw = try #require(data)
        #expect(raw.count > 1000)
        #expect(Array(raw.prefix(8)) == Self.pngHeader)
    }

    @Test("KuroYearShareCard renders non-empty 3x editorial PNG in EN and DE")
    func yearCardRenders() throws {
        let year = ProfileStats.Year(
            year: 2026,
            titles: 18,
            completed: 11,
            mostTime: .init(key: MediaKey(kind: .anime, id: 1), title: "Frieren: Beyond Journey's End", minutes: 672, artwork: nil)
        )
        for german in [false, true] {
            let card = KuroYearShareCard(
                year: year,
                timeHours: 64,
                episodesTotal: 142,
                chaptersTotal: 88,
                genres: ["Fantasy", "Drama", "Adventure"],
                heroArtwork: nil,
                german: german
            )
            let image = try #require(KuroShareCardRenderer.renderImage(card, scale: 3.0))
            #expect(Int(image.size.width * image.scale) == 1080)
            #expect(Int(image.size.height * image.scale) == 1350)
            try assertValidPNG(KuroShareCardRenderer.renderPNG(card, scale: 3.0))
        }
    }

    @Test("KuroMediaShareCard renders non-empty PNG for Anime and Manga without artwork blocking")
    func mediaCardRenders() throws {
        for (kind, german) in [(MediaKind.anime, false), (MediaKind.manga, true)] {
            let card = KuroMediaShareCard(
                kind: kind,
                title: kind == .anime ? "Mushishi" : "Witch Hat Atelier",
                metadataLine: kind == .anime ? "2005 · TV · 26 ep" : "2016 · Manga",
                excerpt: "Quiet stories of travelling along the mountain mist.",
                statusBadge: german ? "Abgeschlossen · 10/10" : "Completed · 10/10",
                linkPath: kind == .anime ? "kuro.app/anime/457" : "kuro.app/manga/977",
                artwork: nil,
                german: german
            )
            try assertValidPNG(KuroShareCardRenderer.renderPNG(card, scale: 2.0))
        }
    }

    @Test("KuroClubInviteShareCard renders non-empty PNG across crests in EN and DE")
    func clubInviteCardRenders() throws {
        for (crest, german) in [(ClubCrest.knot, false), (ClubCrest.torii, true), (ClubCrest.moon, false)] {
            let card = KuroClubInviteShareCard(
                clubName: "Sunday Film Room",
                clubDescription: "Two episodes every Sunday night.",
                inviteCode: "Ab12Cd34",
                crest: crest,
                german: german
            )
            try assertValidPNG(KuroShareCardRenderer.renderPNG(card, scale: 2.0))
        }
    }

    @Test("Universal Link share URL helpers produce https://kuro.app URLs and validate invite codes")
    func universalLinkHelpers() {
        #expect(KuroLegalLinks.animeURL(id: 42)?.absoluteString == "https://kuro.app/anime/42")
        #expect(KuroLegalLinks.animeURL(id: 0) == nil)
        #expect(KuroLegalLinks.mangaURL(id: 99)?.absoluteString == "https://kuro.app/manga/99")
        #expect(KuroLegalLinks.clubURL(id: "abc-123")?.absoluteString == "https://kuro.app/club/abc-123")
        #expect(KuroLegalLinks.clubInviteURL(code: "Ab12Cd34")?.absoluteString == "https://kuro.app/join/Ab12Cd34")
        #expect(KuroLegalLinks.clubInviteURL(code: "bad!") == nil)
    }

    @Test("KuroCustomListShareCard renders valid 1080x1350 PNG in Top 5 and Grid styles across EN/DE")
    func customListShareCardRenders() throws {
        let items = (1...9).map { idx in
            KuroCustomListShareCard.Item(
                title: "Title \(idx)",
                metadata: idx % 2 == 0 ? "Manga · 201\(idx % 9)" : "Anime · 202\(idx % 6)",
                artwork: nil
            )
        }
        for style in KuroCustomListShareCardStyle.allCases {
            for german in [false, true] {
                let card = KuroCustomListShareCard(
                    listName: "All-Time Favorites",
                    subtitleLine: german ? "9 Titel · Anime · Manga" : "9 titles · Anime · Manga",
                    items: items,
                    style: style,
                    ranked: true,
                    german: german
                )
                let image = try #require(KuroShareCardRenderer.renderImage(card, scale: 3.0))
                #expect(Int(image.size.width * image.scale) == 1080)
                #expect(Int(image.size.height * image.scale) == 1350)
                try assertValidPNG(KuroShareCardRenderer.renderPNG(card, scale: 3.0))
            }
        }
    }
}
