import KuroCore
import KuroLibrary
import SwiftUI

// MARK: - Anime detail page (prototype fidelity, Task 6; spec §5.2; ref-detail-anime-390.png)
// The one anime detail for everybody (series flags on or off). Data comes from the existing owners:
// | Read                                   | Owner                       | Feeds                                      |
// | -------------------------------------- | --------------------------- | ------------------------------------------ |
// | `fetchMediaLadder` (+ cached chain walk) | CatalogStore              | seasons, the original story                |
// | studios / staff (credits_cast_v1)      | CatalogStore                | "Behind the frames."                       |
// | `fetchCast` (credits_cast_v1; anime_cast_v1 when live) | CatalogStore | "The characters." with voice chips     |
// | `fetchEpisodesNext` / `fetchEpisodesPage` | CatalogStore             | Up next, episode rows, "More episodes"     |
// | `mediaSchedule` / `themes`             | ReleasesStore (`.detailReleases`) | hero next row + bell, timeline, songs |
// | `fetchSimilar` (media_similar_v1, else the live RPC) | RecommendationsReader | "More like this." (Plan keys) |
// | `detailBundle` (series flags on only)  | HomeStore                   | `detail_copy` hook, manga coverage, songs  |
// | `resolveWatchLinks`                    | ProviderAvailabilityStore   | Where to watch                             |
// | friend activity (`FriendsActivitySection`) | SocialActivityStore     | club presence, "Between us." (social_activity_v1) |
// | `clubActivityForMedia` (cached bundles) | ClubsStore                 | club rails holding this title ("Between us.") |
// Loading: the hero and story draw at once; the other sections wait behind `KuroSkeleton(.detailSection)`
// until the ladder walk, the first units and credits settle (no pop-in), and an offline band with Try
// again sits under the hero. A failed ladder read (`DetailReadState.ladderFailed`: no coverage status)
// shows the branded failed state with Try again under the story. The episode, credit and link owners
// still answer a failed read with an empty list, which the page cannot tell from "none" (open item:
// those owners need a throwing read).
// Tracking writes go through `LibraryActions.apply` (`DetailAdvance`: a +1 on a Planned title also
// makes it Watching), `LibraryActions.remove` (asked first, with Undo) and the shared tracking editor
// route; the page acts only on the entry that is open.
// Navigation (contract 2026-11-02, DetailNavigation.swift): a journey page with the shrinking header
// (`.detailJourneyChrome`); every tap inside pushes through `\.kuroRoutes`; folds remember their state.

/// Everything the page shows besides the catalogue row and the Library entry. Fixture renders pass a
/// complete value; the live page fills it from the owners above.
struct AnimeDetailContent {
    var numbered: [LadderSeason] = []
    var extras: [LadderSeason] = []
    /// The chain walk reached the first season: numbers are real. Otherwise tiles show no numbers.
    var chainIsProven = false
    var source: MediaLadderItem? = nil
    var characters: [(character: Character, role: String)] = []
    /// The cast with voice actors (details-songs §6.7); when empty, `characters` fill the rail.
    var cast: [CastMember] = []
    var staff: [(staff: Staff, role: String)] = []
    var studios: [Studio] = []
    var episodes: [Episode] = []
    var songs: [ThemeSong] = []
    var schedule: [ReleaseScheduleItem] = []
    var bundle: SeriesDetailBundle? = nil
    var friendsPreview: SocialActivityStore.FriendActivityResponse? = nil
    /// "More like this." cards (renders; the live page reads `RecommendationsReader`).
    var similar: [SimilarTitle] = []
    /// Renders: the bell's state without the release store (nil: the store's answer).
    var reminderOn: Bool? = nil
    /// Official YouTube / trailer link loaded alongside watch links.
    var trailerURL: URL? = nil
    /// Story tags split into spoiler-free and spoiler-gated themes (max 8 each).
    var tagSplit: CatalogStore.TitleTagSplit = .empty
    /// Global streaming availability rows for inline `"Where to watch."` preview rendering.
    var globalProviders: [ProviderAvailabilityProvider] = []
}

/// A credit row of "Behind the frames." (only rows with a real name exist).
struct DetailCreditRow: Identifiable {
    /// `media`: the ladder's original work when it maps to a catalogue title (pushed like a source card).
    enum Target { case staff(Staff), studio(Studio), author(Author), media(MediaKey), none }
    let role: String
    let name: String
    let target: Target
    var id: String { "\(role)|\(name)" }

    /// Only a row with a record to open is a button (an "Original work" name from the ladder that maps to
    /// no title is text).
    var isInteractive: Bool {
        if case .none = target { return false }
        return true
    }

    /// - Parameter sourceKey: the ladder's original work as a title (`DetailNavigation.ladderKey`): the
    ///   ladder-sourced "Original work" row opens it (N9); nil keeps the row plain text.
    static func anime(staff: [(staff: Staff, role: String)], studios: [Studio], sourceAuthor: String?,
                      sourceKey: MediaKey? = nil, german: Bool) -> [DetailCreditRow] {
        var rows: [DetailCreditRow] = []
        let original = staff.first { CreditRole.from(raw: $0.role) == .originalCreator }
        if let original, let name = original.staff.nameFull, !name.isEmpty {
            rows.append(DetailCreditRow(role: german ? "Vorlage" : "Original work", name: name, target: .staff(original.staff)))
        } else if let sourceAuthor = sourceAuthor?.trimmingCharacters(in: .whitespacesAndNewlines), !sourceAuthor.isEmpty {
            rows.append(DetailCreditRow(role: german ? "Vorlage" : "Original work", name: sourceAuthor,
                                        target: sourceKey.map { .media($0) } ?? .none))
        }
        if let director = staff.first(where: { CreditRole.from(raw: $0.role) == .director }),
           let name = director.staff.nameFull, !name.isEmpty {
            rows.append(DetailCreditRow(role: german ? "Regie" : "Director", name: name, target: .staff(director.staff)))
        }
        let studio = studios.first(where: { $0.isAnimationStudio == true }) ?? studios.first
        if let studio, let name = studio.name, !name.isEmpty {
            rows.append(DetailCreditRow(role: "Animation", name: name, target: .studio(studio)))
        }
        return rows
    }
}

struct AnimeDetailPage: View {
    let anime: Anime
    private let preview: AnimeDetailContent?

    init(anime: Anime, preview: AnimeDetailContent? = nil) {
        self.anime = anime
        self.preview = preview
        self._content = State(initialValue: preview ?? AnimeDetailContent())
        self._pending = State(initialValue: preview == nil ? DetailLoadPart.anime : [])
        self._globalProviders = State(initialValue: preview?.globalProviders ?? [])
    }

    @Environment(CatalogStore.self) private var catalog
    @Environment(FeatureFlags.self) private var flags
    @Environment(HomeStore.self) private var home
    @Environment(LibraryStore.self) private var library
    @Environment(LibraryActions.self) private var libraryActions
    @Environment(ArtworkMaterialStore.self) private var materials
    @Environment(ClubsStore.self) private var clubs
    @Environment(SocialActivityStore.self) private var social
    @Environment(ProviderAvailabilityStore.self) private var availability
    @Environment(OutboundLinkTelemetry.self) private var outboundLinks
    /// Optional: fixture hosts may not inject one (then "More like this." stays hidden).
    @Environment(RecommendationsReader.self) private var recommendations: RecommendationsReader?
    @Environment(\.kuroRoutes) private var routes
    @Environment(GuestSession.self) private var guest: GuestSession?
    @Environment(\.kuroFoldMemory) private var folds
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Optional: fixture hosts may not inject one (then the page counts as online).
    @Environment(NetworkMonitor.self) private var network: NetworkMonitor?

