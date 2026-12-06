import KuroCore
import KuroLibrary
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Editorial Share Card Renderer

struct KuroShareCardTransferable: Transferable {
    let pngData: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { card in
            card.pngData
        }
    }
}

@MainActor
enum KuroShareCardRenderer {
    static func renderImage<Content: View>(
        _ card: Content,
        aspect: KuroShareCardAspect = .feed,
        scale: CGFloat = 3.0
    ) -> UIImage? {
        let renderer = ImageRenderer(content: card)
        renderer.proposedSize = ProposedViewSize(aspect.size)
        renderer.scale = scale
        renderer.isOpaque = true
        return renderer.uiImage
    }

    static func renderPNG<Content: View>(
        _ card: Content,
        aspect: KuroShareCardAspect = .feed,
        scale: CGFloat = 3.0
    ) -> Data? {
        renderImage(card, aspect: aspect, scale: scale)?.pngData()
    }

    static func cachedArtwork(urls: [URL?], maxPixelSizes: [Int?]) -> UIImage? {
        for url in urls.compactMap({ $0 }) {
            for maxSize in maxPixelSizes {
                if let cached = ImagePipeline.shared.cachedImageSync(url: url, maxPixelSize: maxSize) {
                    return cached
                }
            }
        }
        return nil
    }

    static func presentClubInviteCard(
        clubName: String,
        description: String?,
        inviteCode: String,
        crest: ClubCrest,
        german: Bool
    ) {
        let card = KuroClubInviteShareCard(
            clubName: clubName,
            clubDescription: description,
            inviteCode: inviteCode,
            crest: crest,
            german: german
        )
        var items: [Any] = []
        if let image = renderImage(card) {
            items.append(image)
        }
        if let url = KuroLegalLinks.clubInviteURL(code: inviteCode) {
            items.append(url)
        }
        present(items: items)
    }

    static func presentCustomListCard(
        listName: String,
        subtitleLine: String,
        items: [KuroCustomListShareCard.Item],
        style: KuroCustomListShareCardStyle,
        ranked: Bool,
        german: Bool
    ) {
        let card = KuroCustomListShareCard(
            listName: listName,
            subtitleLine: subtitleLine,
            items: items,
            style: style,
            ranked: ranked,
            german: german
        )
        guard let image = renderImage(card, scale: 3.0) else { return }
        present(items: [image])
    }

    static func makeMediaShareCard(
        kind: MediaKind,
        mediaId: Int,
        title: String,
        metadataLine: String?,
        excerpt: String?,
        entry: LibraryEntry?,
        artworkURLs: [URL?],
        aspect: KuroShareCardAspect = .feed,
        german: Bool
    ) -> (card: KuroMediaShareCard, url: URL)? {
        let fallbackScheme = kind == .anime ? "kuro://anime/\(mediaId)" : "kuro://manga/\(mediaId)"
        let url: URL? = kind == .anime
            ? (KuroLegalLinks.animeURL(id: mediaId) ?? URL(string: fallbackScheme))
            : (KuroLegalLinks.mangaURL(id: mediaId) ?? URL(string: fallbackScheme))
        guard let url else { return nil }

        let artwork = cachedArtwork(urls: artworkURLs, maxPixelSizes: [600, 1400, 1100, 520, nil])
        let badge: String? = entry.flatMap { e in
            let statusWord = DetailCopy.listStatus(e.status.rawValue, medium: kind, german: german, perspective: .own)
            if let rating = e.rating?.value, let statusWord {
                return "\(statusWord) · \(rating)/10"
            }
            return statusWord
        }
        let pathPrefix = kind == .anime ? "anime" : "manga"
        let card = KuroMediaShareCard(
            kind: kind,
            title: title,
            metadataLine: metadataLine,
            excerpt: excerpt,
            statusBadge: badge,
            linkPath: "kuro.app/\(pathPrefix)/\(mediaId)",
            artwork: artwork,
            german: german,
            aspect: aspect
        )
        return (card, url)
    }

    static func presentMediaCard(
        kind: MediaKind,
        mediaId: Int,
        title: String,
        metadataLine: String?,
        excerpt: String?,
        entry: LibraryEntry?,
        artworkURLs: [URL?],
        aspect: KuroShareCardAspect = .feed,
        german: Bool
    ) {
        guard let built = makeMediaShareCard(
            kind: kind,
            mediaId: mediaId,
            title: title,
            metadataLine: metadataLine,
            excerpt: excerpt,
            entry: entry,
            artworkURLs: artworkURLs,
            aspect: aspect,
            german: german
        ) else { return }

        var items: [Any] = []
        if let image = renderImage(built.card, aspect: aspect) {
            items.append(image)
        }
        items.append(built.url)
        present(items: items)
    }

    static func present(items: [Any]) {
        guard !items.isEmpty else { return }
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              let root = scene.keyWindow?.rootViewController else {
            return
        }
        var top = root
        while let presented = top.presentedViewController {
            top = presented
        }
        if let popover = controller.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        top.present(controller, animated: true)
    }
}
