import KuroCore
import SwiftUI

// MARK: - Local refinement and the one rail (Discover + Clubs redesign §6.2 item 8; usability R6, D10)
// A rail's refinement is local (editorial-first rule: it filters the loaded rail, never the catalogue,
// and never resets the page): 11 pt medium words "Any length · Up to 13 episodes · Over 50 episodes ·
// Finished" (Discover's own words, D10; `DiscoverRailFilter`'s labels stay for its other users), the
// unselected in `kuroMuted`, the selected in ink with a 16 × 1.5 rule, wrapping so they never clip at
// 288, each a 44 pt target; VoiceOver hears the group as "Refine this rail".
// The rail: 2 : 3 covers (radius 4) sized by the edge-peek rule (100 × 150 at 390, a slice of the next
// cover always showing; details-songs spec §5.1), a 12 pt title, a 10 pt line and the Plan key (R3),
// 14 pt apart, bleeding past the trailing gutter; up to ten, then "See all {n} ›" under it.

struct DiscoverRefineRow: View {
    @Binding var selection: DiscoverRailFilter

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(DiscoverRailFilter.allCases, id: \.self) { filter in
                    let selected = filter == selection
                    let word = DiscoverIssueCopy.refineWord(filter, german: KuroLocale.isGerman)
                    Button {
                        guard !selected else { return }
                        KuroAccessibility.impactHaptic(.light)
                        selection = filter
                    } label: {
                        Text(word)
                            .font(.kuroCustom(12, weight: .medium, relativeTo: .caption1, maxSize: 22))
                            .foregroundStyle(selected ? Color.white : Color.kuroInkSecondary)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(selected ? Color.kuroIndigo : Color.kuroControlFill)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(selected ? Color.clear : Color.kuroHairline, lineWidth: 0.5)
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(HomeContactStyle())
                    .accessibilityLabel(word)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .kuroSwipeExclusionZone()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(DiscoverIssueCopy.refineLabel(german: KuroLocale.isGerman))
    }
}

/// Trending (with its refinement) and Tonight's shelf: the page's one horizontal rail grammar.
struct DiscoverIssueRail: View {
    let anchor: String
    let title: String
    let purpose: String?
    var newMarker: String? = nil
    /// The section's titles still on the page, in claim order.
    let cards: [TasteCard]
    /// What "See all {n}" counts (after dedupe and hiding).
    let total: Int
    /// false: the section's See all is open-ended (it pages past the loaded rows): "See all ›", no number.
    var exactCount: Bool = true
    /// The content column's width; `gutter` is the page's, so the rail bleeds to the column's edge.
    let column: CGFloat
    let gutter: CGFloat
    var refines: Bool = false
    /// The section's own list (what See all draws) and the part of it no other section shows: a
    /// refinement draws from `refinePool` and counts `ownCards` (R6), so it never runs out after the
    /// claimed ten nor repeats a series another section shows (R2).
    var ownCards: [TasteCard] = []
    var refinePool: [TasteCard] = []
    var airingSlots: [Int: DiscoverAiringSlot] = [:]
    var mangaSlots: [Int: DiscoverMangaSlot] = [:]
    var showsEpisodeBadge: Bool = false
    var onSeeAll: (() -> Void)? = nil
    /// See all with the rail's refinement selected (R6); falls back to `onSeeAll`.
    var onSeeAllRefined: ((DiscoverRailFilter) -> Void)? = nil

    @State private var filter: DiscoverRailFilter = .all
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let compact = DiscoverIssueLayout.isCompact(column: column)
        let refined = DiscoverRailRefine.make(filter: refines ? filter : .all, cards: cards, total: total,
                                              ownCards: ownCards, refinePool: refinePool)
        let rail = Array(refined.cards.prefix(DiscoverIssueLayout.railCap))
        let seeAllTotal = refined.total
        let offersSeeAll = onSeeAll != nil && DiscoverIssueLayout.offersSeeAll(total: seeAllTotal, shown: rail.count)
        let german = KuroLocale.isGerman
        let motion = KuroMotion.playsMotionNow(reduceMotion: reduceMotion)
        VStack(alignment: .leading, spacing: 0) {
            DiscoverSectionHeader(
                title: title,
                purpose: purpose,
                newMarker: newMarker,
                compact: compact,
                seeAllTitle: offersSeeAll ? DiscoverIssueCopy.seeAll(exactCount ? seeAllTotal : nil, german: german) : nil,
                seeAllSpoken: offersSeeAll ? DiscoverIssueCopy.seeAllSpoken(exactCount ? seeAllTotal : nil, section: title, german: german) : nil,
                onSeeAll: offersSeeAll ? {
                    if refines, filter != .all, let onSeeAllRefined { onSeeAllRefined(filter) } else { onSeeAll?() }
                } : nil
            )
            .padding(.horizontal, gutter)
            .padding(.bottom, purpose == nil ? (refines ? 4 : DiscoverIssueLayout.headingToContent) : 0)
            if refines {
                DiscoverRefineRow(selection: $filter)
                    .padding(.horizontal, gutter)
                    .padding(.bottom, 6)
            }
            if rail.isEmpty {
                KuroStateView(.empty,
                              title: KuroLocale.text("Nothing here for this choice.", "Für diese Auswahl gibt es hier nichts."),
                              layout: .inline)
                    .padding(.horizontal, gutter)
            } else {
                let cover = DiscoverIssueLayout.railCover(column: column, gutter: gutter)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: DiscoverIssueLayout.railSpacing) {
                        ForEach(Array(rail.enumerated()), id: \.element.id) { index, card in
                            DiscoverCoverTile(
                                card: card,
                                width: cover.width,
                                height: cover.height,
                                position: index,
                                airing: card.media.kind == .anime ? airingSlots[card.media.id] : nil,
                                mangaSlot: card.media.kind == .manga ? mangaSlots[card.media.id] : nil,
                                showsEpisodeBadge: showsEpisodeBadge
                            )
                                .transition(DiscoverCardMotion.transition(motion: motion))
                        }
                    }
                    .padding(.horizontal, gutter)
                    // Room for the covers' soft drop inside the horizontal scroll's clip.
                    .padding(.vertical, 6)
                }
                .kuroSwipeExclusionZone()
            }
        }
        .animation(motion ? KuroMotion.settle : nil, value: cards.map(\.id))
        .id(anchor)
    }
}

/// What a rail draws and counts for one refinement (pure; R6). "Any length" keeps the claimed cards
/// and the section's total; a choice filters the section's whole unclaimed list (not only the claimed
/// ten plus reserve) and counts the matching titles of its See all list.
struct DiscoverRailRefine {
    let cards: [TasteCard]
    let total: Int

    static func make(filter: DiscoverRailFilter, cards: [TasteCard], total: Int,
                     ownCards: [TasteCard], refinePool: [TasteCard]) -> DiscoverRailRefine {
        guard filter != .all else { return DiscoverRailRefine(cards: cards, total: total) }
        let matches: (TasteCard) -> Bool = { filter.includes(episodes: $0.media.episodes, statusRaw: $0.media.statusRaw) }
        // The claimed cards first, in their order, then the rest of the unclaimed list.
        let claimed = cards.filter(matches)
        let claimedKeys = Set(claimed.map(\.key))
        let rest = refinePool.filter { matches($0) && !claimedKeys.contains($0.key) }
        let source = ownCards.isEmpty ? cards : ownCards
        return DiscoverRailRefine(cards: claimed + rest, total: max(claimed.count + rest.count, source.filter(matches).count))
    }
}
