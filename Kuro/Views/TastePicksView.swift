import KuroCore
import KuroLibrary
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Taste page (prototype-fidelity pass, plan Task 8)
// The prototype's Taste page (`ref-taste-{busy,new}-{anime,manga}-390.png`, PROTOTYPE_SPEC.md §4
// "Taste" and §8.10): the medium words, "FOR YOUR TASTE" with "Another world." / "Another chapter.",
// one heading ("Your next story." / "Turn to something new.", or "A first favourite." for a new
// account), then story cards with a separate Plan key. Anime: the first title with a banner is the
// wide landscape card, the rest are portrait cards (art beside the copy). Manga: a two-column grid
// of framed covers. The page reads the launch's Discover bundle (one `discover_bundle` per launch,
// shared with Discover) and the because-you rail; every card is a real title. Each shown pick is then
// read from the catalogue (`TasteCardDetails`, `CatalogStore`'s cached detail read) for what its rail
// row lacks: the premise (bundle rows carry no synopsis) and, for anime, the banner of the landscape
// card (because-you rows carry none). A premise is shown only where the catalogue has a real synopsis.
// The page waits at most a second for those reads before it shows the cards; later reads fill in.
// The story cards (`TasteStoryList`) are shared with the new-account Home (`HomeNewAccount`).

struct TastePicksView: View {
    @Environment(DiscoveryStore.self) private var discovery
    @Environment(LibraryStore.self) private var library
    @Environment(NetworkMonitor.self) private var networkMonitor
    /// The picks' premise and banner (`TasteCardDetails`); nil in fixtures without one.
    @Environment(CatalogStore.self) private var catalog: CatalogStore?
    /// Personal taste feedback recording & Undo for "Seen it" / "Not for me" on recommendations.
    @Environment(TasteStore.self) private var taste: TasteStore?
    @Environment(LibraryActions.self) private var libraryActions: LibraryActions?
    @Environment(\.kuroRoutes) private var routes

    /// The selected medium, owned by the pager (`ContentView`) so its canvas and the header follow it.
    @Binding var medium: MediaKind
    var scrollToTopTick: Int = 0

    init(medium: Binding<MediaKind>, scrollToTopTick: Int = 0) {
        self._medium = medium
        self.scrollToTopTick = scrollToTopTick
    }
    @State private var animePicks: [TasteCard] = []
    @State private var mangaPicks: [TasteCard] = []
    @State private var isLoading = true
    /// Per medium: the last load could not settle that medium's picks and nothing is on screen.
    @State private var animeFailed = false
    @State private var mangaFailed = false
    /// "A first favourite." is decided once (`TastePageCopy.latchNewAccount`): a Plan on this page
    /// never swaps the heading under the user's finger. It is cleared when the Library leaves `.loaded`
    /// (sign-out, account switch) and when the page is mounted again (the pager keeps the current page
    /// and its neighbours mounted, so it holds while the user stays near Taste).
    @State private var startedAsNewAccount: Bool?
    /// The Plan keys' writes, their double-tap guard and the result toast with Undo.
    @State private var plans = TastePlanController()
    @State private var browseMode: TasteBrowseMode = .deck
    @State private var inlineDeck = TasteInlineDeckController()
    @State private var showLeanings = false
    @State private var feedScrollPosition = ScrollPosition(edge: .top)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.kuroIsCurrentPagerSection) private var isCurrentPagerSection

    private let cap = 8

    private var showsDeckStage: Bool {
        taste != nil && libraryActions?.accountSession.current != nil
    }

    var body: some View {
        let german = KuroLocale.isGerman
        GeometryReader { geo in
            let width = horizontalSizeClass == .regular
                ? min(geo.size.width, KuroReadableWidth.maxWidth)
                : geo.size.width
            if showsDeckStage && browseMode == .deck {
                pureDeckMode(width: width, german: german)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    TastePageContent(
                        medium: $medium,
                        state: state,
                        newAccount: startedAsNewAccount ?? false,
                        switchArt: switchArt,
                        width: width,
                        headerAccessory: showsDeckStage ? AnyView(
                            HStack(spacing: 6) {
                                Button {
                                    KuroAccessibility.selectionHaptic()
                                    showLeanings = true
                                } label: {
                                    Image(systemName: "sparkles")
                                        .font(.kuroCustom(11, weight: .medium, relativeTo: .caption2, maxSize: 18))
                                        .foregroundStyle(Color.kuroInk)
                                        .frame(width: 30, height: 30)
                                        .background(Color.kuroPaper, in: Circle())
                                        .overlay(Circle().strokeBorder(Color.kuroLine, lineWidth: 1))
                                        .frame(minWidth: 36, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(KuroPressStyle(pressedScale: 0.94))
                                .accessibilityLabel(TasteDeckCopy.leaningsButton(german: german))

                                TasteModeSwitch(mode: $browseMode, german: german)
                            }
                        ) : nil,
                        topStage: nil,
                        retry: { Task { await load() } },
                        onFeedback: { card, feedback in recordFeedback(feedback, card: card) }
                    )
                    .kuroReadableWidth()
                }
                .scrollPosition($feedScrollPosition)
                .scrollDisabled(false)
                .onChange(of: scrollToTopTick) { _, _ in
                    let animation = KuroMotion.playsMotionNow(reduceMotion: reduceMotion) ? KuroMotion.settle : nil
                    withAnimation(animation) { feedScrollPosition.scrollTo(edge: .top) }
                }
                .background(TastePageContent.canvas(for: medium).ignoresSafeArea())
            }
        }
        .tastePlanHost(plans, offerSlot: true, suppressBottomToast: showsDeckStage && browseMode == .deck)
        .task(id: "\(isCurrentPagerSection)|\(browseMode.rawValue)|\(medium.rawValue)|\(libraryActions?.accountSession.current?.userId ?? "anon")") {
            guard isCurrentPagerSection else { return }
            startedAsNewAccount = nil
            latchNewAccount()
            if showsDeckStage && browseMode == .deck {
                if let taste {
                    await inlineDeck.ensureLoaded(for: medium, taste: taste, accountId: libraryActions?.accountSession.current?.userId)
                }
            } else if animePicks.isEmpty || mangaPicks.isEmpty {
                await load()
            }
        }
        .onChange(of: library.loadState) { _, state in
            // Leaving `.loaded` (sign-out, account switch, reload) ends the latch and the toast.
            if state != .loaded {
                startedAsNewAccount = nil
                plans.dismiss()
                inlineDeck.resetIfAccountChanged(libraryActions?.accountSession.current?.userId)
            } else if let taste, showsDeckStage, isCurrentPagerSection, browseMode == .deck {
                Task { await inlineDeck.ensureLoaded(for: medium, taste: taste, accountId: libraryActions?.accountSession.current?.userId) }
            }
            latchNewAccount()
        }
        .onChange(of: networkMonitor.reconnectionGeneration) { _, _ in
            guard networkMonitor.isConnected else { return }
            if isCurrentPagerSection && (!showsDeckStage || browseMode == .feed) && (animeFailed || mangaFailed) {
                Task { await load() }
            }
            if let taste, showsDeckStage, isCurrentPagerSection, browseMode == .deck, inlineDeck.loadFailed {
                Task { await inlineDeck.refresh(for: medium, taste: taste, force: true) }
            }
        }
        .sheet(isPresented: $showLeanings) {
            if let taste {
                TasteLeaningsSheet(latestSignalAt: inlineDeck.lastSignalAt)
                    .environment(taste)
                    .kuroLeavesJourney()
            }
        }
        .kuroNavigationLayer("taste.leanings", isPresented: $showLeanings)
    }

    @ViewBuilder
    private func pureDeckMode(width: CGFloat, german: Bool) -> some View {
        let metrics = TasteMetrics(pageWidth: width)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                KuroMediumSwitch(selection: $medium, size: .compact)
                Spacer(minLength: 6)
                TasteModeSwitch(mode: $browseMode, german: german)
            }
            .padding(.horizontal, metrics.openingGutter)
            .padding(.top, 8)

            TasteSwipeDeckStage(
                medium: medium,
                controller: inlineDeck,
                plans: plans,
                german: german,
                onPass: { card in
                    guard let taste else { return }
                    inlineDeck.pass(card, taste: taste)
                },
                onSkip: { card in
                    guard let taste else { return }
                    inlineDeck.skip(card, taste: taste)
                },
                onTrack: { card, status in
                    guard let taste, let libraryActions else { return }
                    inlineDeck.track(card, to: status, library: library, actions: libraryActions, taste: taste, plans: plans, german: german)
                },
                onUndo: {
                    guard let taste, let libraryActions else { return }
                    inlineDeck.undo(actions: libraryActions, taste: taste)
                },
                onRefresh: {
                    guard let taste else { return }
                    Task { await inlineDeck.refresh(for: medium, taste: taste, force: true) }
                },
                onOpen: { card in
                    let kind: MediaKind = card.mediaType.uppercased() == "MANGA" ? .manga : .anime
                    routes.openMedia(MediaRoute(kind: kind, id: card.mediaId))
                },
                onOpenLeanings: {
                    showLeanings = true
                }
            )
            .padding(.horizontal, metrics.paperGutter)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: width, alignment: .topLeading)
        .kuroReadableWidth()
        .frame(maxHeight: .infinity, alignment: .top)
        .background(TastePageContent.canvas(for: medium).ignoresSafeArea())
    }

    private func recordFeedback(_ feedback: DiscoverFeedback, card: TasteCard) {
        let currentMedium = card.media.kind
        let german = KuroLocale.isGerman
        let removedIndex: Int?
        switch currentMedium {
        case .anime:
            removedIndex = animePicks.firstIndex { $0.id == card.id }
            if let idx = removedIndex { animePicks.remove(at: idx) }
        case .manga:
            removedIndex = mangaPicks.firstIndex { $0.id == card.id }
            if let idx = removedIndex { mangaPicks.remove(at: idx) }
        }
        let receipt = taste?.recordDiscoverFeedback(feedback, for: card.key)
        let message: String = switch feedback {
        case .seenIt:
            card.media.kind == .manga
                ? (german ? "Als gelesen markiert." : "Marked as read.")
                : (german ? "Als gesehen markiert." : "Marked as seen.")
        case .notInterested:
            german ? "Aus Geschmack entfernt." : "Removed from Taste."
        }
        plans.showFeedbackToast(message) { [card, removedIndex, currentMedium, receipt] in
            if let idx = removedIndex {
                switch currentMedium {
                case .anime:
                    if !animePicks.contains(where: { $0.id == card.id }) {
                        animePicks.insert(card, at: min(idx, animePicks.count))
                    }
                case .manga:
                    if !mangaPicks.contains(where: { $0.id == card.id }) {
                        mangaPicks.insert(card, at: min(idx, mangaPicks.count))
                    }
                }
            }
            if let receipt {
                _ = taste?.undoDiscoverFeedback(receipt)
            }
        }
    }

    private func latchNewAccount() {
        startedAsNewAccount = TastePageCopy.latchNewAccount(current: startedAsNewAccount,
                                                            loaded: library.loadState == .loaded,
                                                            entryCount: library.allEntries.count)
    }

    private var picks: [TasteCard] { medium == .anime ? animePicks : mangaPicks }
    private var failed: Bool { medium == .anime ? animeFailed : mangaFailed }

    private var state: TastePageContent.State {
        if isLoading { return .loading }
        if failed { return .unavailable(offline: !networkMonitor.isConnected) }
        if picks.isEmpty { return .empty }
        return .cards(Array(picks.prefix(TastePicksCopy.visibleCount(newAccount: startedAsNewAccount ?? false))))
    }

    /// The selected medium word shows the first pick's artwork clipped into its letters, as Home's
    /// does with its lead title (LANE_AMENDMENTS 7: Taste follows Home); the solid word until it is known.
    private var switchArt: String? {
        picks.first?.media.imageURL
    }

    private func load() async {
        isLoading = animePicks.isEmpty && mangaPicks.isEmpty
        animeFailed = false
        mangaFailed = false
        async let deltaTask = discovery.fetchPersonalDelta(animeLimit: 12, mangaLimit: 12, becauseLimit: 8)
        async let bundle = discovery.ensureDiscoverBundle()
        let delta = await deltaTask
        let fetched = await bundle
        defer { isLoading = false }
        if let delta {
            applyDelta(delta, bundle: fetched)
        } else {
            let becauseRows = await discovery.fetchBecauseYouRail(limit: 8)
            apply(because: becauseRows, bundle: fetched)
        }
        let needsHydration = animePicks.contains { $0.premise == nil || $0.bannerURL == nil }
            || mangaPicks.contains { $0.premise == nil }
        if needsHydration {
            await completePicks()
        }
    }

    private func applyDelta(_ delta: DiscoverPersonalDelta, bundle: DiscoverBundle?) {
        let german = KuroLocale.isGerman
        let animePersonal = open(delta.becauseYou.filter { $0.mediaType.uppercased() != "MANGA" }.map(TasteCard.init(deltaBecause:)))
        let mangaPersonal = open(delta.becauseYou.filter { $0.mediaType.uppercased() == "MANGA" }.map(TasteCard.init(deltaBecause:)))
        let animeUnseen = open(delta.animeNewToYou.map(TasteCard.init(deltaAnime:)))
        let mangaUnseen = open(delta.mangaNewToYou.map(TasteCard.init(deltaManga:)))

        let animeChoice = TastePicksCopy.choose(
            personal: animePersonal,
            unseen: animeUnseen.isEmpty ? open((bundle?.anime.newToYou ?? []).map(TasteCard.init(anime:))) : animeUnseen,
            start: open((bundle?.anime.essentials ?? []).map(TasteCard.init(anime:))),
            cap: cap, german: german
        )
        let mangaChoice = TastePicksCopy.choose(
            personal: mangaPersonal,
            unseen: mangaUnseen.isEmpty ? open((bundle?.manga.newToYou ?? []).map(TasteCard.init(manga:))) : mangaUnseen,
            start: open((bundle?.manga.essentials ?? []).map(TasteCard.init(manga:))),
            cap: cap, german: german
        )
        let bundleLoaded = bundle != nil
        if TastePicksCopy.isSettled(
            personal: animePersonal.count, bundleLoaded: bundleLoaded || !animeChoice.items.isEmpty, chosen: animeChoice.items.count
        ) {
            animePicks = animeChoice.items
        } else {
            animeFailed = animePicks.isEmpty
        }
        if TastePicksCopy.isSettled(
            personal: mangaPersonal.count, bundleLoaded: bundleLoaded || !mangaChoice.items.isEmpty, chosen: mangaChoice.items.count
        ) {
            mangaPicks = mangaChoice.items
        } else {
            mangaFailed = mangaPicks.isEmpty
        }
    }

    /// The catalogue's premises and the landscape banner (`TasteCardDetails`). The medium on screen
    /// waits up to `TasteCardDetails.waitLimit` so its cards usually show complete (no reflow); a slow
    /// read never holds the page on its skeleton, and whatever lands later fills in. The other medium
    /// fills in whenever its reads land.
    private func completePicks() async {
        let anime = animePicks, manga = mangaPicks
        let animeTask = Task { await TasteCardDetails.hydrate(anime, catalog: catalog) }
        let mangaTask = Task { await TasteCardDetails.hydrate(manga, catalog: catalog) }
        let visible = medium == .anime ? animeTask : mangaTask
        if await TasteCardDetails.finishes(visible, within: TasteCardDetails.waitLimit) {
            fill(await visible.value, medium: medium)
        }
        Task { fill(await animeTask.value, medium: .anime) }
        Task { fill(await mangaTask.value, medium: .manga) }
    }

    /// Completed cards replace the shown ones only while they are still the same picks.
    private func fill(_ cards: [TasteCard], medium: MediaKind) {
        switch medium {
        case .anime: if cards.map(\.id) == animePicks.map(\.id) { animePicks = cards }
        case .manga: if cards.map(\.id) == mangaPicks.map(\.id) { mangaPicks = cards }
        }
    }

    /// Writes each medium's choice only when the reads it depends on loaded (rulebook §9: a failed
    /// read never shows as the empty state). An unsettled medium keeps the picks already on screen
    /// and reports a failure only when it has none.
    private func apply(because: [BecauseYouCard]?, bundle: DiscoverBundle?) {
        let german = KuroLocale.isGerman
        let rows = because ?? []
        // The because-you rows carry no banner; a title the launch's bundle also holds lends its banner
        // to the landscape card (no extra read).
        let banners = TasteBanners.map(bundle)
        let animePersonal = open(rows.filter { $0.mediaType.uppercased() != "MANGA" }
            .map { TasteCard(because: $0).withBanner(banners[$0.mediaId]) })
        let mangaPersonal = open(rows.filter { $0.mediaType.uppercased() == "MANGA" }.map(TasteCard.init(because:)))
        let animeChoice = TastePicksCopy.choose(
            personal: animePersonal,
            unseen: open((bundle?.anime.newToYou ?? []).map(TasteCard.init(anime:))),
            start: open((bundle?.anime.essentials ?? []).map(TasteCard.init(anime:))),
            cap: cap, german: german
        )
        let mangaChoice = TastePicksCopy.choose(
            personal: mangaPersonal,
            unseen: open((bundle?.manga.newToYou ?? []).map(TasteCard.init(manga:))),
            start: open((bundle?.manga.essentials ?? []).map(TasteCard.init(manga:))),
            cap: cap, german: german
        )
        let personalLoaded = because != nil
        let bundleLoaded = bundle != nil

        if TastePicksCopy.isSettled(
            personal: personalLoaded ? animePersonal.count : nil, bundleLoaded: bundleLoaded, chosen: animeChoice.items.count
        ) {
            animePicks = animeChoice.items
        } else {
            animeFailed = animePicks.isEmpty
        }
        if TastePicksCopy.isSettled(
            personal: personalLoaded ? mangaPersonal.count : nil, bundleLoaded: bundleLoaded, chosen: mangaChoice.items.count
        ) {
            mangaPicks = mangaChoice.items
        } else {
            mangaFailed = mangaPicks.isEmpty
        }
    }

    /// Real titles not on the list or hidden on Taste/Discover yet, once each (`FirstFavouritePicks`).
    private func open(_ cards: [TasteCard]) -> [TasteCard] {
        let excluded = Set(cards.map(\.key).filter { library.isTracked($0) })
            .union(taste?.discoverHiddenKeys ?? [])
        return FirstFavouritePicks.pick(from: cards, max: Int.max, excluding: excluded)
    }
}

