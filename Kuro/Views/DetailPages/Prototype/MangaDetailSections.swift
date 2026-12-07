import KuroCore
import KuroLibrary
import SwiftUI

// MARK: - Manga detail page (prototype fidelity, Task 7; spec §5.2; ref-detail-manga-390.png)
// The one manga detail for everybody (series flags on or off). Data comes from the existing owners:
// | Read                                         | Owner                       | Feeds                                        |
// | -------------------------------------------- | --------------------------- | -------------------------------------------- |
// | `fetchMediaLadder`                           | CatalogStore                | "Seen the anime?" (the ladder's adaptation)  |
// | authors / characters (credits_cast_v1)       | CatalogStore                | "Behind the pages.", "The characters."       |
// | `fetchChaptersNext` / `fetchChaptersPage`    | CatalogStore                | chapter rows (only when real), More chapters |
// | `resolveReadLinks`                           | ProviderAvailabilityStore   | Where to read, "Read legally", chapter rows  |
// | `fetchExternalLinks` (the adaptation's)      | CatalogStore                | "Official anime site ↗"                      |
// | `clubActivityForMedia` (cached bundles)      | ClubsStore                  | club rails holding this title ("Between us.") |
// | `mediaSchedule`                              | ReleasesStore (`.detailReleases`) | the next-chapter glance (+ bell)       |
// | `fetchSimilar` (media_similar_v1, else the live RPC) | RecommendationsReader | "More like this." (Plan keys)     |
// | `detailBundle` (series flags on only)        | HomeStore                   | `detail_copy` hook/premise, watched guide    |
// | friend activity (`FriendsActivitySection`)   | SocialActivityStore         | club presence, "Between us." (social_activity_v1) |
// Loading: the hero and story draw at once; the other sections wait behind `KuroSkeleton(.detailSection)`
// until the ladder, the first chapters, credits and read links settle, and an offline band with Try
// again sits under the hero. A failed ladder read shows the branded failed state with Try again; the
// chapter, credit and link owners still answer a failed read with an empty list (open item).
// Tracking writes go through `LibraryActions.apply` (`DetailAdvance`: a +1 on a Planned title also
// makes it Reading), `LibraryActions.remove` (asked first, with Undo) and the shared tracking editor
// route; the page acts only on the entry that is open.
//
// Look (PROTOTYPE_SPEC.md §4 manga tables, instrument.css `dialog[data-rich=true][data-medium=manga]`):
// paper `#f6f5ef`; the intro band is the artwork `wash → #faf9f2` with a faint 7 pt ruling (the
// prototype's measured band; the anime band is `base → deep`); the serif appears on the title, the
// hook, "Your bookmark", chapter numbers (italic) and "Seen the anime?".
// Navigation (contract 2026-11-02, DetailNavigation.swift): a journey page with the shrinking header
// (`.detailJourneyChrome`; the round keys are the neutral paper key over the light folio band); every
// tap inside pushes through `\.kuroRoutes`; folds remember their state for the session.

/// Everything the page shows besides the catalogue row and the Library entry. Fixture renders pass a
/// complete value; the live page fills it from the owners above.
struct MangaDetailContent {
    var adaptation: MediaLadderItem? = nil
    var characters: [(character: Character, role: String)] = []
    var authors: [(author: Author, role: String)] = []
    var staff: [(staff: Staff, role: String)] = []
    var chapters: [MangaChapter] = []
    var readLinks: [ProviderSheetItem] = []
    /// Availability freshness for the provider sheet ("Checked 2 days ago."), when there is one.
    var readStatusCaption: String? = nil
    /// The anime adaptation's official site (its external links), when it has a valid one.
    var adaptationSite: URL? = nil
    var bundle: SeriesDetailBundle? = nil
    var friendsPreview: SocialActivityStore.FriendActivityResponse? = nil
    /// Release rows for renders (the live page reads `ReleasesStore` through `.detailReleases`).
    var schedule: [ReleaseScheduleItem] = []
    /// "More like this." cards (renders; the live page reads `RecommendationsReader`).
    var similar: [SimilarTitle] = []
    /// Renders: the bell's state without the release store (nil: the store's answer).
    var reminderOn: Bool? = nil
    /// Story tags split into spoiler-free and spoiler-gated themes (max 8 each).
    var tagSplit: CatalogStore.TitleTagSplit = .empty
}

/// The manga sheet's measured colours.
enum MangaInk {
    static let paper = Color(hex: "F6F5EF")
    static let bandEnd = Color(hex: "FAF9F2")
    static let bandRule = Color(hex: "D2D4C6")
    static let ruling = Color(hex: "242920", opacity: Double(0x03) / 255)
    static let kicker = Color(hex: "62695B")
    static let closeFill = Color(hex: "EDEEDF", opacity: Double(0xEF) / 255)
    static let closeInk = Color(hex: "394631")
    static let bodyGlow = Color(hex: "ADB497", opacity: Double(0x16) / 255)
    static let adaptationCaption = Color(hex: "687668")
    static let symbolFill = Color(hex: "F7F8F0")
    static let guideShadow = Color(hex: "E0E4D9", opacity: Double(0x66) / 255)
    static let publisherRule = Color(hex: "BFC7B7")
    static let publisherCaption = Color(hex: "6F7769")
    static let guideText = Color(hex: "65745E")
}

struct MangaDetailPage: View {
    let manga: Manga
    private let preview: MangaDetailContent?

    init(manga: Manga, preview: MangaDetailContent? = nil) {
        self.manga = manga
        self.preview = preview
        self._content = State(initialValue: preview ?? MangaDetailContent())
        self._pending = State(initialValue: preview == nil ? DetailLoadPart.manga : [])
    }

    @Environment(CatalogStore.self) private var catalog
    @Environment(FeatureFlags.self) private var flags
    @Environment(HomeStore.self) private var home
    @Environment(LibraryStore.self) private var library
    @Environment(LibraryActions.self) private var libraryActions
    @Environment(ArtworkMaterialStore.self) private var materials
    @Environment(ClubsStore.self) private var clubs
    @Environment(ProviderAvailabilityStore.self) private var availability
    @Environment(OutboundLinkTelemetry.self) private var outboundLinks
    /// Optional: fixture hosts may not inject one (then print commerce stays hidden).
    @Environment(MangaCommerceStore.self) private var commerce: MangaCommerceStore?
    /// Optional: fixture hosts may not inject one (then "More like this." stays hidden).
    @Environment(RecommendationsReader.self) private var recommendations: RecommendationsReader?
    @Environment(\.kuroRoutes) private var routes
    @Environment(GuestSession.self) private var guest: GuestSession?
    @Environment(\.kuroFoldMemory) private var folds
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Optional: fixture hosts may not inject one (then the page counts as online).
    @Environment(NetworkMonitor.self) private var network: NetworkMonitor?

    @State private var content: MangaDetailContent
    /// The shrinking header's progress (read by the chrome only).
    @State private var collapse = DetailCollapseState()
    /// Foldable sections whose top has scrolled above the view (F2: a collapse scrolls them back).
    @State private var foldsAbove: Set<DetailSection> = []
    @State private var releaseItems: [ReleaseScheduleItem]?
    @State private var releaseSongs: [ThemeSong]?
    @State private var roster: [SocialActivityStore.FriendTitleActivity] = []
    @State private var toast: KuroToastState?
    @State private var toastTask: Task<Void, Never>?
    @State private var showVerdict = false
    @State private var showProviders = false
    @State private var sharePayload: KuroMediaSharePayload? = nil
    @State private var commercePayload: MangaCommercePayload? = nil
    @State private var actionScope = AccountActionScope()
    @State private var confirmTrigger = 0
    @State private var savingNext = false
    @State private var loadGeneration = UUID()
    @State private var creditsGeneration = UUID()
    /// First loads still pending (the skeleton holds the page's lower sections until they settle).
    @State private var pending: Set<DetailLoadPart>
    /// Try again (offline band) and a reconnect reload the page's reads.
    @State private var reloadToken = 0
    /// The ladder read failed (not "no adaptation"): the failed state with Try again shows.
    @State private var ladderFailed = false
    /// The entry a confirmed "Remove from list" will remove.
    @State private var pendingRemoval: LibraryEntry?
    /// "More like this." for one account and title (dropped when the account changes).
    @State private var similar: [SimilarTitle] = []
    @State private var similarKey: String?
    /// The page's Plan controller for the "More like this." keys.
    @State private var plans = TastePlanController()

    private var german: Bool { KuroLocale.isGerman }
    private var entry: LibraryEntry? { library.entry(for: manga.libraryKey) }
    private var accountId: String? { libraryActions.accountSession.current?.userId }
    private var castMembers: [CastMember] { DetailCastRail.members(content.characters) }

    /// The page's own ladder titles ("Seen the anime?"), which "More like this." never repeats.
    private var ownLadder: Set<MediaKey> {
        var keys: Set<MediaKey> = [manga.libraryKey]
        if let adaptation = content.adaptation, let key = DetailNavigation.ladderKey(adaptation) { keys.insert(key) }
        return keys
    }

    private var shownSimilar: [SimilarTitle] {
        let items = preview != nil && !content.similar.isEmpty ? content.similar
            : (similarKey == DetailMoreLikeThisRule.stateKey(account: accountId, kind: .manga, id: manga.id) ? similar : [])
        return DetailMoreLikeThisRule.filtered(items, key: \.key, excluding: ownLadder)
    }