    @State private var content: AnimeDetailContent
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
    @State private var watchLinks: ProviderLinkSnapshot?
    @State private var globalProviders: [ProviderAvailabilityProvider]
    @State private var providerSheetInitialScope: ProviderAvailabilityScope? = nil
    @State private var providerSheetInitialLanguage: String? = nil
    @State private var actionScope = AccountActionScope()
    @State private var confirmTrigger = 0
    @State private var savingNext = false
    @State private var loadGeneration = UUID()
    @State private var creditsGeneration = UUID()
    /// First loads still pending (the skeleton holds the page's lower sections until they settle).
    @State private var pending: Set<DetailLoadPart>
    /// Try again (offline band) and a reconnect reload the page's reads.
    @State private var reloadToken = 0
    /// The ladder read failed (not "no relations"): the failed state with Try again shows.
    @State private var ladderFailed = false
    /// The entry a confirmed "Remove from list" will remove.
    @State private var pendingRemoval: LibraryEntry?
    /// "More like this." for one account and title (`DetailMoreLikeThisRule.stateKey`): dropped when
    /// the account changes, never shown to another account.
    @State private var similar: [SimilarTitle] = []
    @State private var similarKey: String?
    /// The page's Plan controller for the "More like this." keys (one toast with Undo).
    @State private var plans = TastePlanController()
    /// The episodes source holds a row past this season's total (the wrong-season stills probe).
    @State private var sourceExceedsTotal = false

    private var german: Bool { KuroLocale.isGerman }
    private var entry: LibraryEntry? { library.entry(for: anime.libraryKey) }
    private var accountId: String? { libraryActions.accountSession.current?.userId }
    private var progress: Int { entry?.progress ?? 0 }
    private var total: Int? { anime.episodeCount.flatMap { $0 > 0 ? $0 : nil } }
    /// The schedule's upcoming rows (the catalogue's own next airing until the schedule answers).
    private var upcoming: [ReleaseScheduleItem] {
        DetailNextReleaseSection.upcoming((releaseItems?.isEmpty == false ? releaseItems : nil)
                                          ?? (content.schedule.isEmpty ? nil : content.schedule)
                                          ?? DetailNextReleaseSection.seed(for: anime))
    }

    private var nextUnit: Int? {
        DetailSectionPolicy.nextUnit(progress: progress, total: total,
                                     airedThrough: DetailSectionPolicy.airedThrough(status: anime.status,
                                                                                    nextEpisode: anime.nextEpisodeNumber,
                                                                                    nextAiringAt: anime.nextAiringAt,
                                                                                    scheduledNext: DetailSectionPolicy.scheduledNext(upcoming, kind: .episode)))
    }

    private var heroURL: URL? {
        [anime.bannerImage, anime.coverImageLarge, anime.coverImageMedium]
            .compactMap { $0.flatMap(Self.webURL) }.first
    }

    private var coverURL: URL? {
        [anime.coverImageLarge, anime.coverImageMedium].compactMap { $0.flatMap(Self.webURL) }.first
    }

    private var material: ArtworkMaterial {
        materials.material(for: heroURL, seedHex: anime.coverImageColor)
    }

    private var hook: String? {
        guard let copy = content.bundle?.copy, copy.storyState == "present" || copy.storyState == "source" else { return nil }
        return copy.hook?.trimmingCharacters(in: .whitespacesAndNewlines).detailNonEmpty
    }

    private var songs: [ThemeSong] {
        if let releaseSongs, !releaseSongs.isEmpty { return releaseSongs }
        if !content.songs.isEmpty { return content.songs }
        return SeriesDetailFallback.songs(from: content.bundle?.themes ?? [])
    }

    private var seasonNumber: Int? {
        content.chainIsProven ? LadderSeasons.currentNumber(content.numbered) : nil
    }

    /// The cast rail's members: the voiced cast, else the plain characters (fixtures, the fallback).
    private var castMembers: [CastMember] {
        content.cast.isEmpty ? DetailCastRail.members(content.characters) : content.cast
    }

    /// The page's own ladder titles, which "More like this." never repeats.
    private var ownLadder: Set<MediaKey> {
        var keys = Set((content.numbered + content.extras).map { MediaKey(kind: .anime, id: $0.entry.mediaId) })
        keys.insert(anime.libraryKey)
        if let source = content.source, let key = DetailNavigation.ladderKey(source) { keys.insert(key) }
        return keys
    }

    private var shownSimilar: [SimilarTitle] {
        let items = preview != nil && !content.similar.isEmpty ? content.similar
            : (similarKey == DetailMoreLikeThisRule.stateKey(account: accountId, kind: .anime, id: anime.id) ? similar : [])
        return DetailMoreLikeThisRule.filtered(items, key: \.key, excluding: ownLadder)
    }

    /// The hero's facts: year · format · episodes · main studio · score (details-songs §6.2).
    private var facts: [DetailFacts.Part] {
        let studio = (content.studios.first(where: { $0.isAnimationStudio == true }) ?? content.studios.first)?.name
        return DetailFacts.anime(year: DetailFacts.animeYear(seasonYear: anime.seasonYear, startDateYear: anime.startDateYear),
                                 format: anime.format, episodes: total, studio: studio,
                                 averageScore: anime.averageScore, german: german, locale: KuroLocale.locale)
    }

    private var credits: [DetailCreditRow] {
        DetailCreditRow.anime(staff: content.staff, studios: content.studios,
                              sourceAuthor: content.source?.sourceAuthorName,
                              sourceKey: content.source.flatMap(DetailNavigation.ladderKey), german: german)
    }

    /// `social_activity_v1`: the server kill switch for notes, reactions and the club roster.
    private var socialEnabled: Bool { flags.isSocialActivityV1Enabled && guest?.isGuest != true }

    private var clubPeople: Int {
        socialEnabled && !clubs.myClubs.isEmpty ? roster.count : 0
    }

    private var clubRails: [ClubMediaActivity] {
        clubs.clubActivityForMedia(mediaId: anime.id, mediaType: "ANIME")
    }

    private var hasWhereToWatch: Bool {
        !globalProviders.isEmpty || !(watchLinks?.all ?? []).isEmpty
    }

    private var input: DetailInput {
        DetailInput(kind: .anime,
                    hasSynopsis: anime.hasMeaningfulSynopsis,
                    hasHook: hook != nil,
                    hasWhereToWatch: hasWhereToWatch,
                    clubPeopleCount: clubPeople,
                    seasonCount: content.numbered.count + content.extras.count,
                    isTracked: entry != nil,
                    unitCount: content.episodes.count,
                    hasNextUnit: nextUnit != nil,
                    hasSource: content.source != nil,
                    songCount: songs.count,
                    // The rail's own filter (no background roles): never an empty "The characters.".
                    characterCount: DetailCastRail.shown(castMembers).count,
                    creditCount: credits.count,
                    hasClubs: !clubs.myClubs.isEmpty,
                    socialEnabled: socialEnabled,
                    clubRailCount: clubRails.count,
                    similarCount: shownSimilar.count,
                    hasNextRelease: !upcoming.isEmpty)
    }

    private var isOffline: Bool { network?.isConnected == false }

    /// Try again, or the network coming back, reloads the reads.
    private var reloadKey: String { "\(reloadToken)-\(network?.reconnectionGeneration ?? 0)" }

    var body: some View {
        let sections = DetailSectionPolicy.sections(for: input)
        let origin = actionScope.capture(session: libraryActions.accountSession)
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    hero(sections: sections, proxy: proxy)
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
                            kind: .anime,
                            nextUnit: nextUnit,
                            isAdvancing: savingNext,
                            hasProviders: watchLinks?.primary != nil || (!globalProviders.isEmpty && flags.isStreamingAvailabilityV1Enabled),
                            showsClub: !clubs.myClubs.isEmpty && guest?.isGuest != true,
                            german: german,
                            pillPaper: .kuroPaper,
                            onStatus: { routes.presentTrackingEditor(TrackingEditorRequest(media: anime)) },
                            onAdvance: { next in advance(to: next, origin: origin) },
                            onVerdict: { showVerdict = true },
                            onProviders: openProviders,
                            onAddToClub: { routes.presentAddToClub(anime.libraryKey) },
                            onShare: share
                        )
                        .padding(.bottom, 16)

