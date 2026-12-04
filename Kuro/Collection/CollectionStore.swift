import Foundation
import KuroCore
import KuroLibrary
import Observation

#if canImport(Supabase)
import Supabase

// MARK: - Collection (feed)
// Owner of the Collection screen's feed: the account's tracked anime and manga interleaved by last
// update (`collectionFeedItems`), paged by keyset in the server's list `updated_at` order
// (`collection_feed_page`; the RPC derives the user from the JWT). Feed entries carry no tracking
// fields: status, rating and progress belong to the Library store (the single tracking authority),
// where the views read them. Separate anime and manga card pages are not loaded; no screen reads them.
//
// Account scope: the feed is the current account's list. Every fetch captures its
// `AccountContext` and publishes only while that context is current and its generation is the latest
// (latest-wins: a new fetch cancels the previous one; a superseded page publishes nothing and leaves
// the loading flags to the fetch that replaced it). On every transition the session funnel cancels
// the in-flight fetch and the sink's refresh and bumps the generation (`cancelAccountWork`), then
// empties the feed, cursor, flags, filter and error (`clearPrivateState`).
//
// Library change sink (`CollectionLibrarySink`, registered by AppComposition): a removed title leaves
// the loaded feed at once; any applied change refreshes the feed for the active filter (one refresh
// at a time: a newer one cancels its predecessor). Inside `withCollectionRefreshDeferred` the refresh
// is deferred (one feed refresh per batch). `applyBatchStatusChange` is that batch for status edits:
// this owner refreshes the visible filter once when the outermost scope ends. Inside
// `withCollectionRefreshSkipped` (a removal whose caller refreshes the feed itself) it is not started.

@MainActor
@Observable
final class CollectionStore: AccountScopedState {
    /// The app's single SDK client (shared by every owner); nil when the configuration is
    /// missing, and then every page request fails like a transport error (`requiredClient()`).
    private let client: SupabaseClient?
    /// The shared account coordinator (every publication is checked against it).
    let accountSession: AccountSessionCoordinator

    /// Device store of the per-account "Group seasons" choice (W6).
    @ObservationIgnored let userDefaults: UserDefaults
    /// `collection_series_grouping_v1`, read at call time (default off: no grouping request is ever sent).
    @ObservationIgnored let groupingEnabled: @MainActor () -> Bool

    init(client: SupabaseClient?, accountSession: AccountSessionCoordinator,
         userDefaults: UserDefaults = .standard, groupingEnabled: @escaping @MainActor () -> Bool = { false }) {
        self.client = client
        self.accountSession = accountSession
        self.userDefaults = userDefaults
        self.groupingEnabled = groupingEnabled
    }

    /// The SDK client, or `MissingSupabaseConfiguration` when the app has none.
    func requiredClient() throws -> SupabaseClient {
        guard let client else { throw MissingSupabaseConfiguration() }
        return client
    }

    // Unified feed used by the main Collection screen (anime + manga interleaved by last updated).
    var collectionFeedItems: [Media] = []
    var isCollectionLoading: Bool = false
    var collectionErrorMessage: String? = nil

    // Collection feed pagination state (keyset by updated_at + source_rank + list row id).
    var hasMoreCollectionFeed: Bool = true
    var isLoadingMoreCollectionFeed: Bool = false
    var collectionFeedCursorUpdatedAt: Date? = nil
    var collectionFeedCursorSourceRank: Int? = nil
    var collectionFeedCursorRowId: Int? = nil