    /// Year · format · status · volumes · chapters (finished / out now) · score (details-songs §7.2).
    private var facts: [DetailFacts.Part] {
        var parts = DetailFacts.manga(year: manga.startDateYear, format: manga.format, status: manga.status,
                          volumes: manga.volumeCount, chapters: manga.chapterCount,
                          averageScore: manga.averageScore, german: german, locale: KuroLocale.locale)
        if manga.chapterCount == nil, let latest = manga.latestChapter, latest > 0 {
            let out = Int(floor(latest))
            let label = german ? "\(out) Kap. da" : "\(out) ch out"
            let insertAt = parts.last?.isScore == true ? parts.count - 1 : parts.count
            parts.insert(DetailFacts.Part(text: label, isScore: false), at: insertAt)
        }
        return parts
    }
    private var progress: Int { entry?.progress ?? 0 }
    private var total: Int? { MangaDetailSections.bookmarkTotal(chapterCount: manga.chapterCount) }
    private var bookmarkCaption: String? {
        if let total {
            return MangaDetailSections.bookmarkCaption(total: total,
                                                       releasing: manga.status?.uppercased() == "RELEASING",
                                                       german: german)
        }
        if let latest = manga.latestChapter, latest > 0 {
            let out = Int(floor(latest))
            let unread = max(0, out - progress)
            if unread > 0 {
                return german ? "\(out) Kap. erschienen · \(unread) ungelesen" : "\(out) chapters out · \(unread) unread"
            }
            return german ? "\(out) Kap. erschienen" : "\(out) chapters out"
        }
        return MangaDetailSections.bookmarkCaption(total: nil,
                                                   releasing: manga.status?.uppercased() == "RELEASING",
                                                   german: german)
    }
    private var upcoming: [ReleaseScheduleItem] {
        DetailNextReleaseSection.upcoming((releaseItems?.isEmpty == false ? releaseItems : nil)
                                          ?? (content.schedule.isEmpty ? nil : content.schedule)
                                          ?? DetailNextReleaseSection.seed(for: manga))
    }
    private var nextChapter: Int? {
        MangaDetailSections.nextChapter(progress: progress, chapterCount: manga.chapterCount, status: manga.status,
                                        scheduledNext: DetailSectionPolicy.scheduledNext(upcoming, kind: .chapter))
    }
    /// The best legal read link (chapter rows open it, as the legacy rows did).
    private var readLink: ProviderSheetItem? { MangaDetailSections.publisherLink(from: content.readLinks) }

    private var coverURL: URL? {
        [manga.coverImageLarge, manga.coverImageMedium].compactMap { $0.flatMap(AnimeDetailPage.webURL) }.first
    }

    private var material: ArtworkMaterial {
        materials.material(for: coverURL, seedHex: manga.coverImageColor)
    }

    private var copy: SeriesDetailBundle.Copy? {
        guard let copy = content.bundle?.copy, copy.storyState == "present" || copy.storyState == "source" else { return nil }
        return copy
    }

    private var hook: String? { copy?.hook?.detailNonEmpty }

    private var credits: [DetailCreditRow] {
        DetailCreditRow.manga(authors: content.authors, staff: content.staff, german: german)
    }
    private var publisher: ProviderSheetItem? { readLink }
    /// `social_activity_v1`: the server kill switch for notes, reactions and the club roster.
    private var socialEnabled: Bool { flags.isSocialActivityV1Enabled && guest?.isGuest != true }
    private var clubPeople: Int { socialEnabled && !clubs.myClubs.isEmpty ? roster.count : 0 }
    private var clubRails: [ClubMediaActivity] { clubs.clubActivityForMedia(mediaId: manga.id, mediaType: "MANGA") }
    private var isOffline: Bool { network?.isConnected == false }
    private var reloadKey: String { "\(reloadToken)-\(network?.reconnectionGeneration ?? 0)" }

    private var input: DetailInput {
        var input = MangaDetailSections.input(hasSynopsis: manga.hasMeaningfulSynopsis, hasHook: hook != nil,
                                              clubPeople: clubPeople, isTracked: entry != nil, chapters: content.chapters,
                                              chapterCount: manga.chapterCount, latestChapter: manga.latestChapter,
                                              nextChapter: nextChapter, hasAdaptation: content.adaptation != nil,
                                              characterCount: DetailCastRail.shown(castMembers).count,
                                              creditRows: credits.count,
                                              hasPublisherLink: publisher != nil, hasClubs: !clubs.myClubs.isEmpty,
                                              socialEnabled: socialEnabled, clubRailCount: clubRails.count)
        input.similarCount = shownSimilar.count
        input.hasNextRelease = !upcoming.isEmpty
        return input
    }

    /// The publisher row moves under "More like this." when that rail shows (details-songs §7.1:
    /// … credits → More like this → publisher → Between us).
    private var publisherAfterSimilar: Bool { !shownSimilar.isEmpty }