// MARK: - Page content (pure presentation; also the fixture renders)

/// The Taste page below the header: the opening block, then the state or the story cards, then the
/// page footer. Everything it shows comes in as values.
struct TastePageContent: View {
    enum State {
        case loading
        case unavailable(offline: Bool)
        case empty
        case cards([TasteCard])
    }

    @Binding var medium: MediaKind
    let state: State
    let newAccount: Bool
    /// The artwork the selected medium word shows (the first pick's), nil for the solid word.
    var switchArt: String?
    let width: CGFloat
    var headerAccessory: AnyView? = nil
    var topStage: AnyView? = nil
    var retry: () -> Void = {}
    var onFeedback: ((TasteCard, DiscoverFeedback) -> Void)? = { _, _ in }

    /// The page canvas: the warm Home canvas for anime, the manga Home canvas for manga
    /// (`ref-taste-*-manga-390.png`; amendment 8, "Taste follows its reference").
    static func canvas(for medium: MediaKind) -> Color {
        medium == .manga ? Color.kuroCanvasHomeManga : Color.kuroCanvasHome
    }

    @Environment(\.tasteGerman) private var germanOverride

    private var metrics: TasteMetrics { TasteMetrics(pageWidth: width) }
    private var german: Bool { germanOverride ?? KuroLocale.isGerman }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            TasteOpening(medium: $medium, artURL: switchArt, metrics: metrics,
                         kicker: TastePageCopy.kicker(german: german),
                         headline: TastePageCopy.opening(medium: medium, german: german))

            if let headerAccessory {
                headerAccessory
                    .padding(.horizontal, metrics.openingGutter)
                    .padding(.bottom, 12)
            }

            if let topStage {
                topStage
                    .padding(.horizontal, metrics.paperGutter)
                    .padding(.bottom, 18)
            }

            Group {
                switch state {
                case .loading:
                    TasteStorySkeleton(medium: medium, metrics: metrics)
                        .padding(.top, metrics.headingTopAfterOpening)
                case .unavailable(let offline):
                    KuroStateView(offline ? .offline(hasCachedContent: false) : .failed(hasCachedContent: false),
                                  layout: .inline, retry: retry)
                case .empty:
                    KuroEmptyView(headline: TastePicksCopy.emptyTitle(german: german),
                                  message: TastePicksCopy.emptyMessage(german: german))
                case .cards(let cards):
                    VStack(alignment: .leading, spacing: 0) {
                        TasteSectionHeading(
                            title: TastePageCopy.heading(medium: medium, newAccount: newAccount, german: german),
                            medium: medium, metrics: metrics, top: metrics.headingTopAfterOpening
                        )
                        TasteStoryList(cards: cards, medium: medium, metrics: metrics,
                                       onFeedback: newAccount ? nil : onFeedback)
                    }
                }
            }
            .padding(.horizontal, metrics.paperGutter)
            .padding(.bottom, 24)

            TasteFooter()
        }
        .frame(width: width, alignment: .leading)
    }
}

// MARK: - Copy (pure)

/// The Taste page's words, EN/DE (PROTOTYPE_SPEC.md §7.1).
nonisolated enum TastePageCopy {
    static func kicker(german: Bool) -> String {
        german ? "FÜR DEINEN GESCHMACK" : "FOR YOUR TASTE"
    }

    static func opening(medium: MediaKind, german: Bool) -> String {
        switch medium {
        case .anime: return german ? "Eine andere Welt." : "Another world."
        case .manga: return german ? "Ein anderes Kapitel." : "Another chapter."
        }
    }

    /// The section heading. "A first favourite." only for an account whose Library has answered and
    /// holds nothing; while the Library is unknown the ordinary heading stands.
    static func heading(medium: MediaKind, newAccount: Bool, german: Bool) -> String {
        if newAccount { return firstFavourite(german: german) }
        switch medium {
        case .anime: return german ? "Deine nächste Geschichte." : "Your next story."
        case .manga: return german ? "Zeit für etwas Neues." : "Turn to something new."
        }
    }

    static func firstFavourite(german: Bool) -> String {
        german ? "Ein erster Favorit." : "A first favourite."
    }

    /// A new account: the Library loaded and holds no title.
    static func isNewAccount(loaded: Bool, entryCount: Int) -> Bool {
        loaded && entryCount == 0
    }

    /// The new-account decision, made once: nil until the Library has loaded, then fixed (a Plan on
    /// the page that adds the first title keeps "A first favourite."). The caller clears it when the
    /// Library leaves `.loaded` (sign-out, account switch) and on the next page visit.
    static func latchNewAccount(current: Bool?, loaded: Bool, entryCount: Int) -> Bool? {
        if let current { return current }
        guard loaded else { return nil }
        return isNewAccount(loaded: loaded, entryCount: entryCount)
    }

    /// The Plan key's words for a title in `status` (nil: not on the list).
    static func planLabel(medium: MediaKind, status: ListStatus?, german: Bool) -> String {
        switch status {
        case .planning?: return german ? "Geplant" : "Planned"  // the app's status word (Folio, Profile)
        case nil:
            if german { return "Vormerken" }
            return medium == .manga ? "Plan to read" : "Plan to watch"
        default: return german ? "Auf deiner Liste" : "On your list"
        }
    }

    static func becauseLine(seedTitle: String?, german: Bool) -> String? {
        guard let cleaned = seedTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !cleaned.isEmpty,
              !TasteCard.isPlaceholderText(cleaned) else { return nil }
        return german ? "Weil dir \(cleaned) gefiel" : "Because you liked \(cleaned)"
    }

    /// The kind kicker over a story card's title ("FILM · ROMANCE", "MANGA · HISTORICAL"): the
    /// title's format and first genre, both real; nil when neither is known.
    static func kind(format: String?, genres: [String]?, german: Bool) -> String? {
        var parts: [String] = []
        if let format = format?.trimmingCharacters(in: .whitespaces), !format.isEmpty {
            parts.append(format.uppercased() == "MOVIE" ? "Film" : DiscoverFrameCopy.formatName(format, german: german))
        }
        if let genre = genres?.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            parts.append(genreName(genre, german: german))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ").uppercased()
    }

    /// AniList genres in reading form (the same words Browse uses).
    static func genreName(_ genre: String, german: Bool) -> String {
        guard german else { return genre }
        switch genre {
        case "Adventure": return "Abenteuer"
        case "Comedy": return "Komödie"
        case "Historical": return "Historisch"
        case "Music": return "Musik"
        case "Psychological": return "Psychologisch"
        case "Romance": return "Romantik"
        case "Slice of Life": return "Alltag"
        case "Sports": return "Sport"
        case "Supernatural": return "Übernatürlich"
        default: return genre
        }
    }
}

/// Which set the page shows, EN/DE. (Kept from the first Taste page: the choice and its settle rule.)
nonisolated enum TastePicksCopy {
    enum Source: Equatable {
        case personal, unseen, start, none
    }

    static func source(personal: Int, unseen: Int, start: Int) -> Source {
        if personal >= 2 { return .personal }
        if unseen > 0 { return .unseen }
        if start > 0 { return .start }
        return .none
    }

    static func note(_ source: Source, german: Bool) -> String {
        switch source {
        case .personal: return german ? "Nah an dem, was du magst." : "Close to what you already like."
        case .unseen: return german ? "Ein paar, die du noch nicht kennst." : "A few you have not really looked at."
        case .start: return german ? "Ein kurzer Anfang, bis Kuro dich besser kennt." : "A short start, until there is more to go on."
        case .none: return emptyTitle(german: german)
        }
    }

    static func emptyTitle(german: Bool) -> String {
        german ? "Gerade nichts Neues für dich." : "Nothing new to put in front of you right now."
    }

    static func emptyMessage(german: Bool) -> String {
        german ? "Speichere ein paar Titel, dann wird die Auswahl persönlicher." : "Save a few titles and the picks get more personal."
    }

    /// Whether one medium's choice can be shown as it is. `personal` is the count of open personal
    /// rows (nil: the because-you read failed); `bundleLoaded` says the Discover bundle read
    /// succeeded; `chosen` is the size of the resulting choice. A choice is settled when it is the
    /// personal set (enough rows, whatever the bundle did), when both reads loaded (an empty choice
    /// is then a true empty state), or when the bundle loaded and gave picks. Anything else may be
    /// hiding a failure and must not render as empty.
    static func isSettled(personal: Int?, bundleLoaded: Bool, chosen: Int) -> Bool {
        if let personal, personal >= 2 { return true }
        guard bundleLoaded else { return false }
        return personal != nil || chosen > 0
    }

    /// How many cards the page shows: a new account sees the reference's two (anime one landscape and
    /// one portrait card, manga one row of two leaves, PROTOTYPE_SPEC.md §8.10); a busy account up to
    /// four.
    static func visibleCount(newAccount: Bool) -> Int {
        newAccount ? 2 : 4
    }

    static func choose<Item>(personal: [Item], unseen: [Item], start: [Item], cap: Int, german: Bool) -> (items: [Item], note: String) {
        let source = source(personal: personal.count, unseen: unseen.count, start: start.count)
        let items: [Item]
        switch source {
        case .personal: items = Array(personal.prefix(cap))
        case .unseen: items = Array(unseen.prefix(cap))
        case .start: items = Array(start.prefix(cap))
        case .none: items = []
        }
        return (items, note(source, german: german))
    }

    /// The first sentence of a synopsis, without markup (the story line under a new pick). Nil for
    /// an empty synopsis and for the catalogue's "no description" placeholder.
    static func storySentence(_ raw: String) -> String? {
        let plain = raw
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty, !TasteCard.isPlaceholderText(plain) else { return nil }
        if let end = plain.range(of: #"[.!?](\s|$)"#, options: .regularExpression) {
            return String(plain[..<end.upperBound]).trimmingCharacters(in: .whitespaces)
        }
        return plain
    }
}

// MARK: - Cards (pure)

/// One recommendation as a story card shows it: the title, its cover, a banner for the landscape
/// card (anime bundle rows only), and a premise only when the read carried a real synopsis.
struct TasteCard: Identifiable {
    let media: Media
    let bannerURL: String?
    let premise: String?
    let provenance: String?

    var id: String { media.stableKey }
    var key: MediaKey { media.libraryKey }

    init(media: Media, bannerURL: String? = nil, premise: String? = nil, provenance: String? = nil) {
        self.media = media
        let banner = bannerURL?.trimmingCharacters(in: .whitespaces)
        self.bannerURL = (banner?.isEmpty ?? true) ? nil : banner
        self.premise = premise.flatMap { TastePicksCopy.storySentence($0) }
        let reason = provenance?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.provenance = (reason.map { !$0.isEmpty && !Self.isPlaceholderText($0) } ?? false) ? reason : nil
    }

    /// A Discover bundle anime row. Its `displayDescription` is a placeholder, so there is no premise.
    init(anime card: AnimeCard) {
        self.init(media: Self.media(kind: .anime, id: card.id, title: card.title, imageURL: card.imageURL,
                                    year: card.year, episodes: card.episodes, chapters: nil, rating: card.rating,
                                    genres: card.genres, statusRaw: card.statusRaw, formatRaw: card.formatRaw,
                                    coverImageColor: card.coverImageColor),
                  bannerURL: card.bannerImage, premise: nil, provenance: nil)
    }

    /// A Discover bundle manga row (no premise, no banner).
    init(manga card: MangaCard) {
        self.init(media: Self.media(kind: .manga, id: card.id, title: card.title, imageURL: card.imageURL,
                                    year: card.year, episodes: nil, chapters: card.chapters, rating: card.rating,
                                    genres: card.genres, statusRaw: card.statusRaw, formatRaw: card.formatRaw,
                                    coverImageColor: card.coverImageColor),
                  bannerURL: nil, premise: nil, provenance: nil)
    }

    /// A because-you row: carries the synopsis, so its first sentence is the premise, plus `reasonTitle`.
    init(because card: BecauseYouCard) {
        self.init(media: card.toMedia(), bannerURL: nil, premise: card.synopsis, provenance: card.reasonTitle)
    }

    init(deltaAnime card: DiscoverPersonalDeltaAnimeCard) {
        let base = card.toAnimeCard()
        self.init(
            media: Self.media(
                kind: .anime, id: base.id, title: base.title, imageURL: base.imageURL,
                year: base.year, episodes: base.episodes, chapters: nil, rating: base.rating,
                genres: base.genres, statusRaw: base.statusRaw, formatRaw: base.formatRaw,
                coverImageColor: base.coverImageColor
            ),
            bannerURL: card.bannerImage ?? base.bannerImage,
            premise: card.synopsis,
            provenance: nil
        )
    }

    init(deltaManga card: DiscoverPersonalDeltaMangaCard) {
        let base = card.toMangaCard()
        self.init(
            media: Self.media(
                kind: .manga, id: base.id, title: base.title, imageURL: base.imageURL,
                year: base.year, episodes: nil, chapters: base.chapters, rating: base.rating,
                genres: base.genres, statusRaw: base.statusRaw, formatRaw: base.formatRaw,
                coverImageColor: base.coverImageColor
            ),
            bannerURL: card.bannerImage,
            premise: card.synopsis,
            provenance: nil
        )
    }

    init(deltaBecause card: DiscoverPersonalDeltaBecauseCard) {
        self.init(
            media: card.toBecauseYouCard().toMedia(),
            bannerURL: card.bannerImage,
            premise: card.synopsis,
            provenance: card.reasonTitle
        )
    }

    /// Any `MediaDisplayable` (Search results and other lightweight rows).
    init(displayable item: any MediaDisplayable) {
        if let media = item as? Media {
            self.init(media: media, bannerURL: nil, premise: nil, provenance: nil)
        } else if let anime = item as? AnimeCard {
            self.init(anime: anime)
        } else if let manga = item as? MangaCard {
            self.init(manga: manga)
        } else {
            self.init(
                media: Self.media(
                    kind: item.kind, id: item.id, title: item.title, imageURL: item.imageURL,
                    year: item.year, episodes: item.episodes, chapters: item.chapters, rating: item.rating,
                    genres: item.genres, statusRaw: item.statusRaw, formatRaw: item.formatRaw,
                    coverImageColor: item.coverImageColor
                ),
                bannerURL: nil,
                premise: nil,
                provenance: nil
            )
        }
    }

    /// The card with what a catalogue read adds: `banner` when it has none, and the first sentence of
    /// `synopsis` as the premise when it has none (never the catalogue's placeholder). Existing data
    /// always stays.
    func hydrated(banner: String?, synopsis: String?) -> TasteCard {
        TasteCard(media: media, bannerURL: bannerURL ?? banner,
                  premise: premise ?? synopsis.flatMap { TastePicksCopy.storySentence($0) },
                  provenance: provenance)
    }

    /// The same card with `banner` when it has none yet (the because-you rows carry no banner).
    func withBanner(_ banner: String?) -> TasteCard {
        guard bannerURL == nil, let banner else { return self }
        // `premise` is already one sentence; `storySentence` leaves it as it is.
        return TasteCard(media: media, bannerURL: banner, premise: premise, provenance: provenance)
    }

    /// The catalogue's stand-ins for a missing title or description (never shown as content).
    nonisolated static func isPlaceholderText(_ text: String) -> Bool {
        let plain = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return plain.isEmpty || plain == "unknown" || plain == "no description available" || plain == "no description available."
    }

    private static func media(kind: MediaKind, id: Int, title: String, imageURL: String?, year: String,
                              episodes: Int?, chapters: Int?, rating: Double?, genres: [String]?,
                              statusRaw: String?, formatRaw: String?, coverImageColor: String? = nil) -> Media {
        Media(id: id, kind: kind, title: title, imageURL: imageURL, year: year, displayDescription: "",
              episodes: episodes, chapters: chapters, rating: rating, genres: genres, statusRaw: statusRaw,
              formatRaw: formatRaw, popularityValue: nil, trendingValue: nil, createdAtValue: nil,
              coverImageColor: coverImageColor)
    }
}

/// The catalogue read that completes the shown picks (`CatalogStore.fetchAnimeById` / `fetchMangaById`,
/// cached in memory and on disk, so a revisit costs nothing and the detail page opens warm). A card
/// that already has its premise (and, for anime, its banner) is not read. A failed read keeps the
/// card as it is: no premise is ever invented.
@MainActor
enum TasteCardDetails {
    /// How long a page waits for the reads before it shows the cards as they are.
    static let waitLimit: Duration = .seconds(1)

    /// Whether `task` finishes within `limit`. Returns at the limit at the latest; the task itself keeps
    /// running either way (a task group would wait for it, since awaiting a task's value ignores
    /// cancellation).
    static func finishes<T>(_ task: Task<T, Never>, within limit: Duration) async -> Bool {
        let race = FirstAnswer()
        return await withCheckedContinuation { continuation in
            race.continuation = continuation
            let timer = Task { @MainActor in
                try? await Task.sleep(for: limit)
                race.answer(false)
            }
            Task { @MainActor in
                _ = await task.value
                timer.cancel()
                race.answer(true)
            }
        }
    }

