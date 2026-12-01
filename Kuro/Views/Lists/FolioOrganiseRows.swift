// W9: the Collection page's two organisation entries: the tag words (a local filter over the whole library)
// and the "Your lists" link (opens the lists journey). Both are text, monochrome, 44 pt targets.

import KuroCore
import SwiftUI

/// Tag words under the medium switch. Choosing one filters Collection to that tag across the whole library;
/// choosing it again clears the filter.
struct FolioTagWords: View {
    let tags: [String]
    let selected: String?
    let gutter: CGFloat
    let onSelect: (String?) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: KuroDesignSpacing.md) {
                ForEach(tags, id: \.self) { tag in
                    let isSelected = selected.map { LibraryTagRules.key($0) == LibraryTagRules.key(tag) } ?? false
                    Button {
                        KuroAccessibility.impactHaptic(.light)
                        onSelect(isSelected ? nil : tag)
                    } label: {
                        Text(tag)
                            .font(.kuroMeta(weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.kuroInk : Color.kuroInkSecondary)
                            .underline(isSelected, color: Color.kuroInk)
                            .lineLimit(1)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("folio.tag.\(tag)")
                }
            }
            .padding(.horizontal, gutter)
        }
        .kuroSwipeExclusionZone()
        .accessibilityElement(children: .contain)
    }
}

/// "Your lists · 3 ›" in the Collection header (kept for backwards compatibility).
struct FolioListsLink: View {
    let count: Int
    let gutter: CGFloat
    var forcedGerman: Bool?
    let action: () -> Void

    private var german: Bool { forcedGerman ?? KuroLocale.isGerman }

    var body: some View {
        Button {
            KuroAccessibility.impactHaptic(.light)
            action()
        } label: {
            HStack(spacing: KuroDesignSpacing.xs) {
                Text("\(OrganiseCopy.string(.yourLists, german: german)) · \(count)")
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(Color.kuroInk)
                Image(systemName: "chevron.right")
                    .font(.kuroCustom(11, weight: .semibold, relativeTo: .caption1, maxSize: 16))
                    .foregroundStyle(Color.kuroInkQuiet)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, gutter)
        .accessibilityIdentifier("folio.yourLists")
    }
}

// MARK: - Cover Collages & Shelf Strip

/// Three overlapping fanned mini-posters representing one custom list.
struct FolioCoverFanView: View {
    let urls: [String?]

