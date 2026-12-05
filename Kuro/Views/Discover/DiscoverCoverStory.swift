import KuroCore
import KuroLibrary
import SwiftUI

// MARK: - Cover story (Discover + Clubs redesign §6.2 items 3, 6 and 9; Home grammar G§8.3)
// One title in Home's scene-card anatomy, on the title's own artwork material:
//   lead     Today's pick (or the season / essential lead when there is none): the banner at 2.2 : 1
//            with the season-style tab ("TODAY'S" + "pick"), the material foot (title 17 semibold
//            −0.35, the argument 11 pt, a 1 pt divider, the Plan key), then a fact row ("2016 · Movie",
//            "{n} in your clubs ›").
//   gem      the Hidden gem: the same at 3.25 : 1 with "HIDDEN" + "gem" in the tab.
//   feature  the first title of a section: 3.25 : 1, no tab, the facts in the foot, no fact row.
// Without a banner each becomes the capped spread: the cover beside a material panel (132 × 198,
// 104 × 156 compact; a feature 107 × 160), never taller than 220 pt outside accessibility sizes (P14).
// The art and the title open the title (`routes.openMedia`, honouring the pager's tap suppression);
// the Plan key is the existing `TastePlanKey` (plan / unplan with Undo; a tracked title opens the
// editor); a long press opens the card menu (`discoverMenu(for:)`: Plan, Seen it, Not interested, Add
// to club, Open; `DiscoverFrameMenu` outside the Discover page). On the All issue the kind leads the
// fact row ("ANIME · 2016 · Movie", usability §5.11). No score or genre (rulebook §14.5).

/// What a cover story shows (pure). Built from the daily feature, the Hidden gem, a season / trending
/// lead or a section's first title; nothing is shown that the row does not carry.
struct DiscoverStory {
    let card: TasteCard
    /// The tab's words ("Today's pick", "Hidden gem", "This season"…).
    let eyebrow: String
    /// The editorial argument (the daily feature's), if any.
    let argument: String?

    var key: MediaKey { card.key }
    var bannerRaw: String? { card.bannerURL }
    var coverRaw: String? { card.media.imageURL }
    /// The art the page's switch word and material follow: the banner, else the cover.
    var artRaw: String? { bannerRaw ?? coverRaw }

    func facts(length: Bool, german: Bool, kindShown: Bool = false) -> String? {
        DiscoverIssueCopy.facts(kind: card.media.kind, year: card.media.year, formatRaw: card.media.formatRaw,
                                episodes: card.media.episodes, chapters: card.media.chapters,
                                length: length, german: german, kindShown: kindShown)
    }
}

extension DiscoverStory {
    /// The daily feature (or the Hidden gem). Its `Media` is built with the internal memberwise init
    /// (spec D5), so `TastePicksView`'s private factory is not needed.
    init(feature: DailyFeature, eyebrow: String) {
        let media = Media(id: feature.mediaId, kind: feature.kind, title: feature.title,
                          imageURL: feature.coverImageLarge, year: feature.year.map(String.init) ?? "TBA",
                          displayDescription: "", episodes: nil, chapters: nil,
                          rating: feature.score.map { Double($0) / 10 }, genres: feature.genres,
                          statusRaw: nil, formatRaw: feature.format, popularityValue: nil,
                          trendingValue: nil, createdAtValue: nil)
        self.init(card: TasteCard(media: media, bannerURL: feature.bannerImage), eyebrow: eyebrow,
                  argument: feature.displayArgument)
    }

    init(card: TasteCard, eyebrow: String) {
        self.init(card: card, eyebrow: eyebrow, argument: nil)
    }
}

struct DiscoverCoverStory: View {
    enum Kind { case lead, gem, feature }

    let story: DiscoverStory
    let kind: Kind
    /// The content column's width.
    let column: CGFloat