    /// Resumes its continuation once, with the first answer.
    private final class FirstAnswer {
        var continuation: CheckedContinuation<Bool, Never>?
        func answer(_ value: Bool) {
            continuation?.resume(returning: value)
            continuation = nil
        }
    }

    static func hydrate(_ cards: [TasteCard], catalog: CatalogStore?) async -> [TasteCard] {
        guard let catalog, !cards.isEmpty else { return cards }
        return await withTaskGroup(of: (Int, TasteCard).self) { group in
            for (index, card) in cards.enumerated() {
                group.addTask { @MainActor in (index, await hydrate(card, catalog: catalog)) }
            }
            var filled = cards
            for await (index, card) in group { filled[index] = card }
            return filled
        }
    }

    private static func hydrate(_ card: TasteCard, catalog: CatalogStore) async -> TasteCard {
        switch card.media.kind {
        case .anime:
            guard card.premise == nil || card.bannerURL == nil else { return card }
            guard let anime = (try? await catalog.fetchAnimeById(card.media.id)) ?? nil else { return card }
            return card.hydrated(banner: anime.bannerImage,
                                 synopsis: anime.hasMeaningfulSynopsis ? anime.displayDescription : nil)
        case .manga:
            guard card.premise == nil else { return card }
            guard let manga = (try? await catalog.fetchMangaById(card.media.id)) ?? nil else { return card }
            return card.hydrated(banner: nil, synopsis: manga.hasMeaningfulSynopsis ? manga.displayDescription : nil)
        }
    }
}

/// Anime banners the launch's Discover bundle already holds, by AniList id, across every anime rail
/// (the first non-empty banner wins). Lets a because-you pick that the bundle also carries become the
/// landscape card without a second read; a title the bundle does not hold stays a portrait card.
nonisolated enum TasteBanners {
    static func map(_ bundle: DiscoverBundle?) -> [Int: String] {
        guard let rails = bundle?.anime else { return [:] }
        var result: [Int: String] = [:]
        for card in rails.essentials + rails.classics + rails.newToYou + rails.trending + rails.topRated
            + rails.newlyAdded + rails.airingToday + rails.currentSeason {
            guard result[card.id] == nil,
                  let banner = card.bannerImage?.trimmingCharacters(in: .whitespaces), !banner.isEmpty else { continue }
            result[card.id] = banner
        }
        return result
    }
}

/// The starter titles for a new account ("A first favourite.") and the Taste page's open set: only
/// cards that were actually loaded, each once, never one without a real title, never one already
/// on the list, at most `max`. An empty input gives an empty row (the row is then hidden).
nonisolated enum FirstFavouritePicks {
    static func pick(from cards: [TasteCard], max: Int, excluding tracked: Set<MediaKey> = []) -> [TasteCard] {
        guard max > 0 else { return [] }
        var seen: Set<String> = []
        var result: [TasteCard] = []
        for card in cards {
            guard !TasteCard.isPlaceholderText(card.media.title),
                  !tracked.contains(card.key),
                  seen.insert(card.id).inserted else { continue }
            result.append(card)
            if result.count >= max { break }
        }
        return result
    }
}

// MARK: - Plan key rule (pure) and write

/// What one tap on a story card's Plan key does: plan a title that is not on the list, take a bare
/// plan off again (planned, no progress, no notes, rating, verdict, repeat count or dates: nothing a
/// removal would lose), or open the list editor for anything else (another status, or a plan the user
/// has since added to; never removed from here).
nonisolated enum TastePlanAction: Equatable {
    case plan, unplan, edit

    static func action(for entry: LibraryEntry?) -> TastePlanAction {
        guard let entry else { return .plan }
        return isBarePlan(entry) ? .unplan : .edit
    }

    static func isBarePlan(_ entry: LibraryEntry) -> Bool {
        entry.status == .planning
            && entry.progress == 0
            && (entry.notes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && entry.rating == nil
            && entry.verdict == nil
            && entry.repeatCount == 0
            // Judged on the stored raw, not on `startedOn`: an unparseable imported raw has no parsed date
            // but is still something a removal would lose. A cached row (no metadata) stays bare.
            && (entry.sourceMetadata?.startedRaw?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && (entry.sourceMetadata?.finishedRaw?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}

/// The Plan key's result toast, EN/DE (PROTOTYPE_SPEC.md §3.4, §7.1 "Toasts").
nonisolated enum TastePlanCopy {
    enum Result: Equatable { case added, removed, undone, failed }

    static func message(_ result: Result, german: Bool) -> String {
        switch result {
        case .added: return german ? "Zu deiner Liste hinzugefügt." : "Added to your list."
        case .removed: return german ? "Von deiner Liste entfernt." : "Removed from your list."
        case .undone: return german ? "Rückgängig gemacht." : "Undone."
        case .failed: return german ? "Nicht gespeichert. Deine Liste ist unverändert." : "Not saved. Your list is unchanged."
        }
    }

    static func undo(german: Bool) -> String { german ? "Rückgängig" : "Undo" }
    static func dismiss(german: Bool) -> String { german ? "Schließen" : "Dismiss" }

    static func statusMessage(_ status: ListStatus, kind: MediaKind, german: Bool) -> String {
        switch (status, kind, german) {
        case (.current, .anime, false): return "Added to Watching."
        case (.current, .anime, true): return "Zu Schaue ich hinzugefügt."
        case (.current, .manga, false): return "Added to Reading."
        case (.current, .manga, true): return "Zu Lese ich hinzugefügt."
        case (.planning, .anime, false): return "Added to Plan to Watch."
        case (.planning, .manga, false): return "Added to Plan to Read."
        case (.planning, _, true): return "Zu Geplant hinzugefügt."
        case (.completed, _, false): return "Marked as Completed."
        case (.completed, _, true): return "Als Abgeschlossen markiert."
        case (.paused, _, false): return "Moved to Paused."
        case (.paused, _, true): return "Auf Pausiert gesetzt."
        case (.dropped, _, false): return "Moved to Dropped."
        case (.dropped, _, true): return "Auf Abgebrochen gesetzt."
        case (.repeating, .anime, false): return "Marked as Rewatching."
        case (.repeating, .anime, true): return "Als Rewatch markiert."
        case (.repeating, .manga, false): return "Marked as Rereading."
        case (.repeating, .manga, true): return "Als Reread markiert."
        }
    }
}

/// The Plan keys' writer for one page (Taste, or the new-account Home): plans through
/// `LibraryActions.save(_:status: .planning)`, takes a bare plan off through `LibraryActions.remove`,
/// ignores a second tap while the title's write is in flight, and shows the result toast with Undo.
/// Undo acts only for the account that made the change (`AccountSessionCoordinator.isCurrent`) and
/// only while the title is still in the state the change left it in.
@MainActor
@Observable
final class TastePlanController {
    struct Toast: Identifiable, Equatable {
        let id = UUID()
        let message: String
        let undo: Undo?
        var hasCustomUndo: Bool = false
        var isDeckUndo: Bool = false
    }

    struct Undo: Equatable {
        enum Step: Equatable {
            case remove
            case replan
            case removeNew(ListStatus)
            case removeNewWithProgress(ListStatus, Int)
            case restoreStatus(ListStatus)
            case restoreStatusAndProgress(ListStatus, Int)
            case readdBare(ListStatus)
        }
        let key: MediaKey
        let step: Step
        let account: AccountContext
    }

    /// True when the row has no progress, notes, rating, verdict, repeats or dates that removal would lose.
    static func isBareEntry(_ entry: LibraryEntry) -> Bool {
        entry.progress == 0
            && (entry.notes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && entry.rating == nil
            && entry.verdict == nil
            && entry.repeatCount == 0
            && (entry.sourceMetadata?.startedRaw?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && (entry.sourceMetadata?.finishedRaw?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    /// One durable Plan result (Discover usability 2026-11-04, R4): the key with `stampsOnConfirm`
    /// stamps on `.added` and restores on `.failed`. `token` grows with every result, so the same
    /// outcome twice still re-triggers.
    struct Result: Equatable {
        enum Outcome: Equatable { case added, removed, undone, failed }
        let key: MediaKey
        let outcome: Outcome
        let token: Int
    }

    /// The toast on screen, if any.
    private(set) var toast: Toast?
    /// Titles whose Plan write (or its Undo) is in flight.
    private(set) var inFlight: Set<MediaKey> = []
    /// The latest result of this controller's writes (nil until one). Only keys built with
    /// `stampsOnConfirm: true` read it, so Taste and Home never observe it.
    private(set) var lastResult: Result?
    /// Per title, how many plans were added and how many writes failed (monotonic, so a stamp
    /// trigger never steps back and replays when another title's result arrives).
    private(set) var stampCounts: [MediaKey: StampCount] = [:]
    @ObservationIgnored private var resultCount = 0

    struct StampCount: Equatable {
        var added = 0
        var failed = 0
    }

    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    @ObservationIgnored private var customUndoHandler: (id: UUID, action: () -> Void)? = nil
    @ObservationIgnored private let holdSeconds: Double
    @ObservationIgnored private let assistiveTechnologyRunning: @MainActor () -> Bool

    init(holdSeconds: Double = 4,
         assistiveTechnologyRunning: @escaping @MainActor () -> Bool = KuroToastHold.assistiveTechnologyRunning) {
        self.holdSeconds = holdSeconds
        self.assistiveTechnologyRunning = assistiveTechnologyRunning
    }

    /// Runs one Plan key tap. Returns the write's task (nil for the editor, a tap while the title's
    /// write is in flight, or no session).
    @discardableResult
    func tap(_ card: TasteCard, library: LibraryStore, actions: LibraryActions, routes: KuroRoutes,
             german: Bool) -> Task<Void, Never>? {
        let key = card.key
        switch TastePlanAction.action(for: library.entry(for: key)) {
        case .edit:
            routes.presentTrackingEditor(TrackingEditorRequest(media: card.media))
            return nil
        case .plan:
            return write(key, step: .plan, actions: actions, german: german)
        case .unplan:
            return write(key, step: .remove, actions: actions, german: german)
        }
    }

    /// Sets one title's status directly from a quick-add menu (Watching/Reading, Completed, Planned,
    /// Paused, Dropped). Marking `.completed` from `progress == 0` when a finished/known total is
    /// available auto-sets progress to that total; Undo restores the exact prior status & progress
    /// or removes a newly created entry cleanly.
    @discardableResult
    func setStatus(_ card: TasteCard, to status: ListStatus, library: LibraryStore, actions: LibraryActions,
                   german: Bool) -> Task<Void, Never>? {
        let key = card.key
        let previous = library.entry(for: key)
        if previous?.status == status { return nil }
        guard let account = actions.accountSession.current, !inFlight.contains(key) else { return nil }
        inFlight.insert(key)
        let kind = card.media.kind
        let autoTotal: Int? = {
            guard status == .completed, (previous == nil || previous?.progress == 0) else { return nil }
            let rawTotal: Int?
            if kind == .anime {
                rawTotal = card.media.episodes
            } else if card.media.statusRaw?.uppercased() != "RELEASING" {
                rawTotal = card.media.chapters
            } else {
                rawTotal = nil
            }
            guard let rawTotal, rawTotal > 0 else { return nil }
            return rawTotal
        }()
        return Task.immediate { @MainActor [weak self] in
            let outcome: LibraryOutcome
            if let total = autoTotal {
                outcome = await actions.apply(
                    LibraryEdit(status: .set(.completed), progress: .set(total)),
                    to: key,
                    createIfMissing: .completed
                )
            } else if previous == nil {
                outcome = await actions.save(key, status: status)
            } else {
                outcome = await actions.apply(LibraryEdit(status: .set(status)), to: key, createIfMissing: status)
            }
            guard let self else { return }
            self.inFlight.remove(key)
            guard actions.accountSession.isCurrent(account) else { return }
            guard case .applied = outcome else {
                self.record(key, .failed)
                self.show(TastePlanCopy.message(.failed, german: german), undo: nil)
                return
            }
            self.record(key, .added)
            let undoStep: Undo.Step
            if let previous {
                undoStep = autoTotal != nil
                    ? .restoreStatusAndProgress(previous.status, previous.progress)
                    : .restoreStatus(previous.status)
            } else {
                undoStep = autoTotal != nil
                    ? .removeNewWithProgress(status, autoTotal ?? 0)
                    : .removeNew(status)
            }
            self.show(TastePlanCopy.statusMessage(status, kind: kind, german: german),
                      undo: Undo(key: key, step: undoStep, account: account))
        }
    }

    /// Removes an entry from a quick-add menu (`forceNonBare: true` skips the bare check after user confirmation),
    /// offering 1-tap Undo when the entry was bare.
    @discardableResult
    func removeEntry(_ card: TasteCard, library: LibraryStore, actions: LibraryActions,
                     german: Bool, forceNonBare: Bool = false) -> Task<Void, Never>? {
        let key = card.key
        guard let previous = library.entry(for: key) else { return nil }
        let isBare = Self.isBareEntry(previous)
        guard isBare || forceNonBare else { return nil }
        guard let account = actions.accountSession.current, !inFlight.contains(key) else { return nil }
        inFlight.insert(key)
        let previousStatus = previous.status
        return Task.immediate { @MainActor [weak self] in
            let outcome = await actions.remove(key)
            guard let self else { return }
            self.inFlight.remove(key)
            guard actions.accountSession.isCurrent(account) else { return }
            guard case .applied = outcome else {
                self.record(key, .failed)
                self.show(TastePlanCopy.message(.failed, german: german), undo: nil)
                return
            }
            self.record(key, .removed)
            self.show(TastePlanCopy.message(.removed, german: german),
                      undo: isBare ? Undo(key: key, step: .readdBare(previousStatus), account: account) : nil)
        }
    }

    /// The toast's Undo: reverses the change it reports, once.
    @discardableResult
    func undo(library: LibraryStore, actions: LibraryActions, german: Bool) -> Task<Void, Never>? {
        guard let undo = toast?.undo else { return nil }
        toast = nil
        guard actions.accountSession.isCurrent(undo.account) else { return nil }
        switch undo.step {
        case .remove:
            // Only the bare plan this toast reported; anything the user has added since stays.
            guard let entry = library.entry(for: undo.key), TastePlanAction.isBarePlan(entry) else { return nil }
            return write(undo.key, step: .undoRemove, actions: actions, german: german)
        case .replan:
            guard library.entry(for: undo.key) == nil else { return nil }
            return write(undo.key, step: .undoPlan, actions: actions, german: german)
        case .removeNew(let expectedStatus):
            guard let entry = library.entry(for: undo.key),
                  entry.status == expectedStatus,
                  Self.isBareEntry(entry) else { return nil }
            return write(undo.key, step: .undoRemove, actions: actions, german: german)
        case .removeNewWithProgress(let expectedStatus, let expectedProgress):
            guard let entry = library.entry(for: undo.key),
                  entry.status == expectedStatus,
                  entry.progress == expectedProgress else { return nil }
            return write(undo.key, step: .undoRemove, actions: actions, german: german)
        case .restoreStatus(let previousStatus):
            guard library.entry(for: undo.key) != nil else { return nil }
            return writeUndoRestore(undo.key, status: previousStatus, progress: nil, account: undo.account, actions: actions, german: german)
        case .restoreStatusAndProgress(let previousStatus, let previousProgress):
            guard library.entry(for: undo.key) != nil else { return nil }
            return writeUndoRestore(undo.key, status: previousStatus, progress: previousProgress, account: undo.account, actions: actions, german: german)
        case .readdBare(let previousStatus):
            guard library.entry(for: undo.key) == nil else { return nil }
            return writeUndoReadd(undo.key, status: previousStatus, account: undo.account, actions: actions, german: german)
        }
    }

    private func writeUndoRestore(_ key: MediaKey, status: ListStatus, progress: Int? = nil, account: AccountContext,
                                  actions: LibraryActions, german: Bool) -> Task<Void, Never>? {
        guard actions.accountSession.isCurrent(account), !inFlight.contains(key) else { return nil }
        inFlight.insert(key)
        let edit = progress.map { LibraryEdit(status: .set(status), progress: .set($0)) }
            ?? LibraryEdit(status: .set(status))
        return Task.immediate { @MainActor [weak self] in
            let outcome = await actions.restore(edit, to: key,
                                                createIfMissing: nil, account: account)
            guard let self else { return }
            self.inFlight.remove(key)
            guard actions.accountSession.isCurrent(account) else { return }
            guard case .applied = outcome else {
                self.record(key, .failed)
                self.show(TastePlanCopy.message(.failed, german: german), undo: nil)
                return
            }
            self.record(key, .undone)
            self.show(TastePlanCopy.message(.undone, german: german), undo: nil)
        }
    }

    private func writeUndoReadd(_ key: MediaKey, status: ListStatus, account: AccountContext,
                                actions: LibraryActions, german: Bool) -> Task<Void, Never>? {
        guard actions.accountSession.isCurrent(account), !inFlight.contains(key) else { return nil }
        inFlight.insert(key)
        return Task.immediate { @MainActor [weak self] in
            let outcome = await actions.save(key, status: status)
            guard let self else { return }
            self.inFlight.remove(key)
            guard actions.accountSession.isCurrent(account) else { return }
            guard case .applied = outcome else {
                self.record(key, .failed)
                self.show(TastePlanCopy.message(.failed, german: german), undo: nil)
                return
            }
            self.record(key, .undone)
            self.show(TastePlanCopy.message(.undone, german: german), undo: nil)
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        toast = nil
        customUndoHandler = nil
    }

    private enum WriteStep { case plan, remove, undoPlan, undoRemove }

    private func write(_ key: MediaKey, step: WriteStep, actions: LibraryActions, german: Bool) -> Task<Void, Never>? {
        guard let account = actions.accountSession.current, !inFlight.contains(key) else { return nil }
        inFlight.insert(key)
        return Task.immediate { @MainActor [weak self] in
            let outcome: LibraryOutcome
            switch step {
            case .plan, .undoPlan: outcome = await actions.save(key, status: .planning)
            case .remove, .undoRemove: outcome = await actions.remove(key)
            }
            guard let self else { return }
            self.inFlight.remove(key)
            // A write that outlives its account shows nothing to the next account.
            guard actions.accountSession.isCurrent(account) else { return }
            guard case .applied = outcome else {
                self.record(key, .failed)
                self.show(TastePlanCopy.message(.failed, german: german), undo: nil)
                return
            }
            switch step {
            case .plan:
                self.record(key, .added)
                self.show(TastePlanCopy.message(.added, german: german),
                          undo: Undo(key: key, step: .remove, account: account))
            case .remove:
                self.record(key, .removed)
                self.show(TastePlanCopy.message(.removed, german: german),
                          undo: Undo(key: key, step: .replan, account: account))
            case .undoPlan, .undoRemove:
                self.record(key, .undone)
                self.show(TastePlanCopy.message(.undone, german: german), undo: nil)
            }
        }
    }

    private func record(_ key: MediaKey, _ outcome: Result.Outcome) {
        resultCount += 1
        lastResult = Result(key: key, outcome: outcome, token: resultCount)
        switch outcome {
        case .added: stampCounts[key, default: StampCount()].added += 1
        case .failed: stampCounts[key, default: StampCount()].failed += 1
        case .removed, .undone: break
        }
    }

    /// Shows one result. With VoiceOver or Switch Control on it waits for × or the next result
    /// (`KuroToastHold`); otherwise it leaves after the hold.
    func show(_ message: String, undo: Undo?) {
        dismissTask?.cancel()
        customUndoHandler = nil
        let toast = Toast(message: message, undo: undo)
        self.toast = toast
        guard !assistiveTechnologyRunning() else { dismissTask = nil; return }
        let hold = holdSeconds
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(hold))
            guard !Task.isCancelled, let self, self.toast?.id == toast.id else { return }
            self.toast = nil
        }
    }

    func showFeedbackToast(_ message: String, holdSeconds overrideHold: Double? = nil, isDeckUndo: Bool = false, onUndo: @escaping () -> Void) {
        dismissTask?.cancel()
        let toast = Toast(message: message, undo: nil, hasCustomUndo: true, isDeckUndo: isDeckUndo)
        customUndoHandler = (toast.id, onUndo)
        self.toast = toast
        guard !assistiveTechnologyRunning() else { dismissTask = nil; return }
        let hold = overrideHold ?? holdSeconds
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(hold))
            guard !Task.isCancelled, let self, self.toast?.id == toast.id else { return }
            self.toast = nil
            self.customUndoHandler = nil
        }
    }

    func triggerUndo(library: LibraryStore, actions: LibraryActions, german: Bool) {
        guard let current = toast else { return }
        if current.hasCustomUndo {
            let handler = customUndoHandler
            toast = nil
            customUndoHandler = nil
            if handler?.id == current.id {
                handler?.action()
            }
            show(TastePlanCopy.message(.undone, german: german), undo: nil)
            return
        }
        undo(library: library, actions: actions, german: german)
    }
}

/// Editorial monochrome confirmation toast: crisp status icon, clean label, a clearly separated
/// translucent capsule Undo button, compact close glyph, and swipe-to-dismiss. Shared by Home,
/// Taste, and Discover so every confirmation pill reads as one coherent family.
struct TastePlanToastView: View {
    let message: String
    let showsUndo: Bool
    let german: Bool
    var compactTopPill: Bool = false
    let onUndo: () -> Void
    let onDismiss: () -> Void

    @State private var dragY: CGFloat = 0

    init(message: String, showsUndo: Bool, german: Bool, compactTopPill: Bool = false,
         onUndo: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.message = message
        self.showsUndo = showsUndo
        self.german = german
        self.compactTopPill = compactTopPill
        self.onUndo = onUndo
        self.onDismiss = onDismiss
    }

    init(toast: TastePlanController.Toast, german: Bool, compactTopPill: Bool = false,
         onUndo: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.init(message: toast.message, showsUndo: toast.undo != nil || toast.hasCustomUndo, german: german,
                  compactTopPill: compactTopPill, onUndo: onUndo, onDismiss: onDismiss)
    }

    private var leadingIcon: String {
        let lower = message.lowercased()
        if lower.contains("not saved") || lower.contains("nicht gespeichert") || lower.contains("failed") || lower.contains("fehlgeschlagen") {
            return "exclamationmark.circle.fill"
        }
        if lower.contains("undone") || lower.contains("rückgängig") {
            return "arrow.uturn.backward.circle.fill"
        }
        return "checkmark.circle.fill"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: leadingIcon)
                .font(.system(size: compactTopPill ? 13 : 14, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.86))
                .accessibilityHidden(true)

            Text(message)
                .font(.kuroCustom(compactTopPill ? 12 : 12.5, weight: .medium, relativeTo: .footnote, maxSize: 22))
                .foregroundStyle(Color.white)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: compactTopPill ? nil : .infinity, alignment: .leading)

            if showsUndo {
                Button(action: onUndo) {
                    Text(TastePlanCopy.undo(german: german))
                        .font(.kuroCustom(11.5, weight: .semibold, relativeTo: .footnote, maxSize: 20))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.16))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                                )
                        )
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(KuroPressStyle(pressedScale: 0.95))
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.76))
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.08), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(KuroPressStyle(pressedScale: 0.94))
            .accessibilityLabel(TastePlanCopy.dismiss(german: german))
        }
        .padding(.leading, 13)
        .padding(.trailing, 2)
        .padding(.vertical, 0)
        .background(
            RoundedRectangle(cornerRadius: compactTopPill ? 22 : 20, style: .continuous)
                .fill(Color.kuroControlInk.opacity(0.95))
                .overlay(
                    RoundedRectangle(cornerRadius: compactTopPill ? 22 : 20, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
                )
        )
        .shadow(color: Color.black.opacity(0.16), radius: compactTopPill ? 10 : 14, y: compactTopPill ? 4 : 7)
        .offset(y: dragY)
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    let dy = value.translation.height
                    if compactTopPill {
                        dragY = min(10, dy)
                    } else {
                        dragY = max(-10, dy)
                    }
                }
                .onEnded { value in
                    let shouldDismiss = compactTopPill ? value.translation.height < -22 : value.translation.height > 22
                    if shouldDismiss {
                        onDismiss()
                    } else {
                        withAnimation(KuroMotion.resolve(KuroMotion.contact)) { dragY = 0 }
                    }
                }
        )
        .padding(.horizontal, compactTopPill ? 10 : 14)
        .padding(.bottom, compactTopPill ? 0 : 12)
        .accessibilityElement(children: .contain)
    }
}

