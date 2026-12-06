import KuroCore
import KuroLibrary
import SwiftUI

// MARK: - Editorial Share Card Sheet (4:5 Feed & 9:16 Story + kuro.app Universal Link)

struct KuroMediaSharePayload: Identifiable {
    let kind: MediaKind
    let mediaId: Int
    let title: String
    let metadataLine: String?
    let excerpt: String?
    let entry: LibraryEntry?
    let artworkURLs: [URL?]

    var id: String { "\(kind.rawValue)-\(mediaId)" }
}

struct KuroShareCardSheet: View {
    let payload: KuroMediaSharePayload

    @Environment(\.dismiss) private var dismiss
    @State private var aspect: KuroShareCardAspect = .feed

    private var german: Bool { KuroLocale.isGerman }

    var body: some View {
        let built = KuroShareCardRenderer.makeMediaShareCard(
            kind: payload.kind,
            mediaId: payload.mediaId,
            title: payload.title,
            metadataLine: payload.metadataLine,
            excerpt: payload.excerpt,
            entry: payload.entry,
            artworkURLs: payload.artworkURLs,
            aspect: aspect,
            german: german
        )

        NavigationStack {
            VStack(spacing: 16) {
                HStack(spacing: 8) {
                    ForEach(KuroShareCardAspect.allCases) { option in
                        let selected = aspect == option
                        Button {
                            KuroAccessibility.selectionHaptic()
                            aspect = option
                        } label: {
                            Text(option.label(german: german))
                                .font(.detailSF(11.5, selected ? .semibold : .medium, relativeTo: .footnote))
                                .foregroundStyle(selected ? Color.kuroWhite : Color.kuroInk)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 34)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(selected ? Color.kuroInk : Color.kuroControlFill)
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(selected ? Color.kuroInk : Color.kuroKeyRim, lineWidth: 1)
                                )
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.top, 8)

                if let built {
                    GeometryReader { geo in
                        let cardSize = aspect.size
                        let scale = max(
                            0.1,
                            min(
                                (geo.size.width - 32) / cardSize.width,
                                (geo.size.height - 16) / cardSize.height,
                                1.0
                            )
                        )
                        built.card
                            .clipShape(RoundedRectangle(cornerRadius: aspect == .feed ? 16 : 12, style: .continuous))
                            .scaleEffect(scale)
                            .frame(width: cardSize.width * scale, height: cardSize.height * scale)
                            .shadow(color: Color.kuroBlack.opacity(0.08), radius: 12, x: 0, y: 6)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }

                Button {
                    KuroAccessibility.impactHaptic(.light)
                    KuroShareCardRenderer.presentMediaCard(
                        kind: payload.kind,
                        mediaId: payload.mediaId,
                        title: payload.title,
                        metadataLine: payload.metadataLine,
                        excerpt: payload.excerpt,
                        entry: payload.entry,
                        artworkURLs: payload.artworkURLs,
                        aspect: aspect,
                        german: german
                    )
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.detailSF(13, .semibold, relativeTo: .subheadline))
                        Text(KuroLocale.text(
                            "Share \(aspect.label(german: false))",
                            "\(aspect.label(german: true)) teilen"
                        ))
                        .font(.detailSF(13, .semibold, relativeTo: .subheadline))
                    }
                    .foregroundStyle(Color.kuroWhite)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color.kuroInk, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }
            .background(Color.kuroBackground)
            .navigationTitle(KuroLocale.text("Share card", "Karte teilen"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    DetailSheetCloseButton { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }
}
