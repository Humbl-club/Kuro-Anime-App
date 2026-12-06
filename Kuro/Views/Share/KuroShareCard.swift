import KuroCore
import KuroLibrary
import SwiftUI
import UIKit

// MARK: - Editorial Share Cards (4:5 Feed & 9:16 Story, synchronous ImageRenderer-safe)
// Every card receives already-loaded `UIImage?` artwork (never async network images) so
// `KuroShareCardRenderer` renders deterministically on frame 0 in light editorial paper palette.

nonisolated enum KuroShareCardAspect: String, CaseIterable, Identifiable, Sendable {
    /// 4:5 editorial feed card (`360 x 450` pt -> `1080 x 1350` px @3x).
    case feed
    /// 9:16 vertical story card (`360 x 640` pt -> `1080 x 1920` px @3x).
    case story

    var id: String { rawValue }

    var size: CGSize {
        switch self {
        case .feed: return CGSize(width: 360, height: 450)
        case .story: return CGSize(width: 360, height: 640)
        }
    }

    func label(german: Bool) -> String {
        switch self {
        case .feed: return german ? "4:5 Beitrag" : "4:5 Feed"
        case .story: return "9:16 Story"
        }
    }
}

enum KuroShareCardMetrics {
    static let size = KuroShareCardAspect.feed.size
    static let storySize = KuroShareCardAspect.story.size
}

private struct ShareCardShell<Content: View>: View {
    let kicker: String
    let linkLabel: String
    var aspect: KuroShareCardAspect = .feed
    @ViewBuilder let content: () -> Content

    var body: some View {
        let isStory = aspect == .story
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Text(kicker)
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.6)
                    .textCase(.uppercase)
                    .foregroundStyle(Color.kuroInkQuiet)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(verbatim: "KURO")
                    .font(.system(size: 11, weight: .heavy))
                    .tracking(2.6)
                    .foregroundStyle(Color.kuroInk)
            }
            .padding(.bottom, 14)

            Rectangle()
                .fill(Color.kuroHairline)
                .frame(height: 1)

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.vertical, isStory ? 26 : 18)

            Rectangle()
                .fill(Color.kuroHairline)
                .frame(height: 1)

            HStack(alignment: .center) {
                Text(verbatim: linkLabel)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.kuroInkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(verbatim: "kuro.app")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.1)
                    .foregroundStyle(Color.kuroInkQuiet)
            }
            .padding(.top, 12)
        }
        .padding(.horizontal, isStory ? 28 : 24)
        .padding(.vertical, isStory ? 44 : 24)
        .frame(width: aspect.size.width, height: aspect.size.height)
        .background(Color.kuroCanvasPage)
        .overlay(
            Rectangle()
                .strokeBorder(isStory ? Color.clear : Color.kuroHairline, lineWidth: 1)
        )
        .environment(\.colorScheme, .light)
    }
}

/// Annual reading / watching summary card rendered from `ProfileStats` + `ProfileStats.Year`.
struct KuroYearShareCard: View {
    let year: ProfileStats.Year
    let timeHours: Int?
    let episodesTotal: Int?
    let chaptersTotal: Int?
    let genres: [String]
    let heroArtwork: UIImage?
    let german: Bool