/// Installs a page's Plan controller for the story cards below it and draws its toast at the foot of
/// the modified view (put it outside the page's ScrollView so the toast stays put).
struct TastePlanHost: ViewModifier {
    let controller: TastePlanController
    /// Taste's own page draws the release alert offer in this slot (W3a); other pages (detail, Home)
    /// register another foot slot for it and keep the default.
    var offerSlot: Bool = false
    /// When true (Taste Deck mode), the bottom toast overlay is suppressed so the Deck's own
    /// non-blocking top pill displays confirmations without covering the bottom action bar.
    var suppressBottomToast: Bool = false

    @Environment(LibraryStore.self) private var library
    @Environment(LibraryActions.self) private var actions
    @Environment(\.tasteGerman) private var germanOverride

    func body(content: Content) -> some View {
        let german = germanOverride ?? KuroLocale.isGerman
        content
            .environment(controller)
            .overlay(alignment: .bottom) {
                if suppressBottomToast {
                    if offerSlot {
                        ReleaseAlertOfferStack(hasToast: false) { EmptyView() }
                    }
                } else if offerSlot {
                    ReleaseAlertOfferStack(hasToast: controller.toast != nil) { toastView(german: german) }
                } else {
                    toastView(german: german)
                }
            }
            .kuroAnimation(KuroMotion.settle, value: controller.toast?.id)
    }

    @ViewBuilder
    private func toastView(german: Bool) -> some View {
        if let toast = controller.toast {
            TastePlanToastView(toast: toast, german: german,
                               onUndo: { controller.triggerUndo(library: library, actions: actions, german: german) },
                               onDismiss: { controller.dismiss() })
                .id(toast.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .onAppear { AccessibilityNotification.Announcement(toast.message).post() }
        }
    }
}

extension View {
    func tastePlanHost(_ controller: TastePlanController, offerSlot: Bool = false, suppressBottomToast: Bool = false) -> some View {
        modifier(TastePlanHost(controller: controller, offerSlot: offerSlot, suppressBottomToast: suppressBottomToast))
    }
}

extension EnvironmentValues {
    /// Fixture override for the first-run lane's words (nil: the reader's language, `KuroLocale`).
    @Entry var tasteGerman: Bool? = nil
}

// MARK: - Metrics

/// The prototype's measured geometry (PROTOTYPE_SPEC.md §4 "Taste"), with its `max-width:360px`
/// small-phone values.
struct TasteMetrics {
    let pageWidth: CGFloat

    var compact: Bool { pageWidth > 0 && pageWidth <= 360 }
    /// `.home-opening` side margin.
    var openingGutter: CGFloat { compact ? 16 : 20 }
    /// `#feed > .suggestions` side padding.
    var paperGutter: CGFloat { compact ? 18 : 22 }
    /// `.section-head` top margin. On Taste it collapses with the opening block's 18 pt bottom margin
    /// (CSS margin collapsing), so the visible gap there is 32, i.e. 14 beyond the opening's padding.
    var headingTop: CGFloat { 32 }
    var headingTopAfterOpening: CGFloat { 32 - 18 }
    var listSpacing: CGFloat { compact ? 14 : 16 }
    var mangaColumnSpacing: CGFloat { compact ? 14 : 17 }
    var portraitArtWidth: CGFloat { compact ? 90 : 103 }
    var portraitCopyLeading: CGFloat { compact ? 12 : 16 }
    /// The manga leaf's frame height: 2 : 3 on the prototype's unsnapped column (`164.5px` at 390, so
    /// 246.75), on whole points as the browser draws it (246), the same for both columns. Nil before
    /// the page is measured.
    var leafArtHeight: CGFloat? {
        let column = (pageWidth - paperGutter * 2 - mangaColumnSpacing) / 2
        return pageWidth > 0 && column > 0 ? (column * 1.5).rounded(.down) : nil
    }
}

/// The leaf frame at `TasteMetrics.leafArtHeight`, or 2 : 3 of its width when there is none
/// (accessibility sizes, where a leaf takes the full width).
private struct TasteLeafArtSize: ViewModifier {
    let height: CGFloat?

    func body(content: Content) -> some View {
        if let height {
            content.frame(maxWidth: .infinity).frame(height: height)
        } else {
            content.aspectRatio(2 / 3, contentMode: .fit)
        }
    }
}

// MARK: - Opening block

/// The medium words over the hairline, then the kicker and the right-aligned opening line.
struct TasteOpening: View {
    @Binding var medium: MediaKind
    /// The artwork clipped into the selected word (the first pick's), nil for the solid word.
    let artURL: String?
    let metrics: TasteMetrics
    let kicker: String
    let headline: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Home's switch (art-filled selected word, two-column grid, hairline and rule).
            KuroPosterMediumSwitch(selection: medium,
                                   contentWidth: max(0, metrics.pageWidth - metrics.openingGutter * 2),
                                   onSelect: { medium = $0 }) {
                KuroArtWordFill(raw: artURL)
            }
            // The prototype's row (kicker left, line right); stacked when the two do not fit side by
            // side (large text sizes, long German words), so the kicker is never cut.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    kickerText
                    Spacer(minLength: 8)
                    headlineText.multilineTextAlignment(.trailing)
                }
                VStack(alignment: .leading, spacing: 6) {
                    kickerText.fixedSize(horizontal: false, vertical: true)
                    headlineText.multilineTextAlignment(.leading)
                }
            }
        }
        .padding(.horizontal, metrics.openingGutter)
        .padding(.top, 7)
        .padding(.bottom, 18)
    }

    private var kickerText: some View {
        Text(kicker)
            .font(.kuroCustom(metrics.compact ? 8 : 9, relativeTo: .caption2, maxSize: 16))
            .tracking(1.05)
            .foregroundStyle(Color(hex: "6B6B6B"))
            .lineLimit(1)
    }

    private var headlineText: some View {
        Text(KuroCardText.balancedHeadline(headline))
            .font(.kuroEditorial(size: metrics.compact ? 15 : 16).italic())
            .foregroundStyle(Color.kuroInk)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The section heading ("Your next story."): SF 24/26.4 w550 −0.85 (manga w500 −0.65, at most 210 wide).
/// SwiftUI has no w550: anime takes `.semibold` (the system's nearest heavier weight; the reference's
/// glyphs measure wider than w500), manga keeps `.medium`.
///
/// Lines follow each other at the prototype's 1.1 pitch (26.4 at 24 pt, on whole points: 26) while
/// every word keeps SF's own line box (FR-C). SwiftUI `Text` ignores a negative line spacing, and an
/// exact line height clips the last line's descenders ("story." loses the foot of its y), so the
/// words are laid out by `TasteHeadingLines`, which wraps them as the browser does.
struct TasteSectionHeading: View {
    let title: String
    let medium: MediaKind
    let metrics: TasteMetrics
    /// Nil: the section's own 32 pt top margin.
    var top: CGFloat? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var baseSize: CGFloat { metrics.compact ? 22 : 24 }
    private var weight: Font.Weight { medium == .manga ? .medium : .semibold }
    private var tracking: CGFloat { medium == .manga ? -0.65 : -0.85 }
    private var size: CGFloat { min(KuroTypeScale.current.scaled(baseSize, relativeTo: .title2), 40) }

    var body: some View {
        _ = dynamicTypeSize
        let font = UIFont.systemFont(ofSize: size, weight: weight == .medium ? .medium : .semibold)
        let space = (" " as NSString).size(withAttributes: [.font: font]).width + tracking
        return TasteHeadingLines(wordSpacing: space, pitch: (size * 1.1).rounded()) {
            ForEach(Array(title.split(separator: " ").enumerated()), id: \.offset) { _, word in
                Text(String(word))
                    .font(.kuroCustom(baseSize, weight: weight, relativeTo: .title2, maxSize: 40))
                    .tracking(tracking)
                    .foregroundStyle(Color.kuroInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: medium == .manga ? 210 : .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isHeader)
        .padding(.top, top ?? metrics.headingTop)
        // 17 in CSS under a 26.4 line box; SF's last line box is 2.24 pt taller, and 16⅓ puts the
        // cards on the reference's row under one line and under two (measured at 1 px = 1 pt).
        .padding(.bottom, 17 - 2.0 / 3.0)
    }
}

/// Words left to right, wrapping when the next one does not fit (the browser's greedy wrap), with
/// each line `pitch` below the one before. The block is as tall as its last line's own box, so a
/// single-line heading keeps SF's line box and nothing is clipped.
struct TasteHeadingLines: Layout {
    let wordSpacing: CGFloat
    let pitch: CGFloat

    private func positions(width: CGFloat, subviews: Subviews) -> (points: [CGPoint], proposals: [ProposedViewSize], size: CGSize) {
        var points: [CGPoint] = [], proposals: [ProposedViewSize] = []
        var x: CGFloat = 0, row = 0, lastHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let natural = subview.sizeThatFits(.unspecified)
            let proposal = natural.width > width ? ProposedViewSize(width: width, height: nil) : ProposedViewSize(natural)
            let size = natural.width > width ? subview.sizeThatFits(proposal) : natural
            if x > 0 && x + size.width > width {
                x = 0
                row += 1
            }
            points.append(CGPoint(x: x, y: CGFloat(row) * pitch))
            proposals.append(proposal)
            x += size.width + wordSpacing
            widest = max(widest, x - wordSpacing)
            lastHeight = size.height
        }
        return (points, proposals, CGSize(width: widest, height: CGFloat(row) * pitch + lastHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? .greatestFiniteMagnitude
        return positions(width: width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let laid = positions(width: bounds.width, subviews: subviews)
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX + laid.points[index].x, y: bounds.minY + laid.points[index].y),
                          anchor: .topLeading, proposal: laid.proposals[index])
        }
    }
}

// MARK: - Story list (shared with HomeNewAccount)

/// The story cards. Anime: the first card with a banner is the landscape card, the others portrait
/// cards. Manga: a two-column grid of framed covers.
struct TasteStoryList: View {
    let cards: [TasteCard]
    let medium: MediaKind
    let metrics: TasteMetrics
    var onFeedback: ((TasteCard, DiscoverFeedback) -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if medium == .manga && dynamicTypeSize.isAccessibilitySize {
                // Accessibility sizes: one leaf per row, so titles and keys keep the full width.
                VStack(alignment: .leading, spacing: 28) {
                    ForEach(cards) { card in
                        TasteLeafCard(card: card, metrics: metrics, onFeedback: onFeedback)
                    }
                }
            } else if medium == .manga {
                VStack(alignment: .leading, spacing: 28) {
                    ForEach(Array(stride(from: 0, to: cards.count, by: 2)), id: \.self) { index in
                        TasteLeafRowLayout(spacing: metrics.mangaColumnSpacing) {
                            TasteLeafCard(card: cards[index], metrics: metrics, onFeedback: onFeedback)
                            if index + 1 < cards.count {
                                TasteLeafCard(card: cards[index + 1], metrics: metrics, onFeedback: onFeedback)
                            } else {
                                Color.clear
                            }
                        }
                    }
                }
            } else {
                let landscapeId = cards.first(where: { $0.bannerURL != nil })?.id
                VStack(alignment: .leading, spacing: metrics.listSpacing) {
                    ForEach(cards) { card in
                        if card.id == landscapeId {
                            TasteLandscapeCard(card: card, metrics: metrics, onFeedback: onFeedback)
                        } else {
                            TastePortraitCard(card: card, metrics: metrics, onFeedback: onFeedback)
                        }
                    }
                }
            }
        }
        .kuroAnimation(KuroMotion.settle, value: cards.map(\.id))
    }
}

/// A row of two manga leaves on whole points, as the browser snaps the prototype's `164.5px 164.5px`
/// grid (165 and 164 at 390): the first column takes the extra half point, so both frames' borders
/// fall on the pixel grid instead of straddling it. Both leaves take the row's height, so their Plan
/// keys stay level.
struct TasteLeafRowLayout: Layout {
    let spacing: CGFloat

    func columns(_ total: CGFloat) -> (CGFloat, CGFloat) {
        let lead = max(0, ((total - spacing) / 2).rounded(.up))
        return (lead, max(0, total - spacing - lead))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? 346
        let (lead, trail) = columns(total)
        var height: CGFloat = 0
        for (subview, width) in zip(subviews, [lead, trail]) {
            height = max(height, subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
        }
        return CGSize(width: total, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (lead, trail) = columns(bounds.width)
        for (index, subview) in subviews.prefix(2).enumerated() {
            let x = index == 0 ? bounds.minX : bounds.minX + lead + spacing
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: index == 0 ? lead : trail, height: bounds.height))
        }
    }
}

/// Story-card text roles (PROTOTYPE_SPEC.md §4 "Taste").
private enum TasteType {
    /// The kind kicker and the premise are a step darker than the prototype's `#626b63` / `#575c59`:
    /// iOS draws the 8–12 pt strokes thinner than the browser the references were captured in (a 3x
    /// device capture, block-averaged, carries about 20% less ink than the reference at the same
    /// colour), so the slightly deeper ink keeps the line's weight (FIDELITY_REVIEW round 3).
    static let kindInk = Color(hex: "5C5C5E")
    static let premiseInk = Color(hex: "4A4A4C")

    static func kind(_ text: String, size: CGFloat, tracking: CGFloat) -> some View {
        Text(text)
            .font(.kuroCustom(size, relativeTo: .caption2, maxSize: 16))
            .tracking(tracking)
            .foregroundStyle(kindInk)
            .lineLimit(1)
    }

    /// Titles are w550 in every card: `.semibold`, the system's nearest weight that keeps the
    /// reference's glyph width (w500 sets them about 2% narrow).
    static func title(_ text: String, size: CGFloat, tracking: CGFloat) -> some View {
        Text(KuroCardText.balancedHeadline(KuroCardText.sanitizeTitleForCard(text)))
            .font(.kuroEditorial(size: size, weight: .regular))
            .tracking(-0.2)
            .foregroundStyle(Color.kuroInk)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func because(_ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "sparkles")
                .font(.system(size: 9, weight: .semibold))
                .accessibilityHidden(true)
            Text(text)
                .font(.kuroCustom(10.5, weight: .medium, relativeTo: .caption2, maxSize: 18))
                .lineLimit(1)
        }
        .foregroundStyle(Color.kuroInkSecondary)
    }

    static func premise(_ text: String, size: CGFloat, lineSpacing: CGFloat) -> some View {
        TastePremiseText(text: text, baseSize: size, lineSpacing: lineSpacing, ink: UIColor(premiseInk), lineLimit: 4)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A premise wrapped as the prototype's browser wraps it: each line takes every word that fits.
/// iOS's standard line-break strategy pushes a word down to avoid a one-word last line ("… in each /
/// other's lives."), which SwiftUI `Text` cannot turn off; a label with `lineBreakStrategy = []` sets
/// "… in each other's / lives." on the same 29ch measure (FIDELITY_REVIEW FR-B). Same face, size,
/// scaling (`KuroTypeScale`, footnote, at most 1.8 ×), line spacing and ink as the `Text` it replaces.
struct TastePremiseText: UIViewRepresentable {
    let text: String
    let baseSize: CGFloat
    let lineSpacing: CGFloat
    let ink: UIColor
    let lineLimit: Int

    /// Re-sets the label when the text size changes.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.backgroundColor = .clear
        label.lineBreakStrategy = []
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .vertical)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        _ = dynamicTypeSize
        label.attributedText = Self.attributed(text, size: fontSize, lineSpacing: lineSpacing, ink: ink)
        label.numberOfLines = lineLimit
        label.lineBreakMode = .byTruncatingTail
        label.lineBreakStrategy = []
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView label: UILabel, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 10_000
        label.preferredMaxLayoutWidth = width
        let fit = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ceil(fit.width), height: ceil(fit.height))
    }

    private var fontSize: CGFloat {
        min(KuroTypeScale.current.scaled(baseSize, relativeTo: .footnote), baseSize * 1.8)
    }

    static func attributed(_ text: String, size: CGFloat, lineSpacing: CGFloat, ink: UIColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.lineBreakMode = .byWordWrapping
        style.lineBreakStrategy = []
        return NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: size), .foregroundColor: ink,
                                                             .paragraphStyle: style])
    }
}