    var currentCollectionStatusFilter: ListStatus? = nil
    /// The medium the feed is scoped to (the Collection lists show one medium at a time); nil reads
    /// both media (the default, kept by every caller that does not set it). See `feedListTypes`.
    var feedMedium: MediaKind? = nil
    /// Wide art (`banner_image`) per loaded anime row: `Media` carries no banner, and the Shelf's
    /// anime scenes prefer it to a cropped cover.
    var feedBanners: [MediaKey: String] = [:]
    /// A list Profile asked the Collection page to open ("Your lists"). The page consumes it once.
    var requestedListFilter: CollectionListRequest? = nil
    /// Profile "Your lists": the newest covers per status, both media (`loadListPreview`).
    var listPreview: [ListStatus: [Media]] = [:]
    var listPreviewFailed = false
    @ObservationIgnored var listPreviewLoadedAt: Date? = nil
    @ObservationIgnored var listPreviewTask: Task<Void, Never>? = nil
    @ObservationIgnored var listPreviewGeneration = 0
    /// The last +1 the Collection lists admitted, for its Undo (`advanceFromList` / `undoListAdvance`).
    var lastListAdvance: CollectionAdvanceReceipt? = nil
    private(set) var importPublicationRevision = 0
    weak var home: HomeStore?
    weak var library: LibraryStore?
    /// Reviewed series membership (W6); wired like `library`.
    weak var catalog: CatalogStore?
    /// Cards of grouped members that are not on the loaded feed (account-scoped; W6).
    var seriesMemberMedia: [MediaKey: Media] = [:]
    /// Bumped when the current account's "Group seasons" choice is written (makes the device read observable).
    var groupSeasonsRevision = 0
    @ObservationIgnored var seriesRowsMemo: (medium: MediaKind, version: Int, entries: [LibraryEntry], rows: [SeriesListRow])?
    @ObservationIgnored var seriesPrepareGeneration = 0
    @ObservationIgnored var seriesChangeTask: Task<Void, Never>?
    var importedTitleKeys: Set<MediaKey>?
    /// What the temporary selection is (import result or a tag); nil when there is no selection (W9).
    var selectionSource: CollectionSelectionSource?
    var importedAccount: AccountContext?
    var importedMedia: [Media] = []
    var importedOffset = 0
    var importedHasMore = false
    var importedGeneration = 0
    var importedLoadTask: Task<Void, Never>?
    var seriesGroups: [CollectionSeriesGroup] = []
    var seriesNextCursor: String?
    private var seriesGeneration = 0
    private var seriesScope: (medium: String, status: String?, query: String?)?
    private var seriesChildrenLoading: Set<String> = []
    private var seriesPageLoading = false

    // De-dupe frequently called network fetches so multiple screens mounting doesn't fan-out.
    // The feed is latest-wins (a new status filter cancels the previous fetch).
    var collectionFeedFetchInFlight: Task<Void, Never>? = nil
    var collectionFeedFetchGeneration: Int = 0
    var collectionFeedFetchInFlightGeneration: Int = 0

    /// Latest page refresh started by the Library change sink (one at a time: latest wins).
    @ObservationIgnored var collectionChangeTask: Task<Void, Never>? = nil
    /// Open scopes that defer (or skip) the sink's page refresh, and whether a change arrived
    /// meanwhile.
    @ObservationIgnored var collectionRefreshDeferrals = 0
    @ObservationIgnored var collectionRefreshDeferred = false
    @ObservationIgnored private var collectionRefreshScopeGeneration = 0

    /// Account-scoped in-memory cache per `(medium, status)` so switching between Watching / Planned /
    /// Completed renders in 0 ms without blanking to a skeleton. Cleared on account switch/sign-out
    /// and selectively invalidated on Library mutations.
    private struct FeedCacheKey: Hashable, Sendable {
        let medium: MediaKind?
        let status: ListStatus?
    }
    private struct CachedFeedPage: Sendable {
        let snapshot: CollectionPagingSnapshot
        let cachedAt: Date
    }
    @ObservationIgnored private var cachedFeeds: [FeedCacheKey: CachedFeedPage] = [:]
    @ObservationIgnored static let feedCacheTTL: TimeInterval = 120

    // MARK: AccountScopedState

    /// Cancels the in-flight feed fetch and the sink's refresh; the bumped generation also rejects
    /// any page of the previous account that is still under way (load-more included).
    func cancelAccountWork() {
        importedGeneration += 1
        importedLoadTask?.cancel(); importedLoadTask = nil
        collectionRefreshScopeGeneration += 1
        collectionRefreshDeferrals = 0
        collectionRefreshDeferred = false
        collectionChangeTask?.cancel()
        collectionChangeTask = nil
        collectionFeedFetchInFlight?.cancel()
        collectionFeedFetchInFlight = nil
        collectionFeedFetchGeneration += 1
        seriesGeneration += 1
        seriesPageLoading = false
        seriesChildrenLoading = []
        listPreviewGeneration += 1
        listPreviewTask?.cancel(); listPreviewTask = nil
        seriesPrepareGeneration += 1
        seriesChangeTask?.cancel(); seriesChangeTask = nil
    }

    /// Empties the feed, cursor, flags, filter and error. Account cancellation already invalidated
    /// open refresh scopes, so an old batch completion cannot alter the next account's counters.
    func clearPrivateState() {
        importPublicationRevision = 0
        selectionSource = nil
        importedTitleKeys = nil; importedAccount = nil; importedMedia = []; importedOffset = 0; importedHasMore = false
        collectionRefreshDeferred = false
        cachedFeeds.removeAll()
        resetCollectionFeedPaging()
        currentCollectionStatusFilter = nil
        isCollectionLoading = false
        collectionErrorMessage = nil
        seriesGroups = []
        seriesNextCursor = nil
        seriesScope = nil
        feedBanners = [:]
        feedMedium = nil
        requestedListFilter = nil
        listPreview = [:]; listPreviewFailed = false; listPreviewLoadedAt = nil
        lastListAdvance = nil
        // W6: the next account's "Group seasons" choice is read from the device store on access.
        seriesMemberMedia = [:]
        seriesRowsMemo = nil
        groupSeasonsRevision += 1
    }