                        if let trailerURL = content.trailerURL {
                            DetailTrailerPill(german: german) {
                                outboundLinks.recordOutboundLink(mediaType: "ANIME", mediaId: anime.id, linkKind: "trailer", provider: "YouTube")
                                openURL(trailerURL)
                            }
                            .padding(.bottom, 16)
                        }
                        ForEach(DetailLoadPart.visibleSections(sections, settled: pending.isEmpty), id: \.self) { section in
                            sectionView(section, sections: sections, origin: origin, proxy: proxy)
                                .detailFoldAnchor(section, above: $foldsAbove)
                                // The hero's season tab scrolls here (details-songs §6.2).
                                .id(section)
                                // The seasons' selection dot sits on the rule above the progress card.
                                .zIndex(section == .seasons ? 1 : 0)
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
                        if pending.isEmpty {
                            DetailSourceCreditLine(sources: anime.dataSources, mediaType: "ANIME", mediaId: anime.id)
                                .padding(.top, 28)
                        }
                    }
                    .animation(KuroMotion.detail(KuroMotion.settle, reduceMotion: reduceMotion), value: pending.isEmpty)
                    .padding(.horizontal, 24)
                    .padding(.top, 23)
                    .padding(.bottom, 24)
                    .kuroReadableWidth()
                }
            }
            .detailCollapseTracking(collapse)
        }
        // The hero reaches the sheet's top edge (no paper cap above the artwork).
        .ignoresSafeArea(edges: .top)
        .background(Color.kuroPaper.ignoresSafeArea())
        // Back (pushed) and ✕ over the hero, then the compact bar (navigation contract N1-N3, H1-H4).
        .detailJourneyChrome(title: pageTitle, material: material, collapse: collapse)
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
        .task(id: "\(anime.id)-\(reloadKey)") { await loadPage() }
        .task(id: "\(anime.id)-\(flags.isCreditsCastV1Enabled)-\(reloadKey)") { await loadCredits() }
        .task(id: "\(anime.id)-episodes-\(progress)-\(reloadKey)") { await loadEpisodes() }
        .task(id: "\(anime.id)-links-\(progress)-\(availability.effectiveStreamingCountryCode)-\(reloadKey)") { await loadWatchLinks() }
        // Not a primary read: it never holds the skeleton, and it is keyed by the account.
        .task(id: DetailMoreLikeThisRule.stateKey(account: accountId, kind: .anime, id: anime.id) + "-\(reloadKey)") {
            await loadSimilar()
        }
        // A cold open (deep link) before the Clubs page ran: warm the clubs so "Between us." can show.
        .task(id: anime.id) {
            guard preview == nil, clubs.myClubs.isEmpty else { return }
            await clubs.refreshMyClubsIfStale()
        }
        .detailReleases(kind: .anime, id: anime.id, schedule: $releaseItems, songs: $releaseSongs)
        // Tool sheets (N7): they close back to this page; their own close never collapses the journey.
        .sheet(isPresented: $showVerdict) {
            QuickVerdictPickerSheet(media: anime, onToast: showToast)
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
            Text(DetailRemoval.confirmMessage(kind: .anime, entry: removed, german: german))
        }
        .sheet(isPresented: $showProviders) {
            ProviderSelectionSheet(title: KuroLocale.text("Watch on", "Ansehen bei"),
                                   links: watchLinks?.all ?? [],
                                   statusCaption: watchLinks?.statusCaption,
                                   mediaType: "ANIME",
                                   mediaId: anime.id,
                                   originalLanguage: anime.inferredOriginalLanguageCode,
                                   initialGlobalProviders: globalProviders,
                                   initialScope: providerSheetInitialScope,
                                   initialLanguage: providerSheetInitialLanguage) { link in
                if let url = ProviderAvailabilityStore.validatedOutboundURL(link.url) {
                    outboundLinks.recordOutboundLink(mediaType: "ANIME", mediaId: anime.id, linkKind: "provider_sheet", provider: link.title)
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

    private var pageTitle: String { content.bundle?.header.title ?? anime.displayTitle }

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
        case .hero:
            EmptyView()
        case .progress:
            // With unit rows (or an Up next) the units case draws progress inside the same block.
            if !sections.contains(.units) {
                seasonContent(showsProgress: true, showsUnits: false, origin: origin, proxy: proxy)
            }
        case .story:
            VStack(alignment: .leading, spacing: 0) {
                DetailStorySection(eyebrow: seasonNumber.map { DetailPageCopy.seasonEyebrow($0, german: german) },
                                   hook: hook,
                                   synopsis: anime.hasMeaningfulSynopsis ? anime.displayDescription : nil,
                                   aboutTitle: DetailPageCopy.aboutTitle(isSeason: seasonNumber != nil, german: german),
                                   expectation: (anime.genreList ?? []).prefix(3).joined(separator: " · ").detailNonEmpty,
                                   expanded: folds.binding(page: DetailFold.page(anime.libraryKey), section: DetailFold.story),
                                   onCollapse: { foldCollapsed(.story, proxy: proxy) })
                DetailThemesStrip(split: content.tagSplit, bookish: false)
            }
        case .whereToWatch:
            DetailWhereToWatchSection(
                globalProviders: globalProviders,
                fallbackLinks: watchLinks?.all ?? [],
                originalLanguage: anime.inferredOriginalLanguageCode,
                activeRegion: availability.effectiveStreamingCountryCode,
                providerRanking: availability.animeProviderRanking,
                isStreamingAvailabilityEnabled: flags.isStreamingAvailabilityV1Enabled,
                onSelectURL: { title, rawURL in
                    if let url = ProviderAvailabilityStore.validatedOutboundURL(rawURL) {
                        outboundLinks.recordOutboundLink(mediaType: "ANIME", mediaId: anime.id, linkKind: "where_to_watch_inline", provider: title)
                        openURL(url)
                    }
                },
                onOpenSheet: { requestedScope, requestedLanguage in
                    providerSheetInitialScope = requestedScope
                    providerSheetInitialLanguage = requestedLanguage
                    showProviders = true
                }
            )
        case .clubPresence:
            DetailClubPresence(names: DetailBetweenUs.rosterNames(roster), count: clubPeople) {
                // Reduce Motion: the jump is instant (prototype §6).
                withAnimation(KuroMotion.detail(KuroMotion.medium, reduceMotion: reduceMotion)) {
                    proxy.scrollTo(DetailSection.betweenUs, anchor: .top)
                }
            }
            .padding(.bottom, 15)
        case .seasons:
            DetailSeasonsSection(numbered: content.numbered, extras: content.extras,
                                 numbersAreReal: content.chainIsProven, material: material) { id in
                routes.openPage(DetailNavigation.seasonPage(id: id))
            }
        case .units:
            seasonContent(showsProgress: sections.contains(.progress), showsUnits: true, origin: origin, proxy: proxy)
        case .source:
            if let source = content.source {
                let sourceKey = DetailNavigation.ladderKey(source)
                let mangaEntry = sourceKey.flatMap { $0.kind == .manga ? library.entry(for: $0) : nil }
                DetailSourceCard(item: source, coverage: content.bundle?.coverage, seasonNumber: seasonNumber,
                                 showsCoverage: folds.binding(page: DetailFold.page(anime.libraryKey), section: DetailFold.coverage),
                                 currentMangaProgress: mangaEntry?.progress,
                                 onBookmarkChapter: sourceKey?.kind == .manga ? { nextChapter in
                                     bookmarkSourceChapter(mediaId: source.mediaId, nextChapter: nextChapter, origin: origin)
                                 } : nil,
                                 onCollapse: { foldCollapsed(.source, proxy: proxy) }) {
                    if let page = DetailNavigation.ladderPage(source) { routes.openPage(page) }
                }
            }
        case .songs:
            DetailSongShelf(songs: songs, material: material, progress: progress,
                            showsAll: folds.binding(page: DetailFold.page(anime.libraryKey), section: DetailFold.songs),
                            onCollapse: { foldCollapsed(.songs, proxy: proxy) })
        case .characters:
            DetailCastRail(members: castMembers)
        case .credits:
            DetailCreditsList(title: KuroLocale.text("Behind the frames.", "Hinter den Bildern."), rows: credits)
        case .moreLikeThis:
            DetailMoreLikeThis(items: shownSimilar)
        case .betweenUs:
            DetailBetweenUs(mediaType: "ANIME", mediaId: anime.id, coverURL: coverURL,
                            socialEnabled: socialEnabled, clubRails: clubRails,
                            onRoster: { roster = $0 }, preview: content.friendsPreview)
                .padding(.top, 28)
                .padding(.bottom, 18)
                .id(DetailSection.betweenUs)
        }
    }

    /// Progress (tracked) and units share the prototype's `season-content` block: the material `wash`
    /// fades down from its top edge.
    @ViewBuilder
    private func seasonContent(showsProgress: Bool, showsUnits: Bool, origin: AccountActionScope.Ticket?,
                               proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsProgress {
                DetailProgressCard(label: DetailPageCopy.progressLabel(season: seasonNumber, german: german),
                                   caption: DetailPageCopy.progressCaption(total: total, releasing: anime.status?.uppercased() == "RELEASING", german: german),
                                   progress: progress, total: total)
            }
            if showsUnits {
            AnimeUnitsSection(anime: anime, episodes: content.episodes, progress: progress, total: total,
                              isTracked: entry != nil, nextUnit: nextUnit, seasonNumber: seasonNumber,
                              upcoming: upcoming,
                              material: material, coverURL: coverURL, savingNext: savingNext,
                              confirmTrigger: confirmTrigger,
                              showsAll: folds.binding(page: DetailFold.page(anime.libraryKey), section: DetailFold.units),
                              showsWatched: folds.binding(page: DetailFold.page(anime.libraryKey), section: DetailFold.watched),
                              sourceExceedsTotal: sourceExceedsTotal,
                              onCollapse: { foldCollapsed(.units, proxy: proxy) }) { next in
                advance(to: next, origin: origin)
            }
            .padding(.top, showsProgress ? 22 : 0)
            }
        }
        .padding(.top, 15)
        .background(alignment: .top) {
            LinearGradient(colors: [material.wash.color, material.wash.color.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 250)
                .allowsHitTesting(false)
        }
    }

    /// The hero as Home's scene card (details-songs §6.2): the facts line and the next-release row with
    /// the bell under the title, and the season tab on the art for a proven chain of two or more seasons.
    private func hero(sections: [DetailSection], proxy: ScrollViewProxy) -> some View {
        let next = upcoming.first
        let showsNext = DetailNextRelease.showsRow(status: anime.status, upcoming: next)
        let tab = DetailSeasonTabRule.tab(chainIsProven: content.chainIsProven, numbered: content.numbered)
        return DetailHero(artworkURL: heroURL, kicker: DetailPageCopy.kindKicker(.anime, german: german),
                   title: content.bundle?.header.title ?? anime.displayTitle, material: material,
                   facts: facts,
                   nextRow: showsNext ? next.map { item in
                       AnyView(DetailNextReleaseRow(item: item,
                                                    showsBell: DetailReminderRule.showsBell(item, status: entry?.status),
                                                    previewBellOn: content.reminderOn,
                                                    onBell: bellChanged))
                   } : nil,
                   seasonTab: tab.map { tab in
                       AnyView(DetailSeasonTab(number: tab.number, total: tab.of) {
                           guard sections.contains(.seasons) else { return }
                           withAnimation(KuroMotion.detail(KuroMotion.medium, reduceMotion: reduceMotion)) {
                               proxy.scrollTo(DetailSection.seasons, anchor: .top)
                           }
                       })
                   }) {
            DetailStatusMark(entry: entry, kind: .anime,
                             onListSettings: { routes.presentTrackingEditor(TrackingEditorRequest(media: anime)) },
                             onFavourite: toggleSaved,
                             onVerdict: { showVerdict = true },
                             onProviders: openProviders,
                             onAddToClub: { routes.presentAddToClub(anime.libraryKey) },
                             onShare: share)
        }
    }

    // MARK: Actions

    /// The bell's result as the page toast (§11.4).
    private func bellChanged(_ change: DetailReminderRule.Change) {
        showToast(DetailReminderToast.state(change, openURL: openURL))
    }

    private func advance(to next: Int, origin: AccountActionScope.Ticket?) {
        guard !savingNext, actionScope.isCurrent(origin, session: libraryActions.accountSession) else { return }
        let key = anime.libraryKey
        let status = entry?.status
        let capped = total.map { min(next, $0) } ?? next
        savingNext = true
        let launched = actionScope.launch(origin: origin, session: libraryActions.accountSession) { ticket in
            // A Planned title becomes Watching in the same edit (Home's in-progress scene follows).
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
        let key = anime.libraryKey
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
        guard GuestGate.allows(.plan(anime.libraryKey, title: anime.title), guest: guest, routes: routes) else { return }
        let origin = actionScope.capture(session: libraryActions.accountSession)
        guard actionScope.isCurrent(origin, session: libraryActions.accountSession) else { return }
        if let entry {
            if DetailRemoval.needsConfirmation(entry) { pendingRemoval = entry } else { remove(entry) }
            return
        }
        let key = anime.libraryKey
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
        let key = anime.libraryKey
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
        let key = anime.libraryKey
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
        let hasGlobal = !globalProviders.isEmpty && flags.isStreamingAvailabilityV1Enabled
        // The links read is still running: say so, never "no link" before the answer.
        if watchLinks == nil && !hasGlobal {
            showToast(KuroToastState(kind: .info,
                                     title: KuroLocale.text("Still checking where to watch. Try again in a moment.",
                                                            "Wir prüfen noch, wo du schauen kannst. Versuch es gleich noch einmal."),
                                     subtitle: nil, actionTitle: nil, onAction: nil))
            return
        }
        providerSheetInitialScope = nil
        providerSheetInitialLanguage = nil
        if hasGlobal {
            showProviders = true
            return
        }
        let links = watchLinks?.all ?? []
        guard let primary = watchLinks?.primary, let url = ProviderAvailabilityStore.validatedOutboundURL(primary.url) else {
            showToast(KuroToastState(kind: .info,
                                     title: KuroLocale.text("No legal provider link is available yet.", "Noch kein legaler Anbieter-Link verfügbar."),
                                     subtitle: nil, actionTitle: nil, onAction: nil))
            return
        }
        if flags.isStreamingAvailabilityV1Enabled || links.count > 1 {
            showProviders = true
        } else {
            outboundLinks.recordOutboundLink(mediaType: "ANIME", mediaId: anime.id, linkKind: "watch", provider: primary.title)
            openURL(url)
        }
    }

    private func share() {
        let metadata = facts.filter { !$0.isScore }.prefix(3).map(\.text).joined(separator: " · ")
        sharePayload = KuroMediaSharePayload(
            kind: .anime,
            mediaId: anime.id,
            title: pageTitle,
            metadataLine: metadata.isEmpty ? nil : metadata,
            excerpt: hook ?? (anime.hasMeaningfulSynopsis ? anime.displayDescription : nil),
            entry: entry,
            artworkURLs: [coverURL, heroURL]
        )
    }

    private func bookmarkSourceChapter(mediaId: Int, nextChapter: Int, origin: AccountActionScope.Ticket?) {
        let targetKey = MediaKey(kind: .manga, id: mediaId)
        guard GuestGate.allows(.plan(targetKey, title: content.source?.title ?? anime.title), guest: guest, routes: routes) else { return }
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
        // Series flags on: the bundle adds `detail_copy` hooks, manga coverage and songs when it has
        // them. Read alongside the ladder walk, not after it.
        async let bundleRead = readBundle()
        #endif
        let ladder = await catalog.fetchMediaLadder(mediaType: "ANIME", mediaId: anime.id)
        guard !Task.isCancelled, loadGeneration == generation else { return }
        ladderFailed = DetailReadState.ladderFailed(ladder)
        content.source = ladder.primarySource ?? ladder.sourceMaterial.first
        let current = LadderChainEntry(mediaId: anime.id, title: anime.displayTitle, format: anime.format,
                                       year: anime.seasonYear, coverImage: anime.coverImageLarge)
        let chain = await LadderSeasons.walk(from: ladder, current: current) { id in
            await catalog.fetchMediaLadder(mediaType: "ANIME", mediaId: id)
        }
        guard !Task.isCancelled, loadGeneration == generation else { return }
        let seasons = LadderSeasons.seasons(chain: chain.entries, current: anime.id)
        content.numbered = seasons.numbered
        content.extras = seasons.extras
        content.chainIsProven = chain.proven
        #if canImport(Supabase)
        if let bundle = await bundleRead {
            guard !Task.isCancelled, loadGeneration == generation else { return }
            content.bundle = bundle
        }
        #endif
        pending.remove(.ladder)
        // Post-paint background enqueue: never block the detail skeleton on a server write RPC.
        let refreshAnimeId = anime.id
        Task { [catalog] in
            await catalog.enqueueMediaRelationRefreshIfNeeded(mediaType: "ANIME", mediaId: refreshAnimeId, ladder: ladder, reason: "detail_open")
        }
    }

    #if canImport(Supabase)
    private func readBundle() async -> SeriesDetailBundle? {
        guard flags.seriesHomeNativeV1Enabled else { return nil }
        return try? await home.detailBundle(medium: "anime", mediaId: anime.id, sectionId: nil)
    }
    #endif

    private func loadCredits() async {
        guard preview == nil else { return }
        defer { pending.remove(.credits) }
        let generation = UUID()
        creditsGeneration = generation
        async let storyTags = catalog.fetchStoryTagSplit(kind: .anime, id: anime.id)
        guard flags.isCreditsCastV1Enabled else {
            // The flag turned off: the sections go with it.
            content.studios = []
            content.staff = []
            content.characters = []
            content.cast = []
            let loadedTags = await storyTags
            guard !Task.isCancelled, creditsGeneration == generation else { return }
            content.tagSplit = loadedTags
            return
        }
        async let studios = catalog.fetchStudiosForAnime(animeId: anime.id)
        async let staff = catalog.fetchStaffForAnime(animeId: anime.id)
        // The cast with Japanese voice actors (anime_cast_v1 when live; until then the characters
        // without voices, from the same table the old rail read).
        async let cast = catalog.fetchCast(forAnime: anime.id)
        let (loadedStudios, loadedStaff, loadedCast, loadedTags) = await (studios, staff, cast, storyTags)
        guard !Task.isCancelled, creditsGeneration == generation else { return }
        content.tagSplit = loadedTags
        guard flags.isCreditsCastV1Enabled else { return }
        content.studios = loadedStudios
        content.staff = loadedStaff
        content.cast = loadedCast
        content.characters = []
    }

    /// "More like this." once per account and title; an empty answer hides the section.
    /// Yields briefly so above-the-fold hero/episodes/watch-links win the initial connection burst.
    private func loadSimilar() async {
        guard preview == nil, let recommendations else { return }
        let key = DetailMoreLikeThisRule.stateKey(account: accountId, kind: .anime, id: anime.id)
        if similarKey != key { similar = []; similarKey = nil }
        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        let items = await recommendations.fetchSimilar(kind: .anime, id: anime.id, limit: 12)
        guard !Task.isCancelled, key == DetailMoreLikeThisRule.stateKey(account: accountId, kind: .anime, id: anime.id) else { return }
        similar = items
        similarKey = key
    }

    private func loadEpisodes() async {
        guard preview == nil else { return }
        defer { pending.remove(.units) }
        // From the episode before the last watched one: the timeline draws the last two watched rows.
        async let rows = catalog.fetchEpisodesNext(animeId: anime.id, fromNumber: max(1, progress - 1), limit: 10)
        // One row past the season's total means the list belongs to another season (JJK S2 carries
        // Season 1's 24 episodes): its stills, titles and dates are not shown. Settled with the rows.
        async let probe = probeBeyondTotal()
        let (loaded, exceeds) = await (rows, probe)
        guard !Task.isCancelled else { return }
        content.episodes = loaded
        sourceExceedsTotal = exceeds
    }

    private func probeBeyondTotal() async -> Bool {
        guard let total else { return false }
        return !(await catalog.fetchEpisodesPage(animeId: anime.id, offset: total, limit: 1)).isEmpty
    }

    private func loadWatchLinks() async {
        guard preview == nil else { return }
        async let linksTask = availability.resolveWatchLinks(animeId: anime.id,
                                                             originalLanguage: anime.inferredOriginalLanguageCode,
                                                             progress: entry?.progress)
        async let globalTask: [ProviderAvailabilityProvider] = flags.isStreamingAvailabilityV1Enabled
            ? availability.fetchGlobalProviderAvailability(mediaType: "ANIME", mediaId: anime.id)
            : []
        async let externalTask = catalog.fetchExternalLinks(mediaType: "ANIME", mediaId: anime.id)
        let (snapshot, loadedGlobal, externalLinks) = await (linksTask, globalTask, externalTask)
        guard !Task.isCancelled else { return }
        if let snapshot { watchLinks = snapshot }
        globalProviders = loadedGlobal
        content.trailerURL = DetailTrailerRule.officialTrailerURL(from: externalLinks)
    }

    nonisolated static func webURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }
}