/// The artwork inside a story card (cover or banner), on a soft material-tinted well.
private struct TasteArt: View {
    let url: String?
    var fill: Bool = false
    /// The well behind a contained cover: `#f0f0ed` on the anime cards, white inside the manga leaf.
    var well: Color = Color(hex: "F2F2F4")
    var seedHex: String? = nil

    @Environment(ArtworkMaterialStore.self) private var materials: ArtworkMaterialStore?

    private var resolvedWell: Color {
        let imageURL = url.flatMap(URL.init(string:))
        if let materials {
            return materials.placeholderFill(for: imageURL, seedHex: seedHex, fallback: well)
        }
        if let seedHex, let rgb = KuroRGB(hex: seedHex) {
            return ArtworkMaterial(base: ArtworkMaterial.clamped(rgb), method: "seed-hex").wash.color
        }
        return well
    }

    var body: some View {
        if fill {
            KuroMediaFrame(url: url.flatMap(URL.init(string:)), maxPixelSize: 520) {
                resolvedWell
            }
        } else {
            resolvedWell
                .overlay {
                    KuroCachedAsyncImage(url: url.flatMap(URL.init(string:)), maxPixelSize: 520) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFit()
                        } else {
                            Color.clear
                        }
                    }
                    .allowsHitTesting(false)
                }
                .clipped()
                .accessibilityHidden(true)
        }
    }
}

/// The open target of a card: the whole card except the Plan key opens the title.
private struct TasteOpenButton<Label: View>: View {
    let card: TasteCard
    var zoomSourceID: String? = nil
    @ViewBuilder let label: () -> Label

    @Environment(\.kuroSuppressCardTaps) private var suppressCardTaps
    @Environment(\.kuroRoutes) private var routes
    @Environment(\.kuroZoomNamespace) private var zoomNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.tasteGerman) private var germanOverride

    var body: some View {
        // A Button so the press state cancels on scroll/drag (rulebook §7).
        Button {
            guard !suppressCardTaps else { return }
            KuroAccessibility.impactHaptic(.light)
            let activeZoomID = (zoomNamespace != nil && !reduceMotion) ? zoomSourceID : nil
            routes.openMedia(MediaRoute(card.key, zoomSourceID: activeZoomID))
        } label: {
            label().contentShape(Rectangle())
        }
        .buttonStyle(KuroPressStyle(pressedScale: 0.987))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(card.media.title))
        .accessibilityHint((germanOverride ?? KuroLocale.isGerman) ? "Öffnet die Details" : "Opens details")
        .accessibilityAddTraits(.isButton)
    }
}

/// The wide anime card: banner over the copy, the Plan key across the foot.
private struct TasteLandscapeCard: View {
    let card: TasteCard
    let metrics: TasteMetrics
    var onFeedback: ((TasteCard, DiscoverFeedback) -> Void)? = nil

    @Environment(\.tasteGerman) private var germanOverride
    @Environment(\.kuroZoomNamespace) private var zoomNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// `max-width: 29ch` at 12 pt, growing with the premise's text size.
    @ScaledMetric(relativeTo: .footnote) private var premiseWidth: CGFloat = 245

    private var zoomID: String? {
        guard zoomNamespace != nil, !reduceMotion else { return nil }
        return "taste-\(card.id)"
    }

    var body: some View {
        let german = germanOverride ?? KuroLocale.isGerman
        VStack(alignment: .leading, spacing: 0) {
            TasteOpenButton(card: card, zoomSourceID: zoomID) {
                VStack(alignment: .leading, spacing: 0) {
                    TasteArt(url: card.bannerURL ?? card.media.imageURL, fill: true, seedHex: card.media.coverImageColor)
                        .aspectRatio(2.8, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .kuroZoomSource(zoomID)
                    VStack(alignment: .leading, spacing: 0) {
                        if let kind = TastePageCopy.kind(format: card.media.formatRaw, genres: card.media.genres, german: german) {
                            TasteType.kind(kind, size: 8, tracking: 0.5)
                        }
                        if let because = TastePageCopy.becauseLine(seedTitle: card.provenance, german: german) {
                            TasteType.because(because)
                                .padding(.top, 5)
                        }
                        TasteType.title(card.media.title, size: 26, tracking: -0.6)
                            .padding(.top, 6)
                        if let premise = card.premise {
                            TasteType.premise(premise, size: 12, lineSpacing: 3.6)
                                .frame(maxWidth: premiseWidth, alignment: .leading)
                                .padding(.top, 6)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 17)
                    .padding(.top, 17)
                    .padding(.bottom, 12)
                }
            }
            HStack(spacing: 8) {
                TastePlanKey(card: card, variant: .landscape, compact: metrics.compact)
                if let onFeedback {
                    TasteFeedbackKey(card: card, compact: false) { feedback in
                        onFeedback(card, feedback)
                    }
                }
            }
            .padding(.horizontal, 17)
            .padding(.bottom, 12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
        .background { TasteCardFace() }
    }
}

/// The portrait anime card: the cover beside the copy, the Plan key under the copy. At accessibility
/// text sizes the cover sits above the copy so the title and the key keep the card's full width.
private struct TastePortraitCard: View {
    let card: TasteCard
    let metrics: TasteMetrics
    var onFeedback: ((TasteCard, DiscoverFeedback) -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.tasteGerman) private var germanOverride
    @Environment(\.kuroZoomNamespace) private var zoomNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var zoomID: String? {
        guard zoomNamespace != nil, !reduceMotion else { return nil }
        return "taste-\(card.id)"
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 0) {
                    art
                    copy.padding(.horizontal, 4)
                    actionsRow
                        .padding(.top, 12)
                        .padding(.horizontal, 4)
                        .padding(.bottom, 4)
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    art
                    VStack(alignment: .leading, spacing: 0) {
                        copy.padding(.trailing, 9)
                        Spacer(minLength: 12)
                        actionsRow
                            .padding(.trailing, 4)
                            .padding(.bottom, 4)
                    }
                    .padding(.leading, metrics.portraitCopyLeading)
                    .frame(minHeight: 180)
                }
            }
        }
        .padding(8)
        .background { TasteCardFace() }
    }

    private var actionsRow: some View {
        HStack(spacing: 8) {
            TastePlanKey(card: card, variant: .portrait, compact: metrics.compact)
            if let onFeedback {
                TasteFeedbackKey(card: card, compact: metrics.compact) { feedback in
                    onFeedback(card, feedback)
                }
            }
        }
    }

    private var art: some View {
        TasteOpenButton(card: card, zoomSourceID: zoomID) {
            TasteArt(url: card.media.imageURL, seedHex: card.media.coverImageColor)
                .frame(width: metrics.portraitArtWidth, height: 180)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .kuroZoomSource(zoomID)
        }
        // The copy is the same open target; VoiceOver hears the title once.
        .accessibilityHidden(true)
    }

    private var copy: some View {
        let german = germanOverride ?? KuroLocale.isGerman
        return TasteOpenButton(card: card, zoomSourceID: zoomID) {
            VStack(alignment: .leading, spacing: 0) {
                if let kind = TastePageCopy.kind(format: card.media.formatRaw, genres: card.media.genres, german: german) {
                    TasteType.kind(kind, size: 9, tracking: 0.5)
                }
                if let because = TastePageCopy.becauseLine(seedTitle: card.provenance, german: german) {
                    TasteType.because(because)
                        .padding(.top, 5)
                }
                TasteType.title(card.media.title, size: metrics.compact ? 19 : 21, tracking: -0.6)
                    .padding(.top, 6)
                if let premise = card.premise {
                    TasteType.premise(premise, size: metrics.compact ? 11 : 12, lineSpacing: 3.6)
                        .padding(.top, 9)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
        }
    }
}

/// The white story-card face on the gallery-white page (2026-11-20): a crisp 1 pt neutral hairline
/// and a soft neutral drop under the card, behind the content so the text never carries the shadow.
private struct TasteCardFace: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .fill(Color.white)
                .padding(11)
                .shadow(color: Color.black.opacity(0.10), radius: 9, y: 5)
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .fill(Color.white)
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .strokeBorder(Color.black.opacity(0.07), lineWidth: 1)
        }
    }
}

/// The manga leaf: a framed cover on white paper, the copy, then the Plan key.
private struct TasteLeafCard: View {
    let card: TasteCard
    let metrics: TasteMetrics
    var onFeedback: ((TasteCard, DiscoverFeedback) -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.tasteGerman) private var germanOverride
    @Environment(\.kuroZoomNamespace) private var zoomNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var zoomID: String? {
        guard zoomNamespace != nil, !reduceMotion else { return nil }
        return "taste-\(card.id)"
    }