    var body: some View {
        let sections = DetailSectionPolicy.sections(for: input)
        let origin = actionScope.capture(session: libraryActions.accountSession)
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    hero
                        .detailCollapseHero(collapse)
                    if isOffline {
                        KuroOfflineView(hasContent: true) { reloadToken += 1 }
                            .padding(.horizontal, 24)
                            .padding(.top, 14)
                            .kuroReadableWidth()
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        DetailActionStrip(
                            entry: entry,
                            kind: .manga,
                            nextUnit: nextChapter,
                            isAdvancing: savingNext,
                            hasProviders: publisher != nil,
                            showsClub: !clubs.myClubs.isEmpty && guest?.isGuest != true,
                            german: german,
                            pillPaper: MangaInk.paper,
                            onStatus: { routes.presentTrackingEditor(TrackingEditorRequest(media: manga)) },
                            onAdvance: { next in advance(to: next, origin: origin) },
                            onVerdict: { showVerdict = true },
                            onProviders: openProviders,
                            onAddToClub: { routes.presentAddToClub(manga.libraryKey) },
                            onShare: share
                        )
                        .padding(.bottom, 16)

                        // The next chapter or volume (details-songs §7.3): Home's glance card above the story.
                        if let next = upcoming.first {
                            DetailMangaNextGlance(item: next,
                                                  showsBell: DetailReminderRule.showsBell(next, status: entry?.status),
                                                  previewBellOn: content.reminderOn,
                                                  onBell: { showToast(DetailReminderToast.state($0, openURL: openURL)) })
                                .padding(.bottom, 20)
                        }
                        ForEach(DetailLoadPart.visibleSections(sections, settled: pending.isEmpty), id: \.self) { section in
                            sectionView(section, sections: sections, origin: origin, proxy: proxy)
                                .detailFoldAnchor(section, above: $foldsAbove)
                        }
                        if pending.isEmpty, ladderFailed, !isOffline {
                            KuroStateView(.failed(hasCachedContent: true), layout: .inline) { reloadToken += 1 }
                                .padding(.top, 12)
                        }
                        if !pending.isEmpty {
                            VStack(alignment: .leading, spacing: 28) {
                                KuroSkeleton(kind: .detailSection)
                                KuroSkeleton(kind: .detailSection)
                            }
                            .padding(.top, 12)
                            .transition(.opacity)
                        }
                        if pending.isEmpty, flags.affiliateLinksV1Enabled, let commercePayload {
                            MangaCommerceSection(payload: commercePayload) { offer, url in
                                outboundLinks.recordOutboundLink(
                                    mediaType: "MANGA",
                                    mediaId: manga.id,
                                    linkKind: "buy_print",
                                    provider: offer.merchantSlug
                                )
                                openURL(url)
                            }
                        }
                        if pending.isEmpty {
                            DetailSourceCreditLine(sources: manga.dataSources, mediaType: "MANGA", mediaId: manga.id)
                                .padding(.top, 28)
                        }
                    }
                    .animation(KuroMotion.detail(KuroMotion.settle, reduceMotion: reduceMotion), value: pending.isEmpty)
                    .padding(.horizontal, 24)
                    .padding(.top, 23)
                    .padding(.bottom, 24)
                    .kuroReadableWidth()
                    .background(alignment: .topLeading) {
                        // The prototype body's faint olive light from the top-left corner.
                        EllipticalGradient(colors: [MangaInk.bodyGlow, .clear], center: .topLeading,
                                           startRadiusFraction: 0, endRadiusFraction: 0.5)
                            .frame(height: 400)
                            .allowsHitTesting(false)
                    }
                }
            }
            .detailCollapseTracking(collapse)
        }
        .ignoresSafeArea(edges: .top)
        .background(MangaInk.paper.ignoresSafeArea())
        // Back (pushed) and ✕ over the folio band, then the compact bar (navigation contract N1-N3, H1-H4).
        // The band is light paper: the neutral paper key (nil material) keeps the ink glyphs legible.
        .detailJourneyChrome(title: pageTitle, material: nil, collapse: collapse)
        .modifier(DetailToastOverlay(toast: $toast))
        // "More like this." Plan keys: one controller, its toast with Undo at the page's foot.
        .tastePlanHost(plans)
        .tint(Color.kuroInk)
        .onAppear { actionScope.activate(session: libraryActions.accountSession) }
        .onDisappear {
            actionScope.deactivate()
            toastTask?.cancel()
            loadGeneration = UUID()
            creditsGeneration = UUID()
            savingNext = false
        }
        .task(id: "\(manga.id)-\(reloadKey)") { await loadPage() }
        .task(id: "\(manga.id)-\(flags.isCreditsCastV1Enabled)-\(reloadKey)") { await loadCredits() }
        .task(id: "\(manga.id)-chapters-\(progress)-\(reloadKey)") { await loadChapters() }
        .task(id: "\(manga.id)-links-\(reloadKey)") { await loadReadLinks() }
        .task(id: "\(manga.id)-commerce-\(flags.affiliateLinksV1Enabled)-\(availability.effectiveStreamingCountryCode)-\(reloadKey)") {
            guard preview == nil, flags.affiliateLinksV1Enabled, let commerce else {
                commercePayload = nil
                return
            }
            let loaded = await commerce.fetchCommerceLinks(
                mangaId: manga.id,
                title: pageTitle,
                market: availability.effectiveStreamingCountryCode
            )
            guard !Task.isCancelled else { return }
            commercePayload = loaded
        }
        // Not a primary read: it never holds the skeleton, and it is keyed by the account.
        .task(id: DetailMoreLikeThisRule.stateKey(account: accountId, kind: .manga, id: manga.id) + "-\(reloadKey)") {
            await loadSimilar()
        }
        // A cold open (deep link) before the Clubs page ran: warm the clubs so "Between us." can show.
        .task(id: manga.id) {
            guard preview == nil, clubs.myClubs.isEmpty else { return }
            await clubs.refreshMyClubsIfStale()
        }
        .detailReleases(kind: .manga, id: manga.id, schedule: $releaseItems, songs: $releaseSongs)
        // Tool sheets (N7): they close back to this page; their own close never collapses the journey.
        .sheet(isPresented: $showVerdict) {
            QuickVerdictPickerSheet(media: manga, onToast: showToast)
                .kuroLeavesJourney()
        }
        // N10: a deep link to this title (already on top) keeps the journey and closes these tools.
        .kuroNavigationLayer("detail.verdict", isPresented: $showVerdict)
        .confirmationDialog(DetailRemoval.confirmTitle(german: german),
                            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
                            titleVisibility: .visible, presenting: pendingRemoval) { removed in
            Button(DetailRemoval.confirmAction(german: german), role: .destructive) { remove(removed) }
            Button(KuroLocale.text("Cancel", "Abbrechen"), role: .cancel) {}
        } message: { removed in
            Text(DetailRemoval.confirmMessage(kind: .manga, entry: removed, german: german))
        }
        .sheet(isPresented: $showProviders) {
            ProviderSelectionSheet(title: KuroLocale.text("Read on", "Lesen bei"),
                                   links: content.readLinks, statusCaption: content.readStatusCaption) { link in
                if let url = ProviderAvailabilityStore.validatedOutboundURL(link.url) {
                    outboundLinks.recordOutboundLink(mediaType: "MANGA", mediaId: manga.id, linkKind: "provider_sheet", provider: link.title)
                    openURL(url)
                }
            }
            .kuroLeavesJourney()
        }
        .kuroNavigationLayer("detail.providers", isPresented: $showProviders)
        .sheet(item: $sharePayload) { payload in
            KuroShareCardSheet(payload: payload)
                .kuroLeavesJourney()
        }
        .kuroNavigationLayer("detail.share", isPresented: Binding(
            get: { sharePayload != nil },
            set: { if !$0 { sharePayload = nil } }
        ))
        // No page-local presenter: inside a journey every tap pushes and tools open from the journey's
        // tool slot (navigation contract; `\.kuroRoutes` comes from the journey host).
    }

    private var pageTitle: String { content.bundle?.header.title ?? manga.displayTitle }

    /// F2: after a fold closes, its section comes back into view when its top had scrolled away.
    private func foldCollapsed(_ section: DetailSection, proxy: ScrollViewProxy) {
        guard foldsAbove.contains(section) else { return }
        withAnimation(KuroFold.animation(reduceMotion: reduceMotion)) { proxy.scrollTo(section, anchor: .top) }
    }

    // MARK: Sections

    @ViewBuilder
    private func sectionView(_ section: DetailSection, sections: [DetailSection],
                             origin: AccountActionScope.Ticket?, proxy: ScrollViewProxy) -> some View {
        switch section {
        case .hero, .whereToWatch, .seasons, .songs:
            EmptyView()
        case .moreLikeThis:
            VStack(alignment: .leading, spacing: 0) {
                DetailMoreLikeThis(items: shownSimilar)
                if publisherAfterSimilar, let link = publisher {
                    MangaPublisherRow(caption: MangaDetailSections.publisherCaption(link, count: content.readLinks.count,
                                                                                    german: german),
                                      action: openProviders)
                        .padding(.top, 28)
                }
            }
        case .story:
            VStack(alignment: .leading, spacing: 0) {
                DetailStorySection(eyebrow: MangaDetailCopy.seriesOverview(german: german),
                                   hook: hook,
                                   synopsis: manga.hasMeaningfulSynopsis ? manga.displayDescription : copy?.synopsis?.detailNonEmpty,
                                   aboutTitle: DetailPageCopy.aboutTitle(isSeason: false, german: german),
                                   expectation: nil,
                                   serifHook: true,
                                   premise: hook == nil ? nil : copy?.premise?.detailNonEmpty,
                                   expanded: folds.binding(page: DetailFold.page(manga.libraryKey), section: DetailFold.story),
                                   onCollapse: { foldCollapsed(.story, proxy: proxy) })
                DetailThemesStrip(split: content.tagSplit, bookish: true)
            }
        case .clubPresence:
            DetailClubPresence(names: DetailBetweenUs.rosterNames(roster), count: clubPeople) {
                // Reduce Motion: the jump is instant (prototype §6).
                withAnimation(KuroMotion.detail(KuroMotion.medium, reduceMotion: reduceMotion)) {
                    proxy.scrollTo(DetailSection.betweenUs, anchor: .top)
                }
            }
            .padding(.bottom, 15)
        case .progress:
            MangaBookmarkCard(progress: progress, total: total,
                              caption: bookmarkCaption,
                              material: material)
                .padding(.top, 16)
                .overlay(alignment: .top) {
                    // The prototype's season-workspace rule (`--art-edge`) above the bookmark.
                    Rectangle().fill(material.edge.color).frame(height: 1).padding(.horizontal, -8)
                }
                .padding(.top, 13)
                .padding(.bottom, 16)
        case .units:
            MangaChaptersSection(manga: manga, chapters: content.chapters, progress: progress, total: total,
                                 isTracked: entry != nil, nextChapter: nextChapter,
                                 // The next release is the glance above the story (details-songs §7.3), not repeated here.
                                 nextRelease: nil,
                                 material: material, coverURL: coverURL, savingNext: savingNext,
                                 confirmTrigger: confirmTrigger,
                                 showsAll: folds.binding(page: DetailFold.page(manga.libraryKey), section: DetailFold.units),
                                 showsRead: folds.binding(page: DetailFold.page(manga.libraryKey), section: DetailFold.watched),
                                 onCollapse: { foldCollapsed(.units, proxy: proxy) },
                                 readLinkTitle: readLink?.title,
                                 onReadChapter: readLink == nil ? nil : { openChapter($0) }) { next in
                advance(to: next, origin: origin)
            }
            .padding(.top, sections.contains(.progress) ? 6 : 0)
        case .source:
            if let adaptation = content.adaptation {
                MangaAdaptationCard(item: adaptation, guides: content.bundle?.adaptations ?? [], material: material,
                                    showsGuide: folds.binding(page: DetailFold.page(manga.libraryKey),
                                                              section: DetailFold.adaptationGuide),
                                    onCollapse: { foldCollapsed(.source, proxy: proxy) },
                                    officialSite: content.adaptationSite,
                                    onOpenSite: { openOfficialSite(adaptation) },
                                    currentMangaProgress: entry?.progress,
                                    onBookmarkChapter: { nextChapter in
                                        bookmarkAdaptationChapter(nextChapter: nextChapter, origin: origin)
                                    }) { id in
                    // The adaptation (and a guide's season) is always an anime: pushed in the journey.
                    routes.openPage(DetailNavigation.seasonPage(id: id))
                }
            }
        case .characters:
            DetailCastRail(members: castMembers, bookish: true)
        case .credits:
            if publisherAfterSimilar {
                // The publisher row sits under "More like this."; without author rows nothing is left here.
                if !credits.isEmpty {
                    DetailCreditsList(title: KuroLocale.text("Behind the pages.", "Hinter den Seiten."), rows: credits)
                }
            } else {
            DetailCreditsList(title: KuroLocale.text("Behind the pages.", "Hinter den Seiten."), rows: credits,
                              footer: publisher.map { link in
                                  AnyView(MangaPublisherRow(caption: MangaDetailSections.publisherCaption(link, count: content.readLinks.count,
                                                                                                        german: german),
                                                            action: openProviders)
                                      .padding(.top, credits.isEmpty ? 0 : 28))
                              })
            }
        case .betweenUs:
            DetailBetweenUs(mediaType: "MANGA", mediaId: manga.id, coverURL: coverURL,
                            socialEnabled: socialEnabled, clubRails: clubRails,
                            onRoster: { roster = $0 }, preview: content.friendsPreview, bookish: true)
                .padding(.top, 28)
                .padding(.bottom, 18)
                .id(DetailSection.betweenUs)
        }
    }

    private var hero: some View {
        MangaDetailHero(coverURL: coverURL, title: content.bundle?.header.title ?? manga.displayTitle, material: material,
                        facts: facts) {
            DetailStatusMark(entry: entry, kind: .manga,
                             onListSettings: { routes.presentTrackingEditor(TrackingEditorRequest(media: manga)) },
                             onFavourite: toggleSaved,
                             onVerdict: { showVerdict = true },
                             onProviders: openProviders,
                             onAddToClub: { routes.presentAddToClub(manga.libraryKey) },
                             onShare: share,
                             tone: .onPaper)
        }
    }

    // MARK: Actions (the anime page's paths, on the entry that is open)

    private func advance(to next: Int, origin: AccountActionScope.Ticket?) {
        guard !savingNext, actionScope.isCurrent(origin, session: libraryActions.accountSession) else { return }
        let key = manga.libraryKey
        let status = entry?.status
        let capped = total.map { min(next, $0) } ?? next
        savingNext = true
        let launched = actionScope.launch(origin: origin, session: libraryActions.accountSession) { ticket in
            // A Planned title becomes Reading in the same edit (Home's in-progress scene follows).
            let outcome = await DetailAdvance.advance(key, from: status, to: capped, actions: libraryActions)
            savingNext = false
            guard actionScope.isCurrent(ticket, session: libraryActions.accountSession) else { return }
            guard let change = outcome.change else {
                KuroAccessibility.errorHaptic()
                showToast(KuroToastState(kind: .error,
                                         title: KuroLocale.text("Not saved. Your progress is unchanged.", "Nicht gespeichert. Dein Fortschritt ist unverändert."),
                                         subtitle: nil, actionTitle: nil, onAction: nil))
                return
            }
            KuroAccessibility.successHaptic()
            confirmTrigger += 1
            let caughtUp = total.map { capped >= $0 } ?? false
            showToast(KuroToastState(kind: .success,
                                     title: caughtUp ? KuroLocale.text("Caught up.", "Auf dem neuesten Stand.")
                                                     : KuroLocale.text("Progress saved.", "Fortschritt gespeichert."),
                                     subtitle: nil,
                                     actionTitle: KuroLocale.text("Undo", "Rückgängig"),
                                     onAction: { undo(change, saved: capped) }))
        }
        // The key never stays on "Saving": not launched, or cancelled before the write ran.
        guard let launched else { savingNext = false; return }
        Task { @MainActor in
            await launched.value
            savingNext = false
        }
    }

    /// Undo reverts the whole +1 (the count and a promoted status; a row the +1 created goes again),
    /// only while the entry still shows the saved position.
    private func undo(_ change: LibraryChange, saved: Int) {
        let origin = actionScope.capture(session: libraryActions.accountSession)
        guard progress == saved else { return }
        let key = manga.libraryKey
        actionScope.launch(origin: origin, session: libraryActions.accountSession) { ticket in
            let outcome: LibraryOutcome
            if change.kind == .added {
                outcome = await libraryActions.remove(key)
            } else if let edit = DetailAdvance.undoEdit(change, projection: entry) {
                outcome = await DetailAdvance.undo(edit, key, account: change.account, actions: libraryActions)
            } else {
                return
            }
            guard actionScope.isCurrent(ticket, session: libraryActions.accountSession) else { return }
            showToast(KuroToastState(kind: outcome.error == nil ? .success : .error,
                                     title: outcome.error == nil ? KuroLocale.text("Undone.", "Rückgängig gemacht.")
                                                                 : KuroLocale.text("Not saved. Your progress is unchanged.", "Nicht gespeichert. Dein Fortschritt ist unverändert."),
                                     subtitle: nil, actionTitle: nil, onAction: nil))
        }
    }

    /// The live dock's heart: saves to Planned, or removes a saved title. Removing asks first when the
    /// entry holds anything beyond a bare plan; the toast then offers Undo.
    private func toggleSaved() {
        // W5: a guest has no library; the heart opens the sign-up sheet (Plan intent) instead.
        guard GuestGate.allows(.plan(manga.libraryKey, title: manga.title), guest: guest, routes: routes) else { return }
        let origin = actionScope.capture(session: libraryActions.accountSession)
        guard actionScope.isCurrent(origin, session: libraryActions.accountSession) else { return }
        if let entry {
            if DetailRemoval.needsConfirmation(entry) { pendingRemoval = entry } else { remove(entry) }
            return
        }
        let key = manga.libraryKey
        actionScope.launch(origin: origin, session: libraryActions.accountSession) { ticket in
            let outcome = await libraryActions.save(key, status: .planning)
            guard actionScope.isCurrent(ticket, session: libraryActions.accountSession) else { return }
            savedToast(outcome, removed: nil)
        }
    }

    private func remove(_ removed: LibraryEntry) {
        pendingRemoval = nil
        let origin = actionScope.capture(session: libraryActions.accountSession)
        guard actionScope.isCurrent(origin, session: libraryActions.accountSession) else { return }
        let key = manga.libraryKey
        actionScope.launch(origin: origin, session: libraryActions.accountSession) { ticket in
            let outcome = await libraryActions.remove(key)
            guard actionScope.isCurrent(ticket, session: libraryActions.accountSession) else { return }
            savedToast(outcome, removed: removed)
        }
    }

    /// Undo after a removal: the removed row comes back with every field.
    private func restore(_ removed: LibraryEntry) {
        let origin = actionScope.capture(session: libraryActions.accountSession)
        guard entry == nil else { return }
        let key = manga.libraryKey
        actionScope.launch(origin: origin, session: libraryActions.accountSession) { ticket in
            let outcome = await DetailRemoval.undo(removed, key, account: ticket.account, actions: libraryActions)
            guard actionScope.isCurrent(ticket, session: libraryActions.accountSession) else { return }
            showToast(KuroToastState(kind: outcome.error == nil ? .success : .error,
                                     title: outcome.error == nil ? KuroLocale.text("Back in your list.", "Wieder in deiner Liste.")
                                                                 : KuroLocale.text("Not restored. Try again from List settings.", "Nicht wiederhergestellt. Versuch es über die Listeneinstellungen."),
                                     subtitle: DetailRemoval.conflictSubtitle(outcome.error, german: KuroLocale.isGerman),
                                     actionTitle: nil, onAction: nil))
        }
    }

    private func savedToast(_ outcome: LibraryOutcome, removed: LibraryEntry?) {
        if outcome.change != nil {
            KuroAccessibility.successHaptic()
            showToast(KuroToastState(kind: .success,
                                     title: removed != nil ? KuroLocale.text("Removed from your list.", "Von deiner Liste entfernt.")
                                                           : KuroLocale.text("Added to your list.", "Zu deiner Liste hinzugefügt."),
                                     subtitle: nil,
                                     actionTitle: removed != nil ? KuroLocale.text("Undo", "Rückgängig") : nil,
                                     onAction: removed.map { row in { restore(row) } }))
        } else {
            KuroAccessibility.errorHaptic()
            showToast(KuroToastState(kind: .error,
                                     title: KuroLocale.text("Not saved. Your list is unchanged.", "Nicht gespeichert. Deine Liste ist unverändert."),
                                     subtitle: outcome.error.map { friendlyListMutationMessage($0, isGerman: KuroLocale.isGerman) },
                                     actionTitle: nil, onAction: nil))
        }
    }

    private func openProviders() {
        // The read-links answer is still out: say so, never "no link" before the answer.
        guard !pending.contains(.links) else {
            showToast(KuroToastState(kind: .info,
                                     title: KuroLocale.text("Still checking where to read. Try again in a moment.",
                                                            "Wir prüfen noch, wo du lesen kannst. Versuch es gleich noch einmal."),
                                     subtitle: nil, actionTitle: nil, onAction: nil))
            return
        }
        guard let primary = publisher, let url = ProviderAvailabilityStore.validatedOutboundURL(primary.url) else {
            showToast(KuroToastState(kind: .info,
                                     title: KuroLocale.text("No legal provider link is available yet.", "Noch kein legaler Anbieter-Link verfügbar."),
                                     subtitle: nil, actionTitle: nil, onAction: nil))
            return
        }
        if content.readLinks.count > 1 {
            showProviders = true
        } else {
            outboundLinks.recordOutboundLink(mediaType: "MANGA", mediaId: manga.id, linkKind: "read", provider: primary.title)
            openURL(url)
        }
    }

    /// A chapter row opens the best legal read link (the legacy rows' behaviour: the catalogue has no
    /// per-chapter reader URL).
    private func openChapter(_ chapter: MangaChapter) {
        guard let link = readLink, let url = ProviderAvailabilityStore.validatedOutboundURL(link.url) else { return }
        KuroAccessibility.impactHaptic(.light)
        outboundLinks.recordOutboundLink(mediaType: "MANGA", mediaId: manga.id, linkKind: "chapter", provider: link.title)
        openURL(url)
    }

    private func openOfficialSite(_ adaptation: MediaLadderItem) {
        guard let url = content.adaptationSite.flatMap({ ProviderAvailabilityStore.validatedOutboundURL($0.absoluteString) }) else { return }
        outboundLinks.recordOutboundLink(mediaType: "ANIME", mediaId: adaptation.mediaId, linkKind: "official_site", provider: url.host ?? "official")
        openURL(url)
    }

    private func share() {
        let metadata = facts.filter { !$0.isScore }.prefix(3).map(\.text).joined(separator: " · ")
        sharePayload = KuroMediaSharePayload(
            kind: .manga,
            mediaId: manga.id,
            title: pageTitle,
            metadataLine: metadata.isEmpty ? nil : metadata,
            excerpt: hook ?? (manga.hasMeaningfulSynopsis ? manga.displayDescription : nil),
            entry: entry,
            artworkURLs: [coverURL]
        )
    }

    private func bookmarkAdaptationChapter(nextChapter: Int, origin: AccountActionScope.Ticket?) {
        let targetKey = manga.libraryKey
        guard GuestGate.allows(.plan(targetKey, title: manga.displayTitle), guest: guest, routes: routes) else { return }
        guard actionScope.isCurrent(origin, session: libraryActions.accountSession) else { return }
        actionScope.launch(origin: origin, session: libraryActions.accountSession) { ticket in
            let outcome = await libraryActions.bookmarkAdaptationHandoff(key: targetKey, nextChapter: nextChapter)
            guard actionScope.isCurrent(ticket, session: libraryActions.accountSession) else { return }
            if outcome.change != nil {
                KuroAccessibility.successHaptic()
                showToast(KuroToastState(
                    kind: .success,
                    title: KuroLocale.text("Continue from Ch. \(nextChapter).", "Weiter bei Kap. \(nextChapter)."),
                    subtitle: nil, actionTitle: nil, onAction: nil
                ))
            } else {
                KuroAccessibility.errorHaptic()
                showToast(KuroToastState(
                    kind: .error,
                    title: KuroLocale.text("Not saved. Try again.", "Nicht gespeichert. Versuch es erneut."),
                    subtitle: nil, actionTitle: nil, onAction: nil
                ))
            }
        }
    }

    @MainActor
    private func showToast(_ next: KuroToastState) {
        toastTask?.cancel()
        let motion = KuroMotion.detail(KuroMotion.settle, reduceMotion: reduceMotion)
        withAnimation(motion) { toast = next }
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(motion) { toast = nil }
        }
    }

    // MARK: Loading

    private func loadPage() async {
        guard preview == nil else { return }
        defer { pending.remove(.ladder) }
        let generation = UUID()
        loadGeneration = generation
        #if canImport(Supabase)
        // Series flags on: the bundle adds `detail_copy` hooks and the watched-anime guide when it has
        // them. Read alongside the ladder, not after it.
        async let bundleRead = readBundle()
        #endif
        let ladder = await catalog.fetchMediaLadder(mediaType: "MANGA", mediaId: manga.id)
        guard !Task.isCancelled, loadGeneration == generation else { return }
        ladderFailed = DetailReadState.ladderFailed(ladder)
        let adaptation = MangaDetailSections.animeAdaptation(in: ladder)
        content.adaptation = adaptation
        if let adaptation {
            let links = await catalog.fetchExternalLinks(mediaType: "ANIME", mediaId: adaptation.mediaId)
            guard !Task.isCancelled, loadGeneration == generation else { return }
            content.adaptationSite = MangaDetailSections.officialSite(in: links)
        }
        #if canImport(Supabase)
        if let bundle = await bundleRead {
            guard !Task.isCancelled, loadGeneration == generation else { return }
            content.bundle = bundle
        }
        #endif
        pending.remove(.ladder)
        // Post-paint background enqueue: never block the detail skeleton on a server write RPC.
        let refreshMangaId = manga.id
        Task { [catalog] in
            await catalog.enqueueMediaRelationRefreshIfNeeded(mediaType: "MANGA", mediaId: refreshMangaId, ladder: ladder, reason: "detail_open")
        }
    }

    #if canImport(Supabase)
    private func readBundle() async -> SeriesDetailBundle? {
        guard flags.seriesHomeNativeV1Enabled else { return nil }
        return try? await home.detailBundle(medium: "manga", mediaId: manga.id, sectionId: nil)
    }
    #endif

    private func loadCredits() async {
        guard preview == nil else { return }
        defer { pending.remove(.credits) }
        let generation = UUID()
        creditsGeneration = generation
        async let storyTags = catalog.fetchStoryTagSplit(kind: .manga, id: manga.id)
        guard flags.isCreditsCastV1Enabled else {
            // The flag turned off: the sections go with it.
            content.authors = []
            content.staff = []
            content.characters = []
            let loadedTags = await storyTags
            guard !Task.isCancelled, creditsGeneration == generation else { return }
            content.tagSplit = loadedTags
            return
        }
        async let authors = catalog.fetchAuthorsForManga(mangaId: manga.id)
        async let cast = catalog.fetchCharactersForManga(mangaId: manga.id)
        let (loadedAuthors, loadedCast, loadedTags) = await (authors, cast, storyTags)
        guard !Task.isCancelled, creditsGeneration == generation else { return }
        content.tagSplit = loadedTags
        guard flags.isCreditsCastV1Enabled else { return }
        content.authors = loadedAuthors
        content.characters = loadedCast
        if DetailCreditRow.manga(authors: loadedAuthors, german: german).isEmpty {
            let loadedStaff = await catalog.fetchStaffForManga(mangaId: manga.id)
            guard !Task.isCancelled, creditsGeneration == generation, flags.isCreditsCastV1Enabled else { return }
            content.staff = loadedStaff
        } else {
            content.staff = []
        }
    }

    private func loadChapters() async {
        guard preview == nil else { return }
        defer { pending.remove(.units) }
        let loaded = await catalog.fetchChaptersNext(mangaId: manga.id, fromNumber: max(1, progress), limit: 10)
        guard !Task.isCancelled else { return }
        content.chapters = loaded
    }

    /// "More like this." once per account and title; an empty answer hides the section.
    /// Yields briefly so above-the-fold hero/chapters/read-links win the initial connection burst.
    private func loadSimilar() async {
        guard preview == nil, let recommendations else { return }
        let key = DetailMoreLikeThisRule.stateKey(account: accountId, kind: .manga, id: manga.id)
        if similarKey != key { similar = []; similarKey = nil }
        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        let items = await recommendations.fetchSimilar(kind: .manga, id: manga.id, limit: 12)
        guard !Task.isCancelled, key == DetailMoreLikeThisRule.stateKey(account: accountId, kind: .manga, id: manga.id) else { return }
        similar = items
        similarKey = key
    }

    private func loadReadLinks() async {
        guard preview == nil else { return }
        defer { pending.remove(.links) }
        let snapshot = await availability.resolveReadLinks(mangaId: manga.id)
        guard !Task.isCancelled, let snapshot else { return }
        content.readLinks = snapshot.all
        content.readStatusCaption = snapshot.statusCaption
    }
}

