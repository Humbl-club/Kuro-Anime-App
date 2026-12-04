import KuroCore
import KuroLibrary
import SwiftUI

/// Accepted Home (rulebook §14.1), composed as the prototype's Poster Home (prototype-fidelity Task 4,
/// `ref-home-{busy,full,undated,quiet}-anime-390.png`, PROTOTYPE_SPEC.md §4): the medium switch with the
/// lead title's artwork clipped into the selected word, the Coming up glance, the opening line (with
/// the caught-up quiet card), two anime scene cards on their artwork material, a 2-column Also
/// watching grid (manga: the "Now reading" leaves), then quiet rows for planned titles, the calendar
/// card, the private club room only for a real club, and the page footer. A new account sees the
/// prototype's new-account block (`HomeNewAccount`) instead. Suggestions stay on Taste.
///
/// Planned titles never take an in-progress slot (a scene, a book or a +1 key). Coming up and the
/// calendar read the account's release schedule from `ReleasesStore` and say how certain each date
/// is (`KuroReleaseLine`). Copy is EN/DE through `KuroLocale`; dates follow `de_DE`/Europe/Berlin
/// for German readers. Layout derives from the measured container (320–430 pt phones, a readable
/// column on iPad), never from the screen.
struct HomeView: View {
    @Environment(HomeStore.self) private var home
    @Environment(LibraryStore.self) private var library
    @Environment(LibraryActions.self) private var libraryActions
    @Environment(ImportsService.self) private var imports
    @Environment(ReleasesStore.self) private var releases
    @Environment(NetworkMonitor.self) private var network
    @Environment(ArtworkMaterialStore.self) private var materials
    @Environment(ClubsStore.self) private var clubs
    @Environment(SurfaceFreshnessLedger.self) private var freshness: SurfaceFreshnessLedger?
    @Environment(\.kuroFoldMemory) private var folds
    @State private var actionScope = AccountActionScope()
    /// The new-account block's Plan results (toast with Undo at the screen foot, `tastePlanHost`).
    @State private var plans = TastePlanController()
    /// Held while the user taps starter picks inside `HomeNewAccount` during this visit so the
    /// block never unmounts under their finger; cleared on medium switch or departure.
    @State private var starterPlanHold = false
    /// Leaf-isolated confirm/pending state so tapping +1 or +Start never invalidates sibling cards or `HomeView.body`.
    @State private var cardFeedback = HomeCardFeedbackState()
    /// Undo metadata for promoting a Planned title from Home via `DetailAdvance`.
    @State private var plannedStartUndo: (toastId: UUID, change: LibraryChange, medium: String, key: MediaKey)? = nil
    /// The +1 result at the screen foot ("Progress saved." / "Caught up." with Undo; §3.4, §6).
    @State private var progressToasts: HomeProgressToasts
    /// The new-account block's first pick cover per medium (the selected medium word's art).
    @State private var newAccountArt: [MediaKind: String] = [:]
    @Environment(\.kuroRoutes) private var routes
    @Environment(\.kuroZoomNamespace) private var zoomNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var showImportRecovery = false
    @State private var showImportChooser = false
    @State private var importRecoveryJob: ImportOutcome?
    @State private var scrollMemory = HomeScrollMemory()
    @State private var presentationAccount: AccountContext?
    @State private var containerSize: CGSize = .zero
    /// The release schedule has been asked for at least once (until then Coming up says so).
    @State private var scheduleChecked: Bool
    /// Extra Home pages fetched by Home itself to find a title in progress, per "medium|revision".
    @State private var inProgressPages: [String: Int] = [:]
    /// Home is fetching a page to find a title in progress (the scene keeps its loading shape).
    @State private var pagingForInProgress = false
    @AccessibilityFocusState private var calendarFocused: Bool
    private let skipNetworkLoad: Bool
    private let onOpenImport: (() -> Void)?
    private let onFindTitle: ((String) -> Void)?
    private let onOpenCollection: (() -> Void)?
    private let onImportNavigation: ((ImportResultDestination) -> Void)?
    private let onExploreTaste: (() -> Void)?
    private let onOpenClubs: (() -> Void)?
    /// `TastePageCopy.latchNewAccount` over the whole Library, held by the pager (`ContentView`) so
    /// its background and this page agree; nil when not known (previews, fixtures).
    private let newAccountLatch: Bool?
    private let scrollToTopTick: Int

    init(skipNetworkLoad: Bool = false, onOpenImport: (() -> Void)? = nil,
         onFindTitle: ((String) -> Void)? = nil,
         onOpenCollection: (() -> Void)? = nil,
         onImportNavigation: ((ImportResultDestination) -> Void)? = nil,
         onExploreTaste: (() -> Void)? = nil,
         onOpenClubs: (() -> Void)? = nil,
         newAccountLatch: Bool? = nil,
         scrollToTopTick: Int = 0,
         progressToasts: HomeProgressToasts? = nil) {
        self.skipNetworkLoad = skipNetworkLoad
        self.onOpenImport = onOpenImport
        self.onFindTitle = onFindTitle
        self.onOpenCollection = onOpenCollection
        self.onImportNavigation = onImportNavigation
        self.onExploreTaste = onExploreTaste
        self.onOpenClubs = onOpenClubs
        self.newAccountLatch = newAccountLatch
        self.scrollToTopTick = scrollToTopTick
        // A caller's slot (fixtures render the toast after a real +1); otherwise Home's own.
        self._progressToasts = State(initialValue: progressToasts ?? HomeProgressToasts())
        self._scheduleChecked = State(initialValue: skipNetworkLoad)
    }

    var body: some View {
        homeOverlayStage
            // The account's release schedule: on first appearance, after an account change and after a
            // Library change reached Home (a new revision). `ReleasesStore` caches per account for five
            // minutes and drops that cache on membership changes, so a repeat costs nothing.
            // Also on every return to the foreground: the store's five-minute answer is re-read when it is
            // stale or holds a release whose moment has passed, so the next unit appears.
            .task(id: "\(home.privacyEpoch)|\(home.bundle?.homeRevision ?? -1)|\(scenePhase == .active)") {
                guard !skipNetworkLoad, scenePhase == .active else { return }
                await releases.loadSchedule()
                guard !Task.isCancelled else { return }
                scheduleChecked = true
            }
            .sheet(isPresented: $showImportChooser) {
                ImportSourceChooser { destination in
                    showImportChooser = false
                    onImportNavigation?(destination)
                }
            }
            // N10: a deep link collapses this page's own sheets too.
            .kuroNavigationLayer("home.import", isPresented: $showImportChooser)
            .sheet(isPresented: $showImportRecovery) {
                ImportWorkflowSheet(imports: imports, job: importRecoveryJob) { destination in
                    showImportRecovery = false
                    onImportNavigation?(destination)
                }
            }
            .kuroNavigationLayer("home.importRecovery", isPresented: $showImportRecovery)
            .task {
                await performInitialLoad()
            }
    }

    private var homeOverlayStage: some View {
        homeScrollStage
            // Outside the scroll view, so the new-account block's Plan toast sits at the screen foot.
            .tastePlanHost(plans)
            // The +1 toast, in the same slot: one result toast on Home at a time.
            .overlay(alignment: .bottom) {
                // The release alert offer (W3a) shares this foot slot, above the toast.
                ReleaseAlertOfferStack(hasToast: progressToasts.toast != nil || plans.toast != nil) { progressToast }
            }
            .kuroAnimation(KuroMotion.contact, value: progressToasts.toast?.id)
            .onChange(of: plans.toast?.id) { _, id in if id != nil { progressToasts.dismiss() } }
            .onChange(of: plans.inFlight.isEmpty) { _, empty in
                if !empty && showsNewAccount { starterPlanHold = true }
            }
            .onChange(of: home.medium) { _, _ in
                progressToasts.dismiss()
                starterPlanHold = false
                plannedStartUndo = nil
            }
            .onAppear {
                resetPresentationForAccount()
                actionScope.activate(session: libraryActions.accountSession)
            }
            .onChange(of: home.privacyEpoch) { _, _ in resetPresentationForAccount() }
            // Leaving `.loaded` (sign-out, account switch, reload) ends the Plan toast and its Undo.
            .onChange(of: library.loadState) { _, state in
                if state != .loaded { plans.dismiss(); progressToasts.dismiss(); plannedStartUndo = nil }
            }
            // The private club room's clubs (`ClubsStore` keeps a 120 s window, decoupled from `homeRevision`).
            .task(id: home.privacyEpoch) {
                guard !skipNetworkLoad else { return }
                await clubs.refreshMyClubsIfStale()
            }
            .onDisappear {
                actionScope.deactivate()
                starterPlanHold = false
            }
    }

    private var homeScrollStage: some View {
        homeScrollReader
            // The container is measured outside anything the content can widen: a frame with both bounds
            // takes the proposed size whatever its child asks. Measured on the scroll view itself, a
            // fixed-width child laid out from the 375 pt fallback (the manga leaves' grid) held the scroll
            // view at 374 pt on a 320 pt phone, so the page never shrank to the real column.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { containerSize = $0 }
            .tint(Color.kuroInk)
    }

    private var homeScrollReader: some View {
        let currentMedium = home.medium
        let initialOffset = currentMedium == "manga" ? scrollMemory.manga : scrollMemory.anime
        return ScrollViewReader { proxy in
            HomeMediumScroll(
                initialOffset: initialOffset,
                scrollToTopTick: scrollToTopTick,
                onOffsetChange: { value in recordScrollOffset(value, medium: currentMedium) },
                onRefresh: refreshAction
            ) {
                homeFeedStack(proxy: proxy)
            }
            .id(currentMedium)
        }
    }

    @ViewBuilder
    private func homeFeedStack(proxy: ScrollViewProxy) -> some View {
        let snapshot = makeDerivedSnapshot()
        LazyVStack(alignment: .leading, spacing: 12) {
            mediumSwitch(snapshot: snapshot)
            importRecoveryBanner
            if let conflict = library.progressConflict {
                KuroProgressConflictBanner(
                    localPosition: conflict.localPosition,
                    serverPosition: conflict.serverPosition,
                    onKeepServer: {
                        let origin = actionScope.capture(session: libraryActions.accountSession)
                        perform(origin: origin) {
                            await libraryActions.resolveProgressConflict(reapply: false, expected: conflict)
                        }
                    },
                    onUseMine: {
                        let origin = actionScope.capture(session: libraryActions.accountSession)
                        perform(origin: origin) {
                            await libraryActions.resolveProgressConflict(reapply: true, expected: conflict)
                        }
                    }
                )
            }
            shelfBody(proxy: proxy, snapshot: snapshot)
            if showsFooter {
                // The page footer, last in the scroll content (PROTOTYPE_SPEC.md §4 "Footer"),
                // on the paper feed's side padding.
                HomeFooter()
                    .padding(.horizontal, HomeFeedInsets.feed)
            }
        }
        .padding(.horizontal, gutter)
        .padding(.top, 7)
        .padding(.bottom, showsFooter ? 0 : 40)
        .frame(maxWidth: .infinity, minHeight: showsInvitation ? invitationHeight : 0, alignment: .topLeading)
        .kuroReadableWidth()
    }

    private var refreshAction: (@MainActor @Sendable () async -> Bool)? {
        guard !skipNetworkLoad else { return nil }
        return { await performRefresh() }
    }

    private func recordScrollOffset(_ value: CGFloat, medium: String) {
        if medium == "manga" {
            scrollMemory.manga = value
        } else {
            scrollMemory.anime = value
        }
    }

    private func performRefresh() async -> Bool {
        await home.drain()
        async let homeLoad: Void = home.load()
        async let scheduleLoad = releases.loadSchedule(force: true)
        async let clubsLoad: Void = clubs.refreshMyClubsIfStale()
        async let libraryLoad: Void? = try? library.refresh()
        _ = await (homeLoad, scheduleLoad, clubsLoad, libraryLoad)
        return home.loadState == .loaded && home.statusMessage == nil && !home.failureIsOffline
    }

    // MARK: State