    /// Confirmed account deletion: removes the deleted account's "Group seasons" choice from this device.
    func removeDeletedAccountData(userId: String) async throws {
        userDefaults.removeObject(forKey: Self.groupSeasonsKey(userId: userId))
        groupSeasonsRevision += 1
    }

    // MARK: - Collection feed (anime + manga interleaved)
    func fetchCollectionFeed(
        status: ListStatus? = nil,
        preferCache: Bool = false,
        preserveExisting: Bool = false,
        invalidateSiblingCaches: Bool = true
    ) async {
        if importedTitleKeys != nil { await fetchImportedTitles(medium: nil, reset: true); return }
        seriesScope = nil
        currentCollectionStatusFilter = status
        collectionFeedFetchGeneration += 1
        let gen = collectionFeedFetchGeneration

        collectionFeedFetchInFlight?.cancel()
        let context = accountSession.current
        guard let context, accountSession.isCurrent(context) else { return }

        let cacheKey = FeedCacheKey(medium: feedMedium, status: status)
        if preferCache, let cached = cachedFeeds[cacheKey] {
            restoreCollectionSnapshot(cached.snapshot)
            collectionErrorMessage = nil
            isCollectionLoading = false
            if Date().timeIntervalSince(cached.cachedAt) < Self.feedCacheTTL {
                return
            }
            // Stale-while-revalidate quietly in the background without blanking visible rows.
            let t = Task { [weak self] in
                guard let self else { return }
                await self._fetchCollectionFeedImpl(status: status, generation: gen, context: context, preserveExisting: true)
            }
            collectionFeedFetchInFlight = t
            collectionFeedFetchInFlightGeneration = gen
            await t.value
            if collectionFeedFetchInFlightGeneration == gen { collectionFeedFetchInFlight = nil }
            return
        }

        if !preferCache && invalidateSiblingCaches {
            // Explicit refresh (pull-to-refresh, realtime sync, or import) invalidates sibling status
            // tabs so switching back within TTL never displays pre-refresh rows.
            cachedFeeds.removeAll()
        }

        let t = Task { [weak self] in
            guard let self else { return }
            await self._fetchCollectionFeedImpl(status: status, generation: gen, context: context, preserveExisting: preserveExisting)
        }
        collectionFeedFetchInFlight = t
        collectionFeedFetchInFlightGeneration = gen
        await t.value
        if collectionFeedFetchInFlightGeneration == gen { collectionFeedFetchInFlight = nil }
    }

    private struct CollectionPagingSnapshot: Sendable {
        let feed: [Media]
        let banners: [MediaKey: String]
        let feedHasMore: Bool
        let feedCursorUpdatedAt: Date?
        let feedCursorSourceRank: Int?
        let feedCursorRowId: Int?
    }

    private func currentPagingSnapshot() -> CollectionPagingSnapshot {
        CollectionPagingSnapshot(
            feed: collectionFeedItems,
            banners: feedBanners,
            feedHasMore: hasMoreCollectionFeed,
            feedCursorUpdatedAt: collectionFeedCursorUpdatedAt,
            feedCursorSourceRank: collectionFeedCursorSourceRank,
            feedCursorRowId: collectionFeedCursorRowId
        )
    }

    private func storeCurrentFeedInCache(medium: MediaKind?, status: ListStatus?) {
        let key = FeedCacheKey(medium: medium, status: status)
        cachedFeeds[key] = CachedFeedPage(snapshot: currentPagingSnapshot(), cachedAt: Date())
    }

    /// True when the `(medium, status)` feed already has an in-memory snapshot ready for 0 ms switching.
    func hasCachedFeed(medium: MediaKind?, status: ListStatus?) -> Bool {
        cachedFeeds[FeedCacheKey(medium: medium, status: status)] != nil
    }

