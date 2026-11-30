// Collection page: the Folio lists (spec D9, rulebook §14.4), in both worlds.
// One data path whatever the series flags say: the Collection feed (title, cover, totals; scoped to
// the selected medium and status) joined with the Library store (status, progress, rating: the one
// tracking authority) and the release schedule. Flags off it replaces the legacy grid; flags on it
// replaces the bare series text list. Writes: +1 and its guarded Undo through the owner
// (`CollectionStore.advanceFromList` / `undoListAdvance`: the durable progress outbox with the unit cap,
// or one capped progress edit when the outbox is unavailable; never `HomeStore`, so Home's Undo is not
// armed by a Collection +1); status and removal through `LibraryActions` (via `CollectionStore`'s
// batch scopes for batches). Search covers every status of the medium (rulebook §14.4).

import KuroCore
import KuroLibrary
import SwiftUI

struct EditorialCollectionView: View {
    /// Moves the pager to its Browse page. Used where the pager has one (the live order); where it has
    /// none (series Home), "Find a title" opens the Browse route instead (spec D2, `DiscoverBrowseEntry`).
    let onOpenBrowsePage: () -> Void
    var scrollToTopTick: Int = 0

    @Environment(LibraryStore.self) private var library
    @Environment(CollectionStore.self) private var collection
    @Environment(ReleasesStore.self) private var releases
    @Environment(NetworkMonitor.self) private var networkMonitor
    @Environment(LibraryActions.self) private var libraryActions
    @Environment(HomeStore.self) private var home
    @Environment(FeatureFlags.self) private var flags
    /// W10: optional, so hosts that do not inject it keep rendering (the section then hides).
    @Environment(UpNextStore.self) private var upNext: UpNextStore?
    /// W9: tags and custom lists; absent in hosts that do not inject them (nothing then shows).
    @Environment(LibraryTagsStore.self) private var libraryTags: LibraryTagsStore?
    @Environment(CustomListsStore.self) private var customLists: CustomListsStore?
    @Environment(\.kuroRoutes) private var routes
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var medium: MediaKind = .anime
    /// The last medium chosen here (a per-device convenience; "" until the first choice).
    @AppStorage("kuro.folio.medium") private var storedMedium: String = ""
    @State private var status: FolioStatus = .watching
    @State private var sort: FolioSort = .recent
    @State private var verdictFilter: FolioVerdictFilter = .all
    @State private var planningFilter: FolioPlanningFilter = .all
    @State private var tonightReshuffle: Int = 0
    @State private var startingPlannedKeys: Set<MediaKey> = []
    @AppStorage("kuro.folio.density.anime") private var animeDensity: FolioDensity = .index
    @AppStorage("kuro.folio.density.manga") private var mangaDensity: FolioDensity = .shelf
    @State private var isSearching = false
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @State private var isSelecting = false
    @State private var selectedKeys: Set<String> = []
    @State private var showRemoveConfirm = false
    @State private var notice: FolioNotice?
    @State private var noticeTask: Task<Void, Never>?
    @State private var pendingAdvance: Set<MediaKey> = []
    @State private var classifyTarget: ClassifyTarget?
    @State private var organiseTarget: OrganiseTarget?
    @State private var showImportChooser = false
    @State private var mountedAccount: AccountContext?
    @State private var didInitialLoad = false
    @State private var isLoadingAll = false
    /// The bounded read for search/sort stopped with titles still unread (shown as an honest line).
    @State private var localOrderingTruncated = false
    @State private var scrollPosition = ScrollPosition(edge: .top)

    private struct ClassifyTarget: Identifiable {
        let media: Media
        var id: String { media.stableKey }
    }

    private struct OrganiseTarget: Identifiable {
        let media: Media
        var id: String { media.stableKey }
    }

    private var german: Bool { KuroLocale.isGerman }
    /// The current account while this page is mounted (writes never start from an unmounted page).
    private var activeAccount: AccountContext? {
        mountedAccount == nil ? nil : collection.accountSession.current
    }
    private var isImportedView: Bool { collection.importedTitleKeys != nil }

    /// W10: whether "Up next in your series" shows (and loads): Completed view only, outside search,
    /// selection and the imported-titles view, and only while `collection_up_next_v1` is on.
    private var upNextShows: Bool {
        upNext != nil && FolioUpNextPlacement.shows(
            status: status, isImportedView: isImportedView, isSearching: isSearching || isQueryActive,
            isSelecting: isSelecting, isEnabled: flags.collectionUpNextV1Enabled)
    }

    private var density: Binding<FolioDensity> {
        medium == .manga ? $mangaDensity : $animeDensity
    }

    /// An active search reads every status of the medium (search covers the whole list, rulebook §14.4).
    private var isQueryActive: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The server-side status filter of the feed this page reads.
    private var feedStatus: ListStatus? {
        isImportedView || isQueryActive ? nil : status.listStatus
    }

    // MARK: Rows