// MARK: - D2 Story

struct DetailStorySection: View {
    let eyebrow: String?
    let hook: String?
    let synopsis: String?
    let aboutTitle: String
    let expectation: String?
    /// Manga: the hook is one of the prototype's Georgia lines (serif 25, tracking −0.6).
    var serifHook = false
    /// The `detail_copy` premise under the hook (manga prototype; SF 12/19.8).
    var premise: String? = nil
    /// Open or closed, kept for the session per title (navigation contract F3, `DetailFold.story`).
    @Binding var expanded: Bool
    /// F2: the page scrolls the story back into view after it closes, when needed.
    var onCollapse: () -> Void = {}
    /// Heights of the synopsis at five lines and in full (hidden probes), to know whether it is cut.
    @State private var limitedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    /// Without a `detail_copy` hook the synopsis opens the section (spec §4), at most five lines.
    private var opensWithSynopsis: Bool { hook == nil }
    private var truncated: Bool { fullHeight > limitedHeight + 0.5 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let eyebrow {
                DetailEyebrow(text: eyebrow).padding(.bottom, 10)
            }
            if let hook {
                Text(hook)
                    .font(serifHook ? .detailGeorgia(25) : .detailSF(22, .medium, relativeTo: .title2))
                    .tracking(serifHook ? -0.6 : -0.65)
                    .lineSpacing(serifHook ? 31.25 - 28.4 : 27.06 - 26.25)
                    .foregroundStyle(Color.kuroInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, serifHook ? 9 : 3)
                if let premise {
                    Text(premise)
                        .font(.detailSF(12, relativeTo: .footnote))
                        .lineSpacing(19.8 - 14.3)
                        .foregroundStyle(Color(hex: "555F59"))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 6)
                }
            } else if let synopsis {
                synopsisText(synopsis)
                    .lineLimit(expanded ? nil : 5)
                    .background { probe(synopsis) }
                    .padding(.bottom, 4)
            }
            if let synopsis, DetailStoryDisclosure.showsToggle(hasHook: !opensWithSynopsis, truncated: truncated,
                                                               hasExpectation: expectation != nil) {
                // A real fold (F1-F3): prototype easing, VoiceOver's expanded/collapsed value, session memory.
                KuroFoldButton(isExpanded: $expanded,
                               expandLabel: DetailStoryDisclosure.label(hasHook: !opensWithSynopsis, expanded: false,
                                                                        about: aboutTitle, german: KuroLocale.isGerman),
                               collapseLabel: DetailStoryDisclosure.label(hasHook: !opensWithSynopsis, expanded: true,
                                                                          about: aboutTitle, german: KuroLocale.isGerman),
                               onCollapse: onCollapse) { title, open in
                    HStack {
                        Text(title)
                            .font(.detailSF(10, relativeTo: .footnote))
                        Spacer()
                        Text(open ? "−" : "+")
                            .font(.detailSF(17, .light, relativeTo: .body))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(DetailInk.disclosure)
                    .frame(minHeight: 44)
                }
                if expanded, !opensWithSynopsis {
                    synopsisText(synopsis).padding(.top, 13)
                }
                // The prototype keeps the expectation line inside the open disclosure, after the
                // synopsis: the collapsed story is the hook and "About this season +" only.
                if expanded, let expectation {
                    Text(expectation)
                        .font(.detailSF(10, relativeTo: .footnote))
                        .tracking(0.05)
                        .foregroundStyle(DetailInk.expectation)
                        .padding(.top, 12)
                }
            }
            // The section's foot: the open expectation line's 18 pt margin; otherwise the hook block's
            // 4 pt (anime) or the folio's 15 pt before the club row (manga), as measured.
            Spacer().frame(height: expanded && expectation != nil ? 18 : (serifHook ? 15 : 4))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func synopsisText(_ text: String) -> some View {
        Text(text)
            .font(.detailSF(13, relativeTo: .callout))
            .lineSpacing(21.45 - 15.5)
            .foregroundStyle(DetailInk.synopsis)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Hidden copies at the visible text's width: five lines and the whole text.
    private func probe(_ text: String) -> some View {
        GeometryReader { box in
            ZStack(alignment: .topLeading) {
                synopsisText(text).lineLimit(5)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { limitedHeight = $0 }
                synopsisText(text)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
            }
            .frame(width: box.size.width, alignment: .topLeading)
            .hidden()
        }
        .accessibilityHidden(true)
    }
}

// MARK: - D3 Club presence

struct DetailClubPresence: View {
    let names: [String]
    let count: Int
    let onJump: () -> Void

    var body: some View {
        Button(action: onJump) {
            HStack(spacing: 10) {
                if !names.isEmpty { DetailAvatars(names: names) }
                Text(DetailPageCopy.clubPeople(count, german: KuroLocale.isGerman))
                    .font(.detailSF(11, relativeTo: .footnote))
                    .foregroundStyle(DetailInk.clubRow)
                Spacer()
                Image(systemName: "arrow.down")
                    .font(.detailSF(11, relativeTo: .footnote))
                    .foregroundStyle(DetailInk.clubRow)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(KuroLocale.text("Goes to Between us.", "Springt zu Unter uns."))
    }
}

// MARK: - D4 Seasons

struct DetailSeasonsSection: View {
    let numbered: [LadderSeason]
    let extras: [LadderSeason]
    let numbersAreReal: Bool
    let material: ArtworkMaterial
    let onOpen: (Int) -> Void

    @State private var showsExtras = false

    private var primaryRow: [LadderSeason] { numbered.isEmpty ? extras : numbered }
    private var collapsibleExtras: [LadderSeason] { numbered.isEmpty ? [] : extras }
    private var seasonCount: Int { numbered.filter { $0.number != nil }.count }

    var body: some View {
        let german = KuroLocale.isGerman
        VStack(alignment: .leading, spacing: 0) {
            DetailSectionHeading(title: KuroLocale.text("Seasons", "Staffeln"), size: 18, tracking: -0.7,
                                 note: showsNumbers ? DetailPageCopy.seasonsCount(seasonCount, german: german) : nil)
                .padding(.bottom, 12)
            seasonRow(primaryRow)
            Rectangle().fill(DetailInk.thread).frame(height: 1)
            if !collapsibleExtras.isEmpty {
                KuroFoldButton(
                    isExpanded: $showsExtras,
                    expandLabel: german ? "OVAs & Nebengeschichten (\(collapsibleExtras.count))" : "OVAs & side stories (\(collapsibleExtras.count))",
                    collapseLabel: german ? "OVAs ausblenden" : "Hide OVAs & side stories"
                )
                if showsExtras {
                    seasonRow(collapsibleExtras)
                        .padding(.bottom, 8)
                }
            }
        }
        .padding(.bottom, 0)
    }

    private func seasonRow(_ entries: [LadderSeason]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(entries) { season in
                    VStack(spacing: 0) {
                        tile(season)
                            .containerRelativeFrame(.horizontal, count: entries.count > 2 ? 5 : 2, span: entries.count > 2 ? 2 : 1, spacing: 8)
                        ZStack(alignment: .bottom) {
                            if season.isCurrent {
                                Rectangle().fill(DetailInk.threadStem).frame(width: 1, height: 18)
                                Circle().fill(material.base.color).frame(width: 6, height: 6)
                                    .overlay(Circle().strokeBorder(Color(hex: "F1F3EF"), lineWidth: 3).frame(width: 12, height: 12))
                                    .offset(y: 3)
                            }
                        }
                        .frame(height: 18)
                    }
                }
            }
            .padding(.top, 2)
            .padding(.horizontal, 1)
        }
        .scrollClipDisabled()
        .zIndex(1)
    }

    /// Numbers only for a proven chain with more than one numbered season: a lone TV entry beside a
    /// film is never labelled "1" (no invented "Season 1").
    private var showsNumbers: Bool { numbersAreReal && seasonCount > 1 }

    private func label(_ season: LadderSeason) -> String {
        if let number = season.number, showsNumbers { return "\(number)" }
        if let part = season.partLabel { return KuroLocale.isGerman ? part.replacingOccurrences(of: "Part", with: "Teil") : part }
        return DetailPageCopy.formatWord(season.entry.format, german: KuroLocale.isGerman)
    }

    private func tile(_ season: LadderSeason) -> some View {
        let current = season.isCurrent
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let text = label(season)
        let isNumber = Int(text) != nil
        return Button {
            guard !current else { return }
            KuroAccessibility.impactHaptic(.light)
            onOpen(season.entry.mediaId)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(text)
                    .font(.detailSF(isNumber ? 33 : 15, isNumber ? .light : .medium, relativeTo: .title1))
                    .tracking(isNumber ? -2 : -0.3)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if !isNumber {
                    Text(season.entry.title)
                        .font(.detailSF(9, relativeTo: .caption2))
                        .lineLimit(2)
                        .padding(.top, 3)
                }
                Spacer(minLength: 4)
                if current {
                    Text(KuroLocale.text("Current", "Aktuell"))
                        .font(.detailSF(8, .medium, relativeTo: .caption2))
                        .tracking(0.1)
                        .frame(maxWidth: .infinity)
                } else {
                    // The tile's ::after foot dash, as rendered in `ref-detail-anime-390.png`: 12 × 1 and
                    // composited to about `#d2d6d4` (tile ink at 40 % inside the tile's 0.72 opacity).
                    DetailSnappedRule(width: 12, color: DetailInk.tileInk.opacity(0.4))
                }
            }
            .foregroundStyle(current ? Color.white : DetailInk.tileInk)
            .padding(.top, 11)
            .padding(.horizontal, 12)
            .padding(.bottom, 9)
            .frame(maxWidth: .infinity, minHeight: 87, alignment: .topLeading)
            .background {
                ZStack(alignment: .topTrailing) {
                    if current {
                        LinearGradient(colors: [material.base.color, material.deep.color], startPoint: .topLeading, endPoint: .bottomTrailing)
                    } else {
                        LinearGradient(colors: [Color.white, DetailInk.tileFillBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                    DetailStripes(ink: current ? Color.white.opacity(0x06 / 255.0) : Color(hex: "232C24", opacity: 0x05 / 255.0))
                        // The ruling gathers toward the foot, as the prototype's light tiles read.
                        .mask(LinearGradient(colors: [Color.black.opacity(current ? 1 : 0.35), .black],
                                             startPoint: .top, endPoint: .bottom))
                    if current {
                        // The bookmark ribbon (::after 7×18 in `base`) with a V cut at its foot.
                        DetailRibbon().fill(material.base.color).frame(width: 7, height: 18).padding(.trailing, 12)
                    }
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(current ? material.base.color : DetailInk.tileBorder, lineWidth: 1))
            .overlay {
                // The current tile's inset ring (`#718478 0 0 0 1px inset`), just inside its border.
                if current { shape.inset(by: 1).strokeBorder(Color(hex: "718478"), lineWidth: 1) }
            }
            .shadow(color: current ? Color(hex: "273B30", opacity: 0x10 / 255.0) : Color(hex: "202923", opacity: 0x05 / 255.0),
                    radius: current ? 3.5 : 1, x: 0, y: current ? 3 : 2)
            .opacity(current ? 1 : 0.72)
            .contentShape(shape)
        }
        .buttonStyle(KuroPressStyle())
        .accessibilityLabel(season.number.map { showsNumbers ? KuroLocale.text("Season \($0), \(season.entry.title)", "Staffel \($0), \(season.entry.title)") : season.entry.title }
                            ?? season.entry.title)
        .accessibilityValue(current ? KuroLocale.text("Current", "Aktuell") : "")
        .accessibilityHint(current ? "" : KuroLocale.text("Opens this entry without changing your progress",
                                                           "Öffnet diesen Eintrag, ohne deinen Fortschritt zu ändern"))
    }
}

/// A 1 pt rule moved onto a whole point, so it draws as one crisp row instead of two half-tone rows
/// when its line falls on a half point (the season tiles sit on one). Whole points are pixel-aligned
/// at every screen scale; the offset does not change layout, so the reader never loops.
struct DetailSnappedRule: View {
    let width: CGFloat
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            let y = proxy.frame(in: .global).minY
            Rectangle().fill(color)
                .frame(width: width, height: 1)
                .offset(y: y.rounded() - y)
        }
        .frame(width: width, height: 1)
        .accessibilityHidden(true)
    }
}

/// A ribbon with a V notch cut into its foot.
struct DetailRibbon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.width * 0.55))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// The prototype tiles' faint vertical ruling (1 pt every 6 pt).
struct DetailStripes: View {
    let ink: Color
    var body: some View {
        Canvas { context, size in
            var x: CGFloat = 5
            while x < size.width {
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(ink))
                x += 6
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - D5 Progress

struct DetailProgressCard: View {
    let label: String
    let caption: String?
    let progress: Int
    let total: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(label)
                        .font(.detailSF(10, .medium, relativeTo: .footnote))
                        .foregroundStyle(DetailInk.progressLabel)
                    if let caption {
                        Text(caption)
                            .font(.detailSF(9, relativeTo: .caption2))
                            .foregroundStyle(DetailInk.progressCaption)
                    }
                }
                Spacer(minLength: 8)
                HStack(alignment: .lastTextBaseline, spacing: 3) {
                    Text(KuroLocale.text("Ep.", "Folge"))
                        .font(.detailSF(10, relativeTo: .footnote))
                        .foregroundStyle(Color.kuroMuted)
                    Text("\(progress)")
                        .font(.detailSF(21, .medium, relativeTo: .title2))
                        .monospacedDigit()
                        .foregroundStyle(Color.kuroInk)
                        .kuroCountRoll(value: progress)
                    if let total {
                        Text("/ \(total)")
                            .font(.detailSF(11, relativeTo: .footnote))
                            .foregroundStyle(Color.kuroMuted.opacity(0.8))
                    }
                }
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(SeriesCopy.position(isManga: false, label: "\(progress)", total: total))
            }
            .padding(.bottom, 12)
            // The prototype row's bottom border (`#344a3914`); its scrub track measures 0 × 1, so no
            // trace is drawn (the count carries the position).
            Rectangle().fill(DetailInk.rowRule).frame(height: 1)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - D6 Episodes
// `AnimeUnitsSection` (the episode timeline) lives in Views/DetailPages/Detail/DetailEpisodeTimeline.swift.

/// The detail's Up next key (prototype `.unit-complete`): 44 × 44, radius 12, `base → deep`, white +.
struct DetailUpNextKey: View {
    let material: ArtworkMaterial
    let pending: Bool
    let confirmTrigger: Int
    let accessibilityText: String
    /// 12 on anime; the manga key is 11 (prototype `.unit-complete`).
    var radius: CGFloat = 12
    let action: () -> Void

    var body: some View {
        Button {
            guard !pending else { return }
            KuroAccessibility.selectionHaptic()
            action()
        } label: {
            ZStack {
                Image(systemName: "plus")
                    .font(.kuroCustom(15, weight: .regular, relativeTo: .body, maxSize: 22))
                    .opacity(pending ? 0.4 : 1)
                    .kuroRestore(trigger: confirmTrigger)
                Image(systemName: "checkmark")
                    .font(.kuroCustom(15, weight: .regular, relativeTo: .body, maxSize: 22))
                    .kuroConfirmStamp(trigger: confirmTrigger)
            }
            .foregroundStyle(Color.white)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(DetailUpNextKeyStyle(material: material, trigger: confirmTrigger, radius: radius))
        .accessibilityLabel(accessibilityText)
        .accessibilityValue(pending ? KuroLocale.text("Saving", "Wird gespeichert") : "")
    }
}

private struct DetailUpNextKeyStyle: ButtonStyle {
    let material: ArtworkMaterial
    let trigger: Int
    var radius: CGFloat = 12

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let gradient = LinearGradient(colors: [material.base.color, material.deep.color], startPoint: .top, endPoint: .bottom)
        return configuration.label
            .background {
                shape
                    .fill(gradient.shadow(.inner(color: pressed ? Color(hex: "14261B", opacity: 0x25 / 255.0) : Color.white.opacity(0x36 / 255.0),
                                                 radius: pressed ? 1.5 : 0, x: 0, y: pressed ? 2 : 1)))
                    .overlay(shape.strokeBorder(material.base.color, lineWidth: 1))
                    .shadow(color: pressed ? .clear : Color(hex: "23392A", opacity: 0x16 / 255.0), radius: 1, x: 0, y: 2)
                    .kuroPressSettle(trigger: trigger)
            }
            .scaleEffect(pressed ? 0.96 : 1)
            .offset(y: pressed ? 1 : 0)
            .kuroAnimation(KuroMotion.contact, value: pressed)
    }
}

// MARK: - D7 The original story

struct DetailSourceCard: View {
    let item: MediaLadderItem
    let coverage: SeriesDetailBundle.Coverage?
    let seasonNumber: Int?
    /// "Where this season meets the manga" open or closed (F3, `DetailFold.coverage`).
    @Binding var showsCoverage: Bool
    var currentMangaProgress: Int? = nil
    var onBookmarkChapter: ((Int) -> Void)? = nil
    /// F2: the page scrolls the card back into view after the guide folds, when needed.
    var onCollapse: () -> Void = {}
    let onOpen: () -> Void

    private var mapped: SeriesDetailBundle.Coverage? {
        guard let coverage, coverage.mappingState == "exact" || coverage.mappingState == "partial" else { return nil }
        return coverage
    }

    static func parsedChapterNumber(from label: String?) -> Int? {
        guard let label else { return nil }
        let pattern = #"(?:Ch(?:ap(?:ter)?)?\.?|Kap(?:itel)?\.?)\s*(\d+)"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
            let range = NSRange(label.startIndex..<label.endIndex, in: label)
            if let match = regex.firstMatch(in: label, range: range),
               let capRange = Range(match.range(at: 1), in: label),
               let value = Int(label[capRange]), value > 0 {
                return value
            }
        }
        return nil
    }

    private var continueChapter: Int? {
        if let next = Self.parsedChapterNumber(from: mapped?.readNext) { return next }
        if let ends = Self.parsedChapterNumber(from: mapped?.endsAt) { return ends + 1 }
        return nil
    }

    var body: some View {
        let german = KuroLocale.isGerman
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 18) {
                book
                VStack(alignment: .leading, spacing: 0) {
                    DetailEyebrow(text: KuroLocale.text("The original story", "Die Vorlage"), size: 7)
                    Text(item.title)
                        .font(.detailSF(17, .semibold, relativeTo: .title3))
                        .tracking(-0.4)
                        .foregroundStyle(Color.kuroInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .detailLineHeight(23.8, size: 17, relativeTo: .title3)
                        .padding(.top, 6)
                        .padding(.bottom, 2)
                    if let author = item.sourceAuthorName?.detailNonEmpty {
                        Text(author)
                            .font(.detailSF(10, relativeTo: .footnote))
                            .foregroundStyle(DetailInk.author)
                            .detailLineHeight(14, size: 10, relativeTo: .footnote)
                    }
                    Button(action: onOpen) {
                        HStack(spacing: 16) {
                            Text(DetailPageCopy.sourceExplore(format: item.format, german: german))
                                .font(.detailSF(11, relativeTo: .footnote))
                            Image(systemName: "arrow.right")
                                .font(.detailSF(13, .light, relativeTo: .body))
                        }
                        .foregroundStyle(Color.kuroInk)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if mapped != nil, let seasonNumber {
                        Text(german ? "Staffel \(seasonNumber) → Manga" : "Season \(seasonNumber) → manga")
                            .font(.detailSF(8, relativeTo: .caption2))
                            .foregroundStyle(DetailInk.note)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 19)
            .padding(.trailing, 8)
            .overlay(alignment: .top) { Rectangle().fill(DetailInk.sourceRule).frame(height: 1) }
            .overlay(alignment: .bottom) { Rectangle().fill(DetailInk.sourceRule).frame(height: 1) }

            if let mapped {
                let guideTitle = KuroLocale.text("Where this season meets the manga", "Wo diese Staffel im Manga steht")
                KuroFoldButton(isExpanded: $showsCoverage, expandLabel: guideTitle, collapseLabel: guideTitle,
                               onCollapse: onCollapse) { title, open in
                    HStack {
                        Text(title)
                            .font(.detailSF(11, relativeTo: .footnote))
                        Spacer()
                        Text(open ? "−" : "+").font(.detailSF(17, .light, relativeTo: .body))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(Color.kuroInk)
                    .frame(minHeight: 48)
                }
                .padding(.horizontal, 4)
                if showsCoverage {
                    VStack(alignment: .leading, spacing: 6) {
                        if let starts = mapped.startsAt { coverageLine(KuroLocale.text("Starts at", "Beginnt bei"), starts) }
                        if let ends = mapped.endsAt { coverageLine(KuroLocale.text("Ends at", "Endet bei"), ends) }
                        if let next = mapped.readNext { coverageLine(KuroLocale.text("Read next", "Weiterlesen ab"), next) }
                        if mapped.mappingState == "partial" {
                            Text(KuroLocale.text("Some chapters differ from the anime.", "Einige Kapitel weichen vom Anime ab."))
                                .font(.detailSF(10, relativeTo: .footnote))
                                .foregroundStyle(DetailInk.author)
                        }
                        if let chapter = continueChapter,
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
                                .frame(minHeight: 36)
                                .background(Capsule(style: .continuous).fill(Color.kuroControlFill))
                                .overlay(Capsule(style: .continuous).strokeBorder(Color.kuroKeyRim, lineWidth: 1))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(KuroPressStyle())
                            .padding(.top, 4)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 12)
                }
                Rectangle().fill(DetailInk.sourceRule).frame(height: 1)
            }
        }
        .padding(.top, 27)
        .padding(.bottom, 0)
    }

    private func coverageLine(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.detailSF(11, relativeTo: .footnote)).foregroundStyle(DetailInk.creditRole)
            Spacer()
            Text(value).font(.detailSF(11, .medium, relativeTo: .footnote)).foregroundStyle(Color.kuroInk)
        }
    }

    /// The original work as a book: its real cover (the ladder's `coverImage`) on a page block with the
    /// prototype's offset page edges, or the paper branded tile when the ladder has no cover
    /// (details-songs §6.5, §5.2: no glyph placeholder).
    private var book: some View {
        let kind = DetailFacts.mangaFormatWord(item.format, german: KuroLocale.isGerman) ?? "Manga"
        let tile = KuroBrandedTile(kind: kind, title: item.title, cornerRadius: 0)
        return ZStack {
            Rectangle().fill(Color(hex: "EDEEDF")).offset(x: 6, y: 2)
            Rectangle().fill(Color(hex: "C7CEBD")).offset(x: 4, y: 1)
            Rectangle().fill(Color(hex: "F6F5E9")).offset(x: 3, y: 1)
            KuroMediaFrame(url: item.coverImage.flatMap(AnimeDetailPage.webURL), maxPixelSize: 240) {
                tile
            }
            .overlay(alignment: .topLeading) { DetailBookSpine().fill(DetailInk.bookSpine.opacity(0.55)) }
            .overlay(Rectangle().strokeBorder(DetailInk.bookBorder, lineWidth: 1))
        }
        .frame(width: 57, height: 77)
        .rotationEffect(.degrees(-4))
        .accessibilityHidden(true)
    }
}

/// The book's spine band: the part of a 100° gradient's first 5 pt that falls inside the page,
/// a wedge from the top-left corner (5.08 pt along the top edge, 28.8 pt down the left edge).
struct DetailBookSpine: Shape {
    func path(in rect: CGRect) -> Path {
        let angle = 100.0 * Double.pi / 180
        // CSS gradient direction (sin a, -cos a); the band holds points whose projection is ≤ 5.
        let dx = sin(angle), dy = -cos(angle)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + min(rect.width, 5 / dx), y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + min(rect.height, 5 / dy)))
        path.closeSubpath()
        return path
    }
}

// MARK: - D8 The sound of it.
// The song shelf lives in `Kuro/Views/DetailPages/Songs/DetailSongShelf.swift` (details-songs spec §8).

// MARK: - D9 The characters.
// `DetailCastRail` (one rail, voice chips, edge peek) lives in Views/DetailPages/Detail/DetailRails.swift.

// MARK: - D10 Behind the frames.

struct DetailCreditsList: View {
    let title: String
    let rows: [DetailCreditRow]
    /// Drawn under the rows (the manga page's "Read with the publisher").
    var footer: AnyView? = nil
    @Environment(\.kuroRoutes) private var routes