    var body: some View {
        let slice = Array(urls.prefix(3))
        ZStack(alignment: .bottomLeading) {
            if slice.isEmpty {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.kuroKeyRim, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .frame(width: 36, height: 52)
                    .overlay {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.kuroInkQuiet)
                    }
            } else {
                ForEach(Array(slice.enumerated()), id: \.offset) { index, rawURL in
                    let spec: (x: CGFloat, y: CGFloat, angle: Double, z: Double) = {
                        switch index {
                        case 0: return (0, 3, -6, 1)
                        case 1: return (22, 0, 0, 3)
                        default: return (44, 3, 6, 2)
                        }
                    }()
                    KuroCachedAsyncImage(url: URL(string: rawURL ?? ""), maxPixelSize: 180) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fill)
                        default:
                            Rectangle().fill(Color.kuroMissingArt)
                        }
                    }
                    .frame(width: 36, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.kuroCanvasPage, lineWidth: 1.5)
                    )
                    .shadow(color: Color.black.opacity(0.14), radius: 4, x: 0, y: 2)
                    .rotationEffect(.degrees(spec.angle))
                    .offset(x: spec.x, y: spec.y)
                    .zIndex(spec.z)
                }
            }
        }
        .frame(width: 86, height: 56, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

/// 2x2 square cover mosaic for custom-list gallery cards.
struct FolioCoverMosaic2x2: View {
    let urls: [String?]
    var cornerRadius: CGFloat = 10

    var body: some View {
        let slots: [String?] = (0..<4).map { idx in idx < urls.count ? urls[idx] : nil }
        GeometryReader { proxy in
            let side = max(1, floor((proxy.size.width - 3) / 2))
            VStack(spacing: 3) {
                HStack(spacing: 3) {
                    slotImage(slots[0], size: side)
                    slotImage(slots[1], size: side)
                }
                HStack(spacing: 3) {
                    slotImage(slots[2], size: side)
                    slotImage(slots[3], size: side)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.kuroHairline, lineWidth: 0.5)
        )
        .accessibilityHidden(true)
    }

    private func slotImage(_ rawURL: String?, size: CGFloat) -> some View {
        KuroCachedAsyncImage(url: URL(string: rawURL ?? ""), maxPixelSize: 240) { phase in
            switch phase {
            case .success(let image):
                image.resizable().aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipped()
            default:
                Rectangle().fill(Color.kuroMissingArt.opacity(0.75))
                    .frame(width: size, height: size)
            }
        }
    }
}

/// Visual horizontal strip of custom lists (or curated empty prompt) inside Collection.
struct FolioListsShelfStrip: View {
    let lists: [CustomList]
    let media: [MediaKey: Media]
    let gutter: CGFloat
    var forcedGerman: Bool? = nil
    let onOpenList: (CustomList) -> Void
    let onSeeAll: () -> Void
    let onCreateList: () -> Void

    private var german: Bool { forcedGerman ?? KuroLocale.isGerman }

    var body: some View {
        VStack(alignment: .leading, spacing: KuroDesignSpacing.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text(german ? "DEINE LISTEN · \(lists.count)" : "YOUR LISTS · \(lists.count)")
                    .kuroKicker()
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button {
                    KuroAccessibility.impactHaptic(.light)
                    onSeeAll()
                } label: {
                    HStack(spacing: 3) {
                        Text(OrganiseCopy.string(.seeAll, german: german))
                            .font(.kuroMeta(weight: .semibold))
                            .foregroundStyle(Color.kuroInk)
                        Image(systemName: "chevron.right")
                            .font(.kuroCustom(11, weight: .semibold, relativeTo: .caption1, maxSize: 16))
                            .foregroundStyle(Color.kuroInkQuiet)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(KuroPressStyle())
                .accessibilityIdentifier("folio.yourLists")
            }
            .padding(.horizontal, gutter)

            if lists.isEmpty {
                emptyPromptCard
                    .padding(.horizontal, gutter)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(lists) { list in
                            miniCard(list)
                        }
                        newListCard
                    }
                    .padding(.horizontal, gutter)
                    .padding(.vertical, 2)
                }
                .kuroSwipeExclusionZone()
            }
        }
        .padding(.bottom, KuroDesignSpacing.sm)
    }

    private func miniCard(_ list: CustomList) -> some View {
        let urls = list.items.prefix(3).map { media[$0]?.imageURL }
        let countLine = german
            ? "\(list.items.count) Titel"
            : "\(list.items.count) \(list.items.count == 1 ? "title" : "titles")"
        return Button {
            KuroAccessibility.impactHaptic(.light)
            onOpenList(list)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                FolioCoverFanView(urls: urls)
                Text(list.name)
                    .font(.kuroMeta(weight: .semibold))
                    .foregroundStyle(Color.kuroInk)
                    .lineLimit(1)
                Text(countLine)
                    .font(.kuroCustom(11, relativeTo: .caption2, maxSize: 20))
                    .foregroundStyle(Color.kuroInkQuiet)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(11)
            .frame(width: 164, alignment: .leading)
            .background(Color.kuroCanvasQuiet, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.kuroHairline, lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(KuroPressStyle(pressedScale: 0.98))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(list.name), \(countLine)")
        .accessibilityIdentifier("folio.miniList.\(list.name)")
    }

    private var newListCard: some View {
        Button {
            KuroAccessibility.impactHaptic(.light)
            onCreateList()
        } label: {
            VStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.kuroCustom(16, weight: .medium, relativeTo: .body, maxSize: 24))
                    .foregroundStyle(Color.kuroInk)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.kuroControlFill))
                Text(OrganiseCopy.string(.newList, german: german))
                    .font(.kuroCustom(12, weight: .semibold, relativeTo: .caption1, maxSize: 20))
                    .foregroundStyle(Color.kuroInk)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .padding(11)
            .frame(width: 116)
            .frame(minHeight: 118)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.kuroKeyRim, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(KuroPressStyle(pressedScale: 0.98))
        .accessibilityIdentifier("folio.miniList.new")
    }

    private var emptyPromptCard: some View {
        HStack(spacing: KuroDesignSpacing.md) {
            Text(OrganiseCopy.string(.curatedShelvesHint, german: german))
                .font(.kuroMeta())
                .foregroundStyle(Color.kuroInkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                KuroAccessibility.impactHaptic(.light)
                onCreateList()
            } label: {
                Text("+ \(OrganiseCopy.string(.newList, german: german))")
                    .font(.kuroMeta(weight: .semibold))
                    .foregroundStyle(Color.kuroWhite)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(Capsule(style: .continuous).fill(Color.kuroControlInk))
            }
            .buttonStyle(KuroPressStyle())
            .accessibilityIdentifier("folio.miniList.emptyNew")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.kuroCanvasQuiet, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.kuroHairline, lineWidth: 0.5))
    }
}