    private func resetPresentationForAccount() {
        let account = libraryActions.accountSession.current
        guard presentationAccount != account else { return }
        presentationAccount = account
        scrollMemory.anime = 0; scrollMemory.manga = 0
        calendarFocused = false
        // The new account's schedule is not known yet: "Checking dates", never "Nothing scheduled".
        scheduleChecked = skipNetworkLoad
        inProgressPages = [:]; pagingForInProgress = false
        cardFeedback.reset()
        starterPlanHold = false
        plannedStartUndo = nil
        plans.dismiss()
        progressToasts.dismiss()
        newAccountArt = [:]
        showImportRecovery = false; importRecoveryJob = nil; showImportChooser = false
    }

    private func performInitialLoad() async {
        guard !skipNetworkLoad else { return }
        home.restoreMedium()
        #if DEBUG
        if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--kuro-home-medium=") }),
           let value = raw.split(separator: "=", maxSplits: 1).last {
            home.selectMedium(String(value))
        }
        if ProcessInfo.processInfo.arguments.contains("--kuro-show-import") {
            showImportChooser = true
        }
        if ProcessInfo.processInfo.arguments.contains("--kuro-seed-samples") {
            let samples: [(MediaKind, Int, ListStatus)] = [
                (.anime, 117, .current),
                (.anime, 758, .planning),
                (.anime, 4525, .planning),
                (.manga, 5, .current),
                (.manga, 11, .planning)
            ]
            for sample in samples {
                let outcome = await libraryActions.save(MediaKey(kind: sample.0, id: sample.1), status: sample.2)
                if case .failed(let error) = outcome {
                    print("Home sample \(sample.1) was not saved: \(error)")
                }
            }
        }
        #endif
        await home.load()
        await home.drain()
        if home.loadState == .loaded && home.statusMessage == nil && !home.failureIsOffline {
            freshness?.markLoaded(.home)
        }
        _ = try? await imports.discoverPendingImports()
    }

    private var mediumKind: MediaKind { home.medium == "manga" ? .manga : .anime }

    private var shelfScene: HomeShelfScene {
        let statuses = library.allEntries.filter { $0.key.kind == mediumKind }.map(\.status)
        return HomeShelfPolicy.scene(
            activeListTypes: home.bundle?.active.map(\.listType) ?? [],
            libraryStatuses: statuses
        )
    }

    private var otherMediumOccupied: Bool {
        let other: MediaKind = mediumKind == .manga ? .anime : .manga
        let libraryCount = library.allEntries.filter { $0.key.kind == other }.count
        let bundleCount = (other == .manga ? home.manga : home.anime)?.active.count ?? 0
        return HomeShelfPolicy.otherMediumOccupied(
            selectedMedium: home.medium,
            animeCount: other == .anime ? max(libraryCount, bundleCount) : 0,
            mangaCount: other == .manga ? max(libraryCount, bundleCount) : 0
        )
    }

    /// The prototype's new-account block instead of the shelf (`HomeShelfPolicy.showsNewAccount`).
    private var showsNewAccount: Bool {
        HomeShelfPolicy.showsNewAccount(latched: newAccountLatch,
                                        onlyPlannedTitles: HomeShelfPolicy.onlyBarePlans(library.allEntries),
                                        scene: shelfScene, otherMediumOccupied: otherMediumOccupied,
                                        starterHold: starterPlanHold || !plans.inFlight.isEmpty)
    }

    /// The approved invitation (this medium empty, the other occupied): the page picture runs behind it.
    private var showsInvitation: Bool { shelfScene == .invitation && !showsNewAccount }

    /// The footer closes the populated shelf and the new-account block, once Home has a page.
    private var showsFooter: Bool { home.bundle != nil && !showsInvitation }

    // MARK: Geometry (from the measured container, never the screen)

    /// 20 pt outer gutter; 16 pt at 320 pt content widths (rulebook §5).
    private var gutter: CGFloat {
        containerSize.width > 0 && containerSize.width <= 330 ? KuroDesignSpacing.md : KuroDesignSpacing.padding
    }

    /// The content column's width: the container, capped to the readable column on regular width.
    private var contentWidth: CGFloat {
        let measured = containerSize.width > 40 ? containerSize.width : 375
        let column = horizontalSizeClass == .regular ? min(measured, KuroReadableWidth.maxWidth) : measured
        return max(240, column - gutter * 2)
    }

    /// The invitation fills one visible page (its picture runs behind it). Derived from the visible
    /// height, so landscape iPad and short phones keep a composed first screen.
    private var invitationHeight: CGFloat {
        containerSize.height > 120 ? containerSize.height : 560
    }

    private func perform(origin: AccountActionScope.Ticket?, operation: @escaping @MainActor () async -> Void) {
        actionScope.launch(origin: origin, session: libraryActions.accountSession) { _ in await operation() }
    }

    /// `perform`, handing the operation its ticket so it can check the account again after an await
    /// (`AccountActionScope`: callers check again after awaits).
    private func performTicketed(origin: AccountActionScope.Ticket?,
                                 operation: @escaping @MainActor (AccountActionScope.Ticket) async -> Void) {
        actionScope.launch(origin: origin, session: libraryActions.accountSession) { ticket in await operation(ticket) }
    }

    // MARK: Import recovery