    @Environment(ArtworkMaterialStore.self) private var materials: ArtworkMaterialStore?
    @Environment(SocialActivityStore.self) private var social
    @Environment(FeatureFlags.self) private var flags
    @Environment(\.kuroSuppressCardTaps) private var suppressCardTaps
    @Environment(\.kuroRoutes) private var routes
    @Environment(\.kuroZoomNamespace) private var zoomNamespace
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(DiscoverPageFeedback.self) private var feedback: DiscoverPageFeedback?
    @Environment(\.discoverSection) private var section
    @Environment(\.discoverKindKicker) private var kindKicker

    private var compact: Bool { DiscoverIssueLayout.isCompact(column: column) }

    /// "ANIME · 2016 · Movie" on the All issue: the kind leads the fact row (usability §5.11).
    private func withKind(_ facts: String?) -> String? {
        guard kindKicker else { return facts }
        let kind = DiscoverIssueCopy.kindKicker(story.card.media.kind)
        guard let facts else { return kind }
        return kind + " · " + facts
    }
    private var german: Bool { KuroLocale.isGerman }

    private var zoomID: String? {
        guard zoomNamespace != nil, !reduceMotion else { return nil }
        return "discover-story-\(section?.id ?? story.eyebrow)-\(story.card.id)"
    }

    private var material: ArtworkMaterial {
        let url = story.artRaw.flatMap { URL(string: $0) }
        return materials?.material(for: url, seedHex: story.card.media.coverImageColor) ?? .neutral
    }

    private var friendCount: Int {
        guard kind != .feature, flags.isSocialActivityV1Enabled else { return 0 }
        return social.friendCount(mediaId: story.card.media.id, mediaType: story.card.media.kind.rawValue.uppercased())
    }

    private var aspect: CGFloat {
        kind == .lead ? DiscoverIssueLayout.coverBannerAspect : DiscoverIssueLayout.featureBannerAspect
    }

    private var usesWarmPaperSpread: Bool {
        kind == .feature && (story.bannerRaw == nil || story.bannerRaw?.isEmpty == true)
    }