    private func _fetchCollectionFeedImpl(
        status: ListStatus?,
        generation: Int,
        context: AccountContext?,
        preserveExisting: Bool = false
    ) async {
        guard let context, accountSession.isCurrent(context), generation == collectionFeedFetchGeneration else { return }
        let requestedMedium = feedMedium
        if !preserveExisting {
            isCollectionLoading = true
        }
        collectionErrorMessage = nil
        defer { if accountSession.isCurrent(context), generation == collectionFeedFetchGeneration { isCollectionLoading = false } }

        let snapshot = currentPagingSnapshot()

        do {
            let listTypes = feedListTypes(status: status, medium: requestedMedium)
            if preserveExisting {
                let fresh = try await fetchFreshFirstCollectionPage(
                    limit: 90,
                    listTypeAnime: listTypes.anime,
                    listTypeManga: listTypes.manga,
                    generation: generation,
                    context: context
                )
                guard let fresh, accountSession.isCurrent(context), generation == collectionFeedFetchGeneration else { return }
                restoreCollectionSnapshot(fresh)
                storeCurrentFeedInCache(medium: requestedMedium, status: status)
            } else {
                resetCollectionFeedPaging()
                let ok = try await fetchNextCollectionFeedPage(
                    limit: 90,
                    listTypeAnime: listTypes.anime,
                    listTypeManga: listTypes.manga,
                    generation: generation,
                    context: context
                )
                if ok, accountSession.isCurrent(context), generation == collectionFeedFetchGeneration {
                    storeCurrentFeedInCache(medium: requestedMedium, status: status)
                }
            }
        } catch {
            guard accountSession.isCurrent(context), generation == collectionFeedFetchGeneration else { return }
            collectionErrorMessage = "Failed to load collection: \(error.localizedDescription)"
            #if DEBUG
            print("❌ collection feed fetch: \(error)")
            #endif
            restoreCollectionSnapshot(snapshot)
        }
    }

    private func fetchFreshFirstCollectionPage(
        limit: Int,
        listTypeAnime: String?,
        listTypeManga: String?,
        generation: Int,
        context: AccountContext?
    ) async throws -> CollectionPagingSnapshot? {
        guard generation == collectionFeedFetchGeneration, !Task.isCancelled else { return nil }
        let perf = KuroPerf.begin("rpc.collection_feed_page")
        let params = RPCCollectionFeedPageParams(
            p_limit: max(1, min(120, limit)),
            p_cursor_updated_at: nil,
            p_cursor_source_rank: nil,
            p_cursor_row_id: nil,
            p_list_type_anime: listTypeAnime,
            p_list_type_manga: listTypeManga
        )
        let client = try requiredClient()
        let rows: [CollectionFeedRow] = try await client
            .rpc("collection_feed_page", params: params)
            .execute()
            .value
        if Task.isCancelled || generation != collectionFeedFetchGeneration || !accountSession.isCurrent(context) {
            KuroPerf.end(perf, message: "cancelled")
            return nil
        }
        let items = rows.map(\.media)
        var banners: [MediaKey: String] = [:]
        for row in rows {
            if let banner = row.banner_image, !banner.isEmpty {
                banners[MediaKey(kind: row.media.kind, id: row.id)] = banner
            }
        }
        let last = rows.last
        KuroPerf.end(perf, message: "ok \(rows.count)")
        return CollectionPagingSnapshot(
            feed: items,
            banners: banners,
            feedHasMore: rows.count == params.p_limit,
            feedCursorUpdatedAt: last?.list_updated_at,
            feedCursorSourceRank: last?.source_rank,
            feedCursorRowId: last?.list_row_id
        )
    }

    private func restoreCollectionSnapshot(_ snapshot: CollectionPagingSnapshot) {
        collectionFeedItems = snapshot.feed
        feedBanners = snapshot.banners
        hasMoreCollectionFeed = snapshot.feedHasMore
        collectionFeedCursorUpdatedAt = snapshot.feedCursorUpdatedAt
        collectionFeedCursorSourceRank = snapshot.feedCursorSourceRank
        collectionFeedCursorRowId = snapshot.feedCursorRowId
    }

    func resetCollectionFeedPaging() {
        collectionFeedItems = []
        feedBanners = [:]
        hasMoreCollectionFeed = true
        isLoadingMoreCollectionFeed = false
        collectionFeedCursorUpdatedAt = nil
        collectionFeedCursorSourceRank = nil
        collectionFeedCursorRowId = nil
    }

    /// `list_type` filter value of the Collection page RPCs (same mapping as the Library adapter).
    func dbListType(for status: ListStatus, mediaType: String) -> String {
        let isManga = mediaType.lowercased() == "manga"
        switch status {
        case .current: return isManga ? "READING" : "WATCHING"
        case .planning: return "PLANNING"
        case .completed: return "COMPLETED"
        case .dropped: return "DROPPED"
        case .paused: return "PAUSED"
        case .repeating: return isManga ? "READING" : "WATCHING"
        }
    }

    /// A `list_type` no row ever has. `collection_feed_page` filters each medium's list type on its
    /// own, so passing this for one medium leaves only the other medium's rows (a medium-scoped page
    /// without a backend change; `list_type` is plain text, so the comparison is valid).
    nonisolated static let excludedMediumListType = "KURO_EXCLUDED_MEDIUM"