    @ViewBuilder
    private var importRecoveryBanner: some View {
        if let pending = imports.pendingImports.first(where: {
            ![ImportPhase.ready, .cancelled, .failed, .undone].contains($0.phase)
                || $0.outcome?.projectionReady == false
        }) {
            let origin = actionScope.capture(session: libraryActions.accountSession)
            Button {
                perform(origin: origin) {
                    importRecoveryJob = pending.outcome
                    showImportRecovery = true
                }
            } label: {
                HStack(spacing: KuroDesignSpacing.sm) {
                    Image(systemName: "arrow.clockwise")
                        .font(.kuroMeta(weight: .medium))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: KuroDesignSpacing.xs) {
                        Text(KuroLocale.text("Resume import", "Import fortsetzen"))
                            .font(.kuroBody(weight: .medium))
                            .foregroundStyle(Color.kuroInk)
                        Text(pending.selection.sourceIdentity)
                            .font(.kuroMeta())
                            .foregroundStyle(Color.kuroInkSecondary)
                    }
                    Spacer(minLength: KuroDesignSpacing.sm)
                    Image(systemName: "arrow.right")
                        .font(.kuroMeta(weight: .medium))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Color.kuroInk)
                .padding(KuroDesignSpacing.md)
                .frame(minHeight: 44)
                .background(Color.kuroCanvasQuiet, in: RoundedRectangle(cornerRadius: KuroRadius.md, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(HomeContactStyle())
            .accessibilityLabel(KuroLocale.text("Resume import from \(pending.selection.sourceIdentity)",
                                                "Import von \(pending.selection.sourceIdentity) fortsetzen"))
        }
    }

    // MARK: Single-pass derived snapshot

    private struct CardSnapshot {
        let keyState: KeyState
        let availableUnits: Int?
        let hasNewUnit: Bool
        let nextRelease: ReleaseScheduleItem?
    }

    private struct DerivedSnapshot {
        let activeByMediaId: [Int: HomeCard]
        let split: HomeShelfPartition
        let hiatusSplit: (active: [HomeCard], onHiatus: [HomeCard])
        let orderedManga: [HomeCard]
        let animeLanes: (scenes: [HomeCard], alsoWatching: [HomeCard])
        let leadOverride: HomeCard?
        let cardSnapshots: [Int: CardSnapshot]
        let scheduleItems: [ReleaseScheduleItem]
        let opening: (available: Int, caughtUp: Bool)
        let topologySignature: [Int]

        func metrics(for card: HomeCard) -> CardSnapshot? {
            cardSnapshots[card.mediaId]
        }
    }

    private func makeDerivedSnapshot() -> DerivedSnapshot {
        let active = home.bundle?.active ?? []
        var byId: [Int: HomeCard] = [:]
        byId.reserveCapacity(active.count)
        for card in active where byId[card.mediaId] == nil {
            byId[card.mediaId] = card
        }

        let now = Date()
        let copy = ReleaseCopy.current(now: now)
        let baseSchedule = releases.scheduleItems(for: mediumKind, now: now)
        let coveredIds = Set(baseSchedule.map(\.mediaId))
        let fallbacks = active.compactMap { card -> ReleaseScheduleItem? in
            guard !coveredIds.contains(card.mediaId) else { return nil }
            let eligible = HomeShelfPolicy.isInProgress(listType: card.listType)
                || card.listType.uppercased() == "PLANNING"
                || HomeShelfPolicy.isPaused(listType: card.listType)
            guard eligible else { return nil }
            return cardFallbackRelease(card, now: now)
        }
        let mergedSchedule = fallbacks.isEmpty ? baseSchedule : (baseSchedule + fallbacks)

        let split = HomeShelfPolicy.partition(active)
        var cardSnapshots: [Int: CardSnapshot] = [:]
        cardSnapshots.reserveCapacity(active.count)

        for card in active {
            let key = MediaKey(kind: mediumKind, id: card.mediaId)
            let directNext = releases.nextRelease(for: key, now: now)
            let unitCandidates: [ReleaseScheduleItem]
            let keyRows = releases.scheduleItems(for: key, now: now)
            if let directNext {
                unitCandidates = [directNext] + keyRows
            } else {
                unitCandidates = keyRows
            }
            let scheduleNext = HomeShelfPolicy.nextUnitNumber(unitCandidates, medium: mediumKind)
            let total = mediumKind == .manga ? card.chapters : card.episodes
            let nextUnit = scheduleNext ?? (mediumKind == .anime ? card.nextEpisodeNumber : nil)
            let policyUnits = HomeShelfPolicy.availableUnits(catalogueStatus: card.catalogueStatus, total: total, nextUnit: nextUnit)
            let available: Int?
            if mediumKind == .manga, let latest = card.latestChapter, latest > 0 {
                let latestFloor = Int(floor(latest))
                let capped = total.map { min($0, latestFloor) } ?? latestFloor
                available = max(policyUnits ?? 0, capped)
            } else {
                available = policyUnits
            }

            let progress = home.displayedProgress(for: card)
            let label = home.displayedProgressLabel(
                medium: home.medium,
                mediaId: card.mediaId,
                serverLabel: card.progressLabel,
                lifecycleId: UUID(uuidString: card.lifecycleId)
            ) ?? String(progress)
            let caughtUp = HomeShelfPolicy.homeKeyCaughtUp(progress: progress, total: total, available: available)
            let unitId = home.displayedUnitId(
                medium: home.medium,
                mediaId: card.mediaId,
                serverUnitId: card.unitId,
                lifecycleId: UUID(uuidString: card.lifecycleId)
            )
            let state = KeyState(
                progress: progress,
                label: label,
                cap: total,
                caughtUp: caughtUp,
                needsChoice: unitId != nil || Int(label) != progress
            )
            let hasNew = HomeShelfPolicy.hasNewUnit(
                progress: progress,
                available: available,
                catalogueStatus: card.catalogueStatus
            )
            let nextRel = (directNext ?? cardFallbackRelease(card, now: now)).flatMap { copy.isAhead($0) ? $0 : nil }
            cardSnapshots[card.mediaId] = CardSnapshot(
                keyState: state,
                availableUnits: available,
                hasNewUnit: hasNew,
                nextRelease: nextRel
            )
        }

        let hiatusSplit = mediumKind == .manga
            ? HomeShelfPolicy.splitHiatusCards(split.inProgress)
            : (active: split.inProgress, onHiatus: [])

        let animeLanes: (scenes: [HomeCard], alsoWatching: [HomeCard])
        let orderedManga: [HomeCard]
        if mediumKind == .anime {
            animeLanes = HomeShelfPolicy.prioritizedScenes(
                split.inProgress,
                hasNewUnit: { cardSnapshots[$0.mediaId]?.hasNewUnit ?? false },
                isCaughtUp: { cardSnapshots[$0.mediaId]?.keyState.caughtUp ?? false }
            )
            orderedManga = []
        } else {
            animeLanes = ([], [])
            let primaryManga = hiatusSplit.active.isEmpty ? hiatusSplit.onHiatus : hiatusSplit.active
            orderedManga = HomeShelfPolicy.prioritizedInProgress(
                primaryManga,
                hasNewUnit: { cardSnapshots[$0.mediaId]?.hasNewUnit ?? false },
                isCaughtUp: { cardSnapshots[$0.mediaId]?.keyState.caughtUp ?? false }
            )
        }

        let leadOverride = mediumKind == .anime ? animeLanes.scenes.first : orderedManga.first
        let openingEntries = split.inProgress.map { card in
            HomeShelfPolicy.OpeningEntry(
                progress: cardSnapshots[card.mediaId]?.keyState.progress ?? home.displayedProgress(for: card),
                available: cardSnapshots[card.mediaId]?.availableUnits,
                catalogueStatus: card.catalogueStatus
            )
        }
        let openingResult = HomeShelfPolicy.opening(openingEntries)
        let topology = split.inProgress.map(\.mediaId) + split.planned.map(\.mediaId)

        return DerivedSnapshot(
            activeByMediaId: byId,
            split: split,
            hiatusSplit: hiatusSplit,
            orderedManga: orderedManga,
            animeLanes: animeLanes,
            leadOverride: leadOverride,
            cardSnapshots: cardSnapshots,
            scheduleItems: mergedSchedule,
            opening: (openingResult.newUnits, openingResult.nothingNew),
            topologySignature: topology
        )
    }

    // MARK: Medium switch (prototype Poster switch; LANE_AMENDMENTS 7)

    private func mediumSwitch(snapshot: DerivedSnapshot) -> some View {
        KuroPosterMediumSwitch(selection: mediumKind, contentWidth: contentWidth,
                                      onSelect: { home.selectMedium($0 == .manga ? "manga" : "anime") }) {
            if showsNewAccount {
                KuroArtWordFill(raw: newAccountArt[mediumKind])
            } else {
                HomePagePictureFill(fallback: shelfScene == .invitation ? .mountain : .solid,
                                    leadOverride: snapshot.leadOverride)
            }
        }
    }

    // MARK: Shelf

    @ViewBuilder
    private func shelfBody(proxy: ScrollViewProxy, snapshot: DerivedSnapshot) -> some View {
        let origin = actionScope.capture(session: libraryActions.accountSession)
        let renderedMedium = home.medium
        switch home.loadState {
        case .idle, .loading:
            if home.bundle != nil {
                loadedShelf(proxy: proxy, origin: origin, renderedMedium: renderedMedium, snapshot: snapshot)
            } else {
                loadingShelf
            }
        case .failed(let message):
            if home.bundle != nil {
                loadedShelf(proxy: proxy, origin: origin, renderedMedium: renderedMedium, snapshot: snapshot)
                KuroStateView(home.failureIsOffline ? .offline(hasCachedContent: true) : .failed(hasCachedContent: true),
                              layout: .inline) {
                    perform(origin: origin) { await home.load() }
                }
            } else {
                KuroStateView(home.failureIsOffline ? .offline(hasCachedContent: false) : .failed(hasCachedContent: false),
                              title: message, layout: .inline) {
                    perform(origin: origin) { await home.load() }
                }
            }
        case .loaded:
            loadedShelf(proxy: proxy, origin: origin, renderedMedium: renderedMedium, snapshot: snapshot)
        }
    }

    @ViewBuilder
    private func loadedShelf(
        proxy: ScrollViewProxy,
        origin: AccountActionScope.Ticket?,
        renderedMedium: String,
        snapshot: DerivedSnapshot
    ) -> some View {
        if showsNewAccount {
            newAccountShelf
        } else if shelfScene == .invitation {
            Spacer().frame(height: min(max(0, invitationHeight * 0.3), 280))
            invitationCopy
            invitationActions
            Text(KuroLocale.text("Dates and club activity appear after you save a title.",
                                 "Termine und Club-Aktivität erscheinen, wenn du einen Titel speicherst."))
                .font(.kuroMeta())
                .foregroundStyle(Color.kuroInkQuiet)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, KuroDesignSpacing.sm)
        } else {
            populatedShelf(proxy: proxy, origin: origin, snapshot: snapshot)
            shelfStatus(origin: origin, renderedMedium: renderedMedium)
        }
    }

    /// The prototype's new-account Home (PROTOTYPE_SPEC.md §4 "New-account Home"; amendment 5): the
    /// opening row ("YOUR COLLECTION / Begin here."), then `HomeNewAccount` (＋, the two lines, Explore
    /// Taste, Import, "A first favourite."). No Coming up glance for a new account (§8.3). The block
    /// lays out its own gutters, so it runs the full column width.
    private var newAccountShelf: some View {
        VStack(alignment: .leading, spacing: 0) {
            HomeOpeningLineView(
                kicker: HomeOpeningLine.kicker(newAccount: true, medium: mediumKind),
                headline: HomeOpeningLine.headline(available: 0, caughtUp: false, newAccount: true, medium: mediumKind),
                compact: compactColumn)
            // `.home-opening`'s 18 pt bottom margin, above the block's own 50 pt top padding, plus the
            // 1 pt the native opening row sets shorter than its 18.2 pt line box (measured against
            // `ref-home-new-*`: the ＋ lands at the reference's y at 320, 390 and 430).
            .padding(.bottom, 19)
            HomeNewAccount(medium: mediumKind,
                           onImport: { showImportChooser = true },
                           onExploreTaste: { onExploreTaste?() },
                           onLeadArt: { medium, art in newAccountArt[medium] = art })
                .padding(.horizontal, -gutter)
        }
    }

    /// Stable geometry while the first page loads (rulebook §9): the branded skeletons shaped like the
    /// scene card (or manga leaves) and a list row, with the travelling scrub line.
    private var loadingShelf: some View {
        VStack(alignment: .leading, spacing: KuroDesignSpacing.lg) {
            sceneLoadingShape
            KuroSkeleton(kind: .row)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(KuroLocale.text("Loading your Home", "Dein Home wird geladen"))
    }

    private var inProgressPagesKey: String {
        "\(home.medium)|\(home.bundle?.homeRevision ?? -1)"
    }

    private func populatedShelf(
        proxy: ScrollViewProxy,
        origin: AccountActionScope.Ticket?,
        snapshot: DerivedSnapshot
    ) -> some View {
        let split = snapshot.split
        let scene = shelfScene
        // The Home page mixes titles in progress and planned ones (most recently updated first): after
        // an import page 1 can hold only planned titles while the Library has one in progress. Home
        // then fetches up to `maxInProgressPages` pages by itself and keeps the scene's loading shape.
        let wantsPage = HomeShelfPolicy.shouldPageForInProgress(
            partition: split, scene: scene, nextCursor: home.bundle?.nextCursor,
            pagesFetched: inProgressPages[inProgressPagesKey] ?? 0)
        let awaitingInProgress = split.inProgress.isEmpty && scene == .inProgress
            && (wantsPage || pagingForInProgress) && !skipNetworkLoad
        let opening = snapshot.opening
        // Coming up and the calendar appear only for real upcoming dates (or a retryable failure):
        // titles in progress alone never raise an empty "Nothing scheduled" glance (2026-11-20).
        let showComingUp = HomeCalendarPresentation.showsComingUp(
            items: snapshot.scheduleItems, copy: ReleaseCopy.current(), offline: !network.isConnected, coverage: scheduleCoverage)
        let showCalendar = !snapshot.scheduleItems.isEmpty || !(home.bundle?.pending.isEmpty ?? true)
        return VStack(alignment: .leading, spacing: KuroDesignSpacing.lg) {
            // The prototype's opening block: glance, 12, opening line, then 18 to the feed; the
            // caught-up quiet card opens the feed with 20 under it.
            VStack(alignment: .leading, spacing: 12) {
                if showComingUp {
                    comingUpLine(proxy: proxy, snapshot: snapshot)
                }
                if !split.inProgress.isEmpty {
                    HomeOpeningLineView(
                        kicker: HomeOpeningLine.kicker(newAccount: false, medium: mediumKind),
                        headline: HomeOpeningLine.headline(available: opening.available, caughtUp: opening.caughtUp,
                                                           newAccount: false, medium: mediumKind),
                        compact: compactColumn)
                    .padding(.bottom, 6)
                    if HomeOpeningLine.showsQuietLine(available: opening.available, caughtUp: opening.caughtUp, newAccount: false) {
                        HomeQuietCard(text: HomeOpeningLine.quietLine())
                            .padding(.bottom, 8)
                    }
                    if mediumKind == .anime {
                        animeScenes(snapshot.animeLanes.scenes, snapshot: snapshot)
                        animeAlsoWatching(snapshot.animeLanes.alsoWatching, snapshot: snapshot)
                    } else if containerSize.width > 0 {
                        // The manga activity stage has no top margin: the covers start 21 pt under the
                        // opening row (the stack's 12 plus the opening's 6 and the line box).
                        mangaLeaves(snapshot.orderedManga, snapshot: snapshot)
                    } else {
                        // Covers are sized from the measured column: wait for the first measurement.
                        sceneLoadingShape
                    }
                } else if !awaitingInProgress && !split.planned.isEmpty {
                    plannedStageView(split.planned, proxy: proxy, snapshot: snapshot)
                }
            }
            if split.inProgress.isEmpty, awaitingInProgress {
                sceneLoadingShape
            } else if split.inProgress.isEmpty, split.planned.isEmpty, scene != .inProgress {
                restingBand(hasPlanned: false, hasPaused: !split.paused.isEmpty)
            }
            if !split.inProgress.isEmpty {
                quietShelf(sectionKey: "planned", title: KuroLocale.text("Planned", "Geplant"),
                           cards: split.planned, state: KuroLocale.text("planned", "geplant"),
                           allowStart: true, proxy: proxy)
            }
            quietShelf(sectionKey: "paused", title: KuroLocale.text("Paused", "Pausiert"),
                       cards: split.paused, state: KuroLocale.text("paused", "pausiert"),
                       allowStart: false, proxy: proxy)
            if mediumKind == .manga {
                let hiatusSplit = snapshot.hiatusSplit
                if !hiatusSplit.active.isEmpty, !hiatusSplit.onHiatus.isEmpty {
                    quietShelf(sectionKey: "hiatus", title: KuroLocale.text("On hiatus", "Auf Hiatus"),
                               cards: hiatusSplit.onHiatus, state: KuroLocale.text("on hiatus", "auf Hiatus"),
                               allowStart: false, proxy: proxy)
                }
            }
            quietShelf(sectionKey: "saved", title: KuroLocale.text("Saved", "Gespeichert"),
                       cards: split.saved, state: nil, allowStart: false, proxy: proxy)
            moreTitlesButton(origin: origin)
            if showCalendar {
                calendarSection(snapshot: snapshot)
            }
            clubSection(origin: origin)
        }
        .kuroAnimation(KuroMotion.settle, value: snapshot.topologySignature)
        .task(id: "\(inProgressPagesKey)|\(home.bundle?.nextCursor ?? "")|\(split.inProgress.isEmpty)|\(scene == .inProgress)") {
            guard !skipNetworkLoad else { return }
            let key = inProgressPagesKey
            let cursor = home.bundle?.nextCursor
            let fetched = inProgressPages[key] ?? 0
            guard HomeShelfPolicy.shouldPageForInProgress(partition: split, scene: scene, nextCursor: cursor,
                                                          pagesFetched: fetched) else {
                pagingForInProgress = false
                return
            }
            inProgressPages[key] = fetched + 1
            pagingForInProgress = true
            await home.loadMore()
            guard !Task.isCancelled else { return }
            // A failed page leaves the cursor as it was: stop waiting (More titles stays available).
            if home.bundle?.nextCursor == cursor { pagingForInProgress = false }
        }
    }

    /// The scene's loading shape (the branded scene-card or cover-leaf skeleton) while its titles arrive.
    private var sceneLoadingShape: some View {
        Group {
            if mediumKind == .manga {
                HomeMangaLeavesLoading(containerWidth: contentWidth)
            } else {
                KuroSkeleton(kind: .sceneCard)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(KuroLocale.text("Loading your titles in progress", "Deine laufenden Titel werden geladen"))
    }

    /// The next Home page, directly under the quiet shelves it extends.
    @ViewBuilder
    private func moreTitlesButton(origin: AccountActionScope.Ticket?) -> some View {
        if home.bundle?.nextCursor?.isEmpty == false {
            KuroInkButton(KuroLocale.text("More titles", "Weitere Titel"), role: .secondary) {
                perform(origin: origin) { await home.loadMore() }
            }
        }
    }

    /// Nothing in progress in this medium: the saved shelf, never "you have nothing" (rulebook §9).
    private func restingBand(hasPlanned: Bool, hasPaused: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(hasPlanned || hasPaused
                 ? KuroLocale.text("Ready when you are.", "Bereit, wenn du es bist.")
                 : KuroLocale.text("You're caught up.", "Du bist auf dem neuesten Stand."))
                .font(.kuroDisplay(weight: .light))
                .tracking(-0.8)
                .foregroundStyle(Color.kuroInk)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Rectangle()
                .fill(Color.kuroInk)
                .frame(width: 46, height: 2)
            if hasPlanned {
                Text(mediumKind == .manga
                     ? KuroLocale.text("Start a planned book from its page.", "Starte ein geplantes Buch auf seiner Seite.")
                     : KuroLocale.text("Start a planned title from its page.", "Starte einen geplanten Titel auf seiner Seite."))
                    .font(.kuroBody())
                    .foregroundStyle(Color.kuroInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if hasPaused {
                Text(KuroLocale.text("Paused titles wait here. Pick one up from its page.",
                                     "Pausierte Titel warten hier. Mach auf ihrer Seite weiter."))
                    .font(.kuroBody())
                    .foregroundStyle(Color.kuroInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                invitationAction(
                    kicker: KuroLocale.text("Collection", "Sammlung"),
                    title: KuroLocale.text("Everything you saved", "Alles, was du gespeichert hast"),
                    label: KuroLocale.text("Open Collection", "Sammlung öffnen")
                ) {
                    onOpenCollection?()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Planned, paused and other saved titles: 44x64 cover, title + honest format/unit line,
    /// optional trailing Start `+` key for planned items, and folded beyond 4 rows.
    @ViewBuilder
    private func quietShelf(sectionKey: String, title: String, cards: [HomeCard], state: String?,
                            allowStart: Bool, proxy: ScrollViewProxy) -> some View {
        if !cards.isEmpty {
            let foldLimit = 4
            let expanded = folds.binding(page: "home:\(home.medium)", section: "quiet:\(sectionKey)")
            let shown = expanded.wrappedValue ? cards : Array(cards.prefix(foldLimit))
            VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .kuroKicker()
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Text(HomeAlsoWatchingHeading.countLine(cards.count))
                        .font(.kuroCustom(10, relativeTo: .caption2, maxSize: 20))
                        .monospacedDigit()
                        .foregroundStyle(Color.kuroMuted)
                }
                .id("home-quiet-\(sectionKey)")

                ForEach(shown) { card in
                    HStack(alignment: .center, spacing: KuroDesignSpacing.sm) {
                        Button { open(card) } label: {
                            HStack(alignment: .center, spacing: KuroDesignSpacing.md) {
                                cover(card.coverImage ?? card.bannerImage)
                                    .frame(width: 44, height: 64)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(Color.black.opacity(0.06), lineWidth: 1))
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(card.title)
                                        .font(.kuroCustom(15, weight: .medium, relativeTo: .subheadline, maxSize: 30))
                                        .tracking(-0.2)
                                        .foregroundStyle(Color.kuroInk)
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(2)
                                    if let meta = HomeShelfPolicy.quietMeta(format: card.format, episodes: card.episodes,
                                                                            chapters: card.chapters, medium: mediumKind) {
                                        Text(meta)
                                            .font(.kuroCustom(11, relativeTo: .caption1, maxSize: 20))
                                            .foregroundStyle(Color.kuroMuted)
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(minHeight: 64)
                            .padding(.vertical, KuroDesignSpacing.xs)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(HomeContactStyle())
                        .accessibilityLabel(state.map { KuroLocale.text("Open \(card.title), \($0)", "\(card.title) öffnen, \($0)") }
                                            ?? KuroLocale.text("Open \(card.title)", "\(card.title) öffnen"))

                        if allowStart {
                            startPlannedKey(card, style: .light)
                                .frame(width: 44, height: 44)
                        }
                    }
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.kuroHairline).frame(height: 0.5) }
                }

                if cards.count > foldLimit {
                    KuroFoldButton(
                        isExpanded: expanded,
                        expandLabel: KuroLocale.text("Show all \(cards.count)", "Alle \(cards.count) zeigen"),
                        collapseLabel: KuroLocale.text("Show fewer", "Weniger anzeigen"),
                        onCollapse: { proxy.scrollTo("home-quiet-\(sectionKey)", anchor: .top) }
                    )
                }
            }
        }
    }

    // MARK: Planned-only Poster Home Stage

    private func plannedStageView(_ planned: [HomeCard], proxy: ScrollViewProxy, snapshot: DerivedSnapshot) -> some View {
        let plannedExpanded = folds.binding(page: "home:\(home.medium)", section: "planned-stage")
        return Group {
            HomeOpeningLineView(
                kicker: HomeOpeningLine.plannedKicker(medium: mediumKind),
                headline: HomeOpeningLine.plannedHeadline(count: planned.count),
                compact: compactColumn)
            .padding(.bottom, 6)
            .id("home-planned-stage")

            if mediumKind == .anime {
                let stage = HomeShelfPolicy.plannedStage(planned)
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(stage.scenes) { card in
                        plannedAnimeScene(card, snapshot: snapshot)
                    }
                }
                let gridCards = stage.grid + (plannedExpanded.wrappedValue ? stage.overflow : [])
                if !gridCards.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(KuroLocale.text("Up next on your list", "Als Nächstes vorgemerkt"))
                                .font(.kuroCustom(15, weight: .semibold, relativeTo: .subheadline, maxSize: 30))
                                .tracking(-0.2)
                                .foregroundStyle(Color.kuroInk)
                                .accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 8)
                            Text(HomeAlsoWatchingHeading.countLine(stage.grid.count + stage.overflow.count))
                                .font(.kuroCustom(10, relativeTo: .caption2, maxSize: 20))
                                .monospacedDigit()
                                .foregroundStyle(Color.kuroMuted)
                        }
                        .frame(minHeight: 21)

                        HomeAlsoWatchingGrid(compact: compactColumn) {
                            ForEach(gridCards) { card in
                                let zID = zoomID(surface: "planned-tile", card: card)
                                HomeAlsoWatchingTile(
                                    title: card.title,
                                    posterURL: (card.coverImage ?? card.bannerImage).flatMap(URL.init(string:)),
                                    material: material(card),
                                    stamp: HomeSeasonTab.make(card),
                                    readout: plannedReadout(card, onTile: true),
                                    compact: compactColumn,
                                    zoomSourceID: zID,
                                    onOpen: { open(card, zoomSourceID: zID) }
                                ) {
                                    startPlannedKey(card, style: .material(material(card)))
                                }
                            }
                        }
                    }
                    .padding(.top, 13)
                }
                if !stage.overflow.isEmpty {
                    KuroFoldButton(
                        isExpanded: plannedExpanded,
                        expandLabel: KuroLocale.text("Show all \(planned.count) planned", "Alle \(planned.count) vorgemerkten zeigen"),
                        collapseLabel: KuroLocale.text("Show fewer", "Weniger anzeigen"),
                        onCollapse: { proxy.scrollTo("home-planned-stage", anchor: .top) }
                    )
                }
            } else if containerSize.width > 0 {
                let stageLimit = 6
                let shown = plannedExpanded.wrappedValue ? planned : Array(planned.prefix(stageLimit))
                HomeMangaLeaves(cards: shown, containerWidth: contentWidth,
                                readout: { plannedMangaReadout($0) },
                                onOpen: { open($0) }) { card in
                    startPlannedKey(card, style: .dark)
                }
                if planned.count > stageLimit {
                    KuroFoldButton(
                        isExpanded: plannedExpanded,
                        expandLabel: KuroLocale.text("Show all \(planned.count) planned", "Alle \(planned.count) vorgemerkten zeigen"),
                        collapseLabel: KuroLocale.text("Show fewer", "Weniger anzeigen"),
                        onCollapse: { proxy.scrollTo("home-planned-stage", anchor: .top) }
                    )
                }
            } else {
                sceneLoadingShape
            }
        }
    }

    private func plannedAnimeScene(_ card: HomeCard, snapshot: DerivedSnapshot) -> some View {
        let names = clubNames(card)
        let fact: HomeSceneFact? = names.isEmpty ? nil : .club(names: Array(names.prefix(2)))
        let zID = zoomID(surface: "planned-scene", card: card)
        return HomeSceneCard(
            title: card.title,
            artURL: artworkURL(card),
            material: material(card),
            season: HomeSeasonTab.make(card),
            readout: plannedReadout(card),
            fact: fact,
            compact: compactColumn,
            zoomSourceID: zID,
            nextRelease: snapshot.metrics(for: card)?.nextRelease,
            onOpen: { open(card, zoomSourceID: zID) },
            onSeason: { routes.openPage(HomeSeasonJourney.page(for: card)) },
            onClub: { open(card, zoomSourceID: zID) }
        ) {
            startPlannedKey(card, style: .light)
        }
    }

    /// Home's status line under the feed. The +1 result and its Undo are the screen-foot toast
    /// (`progressToast`), so this line carries only what the toast does not: Library's "Saved on this
    /// device." while a save is still waiting in the outbox (online or offline; Library keeps the
    /// message after the receipt, so the outbox decides), and Home's other states (choose the next unit
    /// on its page, a page that failed to load).
    @ViewBuilder
    private func shelfStatus(origin: AccountActionScope.Ticket?, renderedMedium: String) -> some View {
        if let status = home.statusMessage,
           HomeProgressToastCopy.statusLineShows(status, savedOnDevice: HomeCopy.librarySavedOnDevice,
                                                 notSaved: HomeCopy.progressNotSaved,
                                                 onItsWay: HomeCopy.libraryMessage("That save is already on its way."),
                                                 savePending: status == HomeCopy.librarySavedOnDevice && progressSavePending,
                                                 offline: !network.isConnected,
                                                 toastShowing: progressToasts.toast != nil) {
            Text(HomeCopy.display(status))
                .font(.kuroMeta())
                .foregroundStyle(Color.kuroInkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if let conflict = home.conflict, let token = home.conflictToken {
            VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
                Text(KuroLocale.text("\(conflict.title) is at \(conflict.serverPosition) on another device.",
                                     "\(conflict.title) steht auf einem anderen Gerät bei \(conflict.serverPosition)."))
                    .font(.kuroBody())
                    .foregroundStyle(Color.kuroInk)
                    .fixedSize(horizontal: false, vertical: true)
                KuroInkButton(KuroLocale.text("Keep that", "Das behalten"), role: .secondary) {
                    perform(origin: origin) { await home.keepServerProgress(expected: token) }
                }
                KuroInkButton(KuroLocale.text("Keep mine (\(conflict.localPosition))", "Meins behalten (\(conflict.localPosition))"),
                              role: .secondary) {
                    perform(origin: origin) { await home.reapplyLocalProgress(expected: token) }
                }
            }
        }
    }

    // MARK: Anime (prototype scene cards and Also watching)

    /// A 320 pt phone's column (the prototype's `@media(max-width:360px)` sizes).
    private var compactColumn: Bool { HomeSceneMetrics.isCompact(columnWidth: contentWidth) }

    private func artworkURL(_ card: HomeCard) -> URL? {
        (card.bannerImage ?? card.coverImage).flatMap(URL.init(string:))
    }

    /// The title's artwork material: the server's seed (or the neutral base) at once, then the material
    /// derived on device from the scene artwork (the prototype tints a title by its scene art).
    private func material(_ card: HomeCard) -> ArtworkMaterial {
        materials.material(for: artworkURL(card), seedHex: card.material?.base)
    }

    /// Units released so far (`HomeShelfPolicy.availableUnits`), from the catalogue status and total
    /// and the next known, non-estimated release of this title.
    private func availableUnits(_ card: HomeCard) -> Int? {
        let total = mediumKind == .manga ? card.chapters : card.episodes
        let key = MediaKey(kind: mediumKind, id: card.mediaId)
        // The title's next release first, then its other rows still ahead (soonest first), so a
        // volume or season row never decides how many chapters or episodes are out.
        let candidates = [releases.nextRelease(for: key)].compactMap { $0 }
            + releases.scheduleItems(for: key)
        let scheduleNext = HomeShelfPolicy.nextUnitNumber(candidates, medium: mediumKind)
        let nextUnit = scheduleNext ?? (mediumKind == .anime ? card.nextEpisodeNumber : nil)
        let policyUnits = HomeShelfPolicy.availableUnits(catalogueStatus: card.catalogueStatus, total: total, nextUnit: nextUnit)
        if mediumKind == .manga, let latest = card.latestChapter, latest > 0 {
            let latestFloor = Int(floor(latest))
            let capped = total.map { min($0, latestFloor) } ?? latestFloor
            return max(policyUnits ?? 0, capped)
        }
        return policyUnits
    }

    private func hasNewUnit(_ card: HomeCard) -> Bool {
        HomeShelfPolicy.hasNewUnit(
            progress: home.displayedProgress(for: card),
            available: availableUnits(card),
            catalogueStatus: card.catalogueStatus
        )
    }

    private func nextReleaseForCard(_ card: HomeCard) -> ReleaseScheduleItem? {
        let key = MediaKey(kind: mediumKind, id: card.mediaId)
        return releases.nextRelease(for: key) ?? cardFallbackRelease(card)
    }

    private func cardFallbackRelease(_ card: HomeCard, now: Date = Date()) -> ReleaseScheduleItem? {
        if mediumKind == .anime, let at = card.nextAiringAt, at > now {
            return ReleaseScheduleItem(
                medium: .anime,
                mediaId: card.mediaId,
                title: card.title,
                coverImage: card.coverImage ?? card.bannerImage,
                unitKind: .episode,
                unitNumber: card.nextEpisodeNumber.map(Double.init),
                unitLabel: card.nextEpisodeNumber.map { "Ep. \($0)" },
                releaseAt: at,
                basis: .confirmed,
                confidence: nil,
                source: "anilist",
                sourceURL: nil,
                isPast: false,
                precision: .instant
            )
        }
        if mediumKind == .manga, let at = card.nextChapterAt, at > now {
            return ReleaseScheduleItem(
                medium: .manga,
                mediaId: card.mediaId,
                title: card.title,
                coverImage: card.coverImage ?? card.bannerImage,
                unitKind: .chapter,
                unitNumber: card.nextChapterNumber.map(Double.init),
                unitLabel: card.nextChapterNumber.map { "Ch. \($0)" },
                releaseAt: at,
                basis: .estimated,
                confidence: 0.85,
                source: "kuro_estimate",
                sourceURL: nil,
                isPast: false,
                precision: .day
            )
        }
        return nil
    }

    /// What the opening line may claim (`HomeShelfPolicy.opening`), over every title in progress in
    /// this medium (scenes and Also watching alike): released units not reached yet, summed, and
    /// whether nothing is new and nothing unknown (the quiet card).
    private func openingState(_ inProgress: [HomeCard]) -> (available: Int, caughtUp: Bool) {
        let entries = inProgress.map { card in
            HomeShelfPolicy.OpeningEntry(progress: home.displayedProgress(for: card), available: availableUnits(card),
                                         catalogueStatus: card.catalogueStatus)
        }
        let opening = HomeShelfPolicy.opening(entries)
        return (opening.newUnits, opening.nothingNew)
    }

    /// Club members who wrote about this title, in this medium (real display names only, never invented).
    private func clubNames(_ card: HomeCard) -> [String] {
        HomeShelfPolicy.clubNames(home.bundle?.club.items ?? [], mediaId: card.mediaId, medium: home.medium)
    }

    private func animeScenes(_ cards: [HomeCard], snapshot: DerivedSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(cards) { card in animeScene(card, snapshot: snapshot) }
        }
    }

    private func animeScene(_ card: HomeCard, snapshot: DerivedSnapshot) -> some View {
        let origin = actionScope.capture(session: libraryActions.accountSession)
        let cardSnap = snapshot.metrics(for: card)
        let state = cardSnap?.keyState ?? keyState(card)
        let fact = HomeSceneFact.make(
            hasNew: cardSnap?.hasNewUnit ?? false,
            // The same rule as the key and the readout, so the card never says "Up to date" beside a +1.
            knownCaughtUp: state.caughtUp,
            clubNames: clubNames(card), medium: mediumKind)
        let zID = zoomID(surface: "scene", card: card)
        return HomeSceneCard(
            title: card.title,
            artURL: artworkURL(card),
            material: material(card),
            season: HomeSeasonTab.make(card),
            readout: readout(card, state: state),
            fact: fact,
            compact: compactColumn,
            zoomSourceID: zID,
            nextRelease: cardSnap?.nextRelease,
            onSetStatus: { status in setCardStatus(card, to: status, origin: origin) },
            onEdit: { editCard(card) },
            onOpen: { open(card, zoomSourceID: zID) },
            // The season overview is a journey (navigation contract N8): its rows push titles.
            onSeason: { routes.openPage(HomeSeasonJourney.page(for: card)) },
            onClub: { open(card, zoomSourceID: zID) }
        ) {
            advanceKey(card, style: .light, onArt: true, precomputedState: state)
        }
    }

    @ViewBuilder
    private func animeAlsoWatching(_ cards: [HomeCard], snapshot: DerivedSnapshot) -> some View {
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HomeAlsoWatchingHeading(count: cards.count, medium: mediumKind)
                HomeAlsoWatchingGrid(compact: compactColumn) {
                    ForEach(cards) { card in
                        let state = snapshot.metrics(for: card)?.keyState ?? keyState(card)
                        let zID = zoomID(surface: "also", card: card)
                        HomeAlsoWatchingTile(
                            title: card.title,
                            posterURL: (card.coverImage ?? card.bannerImage).flatMap(URL.init(string:)),
                            material: material(card),
                            stamp: HomeSeasonTab.make(card),
                            readout: readout(card, state: state, onTile: true),
                            compact: compactColumn,
                            zoomSourceID: zID,
                            onOpen: { open(card, zoomSourceID: zID) }
                        ) {
                            advanceKey(card, style: .material(material(card)), onArt: false, precomputedState: state)
                        }
                    }
                }
            }
            // 25 pt under the last scene (the opening block's 12 pt spacing plus 13), to the heading
            // row's 21 pt line box.
            .padding(.top, 13)
        }
    }

    // MARK: Manga ("Now reading" leaves: equal covers, the chapter count and the solid manga key)

    private func mangaLeaves(_ cards: [HomeCard], snapshot: DerivedSnapshot) -> some View {
        let origin = actionScope.capture(session: libraryActions.accountSession)
        return HomeMangaLeaves(cards: cards, containerWidth: contentWidth,
                               readout: { card in
                                   let state = snapshot.metrics(for: card)?.keyState ?? keyState(card)
                                   return HomeMangaLeafReadout(
                                       label: state.label,
                                       caughtUp: state.caughtUp,
                                       spoken: progressSpoken(card, state: state),
                                       outNow: mangaLeafOutNow(card, progress: state.progress)
                                   )
                               },
                               onOpen: { open($0) },
                               onSetStatus: { card, status in setCardStatus(card, to: status, origin: origin) },
                               onEdit: { card in editCard(card) }) { card in
            advanceKey(card, style: .dark, precomputedState: snapshot.metrics(for: card)?.keyState)
        }
    }

    private func setCardStatus(_ card: HomeCard, to status: ListStatus, origin: AccountActionScope.Ticket?) {
        let renderedKind = mediumKind
        let key = MediaKey(kind: renderedKind, id: card.mediaId)
        let cap = renderedKind == .manga ? card.chapters : card.episodes
        let progressEdit: FieldChange<Int> = {
            if status == .completed, let cap, cap > 0, home.displayedProgress(for: card) < cap {
                return .set(cap)
            }
            return .unchanged
        }()
        performTicketed(origin: origin) { ticket in
            let outcome = await libraryActions.apply(
                LibraryEdit(status: .set(status), progress: progressEdit),
                to: key,
                createIfMissing: status
            )
            guard actionScope.isCurrent(ticket, session: libraryActions.accountSession) else { return }
            let german = KuroLocale.isGerman
            if case .failed = outcome {
                KuroAccessibility.errorHaptic()
                progressToasts.show(HomeProgressToastCopy.message(.failed, german: german), undo: nil)
                return
            }
            KuroAccessibility.successHaptic()
            plans.dismiss()
            let label = DiscoverPlanKey.menuChoiceTitle(status, kind: renderedKind, german: german)
            progressToasts.show("\(card.title): \(label)", undo: nil)
        }
    }

    private func editCard(_ card: HomeCard) {
        let media = Media(
            id: card.mediaId,
            kind: mediumKind,
            title: card.title,
            imageURL: card.coverImage ?? card.bannerImage,
            year: "",
            displayDescription: "",
            episodes: card.episodes,
            chapters: card.chapters,
            rating: nil,
            genres: nil,
            statusRaw: card.catalogueStatus,
            formatRaw: card.format,
            popularityValue: nil,
            trendingValue: nil,
            createdAtValue: nil
        )
        routes.presentTrackingEditor(TrackingEditorRequest(media: media))
    }

    /// One leaf's "Ch. N" readout: the same count, caught-up rule and spoken label as the key,
    /// plus a concise monochrome indicator of chapters currently released on ongoing manga.
    private func mangaReadout(_ card: HomeCard) -> HomeMangaLeafReadout {
        let state = keyState(card)
        return HomeMangaLeafReadout(
            label: state.label,
            caughtUp: state.caughtUp,
            spoken: progressSpoken(card, state: state),
            outNow: mangaLeafOutNow(card, progress: state.progress)
        )
    }

    private func mangaLeafOutNow(_ card: HomeCard, progress: Int) -> String? {
        guard mediumKind == .manga,
              card.catalogueStatus?.uppercased() == "RELEASING" || card.chapters == nil,
              let latest = card.latestChapter, latest > 0 else { return nil }
        let out = Int(floor(latest))
        let unread = max(0, out - progress)
        if KuroLocale.isGerman {
            return unread > 0 ? "\(out) da · +\(unread)" : "\(out) da"
        }
        return unread > 0 ? "\(out) out · +\(unread)" : "\(out) out"
    }

    // MARK: Progress and the advance key

    private struct KeyState {
        let progress: Int
        let label: String
        let cap: Int?
        let caughtUp: Bool
        let needsChoice: Bool
    }

    private func keyState(_ card: HomeCard) -> KeyState {
        let progress = home.displayedProgress(for: card)
        let label = home.displayedProgressLabel(medium: home.medium, mediaId: card.mediaId,
            serverLabel: card.progressLabel, lifecycleId: UUID(uuidString: card.lifecycleId)) ?? String(progress)
        let cap = mediumKind == .manga ? card.chapters : card.episodes
        // Both media: also caught up when every released unit is reached (the next episode has not
        // aired, the next chapter is not out), so Home never offers a +1 for an unreleased unit. The
        // same released count the opening line and the manga detail page's Up next read
        // (`availableUnits`: nil without a schedule, so an unknown count never reads caught up).
        let caughtUp = HomeShelfPolicy.homeKeyCaughtUp(progress: progress, total: cap, available: availableUnits(card))
        let unitId = home.displayedUnitId(medium: home.medium, mediaId: card.mediaId,
            serverUnitId: card.unitId, lifecycleId: UUID(uuidString: card.lifecycleId))
        return KeyState(progress: progress, label: label, cap: cap, caughtUp: caughtUp,
                        needsChoice: unitId != nil || Int(label) != progress)
    }

    /// The prototype readout's values for a scene or tile: "Ep." (or "Caught up" on a scene; a tile
    /// keeps "Ep.", as the prototype hides the completion word there), the count, the catalogue total
    /// when known, and how far along the scrub is. One caught-up string for the readout, the key and
    /// the spoken label (`KuroAdvanceCopy.caughtUpLabel`).
    private func readout(_ card: HomeCard, state: KeyState, onTile: Bool = false) -> HomeProgressReadout {
        let unit = mediumKind == .manga ? KuroLocale.text("Ch.", "Kap.") : KuroLocale.text("Ep.", "Folge")
        let fraction = state.cap.flatMap { $0 > 0 ? min(1, Double(state.progress) / Double($0)) : nil }
        return HomeProgressReadout(
            unit: state.caughtUp && !onTile ? KuroAdvanceCopy.caughtUpLabel(title: nil, german: KuroLocale.isGerman) : unit,
            value: state.label,
            total: state.cap,
            caughtUp: state.caughtUp,
            // A tile shows no total: caught up, its trace is full (everything out so far is watched),
            // as the prototype's tiles read; a scene keeps the catalogue fraction beside "N / total".
            fraction: onTile && state.caughtUp ? 1 : fraction,
            spoken: progressSpoken(card, state: state))
    }

    /// "Episode 7 of 26" / "Folge 7 von 26"; "Caught up" when there is nothing left.
    private func progressSpoken(_ card: HomeCard, state: KeyState) -> String {
        if state.caughtUp { return KuroAdvanceCopy.caughtUpLabel(title: nil, german: KuroLocale.isGerman) }
        let word = mediumKind == .manga ? KuroLocale.text("Chapter", "Kapitel") : KuroLocale.text("Episode", "Folge")
        guard let cap = state.cap, cap > 0 else { return "\(word) \(state.label)" }
        return KuroLocale.text("\(word) \(state.label) of \(cap)", "\(word) \(state.label) von \(cap)")
    }

    private func confirmationKey(_ card: HomeCard) -> String { "\(home.medium)|\(card.mediaId)" }

    /// The +1 key (shared `KuroAdvanceKey`): a sibling of the title's detail target, never nested.
    /// `onArt` set (anime scenes and tiles): a caught-up key is the prototype's disabled step, a quiet
    /// ✓ with no face. After a durable save (the displayed progress rose) the key plays its confirm /
    /// restore stamp; a refused or failed advance never stamps.
    @ViewBuilder
    private func advanceKey(
        _ card: HomeCard,
        style: KuroAdvanceKey.Style,
        onArt: Bool? = nil,
        precomputedState: KeyState? = nil
    ) -> some View {
        let origin = actionScope.capture(session: libraryActions.accountSession)
        let renderedMedium = home.medium
        let state = precomputedState ?? keyState(card)
        let phase: KuroAdvanceKey.Phase = state.needsChoice ? .needsChoice : (state.caughtUp ? .caughtUp : .advance)
        let label: String = {
            switch phase {
            case .needsChoice:
                return mediumKind == .manga
                    ? KuroLocale.text("Choose the next chapter of \(card.title)", "Nächstes Kapitel von \(card.title) auswählen")
                    : KuroLocale.text("Choose the next episode of \(card.title)", "Nächste Folge von \(card.title) auswählen")
            case .caughtUp:
                return KuroAdvanceCopy.caughtUpLabel(title: card.title, german: KuroLocale.isGerman)
            case .advance, .pending:
                return KuroAdvanceCopy.label(medium: mediumKind, nextUnit: state.progress + 1, title: card.title,
                                             current: state.progress, total: state.cap, german: KuroLocale.isGerman)
            }
        }()
        let stampKey = confirmationKey(card)
        if phase == .caughtUp, let onArt {
            HomeCaughtUpKey(onArt: onArt, accessibilityText: label)
        } else if phase == .caughtUp, style == .dark {
            // The manga leaf: the prototype's disabled light raised key (pale face, grey rule, thin ✓);
            // the solid #2b342e face is only the active +1 (`ref-home-quiet-manga-390.png`).
            HomeLeafCaughtUpKey(accessibilityText: label)
        } else {
            HomeAdvanceKeyLeaf(
                style: style,
                phase: phase,
                accessibilityText: label,
                stampKey: stampKey,
                feedback: cardFeedback
            ) {
                if state.needsChoice {
                    open(card)
                } else {
                    performTicketed(origin: origin) { ticket in
                        guard home.medium == renderedMedium else { return }
                        let before = home.displayedProgress(for: card)
                        let account = libraryActions.accountSession.current
                        await home.advance(card)
                        let current = actionScope.isCurrent(ticket, session: libraryActions.accountSession)
                        let sameMedium = home.medium == renderedMedium
                        guard current, sameMedium else { return }
                        let after = home.displayedProgress(for: card)
                        reportAdvance(card, before: before, after: after, account: account)
                        guard HomeShelfPolicy.shouldStamp(before: before, after: after, ticketCurrent: current,
                                                          mediumUnchanged: sameMedium) else { return }
                        cardFeedback.confirmations[stampKey, default: 0] += 1
                    }
                }
            }
        }
    }

    // MARK: +1 toast (PROTOTYPE_SPEC.md §3.4, §6)

    /// After a +1 for the presentation that made it: "Progress saved." / "Caught up." with Undo, or the
    /// failure (no Undo). A +1 that needs a choice on the title's page shows no toast (the status line
    /// says so).
    private func reportAdvance(_ card: HomeCard, before: Int, after: Int, account: AccountContext?) {
        // Every way Home's +1 fails to save says `progressNotSaved` (storage unavailable included).
        let saveFailed = home.statusMessage == HomeCopy.progressNotSaved
        guard let result = HomeProgressToastCopy.advanceResult(
            before: before, after: after, caughtUpAfter: keyState(card).caughtUp, saveFailed: saveFailed) else { return }
        let undo = account.flatMap { account -> HomeProgressToasts.Undo? in
            guard result != .failed else { return nil }
            return HomeProgressToasts.Undo(medium: home.medium, mediaId: card.mediaId, lifecycleId: card.lifecycleId,
                                           before: before, after: after, account: account)
        }
        plans.dismiss()
        progressToasts.show(HomeProgressToastCopy.message(result, german: KuroLocale.isGerman), undo: undo)
    }

    private func plannedReadout(_ card: HomeCard, onTile: Bool = false) -> HomeProgressReadout {
        let cap = mediumKind == .manga ? card.chapters : card.episodes
        let unit = mediumKind == .manga ? KuroLocale.text("Ch.", "Kap.") : KuroLocale.text("Ep.", "Folge")
        let fraction: Double? = cap.flatMap { $0 > 0 ? 0.0 : nil }
        let spoken: String = {
            guard let cap, cap > 0 else {
                return KuroLocale.text("Planned, not started yet", "Vorgemerkt, noch nicht begonnen")
            }
            let unitWord = mediumKind == .manga ? KuroLocale.text("chapters", "Kapitel") : KuroLocale.text("episodes", "Folgen")
            return KuroLocale.text("Planned, \(cap) \(unitWord)", "Vorgemerkt, \(cap) \(unitWord)")
        }()
        return HomeProgressReadout(
            unit: unit,
            value: "0",
            total: cap,
            caughtUp: false,
            fraction: onTile ? nil : fraction,
            spoken: spoken
        )
    }

    private func plannedMangaReadout(_ card: HomeCard) -> HomeMangaLeafReadout {
        let spoken: String = {
            if let cap = card.chapters, cap > 0 {
                return KuroLocale.text("Planned, \(cap) chapters", "Vorgemerkt, \(cap) Kapitel")
            }
            if let latest = card.latestChapter, latest > 0 {
                return KuroLocale.text("Planned, \(Int(floor(latest))) chapters out", "Vorgemerkt, \(Int(floor(latest))) Kapitel erschienen")
            }
            return KuroLocale.text("Planned, not started yet", "Vorgemerkt, noch nicht begonnen")
        }()
        return HomeMangaLeafReadout(label: "0", caughtUp: false, spoken: spoken, outNow: mangaLeafOutNow(card, progress: 0))
    }

    @ViewBuilder
    private func startPlannedKey(_ card: HomeCard, style: KuroAdvanceKey.Style) -> some View {
        let origin = actionScope.capture(session: libraryActions.accountSession)
        let renderedMedium = home.medium
        let cap = mediumKind == .manga ? card.chapters : card.episodes
        let label = mediumKind == .manga
            ? KuroLocale.text("Start reading \(card.title) at chapter 1", "\(card.title) ab Kapitel 1 starten")
            : KuroLocale.text("Start watching \(card.title) at episode 1", "\(card.title) ab Folge 1 starten")
        let stampKey = confirmationKey(card)
        HomePlannedStartKeyLeaf(
            style: style,
            accessibilityText: label,
            mediaId: card.mediaId,
            stampKey: stampKey,
            feedback: cardFeedback
        ) {
            guard !cardFeedback.startingPlannedIds.contains(card.mediaId) else { return }
            cardFeedback.startingPlannedIds.insert(card.mediaId)
            performTicketed(origin: origin) { ticket in
                defer { cardFeedback.startingPlannedIds.remove(card.mediaId) }
                guard home.medium == renderedMedium else { return }
                let key = MediaKey(kind: mediumKind, id: card.mediaId)
                let entry = library.entry(for: key)
                let current = max(entry?.progress ?? card.progress, 0)
                let target = cap.map { min(max(1, current + 1), max(1, $0)) } ?? max(1, current + 1)
                let outcome = await DetailAdvance.advance(key, from: entry?.status ?? .planning, to: target,
                                                          actions: libraryActions)
                guard actionScope.isCurrent(ticket, session: libraryActions.accountSession),
                      home.medium == renderedMedium else { return }
                guard let change = outcome.change else {
                    KuroAccessibility.errorHaptic()
                    plans.dismiss()
                    plannedStartUndo = nil
                    progressToasts.show(HomeProgressToastCopy.message(.failed, german: KuroLocale.isGerman), undo: nil)
                    return
                }
                KuroAccessibility.successHaptic()
                cardFeedback.confirmations[stampKey, default: 0] += 1
                let caughtUp = cap.map { target >= $0 } ?? false
                let message = HomeProgressToastCopy.message(caughtUp ? .caughtUp : .saved, german: KuroLocale.isGerman)
                plans.dismiss()
                progressToasts.show(message, undo: nil)
                if let toastId = progressToasts.toast?.id {
                    plannedStartUndo = (toastId: toastId, change: change, medium: renderedMedium, key: key)
                }
            }
        }
    }

    /// The toast's Undo, offered only while `HomeStore.undo` would act on its title.
    private var progressUndoApplies: Bool {
        guard let undo = progressToasts.toast?.undo else { return false }
        return HomeProgressToasts.undoApplies(undo, lastKey: home.lastAdvancedKey,
                                              lastLifecycle: home.lastAdvancedLifecycle?.uuidString)
    }

    private var startUndoApplies: Bool {
        guard let toastId = progressToasts.toast?.id, let undo = plannedStartUndo else { return false }
        return undo.toastId == toastId && undo.medium == home.medium
    }

    @ViewBuilder
    private var progressToast: some View {
        if let toast = progressToasts.toast {
            let german = KuroLocale.isGerman
            let canUndoStart = startUndoApplies
            TastePlanToastView(message: toast.message, showsUndo: progressUndoApplies || canUndoStart, german: german,
                               onUndo: {
                                   if canUndoStart {
                                       undoPlannedStart()
                                   } else {
                                       undoAdvance()
                                   }
                               },
                               onDismiss: {
                                   plannedStartUndo = nil
                                   progressToasts.dismiss()
                               })
                .id(toast.id)
                .transition(.opacity)
                .onAppear { AccessibilityNotification.Announcement(toast.message).post() }
        }
    }

    private func undoPlannedStart() {
        guard startUndoApplies, let undo = plannedStartUndo,
              libraryActions.accountSession.isCurrent(undo.change.account),
              home.medium == undo.medium else { return }
        plannedStartUndo = nil
        progressToasts.dismiss()
        let origin = actionScope.capture(session: libraryActions.accountSession)
        performTicketed(origin: origin) { ticket in
            guard let edit = DetailAdvance.undoEdit(undo.change, projection: library.entry(for: undo.key)) else { return }
            let outcome = await DetailAdvance.undo(edit, undo.key, account: undo.change.account, actions: libraryActions)
            guard actionScope.isCurrent(ticket, session: libraryActions.accountSession),
                  home.medium == undo.medium else { return }
            progressToasts.show(HomeProgressToastCopy.message(outcome.error == nil ? .undone : .failed,
                                                              german: KuroLocale.isGerman), undo: nil)
        }
    }

    /// A progress save of this account still waits in the outbox (unsent, on its way, or offline).
    private var progressSavePending: Bool {
        library.allEntries.contains { library.pendingProgress(for: $0.key) != nil }
    }

    /// Restores the count the toast reports, once, for the account and medium that made the +1, also
    /// once the drain has attempted it (`HomeProgressToasts.performUndo`); then "Undone." or where the
    /// progress stays.
    private func undoAdvance() {
        guard progressUndoApplies, let undo = progressToasts.takeUndo(),
              libraryActions.accountSession.isCurrent(undo.account), home.medium == undo.medium,
              let card = home.bundle?.active.first(where: {
                  $0.mediaId == undo.mediaId && $0.lifecycleId.lowercased() == undo.lifecycleId.lowercased()
              }) else { return }
        let origin = actionScope.capture(session: libraryActions.accountSession)
        performTicketed(origin: origin) { ticket in
            let result = await HomeProgressToasts.performUndo(undo, card: card, home: home,
                                                              session: libraryActions.accountSession)
            guard actionScope.isCurrent(ticket, session: libraryActions.accountSession),
                  home.medium == undo.medium else { return }
            progressToasts.show(HomeProgressToastCopy.message(result, german: KuroLocale.isGerman), undo: nil)
        }
    }

    // MARK: Invitation (approved 2026-10-09; copy frozen)

    private var invitationActions: some View {
        VStack(alignment: .leading, spacing: 22) {
            invitationAction(
                kicker: KuroLocale.text("Find", "Finden"),
                title: KuroLocale.text("Your first title", "Deinen ersten Titel"),
                label: KuroLocale.text("Find your first title", "Finde deinen ersten Titel")
            ) {
                onFindTitle?(home.medium)
            }
            invitationAction(
                kicker: "Import",
                title: KuroLocale.text("Your list", "Deine Liste"),
                label: KuroLocale.text("Import your list", "Importiere deine Liste")
            ) {
                showImportChooser = true
            }
            if otherMediumOccupied {
                invitationAction(
                    kicker: mediumKind == .manga ? "Anime" : "Manga",
                    title: mediumKind == .manga
                        ? KuroLocale.text("Go to your anime", "Zu deinen Anime")
                        : KuroLocale.text("Go to your manga", "Zu deinen Manga"),
                    label: mediumKind == .manga
                        ? KuroLocale.text("Go to your anime", "Zu deinen Anime")
                        : KuroLocale.text("Go to your manga", "Zu deinen Manga")
                ) {
                    home.selectMedium(mediumKind == .manga ? "anime" : "manga")
                }
            }
        }
    }

    private func invitationAction(
        kicker: String,
        title: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Text(kicker)
                    .kuroKicker()
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(title)
                        .font(.kuroTitle())
                        .foregroundStyle(Color.kuroInk)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.right")
                        .font(.kuroCustom(13, weight: .medium, relativeTo: .footnote, maxSize: 22))
                        .foregroundStyle(Color.kuroInk)
                        .accessibilityHidden(true)
                }
                Rectangle()
                    .fill(Color.kuroInk)
                    .frame(height: 1)
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(HomeContactStyle())
        .accessibilityLabel(label)
    }