// MARK: - D1 Hero (manga)

/// The folio intro band: the cover as a book (stacked page edges) beside the kicker, the serif title
/// and the status mark, on `wash → #faf9f2` with the prototype's faint horizontal ruling.
struct MangaDetailHero<Mark: View>: View {
    let coverURL: URL?
    let title: String
    let material: ArtworkMaterial
    /// Details-songs §7.2: year · format · status · volumes · chapters · score, under the title.
    var facts: [DetailFacts.Part] = []
    @ViewBuilder let mark: () -> Mark

    init(coverURL: URL?, title: String, material: ArtworkMaterial, facts: [DetailFacts.Part] = [],
         @ViewBuilder mark: @escaping () -> Mark) {
        self.coverURL = coverURL
        self.title = title
        self.material = material
        self.facts = facts
        self.mark = mark
    }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            // iPad: the band's cover and heading sit in the body's readable column (the band stays full-bleed).
            .kuroReadableWidth()
            .background {
                ZStack {
                    LinearGradient(colors: [material.wash.color, MangaInk.bandEnd],
                                   startPoint: UnitPoint(x: 0, y: 0.32), endPoint: UnitPoint(x: 1, y: 0.68))
                    MangaRuling()
                }
                .ignoresSafeArea(edges: .top)
            }
            .overlay(alignment: .bottom) { Rectangle().fill(MangaInk.bandRule).frame(height: 1) }
    }

    @ViewBuilder
    private var content: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 18) {
                book.frame(width: 96)
                heading(titleSize: 29)
            }
            .padding(.top, 72)
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        } else {
            ViewThatFits(in: .horizontal) {
                row(inset: 24, gap: 23, titleSize: 29, titleWidth: 176)
                // Small phones (prototype ≤360): tighter inset, 26 pt title.
                row(inset: 20, gap: 18, titleSize: 26, titleWidth: 125)
            }
        }
    }

    /// The prototype's folio band at its measured size (padding 28/24/24, a 107 × 161 cover, a heading
    /// column of at most 176 pt, so "Chainsaw Man" breaks onto two lines as in the reference). A wider
    /// sheet leaves the extra width beside the heading, under the close control.
    private func row(inset: CGFloat, gap: CGFloat, titleSize: CGFloat, titleWidth: CGFloat) -> some View {
        HStack(alignment: .center, spacing: gap) {
            // 35 % of the prototype's 306 pt content width (107 pt), smaller on narrower phones.
            book.containerRelativeFrame(.horizontal) { width, _ in min(107.1, max(0, width - inset * 2) * 0.35) }
            // Only the title keeps the measured column (so "Chainsaw / Man" breaks as in the reference);
            // the facts line and the mark use the full width beside the cover, so they do not wrap early.
            heading(titleSize: titleSize, titleWidth: titleWidth)
                // idealWidth keeps ViewThatFits' measurement at the reference column (a one-line facts
                // ideal of about 250 pt must not push the 390 row out to the small-phone variant).
                .frame(minWidth: min(titleWidth, 125), idealWidth: titleWidth, maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 28)
        .padding(.horizontal, inset)
        .padding(.bottom, 24)
    }

    private func heading(titleSize: CGFloat, titleWidth: CGFloat? = nil) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(DetailPageCopy.kindKicker(.manga, german: KuroLocale.isGerman).uppercased())
                .font(.detailSF(8, relativeTo: .caption2))
                .tracking(1.7)
                .foregroundStyle(MangaInk.kicker)
            Text(title)
                .font(.detailGeorgia(titleSize, relativeTo: .title1))
                .tracking(-1)
                .foregroundStyle(Color.kuroInk)
                // Review focus 1: three lines at most; a word wider than the column shrinks a little
                // before anything is cut (a two-line title such as "Chainsaw / Man" keeps its size).
                .lineLimit(3)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: titleWidth ?? .infinity, alignment: .leading)
                // m 9/0/15 around a 31.9 pt CSS line; Georgia's own line box sits a little higher.
                .padding(.top, 11)
                .padding(.bottom, facts.isEmpty ? 19 : 8)
                .accessibilityAddTraits(.isHeader)
            if !facts.isEmpty {
                DetailFactsLine(parts: facts, tone: .paper)
                    .padding(.bottom, 14)
            }
            mark()
        }
    }

    /// The cover as a closed book: the page block's offset edges on the right and below, a 3 pt spine
    /// shade, and the skewed page stack under it (prototype `.detail-object img` box-shadow
    /// `#f8f7ef 4 2, #bbb9ae 5 2, #f4f2e9 8 4, #c6c2b6 9 4` + drop shadow). Only the cover is clipped;
    /// the page edges and the shadow sit behind it, outside the clip.
    private var book: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 2, bottomTrailingRadius: 5,
                                           topTrailingRadius: 5, style: .continuous)
        return KuroMediaFrame(url: coverURL, maxPixelSize: 600, aspectRatio: 2.0 / 3.0, shape: shape) {
            Color(hex: "E1E4DB")
        }
        .overlay(alignment: .leading) {
            LinearGradient(colors: [Color.black.opacity(0x22 / 255.0), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: 3)
        }
        .overlay(shape.strokeBorder(Color.white.opacity(0x45 / 255.0), lineWidth: 1))
            .background {
                ZStack {
                    shape.fill(Color(hex: "C6C2B6")).offset(x: 9, y: 4)
                    shape.fill(Color(hex: "F4F2E9")).offset(x: 8, y: 4)
                    shape.fill(Color(hex: "BBB9AE")).offset(x: 5, y: 2)
                    shape.fill(Color(hex: "F8F7EF")).offset(x: 4, y: 2)
                }
                // One shadow for the whole stack: without the group SwiftUI shadows every sheet, so the
                // upper sheets' shadows darkened the lower ones and the drop read four times as heavy.
                .compositingGroup()
                .shadow(color: Color(hex: "25281D", opacity: Double(0x18) / 255), radius: 12, x: 0, y: 16)
            }
            .background(alignment: .bottom) {
                // The cover's ::after page edge (93 × 6, inset 7 at each side): only its lowest rule
                // shows, 2 pt under the last sheet (measured `#bdbcb2` in `ref-detail-manga-390.png`).
                Rectangle().fill(Color(hex: "BDBCB2"))
                    .frame(height: 1)
                    .padding(.horizontal, 7)
                    .offset(y: 6)
            }
            .accessibilityHidden(true)
    }
}