    var body: some View {
        ShareCardShell(
            kicker: german ? "JAHRESRÜCKBLICK" : "YEAR IN REVIEW",
            linkLabel: german ? "Persönliches Regal" : "Personal shelf"
        ) {
            VStack(alignment: .leading, spacing: 14) {
                if let heroArtwork {
                    ZStack(alignment: .bottomLeading) {
                        Image(uiImage: heroArtwork)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(height: 98)
                            .frame(maxWidth: .infinity)
                            .clipped()
                            .overlay(
                                LinearGradient(
                                    colors: [.clear, Color.black.opacity(0.32)],
                                    startPoint: .center,
                                    endPoint: .bottom
                                )
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                        Text(verbatim: String(year.year))
                            .font(.system(size: 26, weight: .bold, design: .serif))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 8)
                    }
                } else {
                    Text(verbatim: String(year.year))
                        .font(.system(size: 46, weight: .bold, design: .serif))
                        .tracking(-1.0)
                        .foregroundStyle(Color.kuroInk)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(ProfileStatsCopy.yearTitle(year.titles, german: german))
                        .font(.system(size: 22, weight: .semibold, design: .serif))
                        .foregroundStyle(Color.kuroInk)
                        .fixedSize(horizontal: false, vertical: true)
                    if year.completed > 0 {
                        Text(ProfileStatsCopy.completed(year.completed, german: german))
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Color.kuroInkSecondary)
                    }
                }

                HStack(spacing: 10) {
                    if let hours = timeHours, hours > 0 {
                        statPill(
                            value: "\(hours) h",
                            label: german ? "Gesehen" : "Watched"
                        )
                    }
                    if let episodes = episodesTotal, episodes > 0 {
                        statPill(
                            value: "\(episodes)",
                            label: german ? "Folgen" : "Episodes"
                        )
                    }
                    if let chapters = chaptersTotal, chapters > 0 {
                        statPill(
                            value: "\(chapters)",
                            label: german ? "Kapitel" : "Chapters"
                        )
                    }
                }

                if !genres.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(german ? "TOP-GENRES" : "TOP GENRES")
                            .font(.system(size: 9, weight: .semibold))
                            .tracking(1.3)
                            .foregroundStyle(Color.kuroInkQuiet)
                        Text(genres.prefix(3).joined(separator: " · "))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.kuroInk)
                            .lineLimit(2)
                    }
                }

                if let most = year.mostTime {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(german ? "MEISTE ZEIT" : "MOST TIME")
                            .font(.system(size: 9, weight: .semibold))
                            .tracking(1.3)
                            .foregroundStyle(Color.kuroInkQuiet)
                        Text(most.title)
                            .font(.system(size: 14, weight: .medium, design: .serif))
                            .foregroundStyle(Color.kuroInk)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 0)
            }
        }
    }

    private func statPill(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.kuroInk)
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.kuroInkSecondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.kuroControlFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Title share card rendered from an Anime or Manga detail page.
struct KuroMediaShareCard: View {
    let kind: MediaKind
    let title: String
    let metadataLine: String?
    let excerpt: String?
    let statusBadge: String?
    let linkPath: String
    let artwork: UIImage?
    let german: Bool
    var aspect: KuroShareCardAspect = .feed

    var body: some View {
        ShareCardShell(
            kicker: kind == .anime ? "ANIME" : "MANGA",
            linkLabel: linkPath,
            aspect: aspect
        ) {
            if aspect == .story {
                storyLayout
            } else {
                feedLayout
            }
        }
    }

    private var storyLayout: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Spacer(minLength: 0)
                artworkView
                    .frame(width: 168, height: 244)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.kuroHairline, lineWidth: 0.75)
                    )
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.system(size: 25, weight: .semibold, design: .serif))
                    .foregroundStyle(Color.kuroInk)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)

                if let metadataLine, !metadataLine.isEmpty {
                    Text(metadataLine)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(Color.kuroInkSecondary)
                        .lineLimit(2)
                }

                if let statusBadge, !statusBadge.isEmpty {
                    Text(statusBadge)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.kuroInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.kuroControlFill, in: Capsule())
                }
            }

            if let excerpt, !excerpt.isEmpty {
                Text(excerpt)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Color.kuroInkSecondary)
                    .lineSpacing(3.5)
                    .lineLimit(5)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
    }

    private var feedLayout: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                artworkView
                    .frame(width: 96, height: 140)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.kuroHairline, lineWidth: 0.5)
                    )

                VStack(alignment: .leading, spacing: 8) {
                    Text(title)
                        .font(.system(size: 21, weight: .semibold, design: .serif))
                        .foregroundStyle(Color.kuroInk)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)

                    if let metadataLine, !metadataLine.isEmpty {
                        Text(metadataLine)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(Color.kuroInkSecondary)
                            .lineLimit(2)
                    }

                    if let statusBadge, !statusBadge.isEmpty {
                        Text(statusBadge)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.kuroInk)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.kuroControlFill, in: Capsule())
                    }
                }
            }

            if let excerpt, !excerpt.isEmpty {
                Text(excerpt)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(Color.kuroInkSecondary)
                    .lineSpacing(3)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var artworkView: some View {
        if let artwork {
            Image(uiImage: artwork)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Color.kuroControlFill
                Text(kind == .anime ? "ANIME" : "MANGA")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(Color.kuroInkQuiet)
            }
        }
    }
}

/// Private screening invitation card rendered from Club Invite Sheet / Settings.
struct KuroClubInviteShareCard: View {
    let clubName: String
    let clubDescription: String?
    let inviteCode: String
    let crest: ClubCrest
    let german: Bool