    private var invitationCopy: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(KuroLocale.text("Your next story starts here.", "Deine nächste Geschichte beginnt hier."))
                .font(.kuroDisplay(weight: .light))
                .tracking(-0.8)
                .lineSpacing(-4)
                .foregroundStyle(Color.kuroInk)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 300, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            Rectangle()
                .fill(Color.kuroInk)
                .frame(width: 46, height: 2)
            Text(KuroLocale.text("Find something to watch or read, or bring the list you already have.",
                                 "Finde etwas zum Schauen oder Lesen, oder bring die Liste mit, die du schon hast."))
                .font(.kuroBody())
                .foregroundStyle(Color.kuroInkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 300, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Coming up and the calendar (the account's release schedule, with certainty)

    private var scheduleItems: [ReleaseScheduleItem] {
        let base = releases.scheduleItems(for: mediumKind)
        guard let active = home.bundle?.active, !active.isEmpty else { return base }
        let coveredIds = Set(base.map(\.mediaId))
        let now = Date()
        let fallbacks = active.compactMap { card -> ReleaseScheduleItem? in
            guard !coveredIds.contains(card.mediaId) else { return nil }
            let isEligibleStatus = HomeShelfPolicy.isInProgress(listType: card.listType)
                || card.listType.uppercased() == "PLANNING"
                || HomeShelfPolicy.isPaused(listType: card.listType)
            guard isEligibleStatus else { return nil }
            return cardFallbackRelease(card, now: now)
        }
        return fallbacks.isEmpty ? base : (base + fallbacks)
    }

    /// The row's cover: the schedule's own, else the matching Home card's (fallback rows carry none).
    private func coverURL(for item: ReleaseScheduleItem, snapshot: DerivedSnapshot) -> String? {
        if let own = item.coverImage, !own.isEmpty { return own }
        let card = snapshot.activeByMediaId[item.mediaId]
        return card?.coverImage ?? card?.bannerImage
    }

    /// What the schedule can claim for the selected medium (previews and snapshots: an answer).
    private var scheduleCoverage: ReleaseScheduleCoverage {
        skipNetworkLoad ? .complete : releases.scheduleCoverage(for: mediumKind)
    }

    @ViewBuilder
    private func comingUpLine(proxy: ScrollViewProxy, snapshot: DerivedSnapshot) -> some View {
        let items = snapshot.scheduleItems
        let hasInstant = !skipNetworkLoad && items.contains { $0.effectivePrecision == .instant && $0.releaseAt != nil }
        if hasInstant {
            TimelineView(.everyMinute) { context in
                comingUpLineContent(items: items, copy: ReleaseCopy.current(now: context.date), proxy: proxy, snapshot: snapshot)
            }
        } else {
            comingUpLineContent(items: items, copy: ReleaseCopy.current(), proxy: proxy, snapshot: snapshot)
        }
    }

    private func comingUpLineContent(items: [ReleaseScheduleItem], copy: ReleaseCopy, proxy: ScrollViewProxy, snapshot: DerivedSnapshot) -> some View {
        let offline = !network.isConnected
        let coverage = scheduleCoverage
        let summary = HomeGlanceSummary.make(items: items, copy: copy, offline: offline, coverage: coverage,
                                             checked: scheduleChecked)
        let retry = scheduleChecked
            && HomeCalendarPresentation.offersRetry(items: items, copy: copy, offline: offline, coverage: coverage)
        let origin = actionScope.capture(session: libraryActions.accountSession)
        let glance = HomeComingUpGlance(summary: summary, compact: compactColumn) { item in
            coverURL(for: item, snapshot: snapshot).flatMap(URL.init(string:))
        }
        return VStack(alignment: .leading, spacing: KuroDesignSpacing.xs) {
            if summary.linksToCalendar {
                Button {
                    if reduceMotion { proxy.scrollTo("upcoming-calendar", anchor: .top) }
                    else { withAnimation(KuroMotion.settle) { proxy.scrollTo("upcoming-calendar", anchor: .top) } }
                    calendarFocused = true
                } label: {
                    glance
                }
                .buttonStyle(HomeContactStyle())
                .accessibilityLabel(summary.spoken(german: copy.german))
                .accessibilityHint(KuroLocale.text("Shows the calendar", "Zeigt den Kalender"))
            } else {
                glance
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(summary.spoken(german: copy.german))
            }
            if retry {
                // Failed refresh (rulebook §9): scoped to this section, with the action that fixes it.
                Button {
                    perform(origin: origin) { await releases.loadSchedule(force: true) }
                } label: {
                    Text(KuroLocale.text("Try again", "Erneut versuchen"))
                        .font(.kuroMeta(weight: .medium))
                        .foregroundStyle(Color.kuroInk)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HomeContactStyle())
            }
        }
    }

    /// The prototype's calendar card (`HomeCalendarCard`: the "Coming up." heading and its summary, the
    /// day groups, "Dates to come"), only when it has rows or the schedule is still being asked (its
    /// in-place loading shape): an empty schedule is said once, by Coming up, never again under a
    /// second heading. The glance scrolls here and moves VoiceOver focus to it.
    @ViewBuilder
    private func calendarSection(snapshot: DerivedSnapshot) -> some View {
        let groups = HomeCalendarPresentation.groups(snapshot.scheduleItems, copy: ReleaseCopy.current())
        let coverage = scheduleCoverage
        if !groups.isEmpty || HomeCalendarCard.showsLoading(groups: groups, coverage: coverage) {
            HomeCalendarCard(groups: groups, coverage: coverage,
                             coverFor: { coverURL(for: $0, snapshot: snapshot) },
                             titleFor: { item in snapshot.activeByMediaId[item.mediaId]?.title ?? "" },
                             seasonFor: { item in seasonPrefix(for: item, snapshot: snapshot) },
                             medium: mediumKind,
                             liveCountdown: !skipNetworkLoad)
                // 32 pt above the heading (the shelf's 24 pt spacing plus 8).
                .padding(.top, 8)
                // The paper feed's 22 pt side padding (18 on small phones): 2 pt inside the gutter.
                .padding(.horizontal, HomeFeedInsets.feed)
                .id("upcoming-calendar")
                .accessibilityFocused($calendarFocused)
        }
    }

    /// "S2" for an anime row whose title's season number Home holds (the card's ladder section);
    /// nil for manga and when the number is unknown (never "S1" by default).
    private func seasonPrefix(for item: ReleaseScheduleItem, snapshot: DerivedSnapshot) -> String? {
        guard item.medium == .anime,
              let card = snapshot.activeByMediaId[item.mediaId],
              let tab = HomeSeasonTab.make(card), tab.word != nil else { return nil }
        return "S\(tab.number)"
    }

    // MARK: Private club room (only with real clubs and real, authorized notes)

    /// The prototype's club room (`HomeClubRoom`) for the club with the latest real activity
    /// (`HomeClubRoom.pick` over `ClubsStore.myClubs`); nothing without one. Notes come from Home's club
    /// slice and are shown only when the reader has one club (`roomNotes`: the slice carries no club
    /// id), so "Couldn't load club notes." is said only then. A failed clubs read with no club known is
    /// the branded failure (or offline), never "no clubs".
    @ViewBuilder
    private func clubSection(origin: AccountActionScope.Ticket?) -> some View {
        let rows = clubs.myClubs.compactMap { ClubSummary(row: $0) }
        let clubCount = rows.count
        let slice = home.bundle?.club
        let readFailure: (failed: Bool, transport: Bool) = {
            if case .failed(let transport) = clubs.myClubsPhase.settled { return (true, transport) }
            return (false, false)
        }()
        let offline = readFailure.transport || !network.isConnected
        let presentation = HomeClubRoom.presentation(
            picked: HomeClubRoom.pick(clubs: rows), clubsReadFailed: readFailure.failed,
            notesFailed: slice?.state == "error" && clubCount <= 1, offline: offline)
        switch presentation {
        case .hidden:
            EmptyView()
        case .room(let club, let notesFailed):
            HomeClubRoom(club: club, notes: roomNotes(slice, club: club, clubCount: clubCount),
                         otherClubCount: max(0, clubCount - 1), medium: mediumKind,
                         notesFailed: notesFailed, notesOffline: notesFailed && !network.isConnected,
                         onRetry: { perform(origin: origin) { await home.load() } },
                         onOpenClubs: onOpenClubs)
                // `.club-room` margin 32/-5/0: 32 pt under the calendar (the shelf's 24 + 8) and 5 pt
                // past the paper feed on each side (3 pt past the page gutter).
                .padding(.top, 8)
                .padding(.horizontal, HomeFeedInsets.room)
        case .failed, .offline:
            HomeClubRoomFailure(medium: mediumKind, offline: presentation == .offline) {
                perform(origin: origin) { await clubs.fetchMyClubs() }
            }
        }
    }

    /// The room's notes with the title and cover Home holds for each (either medium's page).
    private func roomNotes(_ slice: HomeClubSlice?, club: ClubSummary, clubCount: Int) -> [HomeClubRoom.Note] {
        let attributed = HomeClubRoom.roomNotes(slice?.items ?? [], club: club, clubCount: clubCount)
        if !attributed.isEmpty {
            return attributed.map { item in
                let manga = item.mediaType.lowercased() == "manga"
                let card = (manga ? home.manga : home.anime)?.active.first { $0.mediaId == item.mediaId }
                return HomeClubRoom.Note(item: item, title: card?.title, coverImage: card?.coverImage ?? card?.bannerImage)
            }
        }
        if clubCount > 1, let cached = clubs.cachedBundle(clubId: club.id) {
            return HomeClubRoom.bundleNotes(from: cached)
        }
        return []
    }

    // MARK: Helpers

    private func zoomID(surface: String, card: HomeCard) -> String? {
        guard zoomNamespace != nil, !reduceMotion else { return nil }
        return "home-\(surface)-\(home.medium)-\(card.lifecycleId)-\(card.mediaId)"
    }

    private func open(_ card: HomeCard, zoomSourceID: String? = nil) {
        routes.openMedia(MediaRoute(kind: mediumKind, id: card.mediaId, zoomSourceID: zoomSourceID))
    }

    @ViewBuilder
    private func cover(_ raw: String?) -> some View {
        KuroMediaFrame(url: raw.flatMap(URL.init(string:)), maxPixelSize: 800) {
            Color.kuroMissingArt
        }
    }
}

/// The prototype's paper feed sits 2 pt inside Home's gutter (22 pt at 390/430, 18 pt at 320, the
/// `.paper-feed` padding 0/22/20); the club room bleeds 5 pt past the feed (`margin 32/-5/0`).
enum HomeFeedInsets {
    static let feed: CGFloat = 2
    static let room: CGFloat = -3
}

/// Leaf-isolated confirm/pending state so tapping +1 or +Start never invalidates `HomeView.body`.
@MainActor
@Observable
private final class HomeCardFeedbackState {
    var startingPlannedIds: Set<Int> = []
    var confirmations: [String: Int] = [:]

    func reset() {
        startingPlannedIds.removeAll()
        confirmations.removeAll()
    }
}

private struct HomeAdvanceKeyLeaf: View {
    let style: KuroAdvanceKey.Style
    let phase: KuroAdvanceKey.Phase
    let accessibilityText: String
    let stampKey: String
    let feedback: HomeCardFeedbackState
    let action: () -> Void

    var body: some View {
        KuroAdvanceKey(
            style: style,
            phase: phase,
            accessibilityText: accessibilityText,
            confirmTrigger: feedback.confirmations[stampKey] ?? 0,
            action: action
        )
    }
}

private struct HomePlannedStartKeyLeaf: View {
    let style: KuroAdvanceKey.Style
    let accessibilityText: String
    let mediaId: Int
    let stampKey: String
    let feedback: HomeCardFeedbackState
    let action: () -> Void

    var body: some View {
        let inFlight = feedback.startingPlannedIds.contains(mediaId)
        KuroAdvanceKey(
            style: style,
            phase: inFlight ? .pending : .advance,
            accessibilityText: accessibilityText,
            confirmTrigger: feedback.confirmations[stampKey] ?? 0,
            action: action
        )
    }
}

/// Non-observable reference storage so 120 Hz vertical scroll updates never invalidate `HomeView.body`.
private final class HomeScrollMemory {
    var anime: CGFloat = 0
    var manga: CGFloat = 0
}

/// ScrollPosition alone discards its absolute point after a user drag. Keep the observed
/// offset in the account-keyed reference box; each medium restores its own offset on remount.
private struct HomeMediumScroll<Content: View>: View {
    let initialOffset: CGFloat
    var scrollToTopTick: Int = 0
    let onOffsetChange: (CGFloat) -> Void
    var onRefresh: (@MainActor @Sendable () async -> Bool)? = nil
    @ViewBuilder let content: () -> Content
    @State private var position = ScrollPosition(edge: .top)
    @State private var restored = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        baseScroll
            .scrollContentBackground(.hidden)
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                max(0, geometry.contentOffset.y + geometry.contentInsets.top)
            } action: { _, value in
                if restored { onOffsetChange(value) }
            }
            .onChange(of: scrollToTopTick) { _, _ in
                let animation = KuroMotion.playsMotionNow(reduceMotion: reduceMotion) ? KuroMotion.settle : nil
                withAnimation(animation) { position.scrollTo(edge: .top) }
            }
            .task {
                position.scrollTo(y: initialOffset)
                restored = true
            }
    }