    /// The feed RPC's two list-type arguments for a status (nil: every status) and a medium (nil: both).
    func feedListTypes(status: ListStatus?, medium: MediaKind?) -> (anime: String?, manga: String?) {
        let anime = medium == .manga ? Self.excludedMediumListType : status.map { dbListType(for: $0, mediaType: "anime") }
        let manga = medium == .anime ? Self.excludedMediumListType : status.map { dbListType(for: $0, mediaType: "manga") }
        return (anime, manga)
    }

    struct CollectionFeedRow: Decodable, Sendable {
        let list_updated_at: Date
        let source_rank: Int
        let list_row_id: Int
        let media_type: String
        let id: Int
        let title_english: String?
        let title_romaji: String?
        let title_native: String?
        let cover_image_large: String?
        let cover_image_medium: String?
        let banner_image: String?
        let format: String?
        let status: String?
        let episode_count: Int?
        let chapter_count: Int?
        let season_year: Int?
        let start_date_year: Int?
        let average_score: Int?
        let popularity: Int?
        let trending: Int?
        let favourites: Int?
        let genres: [String]?
        let created_at: Date?

        var media: Media {
            let kind: MediaKind = media_type.uppercased() == "MANGA" ? .manga : .anime
            let yearInt: Int? = kind == .anime ? (season_year ?? start_date_year) : start_date_year
            let rating: Double? = average_score.map { Double($0) / 10.0 }
            let image = cover_image_large ?? cover_image_medium
            let title = (title_english?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? title_english : nil)
                ?? title_romaji
                ?? title_native
                ?? "Untitled"

            return Media(
                id: id,
                kind: kind,
                title: title,
                imageURL: image,
                year: yearInt.map(String.init) ?? "TBA",
                displayDescription: "",
                episodes: episode_count,
                chapters: chapter_count,
                rating: rating,
                genres: genres,
                statusRaw: status,
                formatRaw: format,
                popularityValue: popularity,
                trendingValue: trending,
                createdAtValue: created_at
            )
        }
    }

    /// Next feed page for the active filter (the Collection screen's load-more).
    @discardableResult
    func fetchNextCollectionFeedPage(limit: Int = 90) async -> Bool {
        if importedTitleKeys != nil { await fetchImportedTitles(medium: nil, reset: false); return importedHasMore }
        let context = accountSession.current
        do {
            let listTypes = feedListTypes(status: currentCollectionStatusFilter, medium: feedMedium)
            return try await fetchNextCollectionFeedPage(
                limit: limit,
                listTypeAnime: listTypes.anime,
                listTypeManga: listTypes.manga,
                generation: collectionFeedFetchGeneration,
                context: context
            )
        } catch {
            guard accountSession.isCurrent(context) else { return false }
            collectionErrorMessage = "Failed to load more: \(error.localizedDescription)"
            #if DEBUG
            print("❌ collection feed page: \(error)")
            #endif
            return false
        }
    }

    // A page publishes only for its own generation and while the account it was started for
    // (`context`) is still current; otherwise it is dropped and leaves the loading flag to the
    // generation that replaced it.

    private func fetchNextCollectionFeedPage(
        limit: Int,
        listTypeAnime: String?,
        listTypeManga: String?,
        generation: Int,
        context: AccountContext?
    ) async throws -> Bool {
        guard generation == collectionFeedFetchGeneration, hasMoreCollectionFeed, !isLoadingMoreCollectionFeed else { return false }
        isLoadingMoreCollectionFeed = true
        // A superseded page leaves the flag to the generation that replaced it.
        defer { if generation == collectionFeedFetchGeneration { isLoadingMoreCollectionFeed = false } }
        if Task.isCancelled { return false }

        let perf = KuroPerf.begin("rpc.collection_feed_page")
        let params = RPCCollectionFeedPageParams(
            p_limit: max(1, min(120, limit)),
            p_cursor_updated_at: collectionFeedCursorUpdatedAt,
            p_cursor_source_rank: collectionFeedCursorSourceRank,
            p_cursor_row_id: collectionFeedCursorRowId,
            p_list_type_anime: listTypeAnime,
            p_list_type_manga: listTypeManga
        )
        let client = try requiredClient()
        let rows: [CollectionFeedRow] = try await client
            .rpc("collection_feed_page", params: params)
            .execute()
            .value
        if Task.isCancelled || generation != collectionFeedFetchGeneration || !accountSession.isCurrent(context) {
            KuroPerf.end(perf, message: "cancelled")
            return false
        }

        let items = rows.map(\.media)
        for row in rows {
            if let banner = row.banner_image, !banner.isEmpty {
                feedBanners[MediaKey(kind: row.media.kind, id: row.id)] = banner
            }
        }
        collectionFeedItems.append(contentsOf: items)
        hasMoreCollectionFeed = rows.count == params.p_limit
        if let last = rows.last {
            collectionFeedCursorUpdatedAt = last.list_updated_at
            collectionFeedCursorSourceRank = last.source_rank
            collectionFeedCursorRowId = last.list_row_id
        }
        storeCurrentFeedInCache(medium: feedMedium, status: currentCollectionStatusFilter)
        KuroPerf.end(perf, message: "ok \(rows.count)")
        return true
    }