    /// Every loaded row of the selected medium joined with its Library entry and next release.
    private var loadedItems: [FolioItem] {
        let feed = collection.displayedFeedItems.compactMap { media -> FolioItem? in
            guard media.kind == medium else { return nil }
            return folioItem(for: media)
        }
        // W6: reviewed series collapse into one row (display only; never in the imported-titles subset).
        guard collection.groupsSeasons else { return feed }
        let loaded = Dictionary(feed.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return FolioGrouping.items(
            feed: feed, index: collection.seriesIndex(medium: medium),
            member: { key in loaded[key] ?? memberItem(key) },
            membership: collection.seriesMembershipMap, german: german)
    }

    /// One item of the list: the catalogue card joined with its Library entry and next release.
    private func folioItem(for media: Media) -> FolioItem? {
        guard let entry = library.entry(for: media.libraryKey) else { return nil }
        let progress = library.displayedProgress(for: entry.key, server: entry.progress, lifecycleId: entry.lifecycleId)
        // Only a displayable date (an estimate needs confidence): sort, row and VoiceOver agree.
        let next = entry.status == .completed || entry.status == .dropped
            ? nil : releases.nextRelease(for: entry.key).flatMap { $0.isDisplayable ? $0 : nil }
        return FolioItem(media: media, entry: entry, progress: progress, next: next,
                         banner: collection.feedBanners[entry.key])
    }

    /// A season of a group that is not on the loaded feed: its hydrated card, or a placeholder (empty title)
    /// while the card loads.
    private func memberItem(_ key: MediaKey) -> FolioItem? {
        let media = collection.memberMedia(key) ?? Media(
            id: key.id, kind: key.kind, title: "", imageURL: nil, year: "", displayDescription: "", episodes: nil,
            chapters: nil, rating: nil, genres: nil, statusRaw: nil, formatRaw: nil, popularityValue: nil,
            trendingValue: nil, createdAtValue: nil)
        return folioItem(for: media)
    }

    private func plannedPoolItems(from loaded: [FolioItem]) -> [FolioItem] {
        guard status == .planned, !isImportedView, !isQueryActive else { return [] }
        let rows = loaded.filter { status.listStatuses.contains($0.entry.status) }
        return FolioPolicy.sorted(rows, by: sort)
    }

    private func filterVisibleItems(from loaded: [FolioItem]) -> [FolioItem] {
        var rows = loaded
        if !isImportedView && !isQueryActive {
            rows = rows.filter { status.listStatuses.contains($0.entry.status) }
            if status == .completed {
                rows = rows.filter { verdictFilter.includes($0.entry.verdict) }
            } else if status == .planned, !isSearching, !isSelecting {
                rows = rows.filter { planningFilter.matches($0) }
            }
        }
        rows = rows.filter { FolioGrouping.matches($0, query: searchText) }
        return FolioPolicy.sorted(rows, by: sort)
    }

    /// Strip counts: rows while grouping is on (a count never disagrees with the strip), else entries.
    private var counts: [FolioStatus: Int] {
        collection.groupsSeasons
            ? FolioGrouping.rowCounts(collection.seriesRows(medium: medium))
            : FolioPolicy.counts(library.allEntries, medium: medium)
    }

    /// W6: the "Group seasons" switch, only when the release switch is on and this medium has a reviewed group.
    private var groupSeasonsBinding: Binding<Bool>? {
        guard collection.isSeriesGroupingAvailable, collection.hasSeriesGroups(medium: medium) else { return nil }
        return Binding(get: { collection.groupSeasonsByAccount }, set: { collection.setGroupsSeasons($0) })
    }

    private var unsortedCompleted: Int {
        library.allEntries.filter { $0.key.kind == medium && $0.status == .completed && $0.verdict == nil }.count
    }

    private var actions: FolioRowActions {
        FolioRowActions(
            open: { item in
                KuroAccessibility.impactHaptic(.light)
                routes.openMedia(MediaRoute(item.key))
            },
            advance: { item in advance(item) },
            edit: { item in routes.presentTrackingEditor(TrackingEditorRequest(media: item.media)) },
            classify: { item in classifyTarget = ClassifyTarget(media: item.media) },
            remove: { item in removeOne(item) },
            toggleSelection: { item in
                KuroAccessibility.impactHaptic(.light)
                if selectedKeys.contains(item.id) { selectedKeys.remove(item.id) } else { selectedKeys.insert(item.id) }
            },
            keyPhase: { item in keyPhase(item) },
            organise: organiseAvailable ? { item in organiseTarget = OrganiseTarget(media: item.media) } : nil,
            setStatus: { item, status in changeItemStatus(item, to: status) }
        )
    }

    /// W9: the tags-and-lists entry shows only once both owners loaded (the switch off or the contract not
    /// deployed keeps both `.unavailable`, so nothing shows).
    private var organiseAvailable: Bool {
        libraryTags?.loadState == .loaded && customLists?.loadState == .loaded
    }

    private var selectedTag: String? {
        if case .tag(let tag)? = collection.selectionSource { return tag }
        return nil
    }

    private func selectTag(_ tag: String?, tags: LibraryTagsStore) {
        guard let tag else { collection.clearImportedTitles(); return }
        let tracked = Set(library.allEntries.map(\.key))
        collection.showTaggedTitles(tag, keys: tags.keys(taggedWith: tag, among: tracked))
    }

    // MARK: Body

    var body: some View {
        GeometryReader { geometry in
            let width = horizontalSizeClass == .regular
                ? min(geometry.size.width, KuroReadableWidth.maxWidth)
                : geometry.size.width
            let gutter = FolioPolicy.gutter(forWidth: width)
            let allLoaded = loadedItems
            let rows = filterVisibleItems(from: allLoaded)
            let plannedPool = plannedPoolItems(from: allLoaded)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    header(gutter: gutter, canSelect: !rows.isEmpty, plannedPool: plannedPool)
                    if upNextShows {
                        FolioUpNextSection(medium: medium, gutter: gutter, width: width,
                                           onPlanned: { upNextPlanned($0) },
                                           onDismissed: { upNextDismissed($0) },
                                           onPlanFailed: { show(FolioUpNextNotices.failed(german: german)) })
                            .padding(.top, KuroDesignSpacing.md)
                    }
                    content(rows: rows, width: width, gutter: gutter)
                        .padding(.top, KuroDesignSpacing.md)
                        .animation(KuroMotion.playsMotionNow(reduceMotion: reduceMotion) ? .easeOut(duration: 0.16) : nil, value: status)
                    Color.clear.frame(height: KuroDesignSpacing.xl)
                }
                .kuroReadableWidth()
            }
            .scrollPosition($scrollPosition)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await reload(refreshLibrary: true) }
            .onChange(of: scrollToTopTick) { _, _ in
                let animation = KuroMotion.playsMotionNow(reduceMotion: reduceMotion) ? KuroMotion.settle : nil
                withAnimation(animation) { scrollPosition.scrollTo(edge: .top) }
            }
            .background(Color.kuroCanvasPage)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: KuroDesignSpacing.sm) {
                    ReleaseAlertOfferStack(hasToast: notice != nil) {
                        if let notice {
                            FolioNoticeBar(notice: notice) { performNoticeAction() }
                                .transition(.opacity)
                        }
                    }
                    if isSelecting && !selectedKeys.isEmpty {
                        FolioBatchBar(count: selectedKeys.count, medium: medium,
                                      onChangeStatus: { target in Task { await batchChangeStatus(target) } },
                                      onRemove: { showRemoveConfirm = true })
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.bottom, isSelecting && !selectedKeys.isEmpty ? 0 : KuroDesignSpacing.sm)
                .kuroReadableWidth()
                .kuroAnimation(KuroMotion.settle, value: notice?.id)
            }
        }
        .confirmationDialog(
            german ? "\(selectedKeys.count) Titel aus deinen Listen entfernen?"
                   : "Remove \(selectedKeys.count) \(selectedKeys.count == 1 ? "title" : "titles") from your lists?",
            isPresented: $showRemoveConfirm,
            titleVisibility: .visible
        ) {
            Button(german ? "Entfernen" : "Remove", role: .destructive) { Task { await confirmBatchRemove() } }
            Button(german ? "Abbrechen" : "Cancel", role: .cancel) {}
        } message: {
            Text(german ? "Status, Fortschritt und Notizen dieser Titel werden gelöscht."
                        : "Their status, progress and notes are deleted.")
        }
        .sheet(item: $classifyTarget) { target in
            QuickVerdictActionSheet(media: target.media) { toast in
                show(FolioNotice(tone: toast.kind == .error ? .problem : .confirmation, message: toast.title, actionTitle: nil))
            }
        }
        // N10: a deep link collapses this page's own sheets too.
        .kuroNavigationLayer("collection.classify", item: $classifyTarget)
        .sheet(item: $organiseTarget) { target in
            TitleOrganiseSheet(media: target.media).kuroLeavesJourney()
        }
        .kuroNavigationLayer("collection.organise", item: $organiseTarget)
        .sheet(isPresented: $showImportChooser) {
            ImportSourceChooser { destination in
                showImportChooser = false
                switch destination {
                case .importedTitles(let keys): collection.showImportedTitles(keys)
                case .fullCollection: collection.clearImportedTitles()
                }
            }
        }
        .kuroNavigationLayer("collection.import", isPresented: $showImportChooser)
        .onAppear { mountedAccount = collection.accountSession.current }
        // W9: both owners are account-scoped and flag-gated (a disabled switch sends nothing).
        .task(id: collection.accountSession.current?.generation ?? -1) {
            await libraryTags?.load()
            await customLists?.load()
        }
        .onDisappear {
            mountedAccount = nil
            noticeTask?.cancel()
        }
        .task {
            guard !didInitialLoad else { return }
            didInitialLoad = true
            if let request = collection.consumeListRequest() {
                apply(request)
            } else if let stored = MediaKind(rawValue: storedMedium) {
                medium = stored
            } else {
                medium = home.medium == "manga" ? .manga : .anime
            }
            await reload(preferCache: true)
            await releases.loadSchedule()
        }
        // W10: loads only while the section can show (never on a Watching landing or with the switch off);
        // a new account or medium loads again.
        .task(id: "\(upNextShows)|\(medium.rawValue)|\(collection.accountSession.current?.generation ?? -1)") {
            guard upNextShows else { return }
            await upNext?.load(medium)
        }
        .onChange(of: collection.requestedListFilter) { _, request in
            guard request != nil, let request = collection.consumeListRequest() else { return }
            apply(request)
            Task { await reload(preferCache: true) }
        }
        .onChange(of: storedMedium) { _, raw in
            // Onboarding's medium choice while this page is already mounted (its first load has run).
            guard didInitialLoad, let chosen = MediaKind(rawValue: raw), chosen != medium else { return }
            medium = chosen
        }
        .onChange(of: medium) { _, value in
            storedMedium = value.rawValue
            resetTransientState()
            Task { await reload(preferCache: true) }
        }
        .onChange(of: status) { _, _ in
            selectedKeys.removeAll()
            verdictFilter = .all
            planningFilter = .all
            // Choosing a status ends a search (which spans every status); the query change reloads.
            if isQueryActive {
                searchText = ""
                isSearching = false
                return
            }
            Task { await reload(preferCache: true) }
        }
        .onChange(of: collection.importedTitleKeys) { _, _ in
            resetTransientState()
            Task { await reload() }
        }
        .onChange(of: collection.currentCollectionStatusFilter) { _, filter in
            // Another surface re-read the feed for a different filter (sync, realtime, import):
            // read the list this page is showing again.
            // Latest wins in the store, so this read replaces the other one; ours already match.
            guard !isImportedView, filter != feedStatus else { return }
            Task { await reload() }
        }
        .onChange(of: isQueryActive) { _, _ in
            // Starting a search reads the whole medium; clearing it reads the selected status again.
            guard !isImportedView else { return }
            Task { await reload() }
        }
        .onChange(of: collection.isCollectionLoading) { _, loading in
            // Any feed refresh (batch end, a Library change) reads the first page again: a sorted or
            // searched list reads the rest again so it is never silently incomplete.
            guard !loading, sort != .recent || isQueryActive else { return }
            Task { await loadAllForLocalOrdering() }
        }
        .onChange(of: sort) { _, value in
            if value != .recent { Task { await loadAllForLocalOrdering() } }
        }
        // W6: a page mounted before the bootstrap Library read prepared with no keys; prepare again once it
        // loaded (keys already checked cost no request; nothing at all while the release switch is off).
        .onChange(of: library.loadState) { _, state in
            guard state == .loaded else { return }
            Task { await prepareSeriesGrouping() }
        }
    }

    private func prepareSeriesGrouping() async {
        guard !isImportedView else { return }
        let loadedFeed = Set(collection.displayedFeedItems.map { MediaKey(kind: $0.kind, id: $0.id) })
        await collection.prepareSeriesGrouping(medium: medium, loadedFeed: loadedFeed)
    }

    // MARK: Header

    @ViewBuilder
    private func header(gutter: CGFloat, canSelect: Bool, plannedPool: [FolioItem]) -> some View {
        VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
            if isImportedView {
                HStack(alignment: .firstTextBaseline, spacing: KuroDesignSpacing.md) {
                    Text(selectedTag.map { OrganiseCopy.tagged($0) } ?? (german ? "Importierte Titel" : "Imported titles"))
                        .font(.kuroTitle())
                        .foregroundStyle(Color.kuroInk)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Button {
                        collection.clearImportedTitles()
                    } label: {
                        Text(german ? "Alle Listen" : "All lists")
                            .font(.kuroMeta(weight: .medium))
                            .foregroundStyle(Color.kuroInk)
                            .underline(true, color: Color.kuroInk)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, gutter)
            }

            KuroMediumSwitch(selection: $medium, size: .compact)
                .padding(.horizontal, gutter)
                .padding(.top, KuroDesignSpacing.sm)

            if let libraryTags, libraryTags.loadState == .loaded {
                let words = libraryTags.allTags(kind: medium, isTracked: { library.isTracked($0) })
                if !words.isEmpty && (!isImportedView || selectedTag != nil) {
                    FolioTagWords(tags: words, selected: selectedTag, gutter: gutter) { selectTag($0, tags: libraryTags) }
                }
            }
            if let customLists, customLists.loadState == .loaded {
                FolioListsLink(count: customLists.lists.count, gutter: gutter) {
                    routes.openPage(CustomListsJourneyPage.page)
                }
            }

            if !isImportedView {
                FolioStatusStrip(selection: $status, counts: counts, medium: medium, gutter: gutter)
            }

            FolioControlsRow(
                density: density,
                sort: $sort,
                isSearching: isSearching,
                isSelecting: isSelecting,
                canSelect: canSelect,
                onToggleSearch: toggleSearch,
                onToggleSelect: toggleSelect,
                gutter: gutter,
                groupSeasons: groupSeasonsBinding
            )

            if isSearching {
                FolioSearchField(text: $searchText, medium: medium, focused: $searchFocused, gutter: gutter)
                    .transition(.opacity)
            }

            if status == .completed && !isImportedView {
                FolioVerdictWords(selection: $verdictFilter, unsortedCount: unsortedCompleted, gutter: gutter)
            }

            if status == .planned && !isImportedView && !isSearching && !isQueryActive && !isSelecting, plannedPool.count >= 2 {
                FolioPlanningTrayView(
                    allPlannedItems: plannedPool,
                    medium: medium,
                    accountId: activeAccount?.userId,
                    activeFilter: $planningFilter,
                    reshuffleSeed: $tonightReshuffle,
                    startingKeys: startingPlannedKeys,
                    gutter: gutter,
                    onOpen: { actions.open($0) },
                    onStart: { startPlanned($0) }
                )
            }

            if let conflict = library.progressConflict {
                KuroProgressConflictBanner(
                    localPosition: conflict.localPosition,
                    serverPosition: conflict.serverPosition,
                    onKeepServer: {
                        Task { await libraryActions.resolveProgressConflict(reapply: false, expected: conflict) }
                    },
                    onUseMine: {
                        Task { await libraryActions.resolveProgressConflict(reapply: true, expected: conflict) }
                    }
                )
                .padding(.horizontal, gutter)
            }

            Rectangle()
                .fill(Color.kuroHairline)
                .frame(height: 0.5)
                .padding(.horizontal, gutter)
                .padding(.top, KuroDesignSpacing.xs)
        }
    }

    // MARK: Content and states

    @ViewBuilder
    private func content(rows: [FolioItem], width: CGFloat, gutter: CGFloat) -> some View {
        let hasError = collection.collectionErrorMessage?.isEmpty == false
        let offline = !networkMonitor.isConnected
        if collection.isCollectionLoading && rows.isEmpty {
            FolioSkeleton(density: density.wrappedValue, medium: medium, width: width)
        } else if rows.isEmpty {
            emptyState(hasError: hasError, offline: offline, gutter: gutter)
        } else {
            VStack(alignment: .leading, spacing: KuroDesignSpacing.md) {
                if hasError || offline {
                    KuroStateView(offline ? .offline(hasCachedContent: true) : .failed(hasCachedContent: true),
                                  layout: .inline, retry: offline ? nil : { Task { await reload(refreshLibrary: true) } })
                        .padding(.horizontal, gutter)
                }
                let hiatusSplit = isQueryActive || isImportedView
                    ? (active: rows, onHiatus: [FolioItem]())
                    : FolioPolicy.partitionHiatusManga(rows, medium: medium, status: status)
                let primaryRows = hiatusSplit.active.isEmpty ? hiatusSplit.onHiatus : hiatusSplit.active
                Group {
                    if density.wrappedValue == .shelf {
                        FolioShelf(items: primaryRows, medium: medium, width: width, isSelecting: isSelecting,
                                   selectedKeys: selectedKeys, actions: actions)
                    } else {
                        FolioIndex(items: primaryRows, width: width, isSelecting: isSelecting,
                                   selectedKeys: selectedKeys, actions: actions)
                    }
                }
                // The density switch is a crossfade, never rows travelling between layouts (§8).
                .id(density.wrappedValue)
                .transition(.opacity)
                if !hiatusSplit.active.isEmpty && !hiatusSplit.onHiatus.isEmpty {
                    VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
                        HStack {
                            Text(german ? "AUF HIATUS" : "ON HIATUS")
                                .kuroKicker()
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            Text("\(hiatusSplit.onHiatus.count)")
                                .font(.kuroCustom(11, relativeTo: .caption2, maxSize: 18))
                                .monospacedDigit()
                                .foregroundStyle(Color.kuroMuted)
                        }
                        .padding(.horizontal, gutter)
                        .padding(.top, KuroDesignSpacing.md)
                        if density.wrappedValue == .shelf {
                            FolioShelf(items: hiatusSplit.onHiatus, medium: medium, width: width, isSelecting: isSelecting,
                                       selectedKeys: selectedKeys, actions: actions)
                        } else {
                            FolioIndex(items: hiatusSplit.onHiatus, width: width, isSelecting: isSelecting,
                                       selectedKeys: selectedKeys, actions: actions)
                        }
                    }
                }
                if sort == .recent && !isQueryActive {
                    KuroLoadMoreSentinel(
                        itemCount: collection.displayedFeedItems.count,
                        hasMore: collection.hasMoreDisplayedFeed,
                        isLoading: collection.isLoadingMoreCollectionFeed
                    ) {
                        _ = await collection.fetchNextCollectionFeedPage(limit: 90)
                    }
                } else if isLoadingAll {
                    KuroBusyMark(width: 44)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(german ? "Weitere Titel werden geladen" : "Loading more titles")
                } else if localOrderingTruncated {
                    truncationLine(gutter: gutter)
                }
            }
        }
    }

    /// The bounded read stopped early: say so instead of implying the order or the matches are complete.
    private func truncationLine(gutter: CGFloat) -> some View {
        Text(FolioCopy.showingFirst(collection.displayedFeedItems.count, german: german))
            .font(.kuroMeta())
            .foregroundStyle(Color.kuroInkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, gutter)
    }

    @ViewBuilder
    private func emptyState(hasError: Bool, offline: Bool, gutter: CGFloat) -> some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let state = CollectionEmptyState.resolve(
            libraryKnown: library.loadState == .loaded || !library.allEntries.isEmpty,
            libraryFailed: library.loadState == .failed,
            libraryIsEmpty: library.allEntries.isEmpty,
            isImportedView: isImportedView,
            hasQuery: !query.isEmpty,
            statusCount: counts[status] ?? 0,
            mediumTotal: counts.values.reduce(0, +),
            hasError: hasError,
            offline: offline,
            feedIsEmpty: collection.displayedFeedItems.isEmpty
        )
        switch state {
        case .awaitingLibrary:
            // The Library has not answered yet: keep stable geometry instead of an "empty" claim.
            KuroStateView(.loading, title: german ? "Deine Listen werden geladen." : "Loading your lists.", layout: .inline)
                .padding(.horizontal, gutter)
        case .statusEmpty:
            // The Library (the tracking authority) knows this status is empty: that is an honest empty
            // line, never a failure, even offline (rulebook §9).
            KuroStateView(.empty, title: status.emptyLine(medium: medium, german: german), layout: .inline)
                .padding(.horizontal, gutter)
        case .unavailable(let isOffline):
            KuroStateView(isOffline ? .offline(hasCachedContent: false) : .failed(hasCachedContent: false),
                          retry: { Task { await reload(refreshLibrary: true) } })
                .frame(minHeight: 280)
        case .noMatches:
            VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
                KuroStateView(.empty, title: FolioCopy.noMatches(query, german: german), layout: .inline)
                if isLoadingAll {
                    KuroBusyMark(width: 44)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(german ? "Weitere Titel werden geladen" : "Loading more titles")
                } else if localOrderingTruncated {
                    Text(FolioCopy.showingFirst(collection.displayedFeedItems.count, german: german))
                        .font(.kuroMeta())
                        .foregroundStyle(Color.kuroInkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, gutter)
        case .invitation:
            libraryInvitation
        case .otherMediumEmpty:
            otherMediumShortcut
        case .importedEmpty:
            KuroStateView(.empty, title: german ? "Keine importierten Titel in diesem Medium." : "No imported titles in this medium.",
                          layout: .inline)
                .padding(.horizontal, gutter)
        }
    }

    /// The whole Library is empty: the new-account invitation (the prototype's ＋ block, spec §5.3),
    /// with Import and Find (rulebook §7, §9). Never a blank page.
    private var libraryInvitation: some View {
        FirstRunInvitation(
            headline: HomeNewAccountCopy.headline(german: german),
            line: HomeNewAccountCopy.line(german: german)
        ) {
            KuroOutlineButton(HomeNewAccountCopy.importList(german: german)) { showImportChooser = true }
            KuroOutlineButton(german ? "Titel finden" : "Find a title") { findTitle() }
        }
    }

    /// Nothing in this medium, but the other medium may have titles: an honest shortcut, never an
    /// auto-switch.
    @ViewBuilder
    private var otherMediumShortcut: some View {
        let other: MediaKind = medium == .anime ? .manga : .anime
        let otherCount = library.allEntries.filter { $0.key.kind == other }.count
        FirstRunInvitation(
            headline: medium == .anime
                ? (german ? "Noch keine Anime in deinen Listen." : "No anime in your lists yet.")
                : (german ? "Noch keine Manga in deinen Listen." : "No manga in your lists yet."),
            line: nil
        ) {
            if otherCount > 0 {
                KuroOutlineButton(other == .manga
                                  ? (german ? "Deine Manga zeigen (\(otherCount))" : "Show your manga (\(otherCount))")
                                  : (german ? "Deine Anime zeigen (\(otherCount))" : "Show your anime (\(otherCount))")) {
                    medium = other
                }
            }
            KuroOutlineButton(german ? "Titel finden" : "Find a title") { findTitle() }
        }
    }

    /// One Browse, never two: the Browse route only where the pager has no Browse page (spec D2).
    private func findTitle() {
        if DiscoverBrowseEntry.isOffered(flags: flags) {
            routes.openBrowse()
        } else {
            onOpenBrowsePage()
        }
    }

    // MARK: Loading

    private func apply(_ request: CollectionListRequest) {
        if let requested = request.medium { medium = requested }
        status = FolioStatus(listStatus: request.status)
        resetTransientState()
    }

    private func resetTransientState() {
        isSelecting = false
        selectedKeys.removeAll()
        searchText = ""
        isSearching = false
        verdictFilter = .all
        planningFilter = .all
    }

    /// Reads the selected medium and status from the feed (the Library store keeps the tracking values).
    private func reload(refreshLibrary: Bool = false, preferCache: Bool = false) async {
        guard let context = collection.accountSession.current else { return }
        if refreshLibrary {
            try? await library.refresh()
            guard collection.accountSession.isCurrent(context) else { return }
        }
        collection.feedMedium = isImportedView ? nil : medium
        localOrderingTruncated = false
        await collection.fetchCollectionFeed(
            status: feedStatus,
            preferCache: preferCache && !refreshLibrary,
            preserveExisting: refreshLibrary
        )
        guard collection.accountSession.isCurrent(context) else { return }
        let isAnimeShelf = density.wrappedValue == .shelf && medium == .anime
        let prefetchBucket = isAnimeShelf ? 1200 : (density.wrappedValue == .shelf ? 640 : 240)
        let prefetchURLs = collection.displayedFeedItems.prefix(24).compactMap { item -> URL? in
            let raw = isAnimeShelf
                ? (collection.feedBanners[MediaKey(kind: item.kind, id: item.id)] ?? item.imageURL)
                : item.imageURL
            return URL(string: raw ?? "")
        }
        if !prefetchURLs.isEmpty {
            Task { await ImagePipeline.shared.prefetch(urls: prefetchURLs, maxPixelSize: prefetchBucket) }
        }
        if sort != .recent || isQueryActive { await loadAllForLocalOrdering() }
        await prepareSeriesGrouping()
        guard collection.accountSession.isCurrent(context) else { return }
        if refreshLibrary { await releases.loadSchedule(force: true) }
        if refreshLibrary, upNextShows { await upNext?.load(medium, force: true) }
    }

    /// Title/score/date sorts and search need the whole list: read the remaining pages (bounded at
    /// `FolioPolicy.localOrderingPageLimit`; past it the page says "Showing the first N titles").
    private func loadAllForLocalOrdering() async {
        guard !isLoadingAll, let context = collection.accountSession.current else { return }
        isLoadingAll = true
        // Reset whatever the account did meanwhile: a flag left set would block the next account.
        defer { isLoadingAll = false }
        var pages = 0
        while collection.hasMoreDisplayedFeed, pages < FolioPolicy.localOrderingPageLimit, !Task.isCancelled {
            let loaded = await collection.fetchNextCollectionFeedPage(limit: 120)
            guard loaded, collection.accountSession.isCurrent(context) else { return }
            pages += 1
        }
        guard collection.accountSession.isCurrent(context) else { return }
        localOrderingTruncated = collection.hasMoreDisplayedFeed && pages >= FolioPolicy.localOrderingPageLimit
    }

    // MARK: Controls

    private func toggleSearch() {
        withAnimation(KuroMotion.resolve(KuroMotion.contextChange)) {
            isSearching.toggle()
            if !isSearching { searchText = "" }
        }
        searchFocused = isSearching
    }

    private func toggleSelect() {
        withAnimation(KuroMotion.resolve(KuroMotion.contextChange)) {
            isSelecting.toggle()
            if !isSelecting { selectedKeys.removeAll() }
        }
    }

    // MARK: Progress

    private func keyPhase(_ item: FolioItem) -> FolioKeyPhase? {
        // A group row's +1 targets its display season with that season's own total; unknown total or no
        // active season: no key on the row.
        if let group = item.group, FolioGrouping.advanceRequest(group: group) == nil { return nil }
        let entry = item.entry
        let unit = library.displayedUnitId(for: entry.key, serverUnitId: entry.unitId, lifecycleId: entry.lifecycleId)
        let label = library.displayedProgressLabel(for: entry.key, serverLabel: entry.progressLabel, lifecycleId: entry.lifecycleId)
        let needsChoice = unit != nil || (label.map { Int($0) != item.progress } ?? false)
        return FolioPolicy.keyPhase(status: entry.status, progress: item.progress, total: item.total,
                                    needsChoice: needsChoice, isPending: pendingAdvance.contains(entry.key))
    }

    private func displayedProgress(_ key: MediaKey) -> Int? {
        guard let entry = library.entry(for: key) else { return nil }
        return library.displayedProgress(for: key, server: entry.progress, lifecycleId: entry.lifecycleId)
    }

    /// +1 with the cap through the owner (`CollectionStore.advanceFromList`: the durable outbox with its
    /// caught-up guard, or one capped edit). A title at its total never advances. One notice per tap.
    private func advance(_ item: FolioItem) {
        guard let context = activeAccount else { return }
        let key = item.key
        switch keyPhase(item) {
        case .needsChoice:
            show(FolioNotice(tone: .confirmation, message: FolioCopy.needsChoice(german: german), actionTitle: nil))
            routes.openMedia(MediaRoute(key))
            return
        case .advance:
            break
        case .caughtUp, .pending, .none:
            return
        }
        guard FolioPolicy.mayAdvance(progress: item.progress, total: item.total) else { return }
        let entry = item.entry
        let before = item.progress
        pendingAdvance.insert(key)
        Task {
            // Released whatever happens meanwhile: a key left pending would show "pending" forever.
            defer { pendingAdvance.remove(key) }
            let result = await collection.advanceFromList(key, cap: item.total)
            guard collection.accountSession.isCurrent(context) else { return }
            switch result {
            case .admitted(let path):
                let after = displayedProgress(key) ?? before
                // Admitted without moving: the outbox found the title already at its total.
                guard after > before else { return }
                KuroAccessibility.successHaptic()
                collection.recordListAdvance(CollectionAdvanceReceipt(
                    key: key, title: item.media.title, lifecycleId: entry.lifecycleId,
                    prior: before, advancedTo: after, account: context, path: path))
                show(FolioNotice(tone: .confirmation, message: FolioCopy.advanced(medium: key.kind, to: after, german: german),
                                 actionTitle: FolioCopy.undoTitle(german: german)), seconds: UIAccessibility.isVoiceOverRunning ? 12 : 5)
            case .refused:
                return
            case .failed:
                KuroAccessibility.errorHaptic()
                show(FolioNotice(tone: .problem, message: FolioCopy.advanceFailed(german: german), actionTitle: nil))
            }
        }
    }

    private func performNoticeAction() {
        guard let current = notice, current.actionTitle != nil else { return }
        hideNotice()
        switch current.undo {
        case .upNextPlan(let receipt)?:
            undoUpNextPlan(receipt)
        case .upNextDismiss(let receipt)?:
            _ = upNext?.undoDismiss(receipt)
        case .statusChange(let key, let prevStatus, let prevProgress)?:
            undoStatusChange(key: key, previousStatus: prevStatus, previousProgress: prevProgress)
        case .advance?, nil:
            undoLastAdvance()
        }
    }

    // MARK: Up next (W10)

    private func upNextPlanned(_ receipt: UpNextPlanReceipt) {
        guard activeAccount != nil else { return }
        if receipt.offersUndo { KuroAccessibility.successHaptic() }
        show(FolioUpNextNotices.planned(receipt, german: german), seconds: receipt.offersUndo ? 5 : 3)
    }

    private func upNextDismissed(_ receipt: DiscoverFeedbackReceipt) {
        guard activeAccount != nil else { return }
        show(FolioUpNextNotices.dismissed(receipt, german: german), seconds: 5)
    }

    /// Undo of a Plan removes only the entry that Plan created and nobody changed since; a refusal says so.
    private func undoUpNextPlan(_ receipt: UpNextPlanReceipt) {
        guard let upNext, let context = activeAccount else { return }
        Task {
            let undone = await upNext.undoPlan(receipt)
            guard collection.accountSession.isCurrent(context) else { return }
            if !undone { show(FolioUpNextNotices.failed(german: german)) }
        }
    }

    /// Guarded Undo through the owner: the receipt's own path (the durable outbox's cancel/compensate,
    /// or the prior position for a plain edit), only while the title still shows the advanced position.
    private func undoLastAdvance() {
        guard let context = activeAccount else { return }
        Task {
            let result = await collection.undoListAdvance()
            guard collection.accountSession.isCurrent(context) else { return }
            switch result {
            case .undone:
                return
            case .alreadySending:
                show(FolioNotice(tone: .problem, message: FolioCopy.undoInFlight(german: german), actionTitle: nil))
            case .failed:
                show(FolioNotice(tone: .problem, message: FolioCopy.undoFailed(german: german), actionTitle: nil))
            }
        }
    }

    // MARK: Removal and batch

    private func changeItemStatus(_ item: FolioItem, to newStatus: ListStatus) {
        guard let context = activeAccount, newStatus != item.entry.status, !pendingAdvance.contains(item.key) else { return }
        let prevStatus = item.entry.status
        let prevProgress = item.progress
        let autoTotal: Int? = {
            guard newStatus == .completed, prevProgress == 0,
                  let total = item.total, total > 0,
                  item.media.statusRaw?.uppercased() != "RELEASING" else { return nil }
            return total
        }()
        let edit = autoTotal.map { LibraryEdit(status: .set(.completed), progress: .set($0)) }
            ?? LibraryEdit(status: .set(newStatus))
        pendingAdvance.insert(item.key)
        Task {
            defer { pendingAdvance.remove(item.key) }
            let outcome = await libraryActions.apply(edit, to: item.key, createIfMissing: newStatus)
            guard collection.accountSession.isCurrent(context) else { return }
            if outcome.change != nil {
                KuroAccessibility.successHaptic()
                show(
                    FolioNotice(
                        tone: .confirmation,
                        message: TastePlanCopy.statusMessage(newStatus, kind: item.media.kind, german: german),
                        actionTitle: FolioCopy.undoTitle(german: german),
                        undo: .statusChange(key: item.key, previousStatus: prevStatus, previousProgress: prevProgress)
                    ),
                    seconds: UIAccessibility.isVoiceOverRunning ? 12 : 4
                )
            } else {
                KuroAccessibility.errorHaptic()
                show(FolioNotice(tone: .problem, message: FolioCopy.advanceFailed(german: german), actionTitle: nil))
            }
        }
    }

    private func undoStatusChange(key: MediaKey, previousStatus: ListStatus, previousProgress: Int) {
        guard let context = activeAccount else { return }
        Task {
            let outcome = await libraryActions.restore(
                LibraryEdit(status: .set(previousStatus), progress: .set(previousProgress)),
                to: key,
                createIfMissing: nil,
                account: context
            )
            guard collection.accountSession.isCurrent(context) else { return }
            if outcome.change != nil {
                show(FolioNotice(tone: .confirmation, message: TastePlanCopy.message(.undone, german: german), actionTitle: nil))
            } else {
                show(FolioNotice(tone: .problem, message: FolioCopy.undoFailed(german: german), actionTitle: nil))
            }
        }
    }

    private func removeOne(_ item: FolioItem) {
        guard let context = activeAccount else { return }
        Task {
            let removed = await LibraryViewActions.remove(item.key, actions: libraryActions)
            guard collection.accountSession.isCurrent(context) else { return }
            show(FolioNotice(tone: removed ? .confirmation : .problem,
                             message: FolioCopy.removed(removed ? 1 : 0, of: 1, german: german), actionTitle: nil))
        }
    }

    private func startPlanned(_ item: FolioItem) {
        guard let context = activeAccount, !startingPlannedKeys.contains(item.key) else { return }
        startingPlannedKeys.insert(item.key)
        Task {
            defer { startingPlannedKeys.remove(item.key) }
            let target = item.total.map { min(1, max(1, $0)) } ?? 1
            let outcome = await DetailAdvance.advance(item.key, from: item.entry.status, to: target, actions: libraryActions)
            guard collection.accountSession.isCurrent(context) else { return }
            if outcome.change != nil {
                KuroAccessibility.successHaptic()
                show(FolioNotice(tone: .confirmation,
                                 message: FolioCopy.advanced(medium: item.key.kind, to: target, german: german),
                                 actionTitle: nil))
            } else {
                KuroAccessibility.errorHaptic()
                show(FolioNotice(tone: .problem, message: FolioCopy.advanceFailed(german: german), actionTitle: nil))
            }
        }
    }

    private func selectedItemKeys() -> [MediaKey] {
        // Looks inside groups: a selected season of a group is a member row, not an item of the list.
        FolioGrouping.selectedKeys(items: loadedItems, selected: selectedKeys)
    }

    private func batchChangeStatus(_ target: FolioStatus) async {
        guard let context = activeAccount else { return }
        let keys = selectedItemKeys()
        guard !keys.isEmpty else { return }
        // A batch has no single save confirmation: no release alert offer for any of its titles (W3a).
        let outcomes = await releases.withAlertOffersSuppressed {
            await collection.applyBatchStatusChange(target.listStatus, to: keys, visibleFilter: feedStatus) { edit, key, create in
                await libraryActions.apply(edit, to: key, createIfMissing: create)
            }
        }
        guard collection.accountSession.isCurrent(context), mountedAccount != nil else { return }
        let updated = outcomes.filter { $0.change != nil }.count
        if updated == keys.count { KuroAccessibility.successHaptic() } else if updated == 0 { KuroAccessibility.errorHaptic() }
        show(FolioNotice(tone: updated == keys.count ? .confirmation : .problem,
                         message: FolioCopy.updated(updated, of: keys.count, german: german), actionTitle: nil))
        withAnimation(KuroMotion.resolve(KuroMotion.contextChange)) {
            selectedKeys.removeAll()
            isSelecting = false
        }
    }

    private func confirmBatchRemove() async {
        guard let context = activeAccount else { return }
        let keys = selectedItemKeys()
        guard !keys.isEmpty else { return }
        let removed = await collection.applyBatchRemoval(to: keys) { key in
            await LibraryViewActions.remove(key, actions: libraryActions)
        }
        guard collection.accountSession.isCurrent(context), mountedAccount != nil else { return }
        if removed == keys.count { KuroAccessibility.successHaptic() } else if removed == 0 { KuroAccessibility.errorHaptic() }
        show(FolioNotice(tone: removed == keys.count ? .confirmation : .problem,
                         message: FolioCopy.removed(removed, of: keys.count, german: german), actionTitle: nil))
        withAnimation(KuroMotion.resolve(KuroMotion.contextChange)) {
            selectedKeys.removeAll()
            isSelecting = false
        }
    }

    // MARK: Notice

    private func show(_ next: FolioNotice, seconds: Double = 3) {
        noticeTask?.cancel()
        notice = next
        UIAccessibility.post(notification: .announcement, argument: next.message)
        noticeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            notice = nil
        }
    }

    private func hideNotice() {
        noticeTask?.cancel()
        notice = nil
    }
}