/// The intro band's 1 pt rule every 7 pt (`#24292003`).
private struct MangaRuling: View {
    var body: some View {
        Canvas { context, size in
            var y: CGFloat = 6
            while y < size.height {
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(MangaInk.ruling))
                y += 7
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - D5 Your bookmark

struct MangaBookmarkCard: View {
    let progress: Int
    let total: Int?
    let caption: String?
    let material: ArtworkMaterial
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // Large type: the count goes under "Your bookmark" so neither breaks inside a word.
                VStack(alignment: .leading, spacing: 10) {
                    label
                    count
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .center, spacing: 10) {
                    label
                    Spacer(minLength: 8)
                    count
                }
            }
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 13)
        .background(LinearGradient(colors: [material.wash.color, MangaInk.bandEnd],
                                   startPoint: UnitPoint(x: 0, y: 0.32), endPoint: UnitPoint(x: 1, y: 0.68)), in: shape)
        .overlay(alignment: .top) { Rectangle().fill(material.edge.color).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(material.edge.color).frame(height: 1) }
        .overlay(alignment: .leading) { Rectangle().fill(material.base.color).frame(width: 2) }
        .clipShape(shape)
        .background(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.5)).frame(height: 2).offset(y: 2)
        }
        .accessibilityElement(children: .combine)
    }

    private var label: some View {
        let german = KuroLocale.isGerman
        return VStack(alignment: .leading, spacing: 4) {
                Text(MangaDetailCopy.bookmark(german: german))
                    .font(.detailGeorgia(22))
                    .tracking(-0.5)
                    .foregroundStyle(DetailInk.progressLabel)
                    .fixedSize(horizontal: false, vertical: true)
                if let caption {
                    Text(caption)
                        .font(.detailSF(9, relativeTo: .caption2))
                        .foregroundStyle(DetailInk.progressCaption)
                }
            }
    }

    private var count: some View {
        let german = KuroLocale.isGerman
        return HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text(MangaDetailCopy.chapterUnit(german: german))
                    .font(.detailSF(10, relativeTo: .footnote))
                    .foregroundStyle(Color.kuroMuted)
                    .padding(.bottom, 1)
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.kuroMuted.opacity(0.35)).frame(height: 1) }
                Text("\(progress)")
                    .font(.detailSF(21, .medium, relativeTo: .title2))
                    .monospacedDigit()
                    .foregroundStyle(Color.kuroInk)
                    .kuroCountRoll(value: progress, pageTurn: true)
                if let total {
                    Text("/ \(total)")
                        .font(.detailSF(11, relativeTo: .footnote))
                        .foregroundStyle(Color.kuroMuted.opacity(0.8))
                }
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(MangaDetailSections.bookmarkSpoken(progress: progress, total: total, german: german))
    }
}