    var body: some View {
        let material = material
        Group {
            if let banner = story.bannerRaw, !banner.isEmpty {
                bannerStory(banner: banner, material: material)
            } else {
                spread(material: material)
            }
        }
        .background {
            if usesWarmPaperSpread {
                Color.white
            } else {
                LinearGradient(colors: [material.base.color, material.deep.color],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .overlay {
            if usesWarmPaperSpread {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.10), lineWidth: 1)
            } else {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
            }
        }
        .shadow(color: Color.black.opacity(usesWarmPaperSpread ? 0.06 : 0.14),
                radius: usesWarmPaperSpread ? 8 : 12,
                y: usesWarmPaperSpread ? 3 : 5)
        .animation(KuroMotion.playsMotionNow(reduceMotion: reduceMotion) ? KuroMotion.medium : nil, value: material)
    }

    /// The card's continuous corner radius (2026-11-20: 14 pt, was 5).
    static let radius: CGFloat = 14

    // MARK: Banner

    private func bannerStory(banner: String, material: ArtworkMaterial) -> some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                Button(action: open) {
                    Color.clear
                        .aspectRatio(aspect, contentMode: .fit)
                        .overlay { HomeArtwork(url: URL(string: banner), maxPixelSize: 1200, placeholder: material.base.color) }
                        .clipped()
                        .kuroZoomSource(zoomID)
                        .overlay {
                            // Seamless immersive gradient blend into the extracted material foot.
                            ZStack {
                                LinearGradient(
                                    colors: [.clear, material.base.color.opacity(0.55), material.base.color],
                                    startPoint: .center,
                                    endPoint: .bottom
                                )
                                UnevenRoundedRectangle(topLeadingRadius: Self.radius, topTrailingRadius: Self.radius, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                            }
                            .allowsHitTesting(false)
                        }
                        .homeEntrance()
                }
                .buttonStyle(HomeArtworkPressStyle())
                .accessibilityHidden(true)
                .discoverMenu(for: DiscoverCardItem(card: story.card, position: 0))
                if kind != .feature { tab }
            }
            .overlay(alignment: .topTrailing) {
                KuroCardRatingBadge(rating: story.card.media.rating)
                    .padding(10)
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: Self.radius, topTrailingRadius: Self.radius, style: .continuous))
            foot
            if kind != .feature { factRow }
        }
    }

    /// The season-style tab on the art's bottom edge: the eyebrow's first word small, the rest large.
    private var tab: some View {
        let parts = DiscoverIssueCopy.tabParts(story.eyebrow)
        return HStack(alignment: .lastTextBaseline, spacing: 5) {
            if let small = parts.small {
                Text(small)
                    .font(.kuroCustom(7, relativeTo: .caption2, maxSize: 14))
                    .tracking(0.3)
                    .textCase(.uppercase)
            }
            Text(parts.large)
                .font(.kuroCustom(13, weight: .semibold, relativeTo: .headline, maxSize: 24))
                .lineLimit(1)
        }
        .foregroundStyle(HomeInk.tabInk)
        .padding(.horizontal, 8)
        .frame(minHeight: 31)
        .fixedSize(horizontal: false, vertical: true)
        .background(HomeInk.tabFace, in: UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8, style: .continuous))
        .shadow(color: Color.white.opacity(Double(0x65) / 255), radius: 0, y: -1)
        .padding(.leading, 12)
        .accessibilityHidden(true)
    }

    private var secondaryLine: String? {
        kind == .feature ? withKind(story.facts(length: true, german: german, kindShown: kindKicker)) : story.argument
    }

    private var titleButton: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 3) {
                Text(KuroCardText.balancedHeadline(KuroCardText.sanitizeTitleForCard(story.card.media.title)))
                    .font(.kuroEditorial(size: 20, weight: .regular))
                    .foregroundStyle(HomeInk.footTitle)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                if let line = secondaryLine {
                    Text(line)
                        .font(.kuroCustom(kind == .feature ? 10 : 11, relativeTo: .caption1, maxSize: 22))
                        .foregroundStyle(kind == .feature ? HomeInk.footFact : HomeInk.footSecondary)
                        // Four lines, so the pick's argument is never cut mid-word beside the key.
                        .lineLimit(kind == .feature ? 1 : 4)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .discoverMenu(for: DiscoverCardItem(card: story.card, position: 0))
        .accessibilityLabel(spoken)
        .accessibilityHint(KuroLocale.text("Opens details", "Öffnet die Details"))
    }

    private var planKey: some View {
        DiscoverPlanKey(card: story.card, variant: .landscape, compact: compact)
    }

    @ViewBuilder
    private var foot: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
                titleButton
                planKey
            }
            .padding(.horizontal, compact ? 11 : 14)
            .padding(.bottom, 10)
            .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(Double(0x18) / 255)).frame(height: 1) }
        } else {
            HStack(alignment: .center, spacing: compact ? 7 : 8) {
                titleButton
                DiscoverAtLeastWidth(minimum: DiscoverIssueLayout.footKeyColumn(compact: compact) - (compact ? 8 : 12)) {
                    planKey
                }
                .padding(.leading, compact ? 8 : 12)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.14)).frame(width: 1, height: 48)
                }
            }
            .padding(.leading, compact ? 11 : 14)
            .padding(.trailing, 10)
            .frame(minHeight: 58)
            .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(Double(0x18) / 255)).frame(height: 1) }
        }
    }

    @ViewBuilder
    private var factRow: some View {
        let facts = withKind(story.facts(length: false, german: german, kindShown: kindKicker))
        let friends = friendCount
        if facts != nil || friends > 0 {
            HStack(spacing: 8) {
                if let facts {
                    Text(facts)
                        .font(.kuroCustom(compact ? 9 : 10, relativeTo: .caption2, maxSize: 22))
                        .foregroundStyle(HomeInk.footFact)
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 8)
                if friends > 0 {
                    Button(action: open) {
                        Text(DiscoverIssueCopy.friendLine(friends, german: german))
                            .font(.kuroCustom(compact ? 9 : 10, relativeTo: .caption2, maxSize: 22))
                            .foregroundStyle(HomeInk.footFact)
                            .lineLimit(1)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(DiscoverFrameCopy.clubCount(friends, german: german))
                    .accessibilityHint(KuroLocale.text("Opens details", "Öffnet die Details"))
                }
            }
            .frame(minHeight: 40)
            .padding(.leading, compact ? 11 : 14)
            .padding(.trailing, compact ? 10 : 12)
            .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(Double(0x0D) / 255)).frame(height: 1) }
        }
    }

    // MARK: Spread (no banner)

    private func spread(material: ArtworkMaterial) -> some View {
        let cover = kind == .feature
            ? DiscoverIssueLayout.featureSpreadCover(compact: compact)
            : DiscoverIssueLayout.spreadCover(compact: compact)
        let insetCoverHeight = usesWarmPaperSpread ? max(80, cover.height - 20) : cover.height
        let featureFacts = withKind(story.facts(length: kind == .feature, german: german, kindShown: kindKicker))
        let isMangaLeaf = usesWarmPaperSpread && story.card.media.kind == .manga
        return HStack(alignment: .top, spacing: 0) {
            Button(action: open) {
                Group {
                    if isMangaLeaf {
                        HomeArtwork(url: story.coverRaw.flatMap { URL(string: $0) }, maxPixelSize: 600,
                                    placeholder: HomeInk.posterFill, seedHex: story.card.media.coverImageColor,
                                    usesMaterialWash: true)
                            .frame(width: cover.width - 8, height: insetCoverHeight - 8)
                            .overlay(alignment: .topTrailing) {
                                KuroCardRatingBadge(rating: story.card.media.rating)
                                    .padding(4)
                            }
                            .padding(4)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(Color.black.opacity(0.10), lineWidth: 1))
                            .kuroZoomSource(zoomID)
                            .background(alignment: .topLeading) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color(hex: "E4E4E6"))
                                        .offset(x: 2, y: 2)
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color(hex: "FAFAFA"))
                                        .padding(1)
                                        .offset(x: 2, y: 2)
                                }
                            }
                            .padding(.leading, 10)
                            .padding(.vertical, 10)
                    } else {
                        HomeArtwork(url: story.coverRaw.flatMap { URL(string: $0) }, maxPixelSize: 600,
                                    placeholder: HomeInk.posterFill, seedHex: story.card.media.coverImageColor,
                                    usesMaterialWash: true)
                            .frame(width: cover.width, height: insetCoverHeight)
                            .overlay(alignment: .topTrailing) {
                                KuroCardRatingBadge(rating: story.card.media.rating)
                                    .padding(6)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: usesWarmPaperSpread ? 8 : 0, style: .continuous))
                            .overlay {
                                if usesWarmPaperSpread {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
                                }
                            }
                            .kuroZoomSource(zoomID)
                            .padding(.leading, usesWarmPaperSpread ? 10 : 0)
                            .padding(.vertical, usesWarmPaperSpread ? 10 : 0)
                    }
                }
                .homeEntrance()
            }
            .buttonStyle(HomeArtworkPressStyle())
            .accessibilityHidden(true)
            .discoverMenu(for: DiscoverCardItem(card: story.card, position: 0))

            VStack(alignment: .leading, spacing: 0) {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 5) {
                        if usesWarmPaperSpread || kind != .feature {
                            Text(story.eyebrow)
                                .font(.kuroCustom(usesWarmPaperSpread ? 9 : 7, weight: usesWarmPaperSpread ? .medium : .regular,
                                                  relativeTo: .caption2, maxSize: 16))
                                .tracking(usesWarmPaperSpread ? 1.0 : 1.4)
                                .textCase(.uppercase)
                                .foregroundStyle(usesWarmPaperSpread ? Color.kuroMuted : HomeInk.footSecondary)
                                .lineLimit(1)
                        }
                        Text(KuroCardText.balancedHeadline(KuroCardText.sanitizeTitleForCard(story.card.media.title)))
                            .font(.kuroEditorial(size: kind == .feature ? 19 : (compact ? 20 : 22), weight: .regular))
                            .foregroundStyle(usesWarmPaperSpread ? Color.kuroInk : HomeInk.footTitle)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : (compact ? 2 : 3))
                        if usesWarmPaperSpread, let featureFacts {
                            Text(featureFacts)
                                .font(.kuroCustom(compact ? 10 : 11, relativeTo: .caption1, maxSize: 22))
                                .foregroundStyle(Color.kuroMuted)
                                .lineLimit(1)
                        } else if kind != .feature, let argument = story.argument {
                            Text(argument)
                                .font(.kuroCustom(11, relativeTo: .caption1, maxSize: 22))
                                .foregroundStyle(HomeInk.footSecondary)
                                .lineLimit(compact ? 2 : 3)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .discoverMenu(for: DiscoverCardItem(card: story.card, position: 0))
                .accessibilityLabel(spoken)
                .accessibilityHint(KuroLocale.text("Opens details", "Öffnet die Details"))

                Spacer(minLength: 8)

                let spreadPlanKey = DiscoverPlanKey(card: story.card,
                                                    variant: .landscape,
                                                    compact: compact,
                                                    trailingAligned: false,
                                                    onLightSurface: usesWarmPaperSpread)
                if usesWarmPaperSpread {
                    spreadPlanKey
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 8) {
                            if let featureFacts { factText(featureFacts) }
                            Spacer(minLength: 0)
                            spreadPlanKey.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            if let featureFacts { factText(featureFacts) }
                            spreadPlanKey
                        }
                    }
                }
            }
            .padding(.horizontal, compact ? 11 : 14)
            .padding(.vertical, compact ? 10 : 12)
            .frame(maxWidth: .infinity, minHeight: cover.height, alignment: .topLeading)
        }
    }

    private func factText(_ facts: String) -> some View {
        Text(facts)
            .font(.kuroCustom(compact ? 9 : 10, relativeTo: .caption2, maxSize: 22))
            .foregroundStyle(usesWarmPaperSpread ? Color.kuroMuted : HomeInk.footFact)
            .lineLimit(1)
            .accessibilityHidden(true)
    }

    // MARK: Actions

    private var spoken: String {
        let title = kindKicker ? DiscoverIssueCopy.kindSpoken(story.card.media.kind, title: story.card.media.title)
                               : story.card.media.title
        if kind == .feature {
            return DiscoverIssueCopy.featureSpoken(title: title, facts: story.facts(length: true, german: german))
        }
        return DiscoverIssueCopy.storySpoken(eyebrow: story.eyebrow, title: title,
                                             argument: story.argument, facts: story.facts(length: false, german: german))
    }

    private func open() {
        guard !suppressCardTaps else { return }
        KuroAccessibility.impactHaptic(.light)
        feedback?.trackOpen(story.key, slot: section.map { DiscoverCardSlot(section: $0.id, position: 0) }, via: "card")
        routes.openMedia(MediaRoute(story.key, zoomSourceID: zoomID))
    }
}

/// Lays its one child out at its own ideal width, but never narrower than `minimum` (the key column
/// keeps Home's measured width and grows only for a longer label, never truncating it). `maximum`
/// (index rows) caps the growth: a long label ("Auf deiner Liste") then uses the key's own 0.7 minimum
/// scale instead of squeezing the row's title and facts into truncation.
struct DiscoverAtLeastWidth: Layout {
    let minimum: CGFloat
    var maximum: CGFloat = .infinity

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let ideal = child.sizeThatFits(.unspecified)
        let width = min(max(minimum, ideal.width), max(minimum, maximum))
        let fitted = child.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
        return CGSize(width: width, height: fitted.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}