    var body: some View {
        let german = germanOverride ?? KuroLocale.isGerman
        return VStack(alignment: .leading, spacing: 0) {
            TasteOpenButton(card: card, zoomSourceID: zoomID) {
                VStack(alignment: .leading, spacing: 0) {
                    TasteArt(url: card.media.imageURL, well: .white, seedHex: card.media.coverImageColor)
                        .padding(10)
                        .modifier(TasteLeafArtSize(height: dynamicTypeSize.isAccessibilitySize ? nil : metrics.leafArtHeight))
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.10), lineWidth: 1))
                        .kuroZoomSource(zoomID)
                        .background(alignment: .topLeading) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(Color(hex: "E4E4E6"))
                                    .offset(x: 2, y: 2)
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(Color(hex: "FAFAFA"))
                                    .padding(1)
                                    .offset(x: 2, y: 2)
                            }
                        }
                    VStack(alignment: .leading, spacing: 0) {
                        if let kind = TastePageCopy.kind(format: card.media.formatRaw, genres: card.media.genres, german: german) {
                            TasteType.kind(kind, size: 9, tracking: 0.2)
                        }
                        if let because = TastePageCopy.becauseLine(seedTitle: card.provenance, german: german) {
                            TasteType.because(because)
                                .padding(.top, 5)
                        }
                        TasteType.title(card.media.title, size: metrics.compact ? 18 : 20, tracking: -0.5)
                            .padding(.top, 7)
                        if let premise = card.premise {
                            TasteType.premise(premise, size: 11, lineSpacing: 2.8)
                                .padding(.top, 8)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 14)
                    .padding(.bottom, 14)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                TastePlanKey(card: card, variant: .leaf, compact: metrics.compact)
                if let onFeedback {
                    TasteFeedbackKey(card: card, compact: true) { feedback in
                        onFeedback(card, feedback)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Secondary recommendation feedback menu ("Already seen / read" or "Not for me") beside `TastePlanKey`.
private struct TasteFeedbackKey: View {
    let card: TasteCard
    let compact: Bool
    let onFeedback: (DiscoverFeedback) -> Void

    @Environment(\.tasteGerman) private var germanOverride

    var body: some View {
        let german = germanOverride ?? KuroLocale.isGerman
        let seenTitle = card.media.kind == .manga
            ? (german ? "Schon gelesen" : "Already read")
            : (german ? "Schon gesehen" : "Already seen")
        let passTitle = german ? "Nicht mein Fall" : "Not for me"
        let size: CGFloat = compact ? 34 : 36
        Menu {
            Button {
                KuroAccessibility.impactHaptic(.light)
                onFeedback(.seenIt)
            } label: {
                Label(seenTitle, systemImage: "eye")
            }
            Button {
                KuroAccessibility.impactHaptic(.light)
                onFeedback(.notInterested)
            } label: {
                Label(passTitle, systemImage: "hand.thumbsdown")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.kuroInkSecondary)
                .frame(width: size, height: size)
                .background(Color.kuroControlFill, in: Circle())
                .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                .frame(width: compact ? 36 : 44, height: 44)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(KuroPressStyle(pressedScale: 0.95))
        .accessibilityLabel(german ? "Empfehlung bewerten" : "Feedback on recommendation")
    }
}

/// The story card's separate Plan key: the label, then a bookmark. Planned: dark face, white ink.
struct TastePlanKey: View {
    enum Variant { case landscape, portrait, leaf }

    let card: TasteCard
    let variant: Variant
    var compact: Bool = false
    /// Discover (2026-11-04, R4/D6): after the durable save the bookmark gives way to a stamped ✓
    /// (`kuroConfirmStamp` / `kuroRestore`) with success feedback; a failed save restores with warning
    /// feedback. Off by default, so Taste and Home keep their pixels.
    var stampsOnConfirm: Bool = false

    @Environment(LibraryStore.self) private var library
    @Environment(LibraryActions.self) private var libraryActions
    @Environment(\.kuroRoutes) private var routes
    @Environment(GuestSession.self) private var guest: GuestSession?
    @Environment(\.tasteGerman) private var germanOverride
    /// The page's Plan controller (`tastePlanHost`); a key outside any host keeps its own, and its
    /// result goes to the app banner instead (no Undo there).
    @Environment(TastePlanController.self) private var hostController: TastePlanController?
    @Environment(BannerCenter.self) private var banner: BannerCenter?
    /// The root pager's tap guard: a horizontal swipe that starts on the key must not plan or unplan.
    @Environment(\.kuroSuppressCardTaps) private var suppressCardTaps
    @State private var localController = TastePlanController()
    @State private var showRemoveConfirm = false

    /// Neutral ink on the light face (2026-11-20 gallery pass; the sage #36433a is retired).
    private static let ink = Color.kuroControlInk

    private var status: ListStatus? { library.entry(for: card.key)?.status }

    /// The light face: a quiet neutral fill with a hairline, the same on every card variant.
    private var face: (fill: Color, border: Color) {
        switch variant {
        case .landscape, .portrait: return (Color.kuroControlFill, Color.black.opacity(0.06))
        case .leaf: return (Color.white, Color.black.opacity(0.14))
        }
    }

    private var savedFace: Color { Color.kuroControlInk }

    var body: some View {
        let entry = library.entry(for: card.key)
        let status = entry?.status
        let action = TastePlanAction.action(for: entry)
        let saved = status != nil
        let german = germanOverride ?? KuroLocale.isGerman
        let controller = hostController ?? localController
        Group {
            if guest?.isGuest == true || !Self.acceptsTap(suppressCardTaps: suppressCardTaps) {
                Button {
                    guard Self.acceptsTap(suppressCardTaps: suppressCardTaps) else { return }
                    KuroAccessibility.impactHaptic(.light)
                    _ = GuestGate.allows(.plan(card.key, title: card.media.title), guest: guest, routes: routes)
                } label: {
                    keyFace(status: status, saved: saved, german: german, controller: controller)
                }
                .buttonStyle(KuroPressStyle(pressedScale: 0.97))
            } else {
                Menu {
                    DiscoverPlanKey.statusMenuContent(
                        card: card,
                        entry: entry,
                        status: status,
                        library: library,
                        libraryActions: libraryActions,
                        controller: controller,
                        routes: routes,
                        german: german,
                        onRequestNonBareRemove: { showRemoveConfirm = true }
                    )
                } label: {
                    keyFace(status: status, saved: saved, german: german, controller: controller)
                }
                .menuStyle(.button)
                .buttonStyle(KuroPressStyle(pressedScale: 0.97))
            }
        }
        .accessibilityLabel(Self.spokenLabel(action: action, title: card.media.title, german: german))
        .accessibilityAddTraits(status != nil ? [.isSelected] : [])
        .confirmationDialog(
            german ? "„\(card.media.title)“ von deiner Liste entfernen?"
                   : "Remove “\(card.media.title)” from your list?",
            isPresented: $showRemoveConfirm,
            titleVisibility: .visible
        ) {
            Button(german ? "Entfernen" : "Remove", role: .destructive) {
                controller.removeEntry(card, library: library, actions: libraryActions, german: german, forceNonBare: true)
            }
            Button(german ? "Abbrechen" : "Cancel", role: .cancel) {}
        } message: {
            Text(german ? "Status, Fortschritt und Notizen werden gelöscht."
                        : "Your status, progress and notes will be deleted.")
        }
        .onChange(of: localController.toast?.id) { _, _ in
            guard hostController == nil, let message = localController.toast?.message else { return }
            banner?.show(message)
        }
    }

    @ViewBuilder
    private func keyFace(status: ListStatus?, saved: Bool, german: Bool, controller: TastePlanController) -> some View {
        HStack(spacing: 5) {
            Text(TastePageCopy.planLabel(medium: card.media.kind, status: status, german: german))
                .font(.kuroCustom(variant == .leaf ? (compact ? 10 : 11) : 12, weight: .semibold,
                                  relativeTo: .caption1, maxSize: 20))
                .lineLimit(1)
                .minimumScaleFactor(variant == .leaf ? 0.72 : 0.85)
            Spacer(minLength: variant == .leaf ? 2 : 4)
            if stampsOnConfirm {
                let stamp = Self.stampTokens(controller.stampCounts[card.key])
                ZStack {
                    Image(systemName: saved ? "checkmark" : "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .kuroRestore(trigger: stamp.restore)
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .kuroConfirmStamp(trigger: stamp.confirm)
                }
                .frame(width: variant == .leaf ? 16 : 26, height: 28)
                .accessibilityHidden(true)
                .sensoryFeedback(.success, trigger: stamp.confirm)
                .sensoryFeedback(.warning, trigger: stamp.failure)
            } else {
                Image(systemName: saved ? "checkmark" : "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: variant == .leaf ? 16 : 26, height: 28)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(saved ? Color.kuroControlInk : Color.white)
        .padding(.horizontal, variant == .leaf ? (compact ? 10 : 12) : 14)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background {
            if saved {
                Color.kuroControlFill
            } else {
                KuroBlurredArtworkFill(
                    raw: card.bannerURL ?? card.media.imageURL,
                    top: Color(hex: "222634"),
                    bottom: Color(hex: "151821"),
                    leadingScrim: 0.54,
                    trailingScrim: 0.34
                )
            }
        }
        .clipShape(Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    saved ? Color.kuroControlInk.opacity(0.22) : Color.white.opacity(0.18),
                    lineWidth: 1
                )
        )
        .contentShape(Capsule(style: .continuous))
        .kuroAnimation(KuroMotion.contact, value: saved)
    }

    /// The stamp triggers of one title (pure; DUpreviewTests): `confirm` changes on each added plan,
    /// `failure` on each failed write, `restore` on either (the bookmark gives way to the ✓ and comes
    /// back; on failure it blinks back). All 0 until the first result; never decreasing.
    static func stampTokens(_ count: TastePlanController.StampCount?) -> (confirm: Int, failure: Int, restore: Int) {
        let count = count ?? TastePlanController.StampCount()
        return (count.added, count.failed, count.added + count.failed)
    }

    /// The key writes to the library, so it honours the pager's tap suppression like every card tap
    /// (the `.edit` route is gated again by `KuroPagerTapGate`; plan / unplan are not routes).
    static func acceptsTap(suppressCardTaps: Bool) -> Bool { !suppressCardTaps }

    static func spokenLabel(action: TastePlanAction, title: String, german: Bool) -> String {
        switch action {
        case .plan: return german ? "\(title) vormerken" : "Plan \(title)"
        case .unplan: return german ? "Geplant. \(title) aus Geplant entfernen" : "Planned. Remove \(title) from Planned"
        case .edit: return german ? "\(title) ist auf deiner Liste. Listeneintrag bearbeiten"
                                  : "\(title) is on your list. Edit list entry"
        }
    }
}

// MARK: - Loading and footer

/// Loading: blocks in the story cards' shape with the travelling scrub line (branded state family).
private struct TasteStorySkeleton: View {
    let medium: MediaKind
    let metrics: TasteMetrics

    /// Black at 0.08: visible on the white story cards and on both canvases (`kuroCanvasQuiet` vanished
    /// on the manga canvas, #F6F6F6 on #F5F5F3).
    private var block: Color { Color.kuroBlack08 }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.listSpacing) {
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(block).frame(width: 190, height: 24)
                .padding(.bottom, 1)
            if medium == .manga {
                HStack(alignment: .top, spacing: metrics.mangaColumnSpacing) {
                    ForEach(0..<2, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 10) {
                            Rectangle().fill(Color.white).aspectRatio(2 / 3, contentMode: .fit)
                                .overlay(Rectangle().strokeBorder(Color.black.opacity(0.10), lineWidth: 1))
                            line(width: 90, height: 9)
                            line(width: nil, height: 16)
                            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(block).frame(height: 44)
                        }
                    }
                }
            } else {
                ForEach(0..<2, id: \.self) { _ in
                    HStack(alignment: .top, spacing: metrics.portraitCopyLeading) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(block)
                            .frame(width: metrics.portraitArtWidth, height: 180)
                        VStack(alignment: .leading, spacing: 10) {
                            line(width: 80, height: 9)
                            line(width: nil, height: 18)
                            line(width: 120, height: 10)
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(block).frame(height: 44)
                        }
                        .padding(.vertical, 12)
                    }
                    .padding(8)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
                }
            }
            KuroScrubLine().frame(maxWidth: 96)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(KuroBrandedCopy.loadingLabel(german: KuroLocale.isGerman))
    }

    private func line(width: CGFloat?, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
            .fill(block)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }
}

/// The page footer (`.app-end`): "Your pace. Your place." and the KURO mark.
struct TasteFooter: View {
    @Environment(\.tasteGerman) private var germanOverride

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text((germanOverride ?? KuroLocale.isGerman) ? "Dein Tempo. Dein Ort." : "Your pace. Your place.")
            Spacer(minLength: 8)
            Text(verbatim: "KURO")
                .fontWeight(.bold)
                .tracking(2)
                .accessibilityHidden(true)
        }
        .font(.kuroCustom(10, relativeTo: .caption2, maxSize: 18))
        // A step deeper than `kuroMuted` (#696c6b), for the same reason as `TasteType.premiseInk`.
        .foregroundStyle(Color(hex: "6B6B6B"))
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 28)
    }
}

// MARK: - Inline Taste Deck Mode & Swipeable Card Stage (Build 29 WS6)

enum TasteBrowseMode: String, CaseIterable {
    case deck
    case feed
}

nonisolated enum TasteDeckCopy {
    static func skipLabel(german: Bool) -> String {
        german ? "Überspringen" : "Skip"
    }

    static func skipBadge(german: Bool) -> String {
        german ? "ÜBERSPRINGEN" : "SKIP"
    }

    static func passLabel(german: Bool) -> String {
        german ? "Überspringen" : "Pass"
    }

    static func passBadge(german: Bool) -> String {
        german ? "ÜBERSPRINGEN" : "PASS"
    }

    static func notForMeLabel(german: Bool) -> String {
        german ? "Nichts für mich" : "Not for me"
    }

    static func notForMeBadge(german: Bool) -> String {
        german ? "NICHTS FÜR MICH" : "NOT FOR ME"
    }

    static func leaningsButton(german: Bool) -> String {
        german ? "Geschmack" : "Leanings"
    }

    static func swipeHint(medium: MediaKind, german: Bool) -> String {
        switch (medium, german) {
        case (.anime, false): return "← Pass · ↓ Not for me · ↑ Watching · → Plan"
        case (.manga, false): return "← Pass · ↓ Not for me · ↑ Reading · → Plan"
        case (.anime, true): return "← Überspringen · ↓ Nichts für mich · ↑ Schaue · → Planen"
        case (.manga, true): return "← Überspringen · ↓ Nichts für mich · ↑ Lese · → Planen"
        }
    }
}

@MainActor
@Observable
final class TasteInlineDeckController {
    struct UndoRecord {
        let card: TasteDeckCard
        let previousEntry: LibraryEntry?
        let createdEntry: Bool
    }

    var pool: [TasteDeckCard] = []
    var seenKeys: Set<String> = []
    var isLoading = false
    var loadFailed = false
    var isExhausted = false
    var lastUndo: UndoRecord? = nil
    var judgedCount: Int = 0
    var lastSignalAt: Date? = nil

    @ObservationIgnored private var accountId: String?
    @ObservationIgnored private var emptyRetryCountByMedium: [MediaKind: Int] = [:]

    func resetIfAccountChanged(_ newAccountId: String?) {
        let normalized = newAccountId?.lowercased()
        guard accountId != normalized else { return }
        accountId = normalized
        pool = []
        seenKeys = []
        isLoading = false
        loadFailed = false
        isExhausted = false
        lastUndo = nil
        judgedCount = 0
        lastSignalAt = nil
        emptyRetryCountByMedium = [:]
    }

    func queue(for medium: MediaKind) -> [TasteDeckCard] {
        pool.filter {
            $0.mediaType.lowercased() == medium.rawValue && !seenKeys.contains($0.stableKey)
        }
    }

    func ensureLoaded(for medium: MediaKind, taste: TasteStore, accountId: String?) async {
        resetIfAccountChanged(accountId)
        guard !isLoading, !isExhausted else { return }
        guard queue(for: medium).count <= 3 else { return }
        guard (emptyRetryCountByMedium[medium] ?? 0) < 2 else { return }
        await refresh(for: medium, taste: taste, force: false)
    }

    func refresh(for medium: MediaKind, taste: TasteStore, force: Bool) async {
        guard !isLoading else { return }
        if force {
            isExhausted = false
            loadFailed = false
            emptyRetryCountByMedium[medium] = 0
        }
        isLoading = true
        defer { isLoading = false }
        let prefix = "\(medium.rawValue)-"
        let excludedIds: [Int] = Array(Set(
            pool.filter { $0.mediaType.lowercased() == medium.rawValue }.map(\.mediaId)
            + seenKeys.compactMap { $0.hasPrefix(prefix) ? Int($0.dropFirst(prefix.count)) : nil }
        ))
        let fetched = await taste.fetchTasteDeckBatchV3(medium: medium, limit: 24, excludeIds: excludedIds)
        guard let fetched else {
            loadFailed = true
            return
        }
        loadFailed = false
        if fetched.isEmpty {
            isExhausted = true
            return
        }
        let existingKeys = Set(pool.map(\.stableKey))
        let fresh = fetched.filter { !existingKeys.contains($0.stableKey) && !seenKeys.contains($0.stableKey) }
        pool.append(contentsOf: fresh)
        let matchingNew = fresh.filter { $0.mediaType.lowercased() == medium.rawValue }.count
        if matchingNew == 0 {
            emptyRetryCountByMedium[medium, default: 0] += 1
        } else {
            emptyRetryCountByMedium[medium] = 0
        }
    }

    func pass(_ card: TasteDeckCard, taste: TasteStore) {
        seenKeys.insert(card.stableKey)
        judgedCount += 1
        lastSignalAt = Date()
        lastUndo = UndoRecord(card: card, previousEntry: nil, createdEntry: false)
        taste.submitSignal(mediaType: card.mediaType, mediaId: card.mediaId, action: .pass)
        Task { [weak self] in
            guard let self else { return }
            let medium: MediaKind = card.mediaType.uppercased() == "MANGA" ? .manga : .anime
            await self.ensureLoaded(for: medium, taste: taste, accountId: self.accountId)
        }
    }

    func skip(_ card: TasteDeckCard, taste: TasteStore) {
        seenKeys.insert(card.stableKey)
        judgedCount += 1
        lastSignalAt = Date()
        lastUndo = UndoRecord(card: card, previousEntry: nil, createdEntry: false)
        taste.submitSignal(mediaType: card.mediaType, mediaId: card.mediaId, action: .skip)
        Task { [weak self] in
            guard let self else { return }
            let medium: MediaKind = card.mediaType.uppercased() == "MANGA" ? .manga : .anime
            await self.ensureLoaded(for: medium, taste: taste, accountId: self.accountId)
        }
    }

    func track(
        _ card: TasteDeckCard,
        to status: ListStatus,
        library: LibraryStore,
        actions: LibraryActions,
        taste: TasteStore,
        plans: TastePlanController,
        german: Bool
    ) {
        let kind: MediaKind = card.mediaType.uppercased() == "MANGA" ? .manga : .anime
        let key = MediaKey(kind: kind, id: card.mediaId)
        guard let account = actions.accountSession.current else { return }
        let previous = library.entry(for: key)
        seenKeys.insert(card.stableKey)
        judgedCount += 1
        lastSignalAt = Date()
        lastUndo = UndoRecord(card: card, previousEntry: previous, createdEntry: previous == nil)
        let signalAction: TasteDeckAction = status == .planning ? .love : .known
        taste.submitSignal(mediaType: card.mediaType, mediaId: card.mediaId, action: signalAction)

        plans.showFeedbackToast(TastePlanCopy.statusMessage(status, kind: kind, german: german), holdSeconds: 2.0, isDeckUndo: true) { [weak self] in
            self?.undo(actions: actions, taste: taste)
        }

        let autoTotal: Int? = {
            guard status == .completed, (previous == nil || previous?.progress == 0) else { return nil }
            let total = kind == .manga ? card.chapters : card.episodes
            return (total ?? 0) > 0 ? total : nil
        }()

        Task { @MainActor [weak self] in
            let outcome: LibraryOutcome
            if let total = autoTotal {
                outcome = await actions.apply(
                    LibraryEdit(status: .set(.completed), progress: .set(total)),
                    to: key,
                    createIfMissing: .completed
                )
            } else if previous == nil {
                outcome = await actions.save(key, status: status)
            } else {
                outcome = await actions.apply(LibraryEdit(status: .set(status)), to: key, createIfMissing: status)
            }
            guard let self else { return }
            if actions.accountSession.isCurrent(account), case .failed = outcome {
                plans.dismiss()
            }
            await self.ensureLoaded(for: kind, taste: taste, accountId: self.accountId)
        }
    }

    func undo(actions: LibraryActions, taste: TasteStore) {
        guard let record = lastUndo else { return }
        lastUndo = nil
        seenKeys.remove(record.card.stableKey)
        judgedCount = max(0, judgedCount - 1)
        lastSignalAt = Date()
        if !pool.contains(where: { $0.stableKey == record.card.stableKey }) {
            pool.insert(record.card, at: 0)
        } else if let idx = pool.firstIndex(where: { $0.stableKey == record.card.stableKey }) {
            let moved = pool.remove(at: idx)
            pool.insert(moved, at: 0)
        }
        taste.submitSignal(mediaType: record.card.mediaType, mediaId: record.card.mediaId, action: .retract)

        let kind: MediaKind = record.card.mediaType.uppercased() == "MANGA" ? .manga : .anime
        let key = MediaKey(kind: kind, id: record.card.mediaId)
        Task { @MainActor in
            if record.createdEntry {
                _ = await actions.remove(key)
            } else if let prev = record.previousEntry {
                _ = await actions.apply(
                    LibraryEdit(status: .set(prev.status), progress: .set(prev.progress)),
                    to: key,
                    createIfMissing: prev.status
                )
            }
        }
    }
}

private struct TasteModeSwitch: View {
    @Binding var mode: TasteBrowseMode
    let german: Bool

    var body: some View {
        HStack(spacing: 6) {
            modePill(.deck, label: "Deck")
            modePill(.feed, label: "Feed")
        }
    }

    private func modePill(_ target: TasteBrowseMode, label: String) -> some View {
        let selected = mode == target
        return Button {
            KuroAccessibility.selectionHaptic()
            mode = target
        } label: {
            Text(label.uppercased())
                .font(.kuroCustom(9.5, weight: selected ? .semibold : .medium, relativeTo: .caption2, maxSize: 16))
                .tracking(1.05)
                .foregroundStyle(selected ? Color.kuroCanvasHome : Color.kuroInk)
                .padding(.horizontal, 12)
                .frame(minHeight: 30)
                .background(
                    Capsule(style: .continuous)
                        .fill(selected ? Color.kuroInk : Color.kuroPaper)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(selected ? Color.kuroInk : Color.kuroLine, lineWidth: 1)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Pure touch-zone policy for `TasteSwipeDeckStage`: keeps "More info" taps strictly on explicit
/// info controls while leaving the left and right edges free for swiping.
nonisolated enum TasteDeckTouchZones {
    static let sideSwipeStripWidth: CGFloat = 52
    static let outerEdgeGuardWidth: CGFloat = 18

    static func isInSideSwipeZone(localX: CGFloat, cardWidth: CGFloat) -> Bool {
        guard cardWidth > sideSwipeStripWidth * 2 else { return false }
        return localX <= sideSwipeStripWidth || localX >= cardWidth - sideSwipeStripWidth
    }

    static func cardShouldClaimDrag(startLocalX: CGFloat, cardWidth: CGFloat, compactContainer: Bool) -> Bool {
        guard cardWidth > outerEdgeGuardWidth * 2 else { return false }
        guard compactContainer else { return true }
        return startLocalX > outerEdgeGuardWidth && startLocalX < cardWidth - outerEdgeGuardWidth
    }

    static func shouldBeginCardPan(
        startLocalX: CGFloat,
        cardWidth: CGFloat,
        compactContainer: Bool,
        translation: CGPoint,
        velocity: CGPoint,
        allowDownwardSwipe: Bool = false
    ) -> Bool {
        guard cardShouldClaimDrag(startLocalX: startLocalX, cardWidth: cardWidth, compactContainer: compactContainer) else {
            return false
        }
        if !allowDownwardSwipe {
            // Scroll-hosted containers keep downward drags reserved for vertical scrolling.
            let movingDown = velocity.y > 0 || (velocity.y == 0 && translation.y > 0)
            if movingDown && abs(velocity.y) > abs(velocity.x) * 1.15 && abs(translation.y) > abs(translation.x) * 1.1 {
                return false
            }
        }
        return true
    }

    static func editorialSynopsis(_ raw: String) -> String {
        guard let first = raw.first, first.isLowercase else { return raw }
        return String(first).uppercased() + raw.dropFirst()
    }
}

@MainActor
@Observable
private final class TasteDeckDragState {
    var offset: CGSize = .zero
    var isDragging: Bool = false
}

private struct TasteDeckActionBadge: View {
    let label: String
    let opacity: Double

    var body: some View {
        Text(label)
            .font(.kuroCustom(12, weight: .bold, relativeTo: .caption1, maxSize: 20))
            .tracking(1.4)
            .foregroundStyle(Color.kuroCanvasHome)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.kuroInk, in: Capsule(style: .continuous))
            .scaleEffect(0.92 + 0.08 * opacity)
            .opacity(opacity)
            .padding(14)
            .allowsHitTesting(false)
    }
}

private struct TasteDeckTopCardDragModifier: ViewModifier {
    let dragState: TasteDeckDragState
    let medium: MediaKind
    let german: Bool
    let reduceMotion: Bool
    let isUndoingTop: Bool
    let undoFlyInOffset: CGSize
    let undoFlyInOpacity: Double

    private var liveBadge: (label: String, opacity: Double)? {
        let offset = dragState.offset
        if offset.width < -20 && abs(offset.width) >= abs(offset.height) * 0.8 {
            let progress = min(1.0, Double((-offset.width - 20) / 65.0))
            return (TasteDeckCopy.passBadge(german: german), progress)
        }
        if offset.height > 24 && abs(offset.height) > abs(offset.width) {
            let progress = min(1.0, Double((offset.height - 24) / 65.0))
            return (TasteDeckCopy.notForMeBadge(german: german), progress)
        }
        if offset.width > 20 && abs(offset.width) >= abs(offset.height) * 0.8 {
            let progress = min(1.0, Double((offset.width - 20) / 65.0))
            return (german ? "PLANEN" : "PLAN", progress)
        }
        if offset.height < -24 && abs(offset.height) > abs(offset.width) {
            let progress = min(1.0, Double((-offset.height - 24) / 65.0))
            let label = medium == .manga
                ? (german ? "LESE" : "READING")
                : (german ? "SCHAUE" : "WATCHING")
            return (label, progress)
        }
        return nil
    }

    func body(content: Content) -> some View {
        let activeOffset: CGSize = isUndoingTop ? undoFlyInOffset : dragState.offset
        let activeTilt: Double = !reduceMotion ? Double(activeOffset.width / 20) : 0
        let activeOpacity: Double = isUndoingTop ? undoFlyInOpacity : 1.0
        let badge = isUndoingTop ? nil : liveBadge

        content
            .offset(activeOffset)
            .rotationEffect(.degrees(activeTilt))
            .opacity(activeOpacity)
            .overlay(alignment: .topTrailing) {
                if let badge, badge.opacity > 0.02 {
                    TasteDeckActionBadge(label: badge.label, opacity: badge.opacity)
                }
            }
    }
}

private struct TasteDeckUnderCardDragModifier: ViewModifier {
    let index: Int
    let dragState: TasteDeckDragState

    func body(content: Content) -> some View {
        let dragProgress = min(1.0, hypot(dragState.offset.width, dragState.offset.height) / 140.0)
        let cardScale: CGFloat = index == 1 ? (0.955 + 0.045 * dragProgress) : (0.915 + 0.04 * dragProgress)
        let cardYOffset: CGFloat = index == 1 ? (10.0 * (1.0 - dragProgress)) : (19.0 - 9.0 * dragProgress)
        let cardOpacity: Double = index == 1 ? (0.88 + 0.12 * dragProgress) : (0.68 + 0.20 * dragProgress)
        content
            .scaleEffect(cardScale)
            .offset(y: cardYOffset)
            .opacity(cardOpacity)
    }
}

#if canImport(UIKit)
private struct TasteCardPanOverlay: UIViewRepresentable {
    let cardId: String
    let isEnabled: Bool
    let compactContainer: Bool
    var allowDownwardSwipe: Bool = true
    let onDragStarted: () -> Void
    let onDragChanged: (CGSize) -> Void
    let onDragEnded: (_ dx: CGFloat, _ dy: CGFloat, _ predictedDx: CGFloat, _ predictedDy: CGFloat) -> Void
    let onDragCancelled: () -> Void

    final class AnchorView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.attachIfNeeded(for: self)
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            coordinator?.attachIfNeeded(for: self)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isOpaque = false
        view.coordinator = context.coordinator
        context.coordinator.boundsView = view
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.parent = self
        uiView.coordinator = context.coordinator
        context.coordinator.boundsView = uiView
        context.coordinator.attachIfNeeded(for: uiView)
        context.coordinator.panRecognizer?.isEnabled = isEnabled
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: TasteCardPanOverlay
        weak var boundsView: UIView?
        weak var attachedView: UIView?
        var panRecognizer: UIPanGestureRecognizer?
        private var dragStartTranslation: CGPoint = .zero
        private var isTracking = false

        init(parent: TasteCardPanOverlay) {
            self.parent = parent
        }

        func attachIfNeeded(for boundsView: UIView) {
            self.boundsView = boundsView
            guard boundsView.window != nil,
                  let target = nearestTouchHost(from: boundsView) ?? boundsView.superview else {
                return
            }
            if attachedView === target, panRecognizer != nil {
                return
            }
            detach()

            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.cancelsTouchesInView = true
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            pan.isEnabled = parent.isEnabled
            target.addGestureRecognizer(pan)
            panRecognizer = pan
            attachedView = target
        }

        func detach() {
            if let attachedView, let panRecognizer {
                attachedView.removeGestureRecognizer(panRecognizer)
            }
            panRecognizer = nil
            attachedView = nil
            isTracking = false
            dragStartTranslation = .zero
        }

        private func nearestTouchHost(from leaf: UIView) -> UIView? {
            var cursor = leaf.superview
            var candidate: UIView?
            while let view = cursor {
                if view is UIWindow { break }
                if view.isUserInteractionEnabled {
                    candidate = view
                    if String(describing: type(of: view)).contains("UIHosting") {
                        return view
                    }
                }
                cursor = view.superview
            }
            return candidate
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard parent.isEnabled,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let boundsView,
                  let window = boundsView.window,
                  boundsView.bounds.width > 1 else {
                return false
            }
            let globalFrame = boundsView.convert(boundsView.bounds, to: nil)
            guard globalFrame.intersects(window.bounds) else {
                return false
            }
            let translation = pan.translation(in: boundsView)
            let velocity = pan.velocity(in: boundsView)
            let location = pan.location(in: boundsView)
            let startPoint = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            guard boundsView.bounds.contains(startPoint) else {
                return false
            }
            return TasteDeckTouchZones.shouldBeginCardPan(
                startLocalX: startPoint.x,
                cardWidth: boundsView.bounds.width,
                compactContainer: parent.compactContainer,
                translation: translation,
                velocity: velocity,
                allowDownwardSwipe: parent.allowDownwardSwipe
            )
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer !== gestureRecognizer
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let boundsView else { return }
            let translation = pan.translation(in: boundsView)
            let velocity = pan.velocity(in: boundsView)

            switch pan.state {
            case .began:
                dragStartTranslation = translation
                isTracking = true
                parent.onDragStarted()
                parent.onDragChanged(.zero)
            case .changed:
                guard isTracking else { return }
                let delta = CGSize(
                    width: translation.x - dragStartTranslation.x,
                    height: translation.y - dragStartTranslation.y
                )
                parent.onDragChanged(delta)
            case .ended:
                guard isTracking else { return }
                let dx = translation.x - dragStartTranslation.x
                let dy = translation.y - dragStartTranslation.y
                let predictedDx = dx + velocity.x * 0.18
                let predictedDy = dy + velocity.y * 0.18
                isTracking = false
                dragStartTranslation = .zero
                parent.onDragEnded(dx, dy, predictedDx, predictedDy)
            case .cancelled, .failed:
                let wasTracking = isTracking
                isTracking = false
                dragStartTranslation = .zero
                if wasTracking {
                    parent.onDragCancelled()
                }
            default:
                break
            }
        }
    }
}
#else
private struct TasteCardPanOverlay: View {
    let cardId: String
    let isEnabled: Bool
    let compactContainer: Bool
    var allowDownwardSwipe: Bool = true
    let onDragStarted: () -> Void
    let onDragChanged: (CGSize) -> Void
    let onDragEnded: (_ dx: CGFloat, _ dy: CGFloat, _ predictedDx: CGFloat, _ predictedDy: CGFloat) -> Void
    let onDragCancelled: () -> Void
    var body: some View { Color.clear }
}
#endif

private struct TasteSwipeDeckStage: View {
    private enum DeckExitDirection: Equatable {
        case left
        case right
        case up
        case down
        case upRight

        func exitOffset(width: CGFloat, height: CGFloat) -> CGSize {
            switch self {
            case .left: return CGSize(width: -(width + 140), height: 28)
            case .right: return CGSize(width: width + 140, height: -18)
            case .up: return CGSize(width: 0, height: -(height + 160))
            case .down: return CGSize(width: 0, height: height + 160)
            case .upRight: return CGSize(width: width * 0.72, height: -(height * 0.80))
            }
        }

        func undoEntryOffset(width: CGFloat, height: CGFloat) -> CGSize {
            switch self {
            case .left: return CGSize(width: -width * 0.65, height: 18)
            case .right: return CGSize(width: width * 0.65, height: -14)
            case .up: return CGSize(width: 0, height: -height * 0.55)
            case .down: return CGSize(width: 0, height: height * 0.55)
            case .upRight: return CGSize(width: width * 0.50, height: -height * 0.45)
            }
        }

        var exitRotation: Double {
            switch self {
            case .left: return -11
            case .right: return 11
            case .up: return 3
            case .down: return 0
            case .upRight: return 9
            }
        }
    }

    private struct DepartingDeckCard: Identifiable {
        let id = UUID()
        let card: TasteDeckCard
        let direction: DeckExitDirection
        let badgeLabel: String?
        let startOffset: CGSize
        let startRotation: Double
        var launched: Bool = false
    }

    let medium: MediaKind
    let controller: TasteInlineDeckController
    let plans: TastePlanController
    let german: Bool
    let onPass: (TasteDeckCard) -> Void
    let onSkip: (TasteDeckCard) -> Void
    let onTrack: (TasteDeckCard, ListStatus) -> Void
    let onUndo: () -> Void
    let onRefresh: () -> Void
    let onOpen: (TasteDeckCard) -> Void
    let onOpenLeanings: () -> Void

    @Environment(LibraryStore.self) private var library
    @Environment(LibraryActions.self) private var libraryActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var dragState = TasteDeckDragState()
    @State private var departingCards: [DepartingDeckCard] = []
    @State private var lastExitDirection: DeckExitDirection = .right
    @State private var undoFlyInCardId: String? = nil
    @State private var undoFlyInOffset: CGSize = .zero
    @State private var undoFlyInOpacity: Double = 1.0
    @State private var deckCardSize: CGSize = CGSize(width: 340, height: 460)

    private var cards: [TasteDeckCard] { controller.queue(for: medium) }
    private var topToastShowsUndo: Bool {
        guard let toast = plans.toast else { return false }
        return toast.undo != nil || toast.hasCustomUndo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(german ? "KURATIERTES DECK" : "TASTE DECK")
                    .font(.kuroCustom(9, weight: .semibold, relativeTo: .caption2, maxSize: 16))
                    .tracking(1.2)
                    .foregroundStyle(Color.kuroMuted)
                if controller.judgedCount > 0 {
                    Text(german ? "· \(controller.judgedCount) bewertet" : "· \(controller.judgedCount) judged")
                        .font(.kuroCustom(9.5, weight: .medium, relativeTo: .caption2, maxSize: 16))
                        .monospacedDigit()
                        .foregroundStyle(Color.kuroInkSecondary)
                }
                Spacer(minLength: 8)
                Button {
                    KuroAccessibility.selectionHaptic()
                    onOpenLeanings()
                } label: {
                    Label(TasteDeckCopy.leaningsButton(german: german), systemImage: "sparkles")
                        .font(.kuroCustom(11, weight: .medium, relativeTo: .caption1, maxSize: 18))
                        .foregroundStyle(Color.kuroInk)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 34)
                        .background(Color.kuroPaper, in: Capsule(style: .continuous))
                        .overlay(Capsule(style: .continuous).strokeBorder(Color.kuroLine, lineWidth: 0.75))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(KuroPressStyle(pressedScale: 0.95))
                .accessibilityIdentifier("taste.leanings")

                if controller.lastUndo != nil && !topToastShowsUndo {
                    Button {
                        KuroAccessibility.selectionHaptic()
                        triggerAnimatedUndo()
                    } label: {
                        Label(german ? "Rückgängig" : "Undo", systemImage: "arrow.uturn.backward")
                            .font(.kuroCustom(11, weight: .medium, relativeTo: .caption1, maxSize: 20))
                            .foregroundStyle(Color.kuroInk)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 36)
                            .background(Color.kuroPaper, in: Capsule(style: .continuous))
                            .overlay(Capsule(style: .continuous).strokeBorder(Color.kuroLine, lineWidth: 0.75))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(KuroPressStyle(pressedScale: 0.95))
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: topToastShowsUndo)

            ZStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    if let top = cards.first {
                        GeometryReader { cardGeo in
                            let stackHeight = max(280, cardGeo.size.height)
                            ZStack(alignment: .top) {
                                deckStack(Array(cards.prefix(3)), size: CGSize(width: cardGeo.size.width, height: stackHeight))
                                    .kuroSwipeExclusionZone()

                                // Departing cards animate smoothly in an independent non-blocking layer so
                                // the promoted card underneath is immediately interactive at 120 Hz.
                                ForEach(departingCards) { departing in
                                    let targetOffset = departing.direction.exitOffset(width: cardGeo.size.width, height: stackHeight)
                                    deckCardView(
                                        departing.card,
                                        isTop: true,
                                        height: max(240, stackHeight - 10),
                                        forcedBadge: departing.badgeLabel,
                                        badgeOpacity: 1.0
                                    )
                                    .offset(departing.launched && !reduceMotion ? targetOffset : departing.startOffset)
                                    .rotationEffect(.degrees(departing.launched && !reduceMotion ? departing.direction.exitRotation : departing.startRotation))
                                    .scaleEffect(departing.launched ? (reduceMotion ? 0.98 : 0.94) : 1.0)
                                    .opacity(departing.launched ? 0 : 1)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                                }
                            }
                            .onAppear { deckCardSize = CGSize(width: cardGeo.size.width, height: stackHeight) }
                            .onChange(of: cardGeo.size) { _, newSize in
                                deckCardSize = CGSize(width: newSize.width, height: max(280, newSize.height))
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if controller.judgedCount == 0 {
                            Text(TasteDeckCopy.swipeHint(medium: medium, german: german))
                                .font(.kuroCustom(10.5, weight: .medium, relativeTo: .caption2, maxSize: 16))
                                .foregroundStyle(Color.kuroMuted)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .transition(.opacity)
                                .accessibilityIdentifier("taste.swipeHint")
                        }
                        actionRow(for: top)
                    } else if controller.isLoading {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.kuroPaper)
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.kuroLine, lineWidth: 1))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay { KuroLoadingView(scope: .inline) }
                    } else {
                        Spacer(minLength: 0)
                        VStack(alignment: .leading, spacing: 10) {
                            Text(controller.loadFailed
                                 ? (german ? "Deck gerade nicht erreichbar." : "Deck couldn't load right now.")
                                 : (german ? "Gerade keine neuen Karten im Deck." : "No more deck cards right now."))
                                .font(.kuroBody())
                                .foregroundStyle(Color.kuroInkSecondary)
                            Button(action: onRefresh) {
                                Text(german ? "Deck neu laden" : "Refresh deck")
                                    .font(.kuroCustom(12, weight: .medium, relativeTo: .footnote, maxSize: 22))
                                    .foregroundStyle(Color.kuroInk)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 44)
                                    .background(Color.kuroPaper, in: Capsule(style: .continuous))
                                    .overlay(Capsule(style: .continuous).strokeBorder(Color.kuroLine, lineWidth: 1))
                            }
                            .buttonStyle(KuroPressStyle(pressedScale: 0.96))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .background(Color.kuroPaper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.kuroLine, lineWidth: 1))
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Non-blocking floating confirmation pill anchored cleanly at top of the
                // deck stage — never covers or blocks the 4 bottom action buttons, and stays
                // reachable even after judging the very last card in the deck.
                if let toast = plans.toast {
                    TastePlanToastView(
                        toast: toast,
                        german: german,
                        compactTopPill: true,
                        onUndo: {
                            KuroAccessibility.selectionHaptic()
                            if toast.isDeckUndo {
                                plans.dismiss()
                                triggerAnimatedUndo()
                            } else {
                                plans.triggerUndo(library: library, actions: libraryActions, german: german)
                            }
                        },
                        onDismiss: { plans.dismiss() }
                    )
                    .id(toast.id)
                    .padding(.top, 8)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .onAppear { AccessibilityNotification.Announcement(toast.message).post() }
                }
            }
            .kuroAnimation(KuroMotion.settle, value: plans.toast?.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: medium) { _, _ in
            departingCards.removeAll()
            undoFlyInCardId = nil
            dragState.offset = .zero
            dragState.isDragging = false
        }
        .task(id: cards.prefix(4).map(\.stableKey)) {
            let urls = cards.prefix(4).compactMap(\.imageURL)
            if !urls.isEmpty {
                await ImagePipeline.shared.prefetch(urls: urls, maxPixelSize: 1200)
            }
        }
    }

    private func commitCard(
        _ card: TasteDeckCard,
        direction: DeckExitDirection,
        badge: String,
        fromDrag: Bool,
        action: () -> Void
    ) {
        undoFlyInCardId = nil
        let capturedOffset = dragState.offset
        let startOffset = fromDrag ? capturedOffset : .zero
        let startRotation = fromDrag && !reduceMotion ? Double(capturedOffset.width / 20) : 0
        let departing = DepartingDeckCard(
            card: card,
            direction: direction,
            badgeLabel: badge,
            startOffset: startOffset,
            startRotation: startRotation,
            launched: false
        )
        lastExitDirection = direction
        departingCards.append(departing)
        dragState.offset = .zero
        dragState.isDragging = false

        // Promote card #2 -> #1 smoothly with a spring while immediately unlocking rapid input.
        if reduceMotion {
            action()
        } else {
            withAnimation(KuroMotion.resolve(KuroMotion.settle)) {
                action()
            }
        }

        // Launch the departing card on the next main-actor turn so SwiftUI commits startOffset cleanly.
        let departingId = departing.id
        Task { @MainActor in
            await Task.yield()
            let exitAnimation: Animation = reduceMotion
                ? .easeOut(duration: 0.16)
                : .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.28)
            withAnimation(exitAnimation) {
                if let idx = departingCards.firstIndex(where: { $0.id == departingId }) {
                    departingCards[idx].launched = true
                }
            }
            try? await Task.sleep(for: .milliseconds(310))
            departingCards.removeAll { $0.id == departingId }
        }
    }

    private func triggerAnimatedUndo() {
        guard let undoneCard = controller.lastUndo?.card else {
            onUndo()
            return
        }
        departingCards.removeAll { $0.card.id == undoneCard.id }
        if reduceMotion {
            onUndo()
            return
        }
        undoFlyInCardId = undoneCard.id
        undoFlyInOffset = lastExitDirection.undoEntryOffset(width: deckCardSize.width, height: deckCardSize.height)
        undoFlyInOpacity = 0.0
        onUndo()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(16))
            withAnimation(KuroMotion.resolve(KuroMotion.medium)) {
                undoFlyInOffset = .zero
                undoFlyInOpacity = 1.0
            }
            try? await Task.sleep(for: .milliseconds(380))
            if undoFlyInCardId == undoneCard.id {
                undoFlyInCardId = nil
            }
        }
    }

    private func deckStack(_ visible: [TasteDeckCard], size: CGSize) -> some View {
        let usableHeight = max(240, size.height - 10)
        let topCard = visible.first
        let compactContainer = horizontalSizeClass != .regular
        return ZStack {
            ForEach(Array(visible.enumerated().reversed()), id: \.element.id) { index, card in
                let isTop = index == 0
                let isUndoingTop = isTop && undoFlyInCardId == card.id

                if isTop {
                    deckCardView(card, isTop: true, height: usableHeight)
                        .modifier(TasteDeckTopCardDragModifier(
                            dragState: dragState,
                            medium: medium,
                            german: german,
                            reduceMotion: reduceMotion,
                            isUndoingTop: isUndoingTop,
                            undoFlyInOffset: undoFlyInOffset,
                            undoFlyInOpacity: undoFlyInOpacity
                        ))
                        .contextMenu {
                            Button(role: .destructive) {
                                KuroAccessibility.selectionHaptic()
                                commitCard(card, direction: .down, badge: TasteDeckCopy.notForMeBadge(german: german), fromDrag: false) {
                                    onSkip(card)
                                }
                            } label: {
                                Label(TasteDeckCopy.notForMeLabel(german: german), systemImage: "hand.thumbsdown")
                            }
                            Button {
                                onOpen(card)
                            } label: {
                                Label(german ? "Mehr Infos" : "More info", systemImage: "info.circle")
                            }
                        }
                        .accessibilityAction(named: TasteDeckCopy.notForMeLabel(german: german)) {
                            KuroAccessibility.selectionHaptic()
                            commitCard(card, direction: .down, badge: TasteDeckCopy.notForMeBadge(german: german), fromDrag: false) {
                                onSkip(card)
                            }
                        }
                        .allowsHitTesting(true)
                } else {
                    deckCardView(card, isTop: false, height: usableHeight)
                        .modifier(TasteDeckUnderCardDragModifier(index: index, dragState: dragState))
                        .allowsHitTesting(false)
                }
            }
        }
        .background {
            if let top = topCard {
                TasteCardPanOverlay(
                    cardId: top.id,
                    isEnabled: true,
                    compactContainer: compactContainer,
                    allowDownwardSwipe: true,
                    onDragStarted: {
                        if undoFlyInCardId != nil { undoFlyInCardId = nil }
                        dragState.isDragging = true
                    },
                    onDragChanged: { delta in
                        dragState.offset = delta
                    },
                    onDragEnded: { dx, dy, predictedDx, predictedDy in
                        dragState.isDragging = false
                        handleTopCardDragEnd(top, dx: dx, dy: dy, predictedDx: predictedDx, predictedDy: predictedDy)
                    },
                    onDragCancelled: {
                        dragState.isDragging = false
                        snapBackTopCard()
                    }
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: size.height, alignment: .top)
    }

    private func snapBackTopCard() {
        if reduceMotion {
            dragState.offset = .zero
        } else {
            withAnimation(KuroMotion.resolve(KuroMotion.gestureRelease())) {
                dragState.offset = .zero
            }
        }
    }

    private func handleTopCardDragEnd(
        _ card: TasteDeckCard,
        dx: CGFloat,
        dy: CGFloat,
        predictedDx: CGFloat,
        predictedDy: CGFloat
    ) {
        if dx < -85 || predictedDx < -180 {
            KuroAccessibility.selectionHaptic()
            commitCard(card, direction: .left, badge: TasteDeckCopy.passBadge(german: german), fromDrag: true) {
                onPass(card)
            }
        } else if (dy > 85 || predictedDy > 180) && abs(dy) > abs(dx) {
            KuroAccessibility.selectionHaptic()
            commitCard(card, direction: .down, badge: TasteDeckCopy.notForMeBadge(german: german), fromDrag: true) {
                onSkip(card)
            }
        } else if dx > 85 || predictedDx > 180 {
            KuroAccessibility.successHaptic()
            commitCard(card, direction: .right, badge: german ? "PLANEN" : "PLAN", fromDrag: true) {
                onTrack(card, .planning)
            }
        } else if (dy < -85 || predictedDy < -180) && abs(dy) > abs(dx) {
            KuroAccessibility.successHaptic()
            let label = medium == .manga
                ? (german ? "LESE" : "READING")
                : (german ? "SCHAUE" : "WATCHING")
            commitCard(card, direction: .up, badge: label, fromDrag: true) {
                onTrack(card, .current)
            }
        } else {
            snapBackTopCard()
        }
    }

    private func deckCardView(
        _ card: TasteDeckCard,
        isTop: Bool,
        height: CGFloat,
        forcedBadge: String? = nil,
        badgeOpacity: Double = 0
    ) -> some View {
        let synopsis = TextNormalization.sanitizeMediaDescription(card.synopsis)
            .map(TasteDeckTouchZones.editorialSynopsis)
        let resolvedBadgeLabel = forcedBadge
        let resolvedBadgeOpacity = forcedBadge != nil ? badgeOpacity : 0
        let chips = card.metaChips
        let metaParts = [card.captionLine, chips.joined(separator: " · ")].filter { !$0.isEmpty }
        let cornerRadius: CGFloat = 20

        return ZStack {
            KuroMediaFrame(url: card.imageURL, maxPixelSize: 1200) {
                Color.kuroMissingArt
            }

            // Top vignette for readable score pill and info key on bright artwork.
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [Color.black.opacity(0.42), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 84)
                Spacer(minLength: 0)
            }
            .allowsHitTesting(false)

            // Deep editorial scrim lifting white type smoothly off full-bleed art.
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .clear, location: 0.36),
                    .init(color: Color.black.opacity(0.32), location: 0.56),
                    .init(color: Color.black.opacity(0.78), location: 0.76),
                    .init(color: Color.black.opacity(0.94), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 8) {
                    if let score = card.averageScore, score > 0 {
                        Text(String(format: "%.1f ★", Double(score) / 10.0))
                            .font(.kuroCustom(11, weight: .semibold, relativeTo: .caption1, maxSize: 18))
                            .monospacedDigit()
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.55), in: Capsule(style: .continuous))
                            .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                            .allowsHitTesting(false)
                    }
                    Spacer(minLength: 8)
                    Button {
                        onOpen(card)
                    } label: {
                        Image(systemName: "info")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .frame(width: 34, height: 34)
                            .background(Color.black.opacity(0.52), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75))
                            .frame(minWidth: 44, minHeight: 44, alignment: .topTrailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(KuroPressStyle(pressedScale: 0.92))
                    .opacity(max(0, 1.0 - resolvedBadgeOpacity * 2.5))
                    .allowsHitTesting(resolvedBadgeOpacity <= 0.05)
                    .accessibilityLabel(german ? "Mehr Infos zu \(card.title)" : "More info about \(card.title)")
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)

                // Middle artwork bands (especially left/right side strips) remain non-tappable
                // so side swipes never accidentally open the detail sheet.
                Spacer(minLength: 0)

                // Dedicated bottom editorial "More info" panel (inset away from side swipe areas).
                Button {
                    onOpen(card)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let slot = card.slot {
                            let eyebrow = slot == "explore"
                                ? (german ? "NEU FÜR DICH" : "EXPLORE")
                                : (german ? "FÜR DEINEN GESCHMACK" : "FOR YOUR TASTE")
                            Text(eyebrow)
                                .font(.kuroCustom(9, weight: .semibold, relativeTo: .caption2, maxSize: 14))
                                .tracking(1.6)
                                .foregroundStyle(Color.white.opacity(0.68))
                        }

                        Text(KuroCardText.sanitizeTitleForCard(card.title))
                            .font(.kuroEditorial(size: 22, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        if !metaParts.isEmpty {
                            Text(metaParts.joined(separator: " · "))
                                .font(.kuroMeta())
                                .monospacedDigit()
                                .foregroundStyle(Color.white.opacity(0.76))
                                .lineLimit(1)
                        }

                        if let synopsis, !synopsis.isEmpty {
                            Text(synopsis)
                                .font(.kuroBody())
                                .foregroundStyle(Color.white.opacity(0.88))
                                .lineLimit(height > 460 ? 3 : 2)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Rectangle()
                            .fill(Color.white.opacity(0.16))
                            .frame(height: 0.75)
                            .padding(.top, 4)

                        HStack(spacing: 6) {
                            Text(german ? "Mehr Infos" : "More info")
                                .font(.kuroCustom(11.5, weight: .medium, relativeTo: .caption1, maxSize: 18))
                                .foregroundStyle(Color.white.opacity(0.92))
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.84))
                        }
                        .padding(.top, 2)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(KuroPressStyle(pressedScale: 0.985))
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
        .shadow(color: Color.black.opacity(isTop ? 0.20 : 0.06), radius: isTop ? 16 : 6, y: isTop ? 8 : 3)
        .overlay(alignment: .topTrailing) {
            if let resolvedBadgeLabel, resolvedBadgeOpacity > 0.02 {
                TasteDeckActionBadge(label: resolvedBadgeLabel, opacity: resolvedBadgeOpacity)
            }
        }
    }

    private func actionRow(for card: TasteDeckCard) -> some View {
        HStack(spacing: 8) {
            deckButton(
                title: TasteDeckCopy.passLabel(german: german),
                icon: "xmark",
                prominent: false
            ) {
                KuroAccessibility.selectionHaptic()
                commitCard(card, direction: .left, badge: TasteDeckCopy.passBadge(german: german), fromDrag: false) {
                    onPass(card)
                }
            }
            .contextMenu {
                Button(role: .destructive) {
                    KuroAccessibility.selectionHaptic()
                    commitCard(card, direction: .down, badge: TasteDeckCopy.notForMeBadge(german: german), fromDrag: false) {
                        onSkip(card)
                    }
                } label: {
                    Label(TasteDeckCopy.notForMeLabel(german: german), systemImage: "hand.thumbsdown")
                }
            }
            deckButton(
                title: german ? "Fertig" : "Completed",
                icon: "checkmark",
                prominent: false
            ) {
                KuroAccessibility.successHaptic()
                commitCard(card, direction: .upRight, badge: german ? "FERTIG" : "COMPLETED", fromDrag: false) {
                    onTrack(card, .completed)
                }
            }
            deckButton(
                title: medium == .manga ? (german ? "Lese" : "Reading") : (german ? "Schaue" : "Watching"),
                icon: medium == .manga ? "book" : "play.fill",
                prominent: false
            ) {
                KuroAccessibility.successHaptic()
                let label = medium == .manga ? (german ? "LESE" : "READING") : (german ? "SCHAUE" : "WATCHING")
                commitCard(card, direction: .up, badge: label, fromDrag: false) {
                    onTrack(card, .current)
                }
            }
            deckButton(
                title: german ? "Planen" : "Plan",
                icon: "plus",
                prominent: true
            ) {
                KuroAccessibility.successHaptic()
                commitCard(card, direction: .right, badge: german ? "PLANEN" : "PLAN", fromDrag: false) {
                    onTrack(card, .planning)
                }
            }
        }
    }

    private func deckButton(title: String, icon: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.kuroCustom(13, weight: .semibold, relativeTo: .subheadline, maxSize: 22))
                Text(title)
                    .font(.kuroCustom(10, weight: .medium, relativeTo: .caption2, maxSize: 18))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(prominent ? Color.kuroCanvasHome : Color.kuroInk)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(prominent ? Color.kuroInk : Color.kuroPaper)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(prominent ? Color.kuroInk : Color.kuroLine, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(KuroPressStyle(pressedScale: 0.95))
    }
}