    // MARK: - Library change sink (registered by AppComposition, see LibraryChangeSinks.swift)

    /// A removed title leaves the loaded feed at once; any applied change then refreshes the feed for
    /// the active filter (one refresh at a time: a newer one cancels its predecessor; deferred inside
    /// `withCollectionRefreshDeferred`, not started inside `withCollectionRefreshSkipped`). The list
    /// projection itself is never re-fetched: the Library store holds it.
    func libraryDidChange(_ change: LibraryChange) {
        guard accountSession.isCurrent(change.account) else { return }
        startSeriesMembershipRead(for: change)   // W6; nothing while collection_series_grouping_v1 is off
        guard !change.isProgressOnly else { return }
        invalidateCachedFeeds(for: change)
        // Profile's "Your lists" covers are re-read on its next open.
        listPreviewLoadedAt = nil
        applyOptimisticChange(change)
        if collectionRefreshDeferrals > 0 {
            collectionRefreshDeferred = true
            return
        }
        refreshCollectionPages()
    }

    /// Patches the visible feed in-place without clearing existing items or flashing a skeleton.
    func applyOptimisticChange(_ change: LibraryChange) {
        if change.kind == .removed {
            dropFromCollectionPages(change.key)
            return
        }
        guard let current = change.current,
              let filter = currentCollectionStatusFilter else { return }
        let matchesFilter = current.status == filter || (filter == .current && current.status == .repeating)
        if !matchesFilter {
            collectionFeedItems.removeAll { $0.kind == change.key.kind && $0.id == change.key.id }
        }
    }

    private func invalidateCachedFeeds(for change: LibraryChange) {
        let affectedStatuses: Set<ListStatus> = Set([change.previous?.status, change.current?.status].compactMap { $0 })
        cachedFeeds = cachedFeeds.filter { key, _ in
            let mediumMatches = key.medium == nil || key.medium == change.key.kind
            guard mediumMatches else { return true }
            if let status = key.status {
                // Keep untouched status tabs warm (e.g. Completed stays 0 ms when editing Planned).
                return !affectedStatuses.contains(status) && !affectedStatuses.isEmpty
            }
            // "All statuses" feed is always invalidated when any title in the medium changes.
            return false
        }
    }

    /// Which filter the deferred refresh reads. `.active` keeps `currentCollectionStatusFilter`.
    /// `.visible` is the filter the Collection screen is showing, including All (`nil`).
    private enum DeferredFeedFilter {
        case active
        case visible(ListStatus?)
        case skipped
    }

    /// Runs `body` (e.g. a batch removal of N titles) with the Collection sink's feed refresh deferred:
    /// removed titles still leave the loaded feed at once, and ONE feed refresh of the active filter
    /// follows when anything changed meanwhile (instead of one per change).
    func withCollectionRefreshDeferred(_ body: () async -> Void) async {
        await deferCollectionRefresh(filter: .active, body)
    }

    /// The Collection screen's batch status change (`EditorialCollectionView.batchChangeStatus`).
    /// Each key is one status-only edit (`createIfMissing` is the new status). Writes run while the
    /// sink's feed refresh is deferred; when this scope is the outermost and anything changed, this
    /// owner refreshes `visibleFilter` once. Nested inside another deferral, that outer scope still
    /// owns the single refresh. Per-item outcomes come back in `keys` order.
    func applyBatchStatusChange(
        _ status: ListStatus,
        to keys: [MediaKey],
        visibleFilter: ListStatus?,
        write: (LibraryEdit, MediaKey, ListStatus?) async -> LibraryOutcome
    ) async -> [LibraryOutcome] {
        let edit = LibraryEdit(status: .set(status))
        return await applyCollectionBatch(to: keys, filter: .visible(visibleFilter)) { key in
            await write(edit, key, status)
        }
    }

    /// Removal uses the same originating-account fence and single-refresh scope as status edits.
    func applyBatchRemoval(to keys: [MediaKey], remove: (MediaKey) async -> Bool) async -> Int {
        let outcomes = await applyCollectionBatch(to: keys, filter: .active, write: remove)
        return outcomes.filter { $0 }.count
    }