    @ViewBuilder
    private var baseScroll: some View {
        if let onRefresh {
            ScrollView { content() }
                .kuroRefreshable(surface: .home) { await onRefresh() }
        } else {
            ScrollView { content() }
        }
    }
}

// Shared by Home and the season detail so the exact artwork material uses one parser.
extension Color {
    init?(hexString: String?) {
        guard var raw = hexString?.trimmingCharacters(in: .whitespacesAndNewlines), raw.hasPrefix("#"), raw.count == 7 else { return nil }
        raw.removeFirst()
        guard Int(raw, radix: 16) != nil else { return nil }
        self.init(hex: raw)
    }
}

/// A small amount of contact feedback (120 ms); Reduce Motion keeps the control stationary.
struct HomeContactStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : KuroMotion.contact, value: configuration.isPressed)
    }
}

/// The season overview as a journey page (navigation contract §1, N8). Opened from Home it is the
/// root of a new journey (✕ and a visible grabber); its season rows push the title onto that journey.
enum HomeSeasonJourney {
    /// The page's identity inside `.seasonOverview` (JourneyPage id `season:home:<mediaId>`).
    nonisolated static func pageID(mediaId: Int) -> String { "home:\(mediaId)" }

    static func page(for card: HomeCard) -> JourneyPage {
        .seasonOverview(AnyJourneyPage(id: pageID(mediaId: card.mediaId), title: card.title) {
            HomeSeasonOverview(card: card)
        })
    }
}