// MARK: - D6 Chapters

struct MangaChaptersSection: View {
    let manga: Manga
    let chapters: [MangaChapter]
    let progress: Int
    let total: Int?
    let isTracked: Bool
    let nextChapter: Int?
    let nextRelease: ReleaseScheduleItem?
    let material: ArtworkMaterial
    let coverURL: URL?
    let savingNext: Bool
    let confirmTrigger: Int
    /// "More chapters" open or closed, kept for the session per title (F3, `DetailFold.units`).
    @Binding var showsAll: Bool
    /// The read run ("Chapters 1–k · read") open or closed (F3, `DetailFold.watched`; details-songs §7.4).
    var showsRead: Binding<Bool> = .constant(false)
    /// F2: the page scrolls the chapters back into view after they fold, when needed.
    var onCollapse: () -> Void = {}
    /// The reading service a chapter row opens; nil leaves the rows inert.
    var readLinkTitle: String? = nil
    var onReadChapter: ((MangaChapter) -> Void)? = nil
    let onAdvance: (Int) -> Void

    @Environment(CatalogStore.self) private var catalog
    @State private var allChapters: [MangaChapter] = []
    @State private var dbOffset = 0
    @State private var dbExhausted = false
    @State private var hasMore = true
    @State private var loadingMore = false
    @State private var runChapters: [MangaChapter] = []
    @State private var loadingRun = false

    private var knownTotal: Int? {
        MangaDetailSections.knownChapterTotal(
            chapterCount: total ?? manga.chapterCount,
            latestChapter: manga.latestChapter,
            loadedChapters: allChapters.isEmpty ? chapters : allChapters
        )
    }

    private var effectiveInitialChapters: [MangaChapter] {
        guard chapters.isEmpty else { return chapters }
        guard let knownTotal, knownTotal > 0 else { return [] }
        let start = isTracked && progress > 0 ? max(1, min(progress, knownTotal)) : 1
        let end = min(knownTotal, start + 9)
        return MangaDetailSections.syntheticChapters(mangaId: manga.id, range: start...end)
    }

    private var hasUnits: Bool { !effectiveInitialChapters.isEmpty }

    private var chapterHeadingNote: String? {
        if let total {
            return KuroLocale.isGerman ? "\(total) Kapitel" : "\(total) chapters"
        }
        if manga.latestChapter == nil || (manga.latestChapter ?? 0) <= 0, let knownTotal {
            return KuroLocale.isGerman ? "\(knownTotal) Kapitel" : "\(knownTotal) chapters"
        }
        return nil
    }

    /// Read runs of three or more: the chapters before the last read one fold into one line.
    private var run: ClosedRange<Int>? {
        guard hasUnits, !showsAll, isTracked, progress >= 3 else { return nil }
        return 1...(progress - 1)
    }

    private var upNext: Int? { isTracked ? nextChapter : nil }

    /// Collapsed: the last finished chapter under Up next (tracked; the prototype shows no later row),
    /// or the first three. Works cleanly for placeholder and synthetic numbered chapters as well.
    private var shownRows: [MangaChapter] {
        guard hasUnits else { return [] }
        if showsAll { return allChapters.isEmpty ? effectiveInitialChapters : allChapters }
        guard isTracked else { return Array(effectiveInitialChapters.prefix(3)) }
        return Self.collapsedRows(effectiveInitialChapters, progress: progress)
    }

    /// The tracked, collapsed list: the last finished chapter only (ref-detail-manga-390.png).
    static func collapsedRows(_ chapters: [MangaChapter], progress: Int) -> [MangaChapter] {
        chapters.last { $0.number <= progress }.map { [$0] } ?? []
    }

    private var hasMoreToShow: Bool {
        guard hasUnits, !showsAll else { return false }
        if let knownTotal { return knownTotal > shownRows.count + (upNext == nil ? 0 : 1) }
        return effectiveInitialChapters.count > shownRows.count
    }

    var body: some View {
        let german = KuroLocale.isGerman
        VStack(alignment: .leading, spacing: 0) {
            DetailSectionHeading(title: KuroLocale.text("Chapters", "Kapitel"), note: chapterHeadingNote)
            if total == nil, let latest = manga.latestChapter, latest > 0 {
                let out = Int(floor(latest))
                let unread = isTracked ? max(0, out - progress) : 0
                let summary = unread > 0
                    ? (german ? "\(out) Kapitel erschienen · \(unread) ungelesen" : "\(out) chapters out · \(unread) unread")
                    : (german ? "\(out) Kapitel erschienen" : "\(out) chapters out")
                Text(summary)
                    .font(.detailSF(10, relativeTo: .footnote))
                    .monospacedDigit()
                    .foregroundStyle(DetailInk.progressCaption)
                    .padding(.top, 4)
            }
            if let nextRelease {
                KuroReleaseLine(nextRelease, font: .detailSF(10, relativeTo: .footnote), color: DetailInk.progressCaption, liveCountdown: true)
                    .padding(.top, 4)
            }
            if let upNext {
                upNextRow(upNext, german: german).padding(.top, 12)
            }
            if let run {
                let words = DetailTimeline.runLine(run, manga: true, german: german)
                KuroFoldButton(isExpanded: showsRead, expandLabel: words, collapseLabel: words) { _, open in
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark")
                            .font(.detailSF(11, relativeTo: .footnote))
                            .foregroundStyle(DetailInk.finished)
                            .accessibilityHidden(true)
                        Text(words)
                            .font(.detailSF(11, relativeTo: .footnote))
                            .foregroundStyle(DetailInk.finished)
                        Spacer(minLength: 8)
                        Text(open ? DetailTimeline.hide(german: german) : DetailTimeline.show(german: german))
                            .font(.detailSF(11, .medium, relativeTo: .footnote))
                            .foregroundStyle(DetailInk.moreLink)
                    }
                    .frame(minHeight: 44)
                }
                .overlay(alignment: .bottom) { Rectangle().fill(DetailInk.rowRule).frame(height: 1) }
                if showsRead.wrappedValue {
                    ForEach(runChapters.filter { run.contains($0.number) }, id: \.id) { chapter in
                        row(chapter, german: german)
                    }
                }
            }
            ForEach(shownRows, id: \.id) { chapter in
                row(chapter, german: german)
            }
            if loadingMore || loadingRun {
                KuroSkeleton(kind: .row).padding(.vertical, 8)
            }
            if hasMoreToShow || showsAll {
                KuroFoldButton(isExpanded: $showsAll,
                               expandLabel: KuroLocale.text("More chapters", "Mehr Kapitel"),
                               collapseLabel: KuroLocale.text("Fewer chapters", "Weniger Kapitel"),
                               onCollapse: onCollapse) { title, open in
                    HStack {
                        Text(title)
                            .font(.detailSF(11, relativeTo: .footnote))
                        Spacer()
                        Image(systemName: open ? "arrow.up" : "arrow.down")
                            .font(.detailSF(14, .light, relativeTo: .body))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(DetailInk.moreLink)
                    .frame(minHeight: 44)
                }
                .overlay(alignment: .top) { Rectangle().fill(DetailInk.rowRule).frame(height: 1) }
            }
            if showsAll, hasMore, !allChapters.isEmpty, !loadingMore {
                Color.clear.frame(height: 1).onAppear { Task { await loadAll() } }
            }
        }
        .padding(.bottom, 8)
        // Opened by the fold, or restored open from the session's memory (F3): load the full list.
        .task(id: showsAll) {
            guard hasUnits, DetailFold.loadsAllUnits(expanded: showsAll, loadedCount: allChapters.count,
                                                     hasMore: hasMore, loading: loadingMore) else { return }
            await loadAll()
        }
        .task(id: showsRead.wrappedValue) {
            guard showsRead.wrappedValue, runChapters.isEmpty, let run else { return }
            await loadRun(through: run.upperBound)
        }
    }