    var body: some View {
        ShareCardShell(
            kicker: german ? "PRIVATER CLUB" : "PRIVATE CLUB",
            linkLabel: "kuro.app/join/\(inviteCode)"
        ) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle().strokeBorder(Color.kuroInk, lineWidth: 1.2)
                        if let symbol = crest.symbolName {
                            Image(systemName: symbol)
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(Color.kuroInk)
                        } else {
                            ClubKnot()
                                .stroke(Color.kuroInk, lineWidth: 1.0)
                                .frame(width: 28, height: 28)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .rotationEffect(crest == .knot ? .degrees(-12) : .zero)

                    Text(german ? "EINLADUNG" : "INVITATION")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(1.6)
                        .foregroundStyle(Color.kuroInkQuiet)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text(clubName)
                        .font(.system(size: 28, weight: .semibold, design: .serif))
                        .foregroundStyle(Color.kuroInk)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)

                    if let desc = clubDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !desc.isEmpty {
                        Text(desc)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Color.kuroInkSecondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 0)

                VStack(alignment: .leading, spacing: 6) {
                    Text(german ? "EINLADUNGSCODE" : "INVITE CODE")
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(1.5)
                        .foregroundStyle(Color.kuroInkQuiet)

                    Text(verbatim: inviteCode)
                        .font(.system(size: 24, weight: .semibold, design: .monospaced))
                        .tracking(3.2)
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.kuroControlInk, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
    }
}

enum KuroCustomListShareCardStyle: String, CaseIterable, Identifiable {
    case top5
    case grid3x3

    var id: String { rawValue }
}

/// Editorial showcase share card for a curated custom list (`360x450` at 3x -> `1080x1350` PNG).
struct KuroCustomListShareCard: View {
    struct Item: Identifiable {
        let id = UUID()
        let title: String
        let metadata: String
        let artwork: UIImage?
    }

    let listName: String
    let subtitleLine: String
    let items: [Item]
    let style: KuroCustomListShareCardStyle
    let ranked: Bool
    let german: Bool

    var body: some View {
        ShareCardShell(
            kicker: german ? "KURATIERTE LISTE" : "CURATED LIST",
            linkLabel: german ? "Persönliche Sammlung" : "Personal archive"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(listName)
                        .font(.system(size: 21, weight: .semibold, design: .serif))
                        .foregroundStyle(Color.kuroInk)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitleLine)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(Color.kuroInkSecondary)
                        .lineLimit(1)
                }

                if style == .grid3x3 {
                    gridContent
                } else {
                    topFiveContent
                }

                Spacer(minLength: 0)
            }
        }
    }

    private var topFiveContent: some View {
        let slice = Array(items.prefix(5))
        return VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(slice.enumerated()), id: \.element.id) { index, item in
                HStack(spacing: 10) {
                    if ranked {
                        Text(String(format: "%02d", index + 1))
                            .font(.system(size: 15, weight: .semibold, design: .serif).monospacedDigit())
                            .foregroundStyle(index < 3 ? Color.kuroInk : Color.kuroInkQuiet)
                            .frame(width: 22, alignment: .leading)
                    }
                    posterThumb(item.artwork, width: 28, height: 40, radius: 4)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(item.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.kuroInk)
                            .lineLimit(1)
                        Text(item.metadata)
                            .font(.system(size: 10, weight: .regular))
                            .foregroundStyle(Color.kuroInkQuiet)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                if index < slice.count - 1 {
                    Rectangle().fill(Color.kuroHairline).frame(height: 0.5)
                }
            }
        }
    }

    @ViewBuilder
    private var gridContent: some View {
        let slice = Array(items.prefix(9))
        let rows = slice.count > 6 ? 3 : 2
        let cellW: CGFloat = rows == 3 ? 52 : 74
        let cellH: CGFloat = rows == 3 ? 76 : 110
        let gridSpacing: CGFloat = rows == 3 ? 6 : 8
        let columns = Array(repeating: GridItem(.fixed(cellW), spacing: gridSpacing), count: 3)
        HStack {
            Spacer(minLength: 0)
            LazyVGrid(columns: columns, spacing: gridSpacing) {
                ForEach(0..<(rows * 3), id: \.self) { index in
                    if index < slice.count {
                        posterThumb(slice[index].artwork, width: cellW, height: cellH, radius: 5)
                    } else {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.kuroControlFill)
                            .frame(width: cellW, height: cellH)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func posterThumb(_ image: UIImage?, width: CGFloat, height: CGFloat, radius: CGFloat) -> some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(Color.kuroMissingArt)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.kuroHairline, lineWidth: 0.5)
        )
    }
}
