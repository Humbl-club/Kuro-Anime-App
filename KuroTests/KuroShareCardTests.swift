import KuroCore
import KuroLibrary
import SwiftUI
import Testing
@testable import Kuro

@MainActor
@Suite("Wave 6: KuroShareCard (4:5 Feed & 9:16 Story + kuro.app links)")
struct KuroShareCardTests {
    @Test("4:5 Feed template renders crisp 1080x1350 PNG and kuro.app anime link")
    func rendersFeedCard4x5() throws {
        let built = try #require(KuroShareCardRenderer.makeMediaShareCard(
            kind: .anime,
            mediaId: 52991,
            title: "Frieren: Beyond Journey's End",
            metadataLine: "2023 · TV · 28 Episodes",
            excerpt: "After a ten-year quest to defeat the Demon King, an elf mage reflects on human time.",
            entry: nil,
            artworkURLs: [],
            aspect: .feed,
            german: false
        ))
        #expect(built.url.absoluteString == "https://kuro.app/anime/52991")
        #expect(built.card.linkPath == "kuro.app/anime/52991")
        #expect(built.card.aspect == .feed)

        let image = try #require(KuroShareCardRenderer.renderImage(built.card, aspect: .feed, scale: 3.0))
        #expect(Int(image.size.width * image.scale) == 1080)
        #expect(Int(image.size.height * image.scale) == 1350)
        #expect(Self.cornerPixelLuminance(image) > 0.85, "Opaque 4:5 PNG must have editorial paper corners, never black corner triangles")

        let png = try #require(KuroShareCardRenderer.renderPNG(built.card, aspect: .feed, scale: 3.0))
        #expect(png.count > 1000)
    }

    @Test("9:16 Story template renders crisp 1080x1920 PNG and kuro.app manga link")
    func rendersStoryCard9x16() throws {
        let built = try #require(KuroShareCardRenderer.makeMediaShareCard(
            kind: .manga,
            mediaId: 126287,
            title: "Sousou no Frieren",
            metadataLine: "2020 · Manga · Ongoing",
            excerpt: "A quiet reflection on memory and the fleeting lives of companions.",
            entry: nil,
            artworkURLs: [],
            aspect: .story,
            german: true
        ))
        #expect(built.url.absoluteString == "https://kuro.app/manga/126287")
        #expect(built.card.linkPath == "kuro.app/manga/126287")
        #expect(built.card.aspect == .story)

        let image = try #require(KuroShareCardRenderer.renderImage(built.card, aspect: .story, scale: 3.0))
        #expect(Int(image.size.width * image.scale) == 1080)
        #expect(Int(image.size.height * image.scale) == 1920)
        #expect(Self.cornerPixelLuminance(image) > 0.85)

        let png = try #require(KuroShareCardRenderer.renderPNG(built.card, aspect: .story, scale: 3.0))
        #expect(png.count > 1000)
    }

    private static func cornerPixelLuminance(_ image: UIImage) -> Double {
        guard let cg = image.cgImage else { return 0 }
        var rgba = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let r = Double(rgba[0]) / 255.0
        let g = Double(rgba[1]) / 255.0
        let b = Double(rgba[2]) / 255.0
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}