    private func applyCollectionBatch<Outcome>(
        to keys: [MediaKey],
        filter: DeferredFeedFilter,
        write: (MediaKey) async -> Outcome
    ) async -> [Outcome] {
        guard let context = accountSession.current, !Task.isCancelled else { return [] }
        let generation = collectionRefreshScopeGeneration
        return await deferCollectionRefresh(filter: filter) {
            var outcomes: [Outcome] = []
            outcomes.reserveCapacity(keys.count)
            for key in keys {
                guard !Task.isCancelled, accountSession.isCurrent(context),
                      collectionRefreshScopeGeneration == generation else { break }
                let outcome = await write(key)
                guard !Task.isCancelled, accountSession.isCurrent(context),
                      collectionRefreshScopeGeneration == generation else { break }
                outcomes.append(outcome)
            }
            return outcomes
        }
    }

    private func deferCollectionRefresh<Result>(
        filter: DeferredFeedFilter,
        _ body: () async -> Result
    ) async -> Result {
        let context = accountSession.current
        let generation = collectionRefreshScopeGeneration
        collectionRefreshDeferrals += 1
        home?.beginLibraryBatch()
        let result = await body()
        // The account funnel resets both owners' batch counts. An obsolete scope must not end a
        // newer account's Home batch, decrement its Collection counter or replace its filter.
        guard accountSession.isCurrent(context), collectionRefreshScopeGeneration == generation else { return result }
        home?.endLibraryBatch()
        collectionRefreshDeferrals -= 1
        guard collectionRefreshDeferrals == 0 else { return result }
        if case .skipped = filter {
            collectionRefreshDeferred = false
            return result
        }
        guard collectionRefreshDeferred else { return result }
        collectionRefreshDeferred = false
        if !Task.isCancelled, case .visible(let status) = filter {
            currentCollectionStatusFilter = status
        }
        await refreshCollectionPages().value
        return result
    }

    /// Suppresses the sink refresh for a removal whose caller refreshes the feed itself. Nested
    /// inside a deferred batch, it keeps that outer scope's pending refresh. Account changes
    /// invalidate this scope just like a deferred scope.
    func withCollectionRefreshSkipped<Result>(_ body: () async -> Result) async -> Result {
        await deferCollectionRefresh(filter: .skipped, body)
    }