    /// A row with a target pushes its page inside the journey (staff, studio, author, or the ladder's
    /// original work as a title; navigation contract N9).
    private func open(_ target: DetailCreditRow.Target) {
        guard let page = DetailNavigation.creditPage(target) else { return }
        routes.openPage(page)
    }

    /// 40.4 pt as measured (padding 12/0, 11/15.4); the row's 44 pt target reaches 2 pt past each rule.
    private func creditLine(_ row: DetailCreditRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 15) {
            Text(row.role)
                .font(.detailSF(11, relativeTo: .footnote))
                .foregroundStyle(DetailInk.creditRole)
            Spacer(minLength: 8)
            Text(row.name)
                .font(.detailSF(11, .semibold, relativeTo: .footnote))
                .foregroundStyle(Color.kuroInk)
                .multilineTextAlignment(.trailing)
        }
        .detailLineHeight(15.4, size: 11, relativeTo: .footnote)
        .padding(.vertical, 12)
        .contentShape(Rectangle().inset(by: -2))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DetailSectionHeading(title: title).padding(.bottom, 13)
            ForEach(rows) { row in
                Group {
                    if row.isInteractive {
                        Button { open(row.target) } label: { creditLine(row) }
                            .buttonStyle(.plain)
                    } else {
                        creditLine(row)
                    }
                }
                .overlay(alignment: .bottom) { Rectangle().fill(DetailInk.creditRule).frame(height: 1) }
                .accessibilityElement(children: .combine)
            }
            if let footer { footer }
        }
        .padding(.top, 30)
    }
}