    /// The read run's chapters (chapter 1 to `last`), at most four pages, with synthetic fill for any gaps.
    private func loadRun(through last: Int) async {
        guard !loadingRun else { return }
        loadingRun = true
        defer { loadingRun = false }
        var loaded: [MangaChapter] = []
        for _ in 0..<4 {
            let page = await catalog.fetchChaptersPage(mangaId: manga.id, offset: loaded.count, limit: 50)
            guard !Task.isCancelled else { return }
            loaded += page
            if page.count < 50 || (loaded.map(\.number).max() ?? 0) >= last { break }
        }
        let existingNumbers = Set(loaded.map(\.number))
        let missing = (1...max(1, last)).filter { !existingNumbers.contains($0) }
        if !missing.isEmpty {
            loaded += missing.compactMap { MangaDetailSections.syntheticChapters(mangaId: manga.id, range: $0...$0).first }
        }
        runChapters = loaded.sorted { $0.number < $1.number }
    }

    private func upNextRow(_ number: Int, german: Bool) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 4, bottomTrailingRadius: 13,
                                           topTrailingRadius: 13, style: .continuous)
        let chapter = chapters.first { $0.number == number }
        let thumb = chapter?.thumbnail.flatMap(AnimeDetailPage.webURL) ?? coverURL
        let realTitle = chapter.flatMap(MangaDetailSections.realTitle)
        return HStack(spacing: 12) {
            KuroMediaFrame(url: thumb, maxPixelSize: 160, shape: RoundedRectangle(cornerRadius: 2, style: .continuous)) {
                Color.clear
            }
            .frame(width: 32, height: 44)
            .background(material.edge.color)
            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(KuroLocale.text("UP NEXT", "ALS NÄCHSTES"))
                    .font(.detailSF(7, .semibold, relativeTo: .caption2))
                    .tracking(1.4)
                    .foregroundStyle(DetailInk.upNextKicker)
                Text(MangaDetailCopy.chapter(number, german: german))
                    .font(.detailSF(12, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(Color.kuroInk)
                if let realTitle {
                    Text(realTitle)
                        .font(.detailSF(9, relativeTo: .caption2))
                        .foregroundStyle(DetailInk.progressCaption)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            DetailUpNextKey(material: material, pending: savingNext, confirmTrigger: confirmTrigger,
                            accessibilityText: KuroAdvanceCopy.label(medium: .manga, nextUnit: number, title: manga.displayTitle,
                                                                     current: progress, total: total, german: german),
                            radius: 11) {
                onAdvance(number)
            }
        }
        // The prototype's 58 pt summary (padding 7/9 → 74): the key sits centred, 14 pt from each edge.
        .frame(minHeight: 58)
        .padding(.vertical, 7)
        .padding(.horizontal, 9)
        .background {
            // The shadow belongs to the row's shape only (on the container it would shadow every child).
            shape.fill(material.wash.color)
                .shadow(color: Color(hex: "292A20", opacity: 0x08 / 255.0), radius: 2.5, x: 0, y: 2)
        }
        .overlay(shape.strokeBorder(material.edge.color, lineWidth: 1))
        .padding(.horizontal, -9)
        .padding(.bottom, 4)
    }

    private func row(_ chapter: MangaChapter, german: Bool) -> some View {
        let finished = isTracked && chapter.number <= progress
        let ink = finished ? DetailInk.finished : Color.kuroInk
        let title = MangaDetailSections.realTitle(chapter) ?? MangaDetailCopy.chapter(chapter.number, german: german)
        let date = (chapter.releaseAt ?? chapter.releaseDate).map { $0.formatted(.dateTime.day().month(.abbreviated).year()) }
        let content = HStack(spacing: 12) {
            Text("\(chapter.number)")
                .font(.detailGeorgia(18, italic: true, relativeTo: .title3))
                .tracking(-1)
                .monospacedDigit()
                .foregroundStyle(DetailInk.finished)
                .frame(minWidth: 26, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.detailSF(12, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(ink)
                    .lineLimit(2)
                if finished {
                    Text(KuroLocale.text("Completed", "Gelesen"))
                        .font(.detailSF(9, relativeTo: .caption2))
                        .foregroundStyle(DetailInk.finishedState)
                } else if let date {
                    Text(date)
                        .font(.detailSF(9, relativeTo: .caption2))
                        .foregroundStyle(DetailInk.finishedState)
                }
            }
            Spacer(minLength: 8)
            // The prototype's only row keys are ✓ and Up next's +: an unread row that opens the
            // reading service says so to VoiceOver (hint) without a ↗ key.
            if finished {
                Image(systemName: "checkmark")
                    .font(.detailSF(11, relativeTo: .footnote))
                    .foregroundStyle(DetailInk.finished)
            }
        }
        // 57 pt as measured; at large type the padding keeps text off the row rules.
        .padding(.vertical, 10)
        .frame(minHeight: 57)
        .contentShape(Rectangle())
        return Group {
            if let onReadChapter {
                Button { onReadChapter(chapter) } label: { content }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint(KuroLocale.text("Opens \(readLinkTitle ?? "the reading service").",
                                                       "Öffnet \(readLinkTitle ?? "den Lesedienst")."))
            } else {
                content.accessibilityElement(children: .combine)
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(DetailInk.rowRule).frame(height: 1) }
    }

    private func loadAll() async {
        guard !loadingMore, hasMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        var appendedFromDB = 0
        if !dbExhausted {
            let page = await catalog.fetchChaptersPage(mangaId: manga.id, offset: dbOffset, limit: 50)
            guard !Task.isCancelled else { return }
            dbOffset += page.count
            appendedFromDB = page.count
            let newRows = page.filter { item in !allChapters.contains(where: { $0.id == item.id }) }
            if !newRows.isEmpty {
                allChapters += newRows
            }
            if page.count < 50 {
                dbExhausted = true
            }
        }
        if dbExhausted, let knownTotal, knownTotal > 0 {
            let existingNumbers = Set(allChapters.map(\.number))
            let missing = (1...knownTotal).filter { !existingNumbers.contains($0) }
            let budget = max(0, 50 - appendedFromDB)
            if budget > 0, !missing.isEmpty {
                let batch = missing.prefix(budget)
                let synthetic = batch.compactMap {
                    MangaDetailSections.syntheticChapters(mangaId: manga.id, range: $0...$0).first
                }
                allChapters += synthetic
                allChapters.sort { $0.number < $1.number }
            }
            let remainingMissing = max(0, missing.count - budget)
            hasMore = remainingMissing > 0
        } else {
            hasMore = !dbExhausted
        }
    }
}

// MARK: - D7 Seen the anime?

/// "From screen to page · Seen the anime?": the ladder's anime adaptation. Its one link is the
/// prototype's "Official anime site ↗" when the adaptation's external links have one; the cover and
/// title open the anime in the app (the live route, kept without an extra link). Without a site the
/// link reads "Explore the anime →" (the in-app route), so the card always leads somewhere.
/// "I've watched the anime" opens the bundle's season guide and only exists when the bundle has one
/// (series flags on): without coverage it could only say "unknown". The guide never marks chapters read.
struct MangaAdaptationCard: View {
    let item: MediaLadderItem
    let guides: [SeriesDetailBundle.Coverage]
    let material: ArtworkMaterial
    /// "I've watched the anime" open or closed (F3, `DetailFold.adaptationGuide`).
    @Binding var showsGuide: Bool
    /// F2: the page scrolls the card back into view after the guide folds, when needed.
    var onCollapse: () -> Void = {}
    /// The adaptation's official site ("Official anime site ↗"), when its external links have one.
    var officialSite: URL? = nil
    var onOpenSite: () -> Void = {}
    var currentMangaProgress: Int? = nil
    var onBookmarkChapter: ((Int) -> Void)? = nil
    let onOpen: (Int) -> Void
    @State private var choice: Int?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let german = KuroLocale.isGerman
        let shape = UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 4, bottomTrailingRadius: 4,
                                           topTrailingRadius: 18, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            DetailEyebrow(text: KuroLocale.text("From screen to page", "Vom Bildschirm aufs Papier"))
            Text(KuroLocale.text("Seen the anime?", "Den Anime gesehen?"))
                .font(.detailGeorgia(27))
                .tracking(-0.7)
                .foregroundStyle(Color.kuroInk)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
                .padding(.bottom, 18)
                .accessibilityAddTraits(.isHeader)
            let stacked = dynamicTypeSize.isAccessibilitySize
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                                 : AnyLayout(HStackLayout(alignment: .center, spacing: 16))
            layout {
                // The anime's cover (or the branded tile) and the title open the anime in the app.
                Button { onOpen(item.mediaId) } label: {
                    cover
                        .frame(width: 62, height: 76)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(material.edge.color, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(KuroPressStyle())
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Button { onOpen(item.mediaId) } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(item.title)
                                .font(.detailSF(15, .semibold, relativeTo: .headline))
                                .foregroundStyle(Color.kuroInk)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(KuroLocale.text("Anime adaptation", "Anime-Adaption"))
                                .font(.detailSF(9, relativeTo: .caption2))
                                .foregroundStyle(MangaInk.adaptationCaption)
                                .padding(.top, 5)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint(KuroLocale.text("Opens the anime.", "Öffnet den Anime."))
                    link(german: german)
                }
                if !stacked { Spacer(minLength: 0) }
            }
            if !guides.isEmpty {
                guide(german: german)
            }
        }
        .padding(.top, 21)
        .padding(.horizontal, 18)
        .padding(.bottom, guides.isEmpty ? 21 : 15)
        .background(LinearGradient(colors: [material.wash.color, Color(hex: "F8F8F0")],
                                   startPoint: UnitPoint(x: 0, y: 0.2), endPoint: UnitPoint(x: 1, y: 0.8)), in: shape)
        .overlay(shape.strokeBorder(material.edge.color, lineWidth: 1))
        .background { shape.fill(MangaInk.guideShadow).offset(x: 3, y: 3) }
        .padding(.top, 27)
        // The card's 30 pt bottom margin collapses into the next section's own 30 pt top (CSS).
        .padding(.bottom, 0)
    }

    /// The adaptation's real cover (the ladder's `coverImage`), else the paper branded tile with its
    /// kind ("Anime · TV") and title (details-songs §7.5; no glyph placeholder).
    @ViewBuilder
    private var cover: some View {
        let german = KuroLocale.isGerman
        let kind = ["Anime", DetailFacts.animeFormatWord(item.format, german: german)].compactMap { $0 }.joined(separator: " · ")
        let tile = KuroBrandedTile(kind: kind, title: item.title, cornerRadius: 3)
        KuroMediaFrame(url: item.coverImage.flatMap(AnimeDetailPage.webURL), maxPixelSize: 240, shape: RoundedRectangle(cornerRadius: 3, style: .continuous)) {
            tile
        }
    }

    /// The card's one link: the official site when known, else the in-app route.
    @ViewBuilder
    private func link(german: Bool) -> some View {
        if officialSite != nil {
            Button(action: onOpenSite) {
                Text(KuroLocale.text("Official anime site ↗", "Offizielle Anime-Seite ↗"))
                    .font(.detailSF(11, relativeTo: .footnote))
                    .foregroundStyle(Color.kuroInk)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(KuroLocale.text("Opens the anime's official website.", "Öffnet die offizielle Website des Anime."))
        } else {
            Button { onOpen(item.mediaId) } label: {
                HStack(spacing: 16) {
                    Text(KuroLocale.text("Explore the anime", "Zum Anime"))
                        .font(.detailSF(11, relativeTo: .footnote))
                    Image(systemName: "arrow.right")
                        .font(.detailSF(13, .light, relativeTo: .body))
                }
                .foregroundStyle(Color.kuroInk)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func label(_ guide: SeriesDetailBundle.Coverage, german: Bool) -> String {
        guide.season?.detailNonEmpty ?? (german ? "Anime-Adaption" : "Anime adaptation")
    }

    @ViewBuilder
    private func guide(german: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            let guideTitle = KuroLocale.text("I've watched the anime", "Ich habe den Anime gesehen")
            KuroFoldButton(isExpanded: $showsGuide, expandLabel: guideTitle, collapseLabel: guideTitle,
                           onCollapse: onCollapse) { title, open in
                HStack {
                    Text(title)
                        .font(.detailSF(12, .medium, relativeTo: .subheadline))
                    Spacer()
                    Text("+")
                        .font(.detailSF(20, .light, relativeTo: .body))
                        .rotationEffect(.degrees(open ? 45 : 0))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Color.kuroInk)
                .frame(minHeight: 52)
            }
            if showsGuide {
                VStack(alignment: .leading, spacing: 10) {
                    Text(KuroLocale.text("Which season did you finish?", "Welche Staffel hast du beendet?"))
                        .font(.detailSF(11, relativeTo: .footnote))
                        .foregroundStyle(Color.kuroInk)
                    Picker(KuroLocale.text("Choose a season", "Staffel wählen"), selection: $choice) {
                        Text(KuroLocale.text("Choose a season", "Staffel wählen")).tag(Int?.none)
                        ForEach(guides.indices, id: \.self) { index in
                            Text(label(guides[index], german: german)).tag(Optional(index))
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                    .padding(.horizontal, 8)
                    .background(Color(hex: "FBFCF6"), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(material.edge.color, lineWidth: 1))
                    if let choice, guides.indices.contains(choice) {
                        result(guides[choice], german: german)
                    } else {
                        Text(KuroLocale.text("Choose a finished season to find your place on the page.",
                                             "Wähle eine beendete Staffel, um deine Stelle im Manga zu finden."))
                            .font(.detailSF(11, relativeTo: .footnote))
                            .foregroundStyle(MangaInk.guideText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(KuroLocale.text("This guide never marks manga chapters as read.",
                                         "Diese Hilfe markiert keine Kapitel als gelesen."))
                        .font(.detailSF(9, relativeTo: .caption2))
                        .foregroundStyle(MangaInk.guideText)
                }
                .padding(.bottom, 8)
            }
        }
        .padding(.top, 16)
        .overlay(alignment: .top) { Rectangle().fill(material.edge.color).frame(height: 1).padding(.top, 16) }
    }

    @ViewBuilder
    private func result(_ guide: SeriesDetailBundle.Coverage, german: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if guide.mappingState == "exact" || guide.mappingState == "partial" {
                if let start = guide.startsAt { line(KuroLocale.text("Starts at", "Beginnt bei"), start) }
                if let end = guide.endsAt { line(KuroLocale.text("Ends at", "Endet bei"), end) }
                if let next = guide.readNext { line(KuroLocale.text("Read next", "Weiterlesen ab"), next) }
            }
            Text(guide.mappingState == "exact"
                 ? KuroLocale.text("The season ends exactly here.", "Die Staffel endet genau hier.")
                 : (guide.mappingState == "partial"
                    ? KuroLocale.text("Some chapters differ from the anime.", "Einige Kapitel weichen vom Anime ab.")
                    : SeriesCopy.boundaryUnknown(sourceKind: "manga")))
                .font(.detailSF(11, relativeTo: .footnote))
                .foregroundStyle(MangaInk.guideText)
                .fixedSize(horizontal: false, vertical: true)
            let continueChapter = DetailSourceCard.parsedChapterNumber(from: guide.readNext)
                ?? DetailSourceCard.parsedChapterNumber(from: guide.endsAt).map { $0 + 1 }
            if (guide.mappingState == "exact" || guide.mappingState == "partial"),
               let chapter = continueChapter,
               let onBookmarkChapter,
               (currentMangaProgress ?? 0) < max(0, chapter - 1) {
                Button {
                    KuroAccessibility.impactHaptic(.light)
                    onBookmarkChapter(chapter)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "bookmark")
                            .font(.detailSF(11, .medium, relativeTo: .footnote))
                        Text(german ? "Lesezeichen ab Kap. \(chapter)" : "Bookmark at Ch. \(chapter)")
                            .font(.detailSF(11, .medium, relativeTo: .footnote))
                    }
                    .foregroundStyle(Color.kuroInk)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(Capsule(style: .continuous).fill(Color.kuroControlFill))
                    .overlay(Capsule(style: .continuous).strokeBorder(Color.kuroKeyRim, lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(KuroPressStyle())
                .padding(.top, 4)
            }
            if let id = guide.animeId, id != item.mediaId {
                Button { onOpen(id) } label: {
                    Text(KuroLocale.text("Open this season →", "Diese Staffel öffnen →"))
                        .font(.detailSF(11, relativeTo: .footnote))
                        .foregroundStyle(Color.kuroInk)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func line(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.detailSF(11, relativeTo: .footnote)).foregroundStyle(DetailInk.creditRole)
            Spacer()
            Text(value).font(.detailSF(11, .medium, relativeTo: .footnote)).foregroundStyle(Color.kuroInk)
        }
    }
}

// MARK: - D10 Read with the publisher

/// "Read legally ↗" with the real service's name under it (one link opens directly; more open the
/// provider sheet). The prototype says "Read with the publisher", but the legal read links carry no
/// publisher marker (a store or catalogue entry may come first), so the row never claims one.
struct MangaPublisherRow: View {
    let caption: String
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 15) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(KuroLocale.text("Read legally", "Legal lesen"))
                        .font(.detailSF(12, relativeTo: .subheadline))
                        .foregroundStyle(Color.kuroInk)
                    Text(caption)
                        .font(.detailSF(10, relativeTo: .footnote))
                        .foregroundStyle(MangaInk.publisherCaption)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right")
                    .font(.detailSF(12, relativeTo: .footnote))
                    .foregroundStyle(Color.kuroInk)
            }
            .padding(.vertical, 10)
            .frame(minHeight: 66)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Rectangle().fill(MangaInk.publisherRule).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(MangaInk.publisherRule).frame(height: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityHint(KuroLocale.text("Opens the reading service.", "Öffnet den Lesedienst."))
    }
}