/// The season overview opened from the artwork's season tab. Inspecting a season never changes
/// progress.
private struct HomeSeasonOverview: View {
    let card: HomeCard
    @Environment(HomeStore.self) private var home
    @Environment(\.kuroRoutes) private var routes
    /// The compact bar's progress: isolated `@Observable` so 120 Hz scroll never invalidates `body`.
    @State private var collapse = DetailCollapseState()
    @State private var detail: SeriesDetailBundle?
    @State private var failed = false
    /// The season read is not deployed (or answers another contract): seasons are not grouped yet.
    @State private var notGrouped = false
    @State private var attempt = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: KuroDesignSpacing.md) {
                Text(card.title)
                    .font(.kuroFeature())
                    .foregroundStyle(Color.kuroInk)
                    .fixedSize(horizontal: false, vertical: true)
                KuroSectionHeader(KuroLocale.text("Seasons", "Staffeln"), size: .title)
                if notGrouped {
                    notGroupedState
                } else if let detail {
                    if detail.sections.isEmpty {
                        notGroupedState
                    }
                    ForEach(detail.sections) { section in
                        ForEach(section.entries ?? []) { entry in
                            seasonRow(section: section, entry: entry)
                        }
                    }
                } else if failed {
                    KuroStateView(.failed(hasCachedContent: false),
                                  title: KuroLocale.text("Couldn't load the seasons.", "Die Staffeln konnten nicht geladen werden."),
                                  layout: .inline) { attempt += 1 }
                } else {
                    KuroStateView(.loading, layout: .inline)
                }
            }
            .padding(KuroDesignSpacing.padding)
            .kuroReadableWidth()
        }
        .kuroCollapseTracking(collapse, start: 0, distance: 44)
        // The chrome's bar sits over the top of the page: the content starts below it.
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: KuroJourneyChrome.barHeight) }
        .background(Color.kuroCanvasPage)
        .tint(Color.kuroInk)
        .task(id: "\(home.privacyEpoch)|\(attempt)") {
            let epoch = home.privacyEpoch
            #if canImport(Supabase)
            do {
                let loaded = try await home.detailBundle(medium: "anime", mediaId: card.mediaId, sectionId: nil)
                guard epoch == home.privacyEpoch, !Task.isCancelled else { return }
                detail = loaded
                failed = false
                notGrouped = false
            }
            catch is CancellationError {} catch {
                guard epoch == home.privacyEpoch, !Task.isCancelled else { return }
                // A missing contract is not a failure a Retry could fix (spec §3.4): say what is true.
                switch ReleaseFailure.classify(error) {
                case .cancelled: return
                case .notDeployed: notGrouped = true; failed = false
                case .transient: failed = true
                }
            }
            #endif
        }
        .onChange(of: home.privacyEpoch) { _, _ in detail = nil; failed = false; notGrouped = false }
        // ✕ (closes the journey) and Back when pushed; a visible grabber (N8). Full height: the titles
        // its rows push are detail pages.
        .kuroJourneyChrome(title: card.title, collapse: collapse)
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private var notGroupedState: some View {
        Text(KuroLocale.text("Seasons aren't grouped for this title yet.",
                             "Für diesen Titel sind noch keine Staffeln zusammengestellt."))
            .font(.kuroBody())
            .foregroundStyle(Color.kuroInkSecondary)
            .fixedSize(horizontal: false, vertical: true)
        KuroInkButton(KuroLocale.text("Open title", "Titel öffnen"), role: .secondary) {
            routes.openMedia(MediaRoute(kind: .anime, id: card.mediaId))
        }
    }

    private func seasonRow(section: SeriesDetailBundle.Section, entry: SeriesDetailBundle.Section.Entry) -> some View {
        let isCurrent = entry.mediaId == card.mediaId
        return Button { routes.openMedia(MediaRoute(kind: .anime, id: entry.mediaId)) } label: {
            HStack(spacing: 12) {
                if let raw = entry.bannerImage ?? entry.coverImage, let url = URL(string: raw) {
                    KuroMediaFrame(
                        url: url,
                        maxPixelSize: 600,
                        shape: RoundedRectangle(cornerRadius: 3, style: .continuous)
                    ) {
                        Color.kuroMissingArt
                    }
                    .frame(width: 96, height: 54)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(section.name)
                        .font(.kuroBody(weight: .medium))
                        .foregroundStyle(Color.kuroInk)
                    if let episodes = entry.episodes {
                        Text(episodes == 1 ? KuroLocale.text("1 episode", "1 Folge")
                                           : KuroLocale.text("\(episodes) episodes", "\(episodes) Folgen"))
                            .font(.kuroMeta())
                            .foregroundStyle(Color.kuroInkSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isCurrent {
                    Image(systemName: "bookmark.fill")
                        .font(.kuroMeta())
                        .foregroundStyle(Color.kuroInk)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 64)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.kuroHairline).frame(height: 0.5) }
            .contentShape(Rectangle())
        }
        .buttonStyle(HomeContactStyle())
        .accessibilityLabel(isCurrent
            ? KuroLocale.text("\(section.name), the one you're watching", "\(section.name), die du gerade schaust")
            : section.name)
    }
}