    @discardableResult
    private func refreshCollectionPages() -> Task<Void, Never> {
        let context = accountSession.current
        collectionChangeTask?.cancel()
        let task = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard let self, !Task.isCancelled, self.accountSession.isCurrent(context) else { return }
            let filter = self.currentCollectionStatusFilter
            let activeSeries = self.seriesScope
            if let activeSeries {
                await self.fetchSeriesPage(medium: activeSeries.medium, status: activeSeries.status, query: activeSeries.query, reset: true)
            } else {
                await self.fetchCollectionFeed(
                    status: filter,
                    preserveExisting: true,
                    invalidateSiblingCaches: false
                )
            }
        }
        collectionChangeTask = task
        return task
    }

    func publishImport(for context: AccountContext) async throws {
        guard accountSession.isCurrent(context) else { throw CancellationError() }
        cachedFeeds.removeAll()
        await refreshCollectionPages().value
        guard accountSession.isCurrent(context), !Task.isCancelled else { throw CancellationError() }
        if let message = collectionErrorMessage { throw LibraryError.unavailable(message: message) }
        importPublicationRevision += 1
    }

    func fetchSeriesPage(medium: String, status: String?, query: String?, reset: Bool) async {
        if importedTitleKeys != nil { await fetchImportedTitles(medium: nil, reset: reset); return }
        guard reset || (!seriesPageLoading && seriesNextCursor != nil) else { return }
        if reset { seriesScope = (medium,status,query) }
        seriesPageLoading = true
        seriesChildrenLoading = []
        collectionErrorMessage = nil
        seriesGeneration += 1
        let generation = seriesGeneration
        let context = accountSession.current
        if reset {
            seriesGroups = []
            seriesNextCursor = nil
            isCollectionLoading = true
        }
        defer { if generation == seriesGeneration { isCollectionLoading = false; seriesPageLoading = false } }
        do {
            let client = try requiredClient()
            let cursor = reset ? nil : seriesNextCursor
            let page: CollectionSeriesPage = try await accountSession.withCredentialLease(for: context) {
                try await client.rpc("collection_series_page_v1", params: CollectionSeriesPageParams(
                    p_medium: medium,
                    p_status: status,
                    p_query: query,
                    p_limit: 30,
                    p_cursor: cursor
                )).execute().value
            }
            guard generation == seriesGeneration, accountSession.isCurrent(context) else { return }
            seriesGroups.append(contentsOf: page.groups.filter { item in !seriesGroups.contains(where: { $0.id == item.id }) })
            seriesNextCursor = page.nextCursor
        } catch {
            guard generation == seriesGeneration, accountSession.isCurrent(context) else { return }
            collectionErrorMessage = "Collection could not be loaded."
        }
    }

    func fetchMoreSeriesChildren(groupKey: String) async {
        guard let scope = seriesScope, !seriesChildrenLoading.contains(groupKey),
            let group = seriesGroups.first(where: { $0.groupKey == groupKey }), let cursor = group.childrenNext else { return }
        let context = accountSession.current, generation = seriesGeneration
        seriesChildrenLoading.insert(groupKey)
        defer { if generation == seriesGeneration { seriesChildrenLoading.remove(groupKey) } }
        do {
            struct Params: Encodable {
                let p_medium: String; let p_group_key: String; let p_status: String?; let p_query: String?; let p_after_id: Int
            }
            struct Page: Decodable { let children: [CollectionSeriesChild]; let next: Int? }
            let client = try requiredClient()
            let page: Page = try await accountSession.withCredentialLease(for: context) {
                try await client.rpc("collection_series_children_v1", params: Params(p_medium: scope.medium, p_group_key: groupKey,
                    p_status: scope.status,p_query: scope.query,p_after_id: cursor)).execute().value
            }
            guard generation == seriesGeneration, accountSession.isCurrent(context),
                let index = seriesGroups.firstIndex(where: { $0.groupKey == groupKey }),seriesGroups[index].childrenNext == cursor else { return }
            let old = seriesGroups[index]
            seriesGroups[index] = CollectionSeriesGroup(groupKey: old.groupKey,updatedAt: old.updatedAt,
                children: old.children + page.children.filter { child in !old.children.contains(where: { $0.id == child.id }) },
                childCount: old.childCount, childrenNext: page.next)
        } catch { if generation == seriesGeneration, accountSession.isCurrent(context) { collectionErrorMessage = "More seasons could not be loaded. Try again." } }
    }

    private func dropFromCollectionPages(_ key: MediaKey) {
        collectionFeedItems.removeAll { $0.kind == key.kind && $0.id == key.id }
        for (cacheKey, entry) in cachedFeeds {
            let filtered = entry.snapshot.feed.filter { !($0.kind == key.kind && $0.id == key.id) }
            if filtered.count != entry.snapshot.feed.count {
                var banners = entry.snapshot.banners
                banners.removeValue(forKey: key)
                cachedFeeds[cacheKey] = CachedFeedPage(
                    snapshot: CollectionPagingSnapshot(
                        feed: filtered,
                        banners: banners,
                        feedHasMore: entry.snapshot.feedHasMore,
                        feedCursorUpdatedAt: entry.snapshot.feedCursorUpdatedAt,
                        feedCursorSourceRank: entry.snapshot.feedCursorSourceRank,
                        feedCursorRowId: entry.snapshot.feedCursorRowId
                    ),
                    cachedAt: entry.cachedAt
                )
            }
        }
        guard (key.kind == .manga ? "manga" : "anime") == seriesScope?.medium else { return }
        seriesGroups = seriesGroups.compactMap { group in
            let children = group.children.filter { $0.mediaId != key.id }
            guard !children.isEmpty else { return nil }
            return CollectionSeriesGroup(groupKey: group.groupKey, updatedAt: group.updatedAt, children: children, childCount: group.childCount.map { max(0,$0-(group.children.count-children.count)) }, childrenNext: group.childrenNext)
        }
    }
}

struct CollectionSeriesChild: Decodable, Identifiable, Equatable, Sendable {
    var id: Int { mediaId }
    let mediaId: Int
    let listType: String
    let progress: Int
    let serverRevision: Int64
    let lifecycleId: String
    let title: String
    var mediaKind: MediaKind? = nil

    enum CodingKeys: String, CodingKey {
        case mediaId = "media_id"
        case listType = "list_type"
        case progress
        case serverRevision = "server_revision"
        case lifecycleId = "lifecycle_id"
        case title
    }
}

struct CollectionSeriesGroup: Decodable, Identifiable, Equatable, Sendable {
    var id: String { groupKey }
    let groupKey: String
    let updatedAt: String
    let children: [CollectionSeriesChild]
    let childCount: Int?
    let childrenNext: Int?

    enum CodingKeys: String, CodingKey {
        case groupKey = "group_key"
        case updatedAt = "updated_at"
        case children
        case childCount = "child_count", childrenNext = "children_next"
    }
}

struct CollectionSeriesPage: Decodable, Sendable {
    let groups: [CollectionSeriesGroup]
    let nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case groups
        case nextCursor = "next_cursor"
    }
}

private struct CollectionSeriesPageParams: Encodable {
    let p_medium: String
    let p_status: String?
    let p_query: String?
    let p_limit: Int
    let p_cursor: String?
}
#endif