// MARK: - Story Themes Strip (Spoiler-Safe)

struct DetailThemesStrip: View {
    let split: CatalogStore.TitleTagSplit
    var bookish: Bool = false
    @State private var showSpoilers = false

    var body: some View {
        if !split.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if !split.safe.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(split.safe, id: \.self) { tag in
                            tagChip(tag, spoiler: false)
                        }
                    }
                }
                if !split.spoilers.isEmpty {
                    let count = split.spoilers.count
                    let closedTitle = KuroLocale.text(
                        "Show story tags (\(count))",
                        "Handlungs-Tags anzeigen (\(count))"
                    )
                    let openTitle = KuroLocale.text(
                        "Hide story tags",
                        "Handlungs-Tags ausblenden"
                    )
                    KuroFoldButton(isExpanded: $showSpoilers, expandLabel: closedTitle, collapseLabel: openTitle) { title, open in
                        HStack(spacing: 6) {
                            Image(systemName: open ? "eye.slash" : "eye")
                                .font(.detailSF(10, relativeTo: .footnote))
                            Text(title)
                                .font(.detailSF(10, .medium, relativeTo: .footnote))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(DetailInk.disclosure)
                        .frame(minHeight: 44)
                    }
                    if showSpoilers {
                        FlowLayout(spacing: 6) {
                            ForEach(split.spoilers, id: \.self) { tag in
                                tagChip(tag, spoiler: true)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
            }
            .padding(.top, 6)
            .padding(.bottom, bookish ? 12 : 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func tagChip(_ name: String, spoiler: Bool) -> some View {
        Text(name)
            .font(.detailSF(10, spoiler ? .regular : .medium, relativeTo: .footnote))
            .foregroundStyle(spoiler ? DetailInk.disclosure : Color.kuroInk)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule(style: .continuous).fill(spoiler ? Color.clear : Color.kuroControlFill))
            .overlay(
                Capsule(style: .continuous).strokeBorder(
                    Color.kuroKeyRim,
                    style: spoiler ? StrokeStyle(lineWidth: 1, dash: [3, 2]) : StrokeStyle(lineWidth: 1)
                )
            )
    }
}

// MARK: - Share

/// Presents the system share sheet for the page's Universal Link and rendered share card.
@MainActor
enum DetailShare {
    static func present(url: URL, subject: String, image: UIImage? = nil) {
        if let image {
            KuroShareCardRenderer.present(items: [image, url])
        } else {
            KuroShareCardRenderer.present(items: [url])
        }
    }
}

extension String {
    /// nil for an empty or whitespace-only string.
    var detailNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