// MARK: - Empty block (pure)

/// Which empty block the Collection shows when the list has no rows. Every input resolves to a block,
/// so an empty list is never a blank page. Order matters: an unanswered Library never claims "empty",
/// a known-empty status is honest even offline, a failure never shows as the invitation.
nonisolated enum CollectionEmptyState: Equatable {
    case awaitingLibrary
    case statusEmpty
    case unavailable(offline: Bool)
    case noMatches
    case invitation
    case otherMediumEmpty
    case importedEmpty

    /// `statusCount`: the selected status's count in this medium; `mediumTotal`: every status of it.
    static func resolve(libraryKnown: Bool, libraryFailed: Bool, libraryIsEmpty: Bool, isImportedView: Bool,
                        hasQuery: Bool, statusCount: Int, mediumTotal: Int, hasError: Bool, offline: Bool,
                        feedIsEmpty: Bool) -> CollectionEmptyState {
        if !libraryKnown && !libraryFailed { return .awaitingLibrary }
        if !isImportedView && !hasQuery && libraryKnown && statusCount == 0 && mediumTotal > 0 { return .statusEmpty }
        if hasError || (libraryFailed && libraryIsEmpty) || (offline && feedIsEmpty && !libraryIsEmpty) {
            return .unavailable(offline: offline)
        }
        if hasQuery { return .noMatches }
        if libraryIsEmpty && !isImportedView { return .invitation }
        if !isImportedView && mediumTotal == 0 { return .otherMediumEmpty }
        if isImportedView { return .importedEmpty }
        return .statusEmpty
    }
}
