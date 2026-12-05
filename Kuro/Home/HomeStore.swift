import Foundation
import KuroCore
import KuroLibrary
import Observation

#if canImport(Supabase)
import Supabase
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Account-scoped Home projection. Progress is committed to the SQLite outbox before the UI
/// reports success. Club bodies are not written to disk.
@MainActor
@Observable
final class HomeStore: AccountScopedState {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private(set) var medium = "anime"
    private(set) var anime: HomeBundle?
    private(set) var manga: HomeBundle?
    private(set) var loadState: LoadState = .idle
    private var localStatusMessage: String?
    private(set) var statusMessage: String? {
        get { localStatusMessage ?? library.progressMessage }
        set { localStatusMessage = newValue }
    }
    private(set) var storageUnavailable: String?
    /// The last failed Home read was a lost connection (the view says "Offline.", not "Couldn't load").
    private(set) var failureIsOffline = false
    var conflict: HomeProgressConflict? {
        guard let value = library.progressConflict else { return nil }
        let medium = value.key.kind.rawValue.lowercased()
        return HomeProgressConflict(key: "\(medium):\(value.key.id)",
            title: (medium == "manga" ? manga : anime)?.active.first { $0.mediaId == value.key.id }?.title
                ?? KuroLocale.text("This title", "Dieser Titel"),
            localPosition: value.localPosition, serverPosition: value.serverPosition,
            serverRevision: value.serverRevision, lifecycleId: value.lifecycleId,
            medium: medium, mediaId: value.key.id)
    }
    var privacyEpoch: Int { permissionGeneration }
    var conflictToken: LibraryProgressConflict? { library.progressConflict }
    private(set) var lastAdvancedKey: MediaKey?
    private(set) var lastAdvancedLifecycle: UUID?
    private var loadGeneration = 0
    private var mediumSelectionGeneration = 0
    private var permissionGeneration = 0
    private var loadingMore = false
    private var loadingEvents=false
    private var eventPageToken: UUID?
    private var pendingPageToken: UUID?
    private var activePageToken: UUID?
    private var loadingPending = false
    private var refreshTask: Task<Void,Never>?
    private var otherMediumRefreshTask: Task<Void,Never>?
    private var staleMedia: Set<String> = []
    private var refreshDeferrals = 0
    private var refreshDeferred = false
    private var snapshotAccount: AccountContext?
    private(set) var cachedSnapshotDates: [String: Date] = [:]
    private let personalSnapshots: HomePersonalSnapshotCache

    #if canImport(Supabase)
    private let client: SupabaseClient?
    #endif
    private let accountSession: AccountSessionCoordinator
    private let library: LibraryStore
    /// Zero-I/O in-memory lookup wired by composition so adding a brand-new title populates Home at 0 ms.
    @ObservationIgnored var cardSeedLookup: (@MainActor (MediaKey) -> HomeCardSeed?)?
    /// Forwards optional `club_disclosure_version` + `unread_club_activity_count` hints from `home_bundle_v1`.
    @ObservationIgnored var clubDisclosureObserver: (@MainActor (_ version: Int64?, _ unreadCount: Int?) -> Void)?
    @ObservationIgnored private var lastObservedClubDisclosureVersion: Int64? = nil

    #if canImport(Supabase)
    init(client: SupabaseClient?, accountSession: AccountSessionCoordinator, library: LibraryStore, outbox: ProgressOutbox? = nil, progressSender: (any HomeProgressSending)? = nil, progressWritesEnabled: @escaping @MainActor @Sendable () -> Bool = { true }, personalSnapshots: HomePersonalSnapshotCache = HomePersonalSnapshotCache()) {
        self.client = client
        let sender = progressSender ?? client.map { SupabaseHomeProgressSender(client: $0) }
        self.accountSession = accountSession
        self.library = library
        self.personalSnapshots = personalSnapshots
        if let storage = outbox ?? Self.makeOutbox() {
            configureProgress(storage: storage, sender: sender, acceptsWrites: progressWritesEnabled)
        } else {
            storageUnavailable = HomeCopy.progressNotSaved
        }
    }
    #else
    init(accountSession: AccountSessionCoordinator, library: LibraryStore, outbox: ProgressOutbox? = nil, progressSender: (any HomeProgressSending)? = nil, personalSnapshots: HomePersonalSnapshotCache = HomePersonalSnapshotCache()) {
        self.accountSession = accountSession
        self.library = library
        self.personalSnapshots = personalSnapshots
        if let outbox { configureProgress(storage: outbox, sender: progressSender) }
    }
    #endif

    #if canImport(Supabase)
    func detailBundle(medium: String, mediaId: Int, sectionId: String?) async throws -> SeriesDetailBundle {
        guard let account = accountSession.current, let client else { throw CancellationError() }
        let permissions = permissionGeneration
        let loaded: SeriesDetailBundle = try await accountSession.withCredentialLease(for: account) {
            try await client.rpc("series_detail_bundle_v1", params: RPCSeriesDetailParams(
                p_medium: medium, p_media_id: mediaId, p_section_id: sectionId
            )).execute().value
        }
        guard accountSession.isCurrent(account), permissionGeneration == permissions else { throw CancellationError() }
        return loaded
    }

    func unitPage(medium: String, mediaId: Int, sectionId: String?, edition: String?, after: SeriesUnitPage.Cursor?) async throws -> SeriesUnitPage {
        guard let account=accountSession.current,let client else { throw CancellationError() }
        let permissions=permissionGeneration
        let page: SeriesUnitPage = try await accountSession.withCredentialLease(for: account) {
            try await client.rpc("series_units_page_v1",params: RPCSeriesUnitPage(p_medium: medium,p_media_id: mediaId,
                p_section_id: sectionId,p_edition_key: edition,p_after_order: after?.order,p_after_id: after?.id)).execute().value
        }
        guard accountSession.isCurrent(account),permissions==permissionGeneration else { throw CancellationError() }
        return page
    }
    func loadEditions(medium: String, mediaId: Int, sectionId: String?, after: String?) async throws -> SeriesEditionPage {
        guard let account = accountSession.current, let client else { throw CancellationError() }
        let permissions = permissionGeneration
        let page: SeriesEditionPage = try await accountSession.withCredentialLease(for: account) {
            try await client.rpc("series_editions_page_v1", params: RPCSeriesEditionPage(
                p_medium: medium, p_media_id: mediaId, p_section_id: sectionId, p_after_key: after
            )).execute().value
        }
        guard accountSession.isCurrent(account), permissions == permissionGeneration else { throw CancellationError() }
        return page
    }
    #endif

    var bundle: HomeBundle? { medium == "manga" ? manga : anime }

    func cancelAccountWork() {
        library.cancelProgressWork()
        refreshTask?.cancel()
        refreshTask = nil
        otherMediumRefreshTask?.cancel()
        otherMediumRefreshTask = nil
        refreshDeferrals = 0
        refreshDeferred = false
        eventPageToken = nil
        pendingPageToken = nil
        activePageToken = nil
        loadingPending = false
        loadingEvents = false
        loadingMore = false
    }

    func removeDeletedAccountData(userId: String) async throws {
        defer { UserDefaults.standard.removeObject(forKey: "kuro.home.medium.\(userId.lowercased())") }
        // Cache purge must run even when the SQLite purge reports a storage failure.
        var failure: (any Error)?
        do { try await library.removeDeletedAccountData(accountId: userId) } catch { failure = error }
        do { try await personalSnapshots.remove(accountId: userId) } catch { if failure == nil { failure = error } }
        if let failure { throw failure }
    }

    func clearPrivateState() {
        loadGeneration += 1
        permissionGeneration += 1
        anime = nil
        manga = nil
        staleMedia.removeAll()
        snapshotAccount = nil
        cachedSnapshotDates = [:]
        loadState = .idle
        failureIsOffline = false
        statusMessage = nil
        lastAdvancedKey = nil
        lastAdvancedLifecycle = nil
        lastObservedClubDisclosureVersion = nil
        medium = "anime"
        mediumSelectionGeneration = 0
    }

    func isStale(medium target: String) -> Bool { staleMedia.contains(target) }

    var hasCachedFoundationMetadata: Bool {
        guard snapshotAccount == accountSession.current, !cachedSnapshotDates.isEmpty else { return false }
        for requested in cachedSnapshotDates.keys {
            let kind: MediaKind = requested == "manga" ? .manga : .anime
            let cards = (requested == "manga" ? manga : anime)?.active ?? []
            for card in cards {
                guard let row = library.entry(for: MediaKey(kind: kind, id: card.mediaId)), row.revision != nil,
                      row.lifecycleId == UUID(uuidString: card.lifecycleId) else { return false }
            }
        }
        return true
    }
    var isUsingCachedSnapshot: Bool { cachedSnapshotDates[medium] != nil }

    private func cacheMatchesKnownLibrary(_ cached: HomeBundle) -> Bool {
        let kind: MediaKind = cached.medium == "manga" ? .manga : .anime
        return cached.active.allSatisfy { card in
            switch library.entry(for: LibraryKnowledgeQuery(MediaKey(kind: kind, id: card.mediaId))) {
            case .unknown: return true // A partial snapshot cannot establish absence.
            case .untracked: return false
            case .tracked(let row):
                return row.lifecycleId == UUID(uuidString: card.lifecycleId)
                    && (row.status == .current || row.status == .planning)
            }
        }
    }

    /// A complete Library refresh can invalidate a snapshot restored before it finished.
    private func discardObsoleteCachedBundles() {
        for requested in Array(cachedSnapshotDates.keys) {
            guard let cached = requested == "manga" ? manga : anime,
                  !cacheMatchesKnownLibrary(cached) else { continue }
            if requested == "manga" { manga = nil } else { anime = nil }
            cachedSnapshotDates[requested] = nil
        }
    }

    enum SnapshotSelectionPolicy { case restorePreference, preserveSelection }

    /// Only authenticated/restored account identity selects a file. Club bodies remain unavailable
    /// until fetched through current authorization; cached tracking stays partial Library knowledge.
    @discardableResult
    func restorePersonalSnapshot(for account: AccountContext, selection: SnapshotSelectionPolicy = .restorePreference) async -> Bool {
        guard accountSession.isCurrent(account) else { return false }
        let request = loadGeneration, selectedAt = mediumSelectionGeneration
        let mayRestoreSelection = selection == .restorePreference && selectedAt == 0
        if mayRestoreSelection { restoreMedium() }
        for requested in ["anime", "manga"] {
            guard let snapshot = await personalSnapshots.read(accountId: account.userId, medium: requested) else { continue }
            guard accountSession.isCurrent(account), request == loadGeneration else { return false }
            let prior = requested == "manga" ? manga : anime
            guard prior == nil || snapshot.revision > (prior?.homeRevision ?? -1) else { continue }
            let restored = snapshot.bundle
            guard cacheMatchesKnownLibrary(restored) else { continue }
            if requested == "manga" { manga = restored } else { anime = restored }
            let kind: MediaKind = requested == "manga" ? .manga : .anime
            library.restoreCachedProgressBaselines(snapshot.tracking.map { $0.entry(medium: kind) }, account: account)
            snapshotAccount = account
            cachedSnapshotDates[requested] = snapshot.savedAt
        }
        guard accountSession.isCurrent(account), request == loadGeneration else { return false }
        discardObsoleteCachedBundles()
        await restorePendingProjection()
        guard accountSession.isCurrent(account), request == loadGeneration else { return false }
        if mayRestoreSelection, selectedAt == mediumSelectionGeneration {
            if bundle == nil, anime != nil { medium = "anime" }
            if bundle == nil, manga != nil { medium = "manga" }
        }
        if bundle != nil, hasCachedFoundationMetadata {
            loadState = .loaded
            statusMessage = HomeCopy.showingSaved
        }
        return hasCachedFoundationMetadata
    }

    /// Persists only an accepted server bundle and confirmed rows, never fixture seeding or pending
    /// optimistic values. Cache failure does not weaken the Library disk commitment.
    func persistPersonalSnapshot(_ accepted: HomeBundle, for account: AccountContext) async {
        guard accountSession.isCurrent(account) else { return }
        let kind: MediaKind = accepted.medium == "manga" ? .manga : .anime
        var baselines: [MediaKey: LibraryEntry] = [:]
        for card in accepted.active.prefix(12) {
            let key = MediaKey(kind: kind, id: card.mediaId)
            baselines[key] = library.progressBaseline(for: key)
        }
        guard let snapshot = HomePersonalSnapshot(accountId: account.userId, bundle: accepted, baselines: baselines) else { return }
        do { try await personalSnapshots.write(snapshot) } catch {
            #if DEBUG
            print("[Home] personal snapshot unavailable: \(error)")
            #endif
        }
    }

    /// Fixed-bundle seed for composition screenshots. Does not hit the network.
    func seedForVisualQA(anime: HomeBundle?, manga: HomeBundle?, medium: String = "anime") {
        self.anime = anime
        self.manga = manga
        if medium == "anime" || medium == "manga" {
            self.medium = medium
        }
        loadState = .loaded
        statusMessage = nil
    }

    func selectMedium(_ next: String) {
        guard next == "anime" || next == "manga", next != medium else { return }
        mediumSelectionGeneration += 1
        medium = next
        if let userId = accountSession.current?.userId.lowercased() {
            UserDefaults.standard.set(next, forKey: "kuro.home.medium.\(userId)")
        }
        if bundle == nil || staleMedia.contains(next) { Task { await load() } }
    }

    func restoreMedium() {
        guard let userId = accountSession.current?.userId.lowercased() else { return }
        let stored = UserDefaults.standard.string(forKey: "kuro.home.medium.\(userId)")
        if stored == "manga" || stored == "anime" { medium = stored ?? "anime" }
    }

    func load(silent: Bool = false) async {
        guard let account = accountSession.current else {
            loadState = .failed(KuroLocale.text("Sign in to see your Home.", "Melde dich an, um dein Home zu sehen."))
            return
        }
        if bundle == nil { _ = await restorePersonalSnapshot(for: account, selection: .preserveSelection) }
        await restorePendingProjection()
        guard accountSession.isCurrent(account) else { return }
        discardObsoleteCachedBundles()
        let requested = medium
        let generation = account.generation
        loadGeneration += 1
        let request = loadGeneration
        let permissions = permissionGeneration
        if !silent || self.bundle == nil {
            loadState = .loading
        }
        #if canImport(Supabase)
        guard let client else {
            failureIsOffline = false
            if self.bundle == nil {
                loadState = .failed(HomeCopy.couldNotLoad)
            }
            return
        }
        do {
            let bundle: HomeBundle = try await accountSession.withCredentialLease(for: account) {
                try await client.rpc("home_bundle_v1", params: RPCHomeBundleParams(
                    p_medium: requested,
                    p_window_days: 7,
                    p_active_limit: 12,
                    p_event_limit: 20,
                    p_cursor: nil
                ))
                .execute()
                .value
            }
            guard accountSession.current?.generation == generation, medium == requested,
                  request == loadGeneration, permissions == permissionGeneration else { return }
            let prior=requested == "manga" ? manga : anime
            if bundle.homeRevision >= (prior?.homeRevision ?? 0) {
                if requested == "manga" { manga = bundle } else { anime = bundle }
            }
            loadState = .loaded
            failureIsOffline = false
            staleMedia.remove(requested)
            cachedSnapshotDates[requested] = nil
            statusMessage = nil
            if let version = bundle.clubDisclosureVersion {
                if let prev = lastObservedClubDisclosureVersion, version != prev {
                    clubDisclosureObserver?(version, bundle.unreadClubActivityCount)
                } else if lastObservedClubDisclosureVersion == nil {
                    clubDisclosureObserver?(version, bundle.unreadClubActivityCount)
                }
                lastObservedClubDisclosureVersion = version
            } else if let unread = bundle.unreadClubActivityCount {
                clubDisclosureObserver?(nil, unread)
            }
            await persistPersonalSnapshot(bundle, for: account)
        } catch {
            guard accountSession.current?.generation == generation, medium == requested,
                  request == loadGeneration, permissions == permissionGeneration else { return }
            failureIsOffline = HomeCopy.isOffline(error)
            if self.bundle != nil {
                loadState = .loaded
                statusMessage = isUsingCachedSnapshot
                    ? (failureIsOffline ? HomeCopy.offlineShowingSaved : HomeCopy.showingSaved)
                    : nil
            } else { loadState = .failed(failureIsOffline ? HomeCopy.offline : HomeCopy.couldNotLoad) }
            #if DEBUG
            print("[Home] bundle failed: \(error.localizedDescription)")
            #endif
        }
        #else
        if isUsingCachedSnapshot {
            loadState = .loaded
            statusMessage = HomeCopy.showingSaved
        } else { loadState = .failed(HomeCopy.couldNotLoad) }
        #endif
    }

    /// Import is ready only after BOTH medium projections meet their committed revision floor.
    /// This prewarms empty/unmounted Home without changing the user's persistent medium.
    func prepareImportHome(revisions:[String:Int64],for account:AccountContext) async throws {
        guard accountSession.isCurrent(account) else { throw CancellationError() }
        guard !revisions.isEmpty else { return }
        guard revisions.allSatisfy({ ["anime","manga"].contains($0.key) && $0.value >= 0 }) else {
            throw LibraryError.invalidValue(field: "Home revision")
        }
        let permissions=permissionGeneration
        #if canImport(Supabase)
        guard let client else { throw MissingSupabaseConfiguration() }
        for requested in ["anime","manga"] where revisions[requested] != nil {
            var adopted=false
            for attempt in 0..<3 {
                try Task.checkCancellation()
                guard accountSession.isCurrent(account),permissions==permissionGeneration else { throw CancellationError() }
                let loaded:HomeBundle = try await accountSession.withCredentialLease(for:account) {
                    try await client.rpc("home_bundle_v1",params:RPCHomeBundleParams(p_medium:requested,p_window_days:7,
                        p_active_limit:12,p_event_limit:20,p_cursor:nil)).execute().value
                }
                guard accountSession.isCurrent(account),permissions==permissionGeneration else { throw CancellationError() }
                if loaded.homeRevision >= (revisions[requested] ?? 0) {
                    let prior=requested == "manga" ? manga : anime
                    if loaded.homeRevision >= (prior?.homeRevision ?? 0) {
                        if requested == "manga" { manga=loaded } else { anime=loaded }
                    }
                    staleMedia.remove(requested)
                    cachedSnapshotDates[requested] = nil
                    await persistPersonalSnapshot(loaded, for: account)
                    adopted=true; break
                }
                if attempt<2 { try await Task.sleep(nanoseconds:UInt64(attempt+1)*250_000_000) }
            }
            guard adopted else { throw NSError(domain:"KuroImport",code:5,userInfo:[NSLocalizedDescriptionKey:KuroLocale.text("Your list is saved. Home is still catching up; try again to finish.", "Deine Liste ist gespeichert. Home holt noch auf; versuch es gleich noch einmal.")]) }
        }
        loadState = .loaded
        await restorePendingProjection()
        #else
        throw CancellationError()
        #endif
    }

    func loadMoreEvents() async {
        #if canImport(Supabase)
        guard !loadingEvents,let account=accountSession.current,let cursor=bundle?.eventsCursor else { return }
        let requested=medium,permissions=permissionGeneration,generation=loadGeneration
        let token=UUID(); eventPageToken=token
        loadingEvents=true
        defer { if eventPageToken==token { loadingEvents=false; eventPageToken=nil } }
        do {
            guard let client else { throw MissingSupabaseConfiguration() }
            let page:HomeEventPage=try await accountSession.withCredentialLease(for:account) {
                try await client.rpc("home_events_page_v1",params:RPCHomeEventPage(p_medium:requested,p_window_days:7,p_cursor:cursor)).execute().value
            }
            guard accountSession.isCurrent(account),medium==requested,permissions==permissionGeneration,
                  generation==loadGeneration,eventPageToken==token,var current=bundle,current.eventsCursor==cursor else { return }
            current.upcoming += page.items.filter { item in !current.upcoming.contains(where:{$0.id==item.id}) }
            current.upcomingTotal=page.total; current.eventsCursor=page.nextCursor
            if requested=="manga" { manga=current } else { anime=current }
        } catch {
            if accountSession.isCurrent(account),medium==requested,permissions==permissionGeneration,generation==loadGeneration,eventPageToken==token {
                statusMessage=KuroLocale.text("Couldn't load more dates. Try again.", "Weitere Termine konnten nicht geladen werden. Versuch es noch einmal.")
            }
        }
        #endif
    }

    func loadMorePending() async {
        #if canImport(Supabase)
        guard !loadingPending, let account = accountSession.current, let cursor = bundle?.pendingCursor else { return }
        let requested = medium, permissions = permissionGeneration, generation = loadGeneration
        let token = UUID(); pendingPageToken = token
        loadingPending = true
        defer { if pendingPageToken == token { loadingPending = false; pendingPageToken = nil } }
        do {
            guard let client else { throw MissingSupabaseConfiguration() }
            let page: HomeEventPage = try await accountSession.withCredentialLease(for: account) {
                try await client.rpc("home_pending_page_v1", params: RPCHomePendingPage(p_medium: requested, p_cursor: cursor)).execute().value
            }
            guard accountSession.isCurrent(account), medium == requested, permissions == permissionGeneration,
                  generation == loadGeneration, pendingPageToken == token, var current = bundle, current.pendingCursor == cursor else { return }
            current.pending += page.items.filter { item in !current.pending.contains(where: { $0.id == item.id }) }
            current.pendingTotal = page.total; current.pendingCursor = page.nextCursor
            if requested == "manga" { manga = current } else { anime = current }
        } catch {
            if accountSession.isCurrent(account), medium == requested, permissions == permissionGeneration,
               generation == loadGeneration, pendingPageToken == token {
                statusMessage = KuroLocale.text("Couldn't load more announcements. Try again.", "Weitere Ankündigungen konnten nicht geladen werden. Versuch es noch einmal.")
            }
        }
        #endif
    }

    func loadMore() async {
        guard !loadingMore else { return }
        guard let cursor = bundle?.nextCursor, !cursor.isEmpty else { return }
        guard let account = accountSession.current else { return }
        let requested = medium
        let generation = account.generation
        #if canImport(Supabase)
        guard let client else { return }
        loadingMore = true
        let token = UUID(); activePageToken = token
        let request = loadGeneration
        let permissions = permissionGeneration
        defer { if activePageToken == token { loadingMore = false; activePageToken = nil } }
        do {
            let page: HomeBundle = try await accountSession.withCredentialLease(for: account) {
                try await client.rpc("home_bundle_v1", params: RPCHomeBundleParams(
                    p_medium: requested,
                    p_window_days: 7,
                    p_active_limit: 12,
                    p_event_limit: 20,
                    p_cursor: cursor
                ))
                .execute()
                .value
            }
            guard accountSession.current?.generation == generation, medium == requested,
                  request == loadGeneration, permissions == permissionGeneration, activePageToken == token,
                  var current = bundle, current.nextCursor == cursor else { return }
            current = current.appendingActive(page.active, cursor: page.nextCursor)
            if requested == "manga" { manga = current } else { anime = current }
        } catch {
            guard accountSession.isCurrent(account), request == loadGeneration,
                  permissions == permissionGeneration, medium == requested else { return }
            statusMessage = KuroLocale.text("Couldn't load more titles. Try again.", "Weitere Titel konnten nicht geladen werden. Versuch es noch einmal.")
        }
        #endif
    }

    /// Every surface reads the Library owner's durable projection.
    func pendingPosition(medium: String, mediaId: Int) -> Int? {
        library.pendingProgress(for: progressKey(medium: medium, mediaId: mediaId))?.position
    }

    func displayedProgress(medium: String, mediaId: Int, server: Int, lifecycleId: UUID? = nil) -> Int {
        library.displayedProgress(for: progressKey(medium: medium, mediaId: mediaId), server: server, lifecycleId: lifecycleId)
    }

    func displayedProgressLabel(medium: String, mediaId: Int, serverLabel: String?, lifecycleId: UUID? = nil, serverRevision: Int64? = nil) -> String? {
        library.displayedProgressLabel(for: progressKey(medium: medium, mediaId: mediaId), serverLabel: serverLabel, lifecycleId: lifecycleId, serverRevision: serverRevision)
    }

    func displayedUnitId(medium: String, mediaId: Int, serverUnitId: String?, lifecycleId: UUID? = nil, serverRevision: Int64? = nil) -> String? {
        library.displayedUnitId(for: progressKey(medium: medium, mediaId: mediaId),
            serverUnitId: serverUnitId.flatMap(UUID.init(uuidString:)), lifecycleId: lifecycleId, serverRevision: serverRevision)?.uuidString
    }

    func displayedProgress(for card: HomeCard) -> Int {
        displayedProgress(medium: medium, mediaId: card.mediaId, server: card.progress, lifecycleId: UUID(uuidString: card.lifecycleId))
    }

    func advance(_ card: HomeCard) async {
        await advance(medium: medium, mediaId: card.mediaId, lifecycleId: card.lifecycleId,
            baseRevision: card.serverRevision, serverProgress: card.progress,
            episodeCap: medium == "manga" ? card.chapters : card.episodes, serverLabel: card.progressLabel, serverUnitId: card.unitId)
    }

    func advance(medium: String, mediaId: Int, lifecycleId: String, baseRevision: Int64,
                 serverProgress: Int, episodeCap: Int? = nil, serverLabel: String? = nil, serverUnitId: String? = nil) async {
        guard let account = accountSession.current, let lifecycle = UUID(uuidString: lifecycleId) else { return }
        let current = displayedProgress(medium: medium, mediaId: mediaId, server: serverProgress, lifecycleId: lifecycle)
        if displayedUnitId(medium: medium, mediaId: mediaId, serverUnitId: serverUnitId, lifecycleId: lifecycle, serverRevision: baseRevision) != nil {
            statusMessage = HomeCopy.chooseNextUnit(medium: medium)
            return
        }
        if let label = displayedProgressLabel(medium: medium, mediaId: mediaId, serverLabel: serverLabel, lifecycleId: lifecycle, serverRevision: baseRevision), Int(label) != current {
            statusMessage = HomeCopy.chooseNextUnit(medium: medium)
            return
        }
        if let episodeCap, current >= episodeCap { statusMessage = KuroLocale.text("You're caught up.", "Du bist auf dem neuesten Stand."); return }
        guard library.progressAvailable else { statusMessage = storageUnavailable ?? HomeCopy.progressNotSaved; return }
        do {
            _ = try await library.storeProgress(ProgressIntent(accountId: account.userId.lowercased(), medium: medium,
                mediaId: mediaId, lifecycleId: lifecycle, baseRevision: baseRevision,
                position: current, priorPosition: current), advancing: true, cap: episodeCap)
            guard accountSession.isCurrent(account) else { return }
            lastAdvancedKey = progressKey(medium: medium, mediaId: mediaId)
            lastAdvancedLifecycle = lifecycle
            statusMessage = nil
            #if canImport(UIKit)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
        } catch { if accountSession.isCurrent(account) { statusMessage = HomeCopy.progressNotSaved } }
    }

    func setPosition(medium: String, mediaId: Int, user: SeriesDetailBundle.UserState, position: Int,
                     unitId: String? = nil, label: String? = nil) async {
        guard let account = accountSession.current, let lifecycle = UUID(uuidString: user.lifecycleId), position >= 0 else { return }
        do {
            _ = try await library.storeProgress(ProgressIntent(accountId: account.userId.lowercased(), medium: medium,
                mediaId: mediaId, lifecycleId: lifecycle, unitId: unitId.flatMap(UUID.init(uuidString:)),
                baseRevision: user.serverRevision, position: position, positionLabel: label,
                priorPosition: displayedProgress(medium: medium, mediaId: mediaId, server: user.progress, lifecycleId: lifecycle)))
            if accountSession.isCurrent(account) { statusMessage = nil }
        } catch { if accountSession.isCurrent(account) { statusMessage = HomeCopy.progressNotSaved } }
    }

    func undo(_ card: HomeCard) async {
        guard let account = accountSession.current, let lifecycle = UUID(uuidString: card.lifecycleId) else { return }
        guard lastAdvancedKey == progressKey(medium: medium,mediaId: card.mediaId),lastAdvancedLifecycle == lifecycle else { return }
        do {
            try await library.undoProgress(for: progressKey(medium: medium, mediaId: card.mediaId), lifecycleId: lifecycle)
            if accountSession.isCurrent(account) { statusMessage = nil }
        } catch {
            if accountSession.isCurrent(account) {
                statusMessage = (error as? LibraryError).map(HomeCopy.libraryError) ?? HomeCopy.progressNotSaved
            }
        }
    }

    func keepServerProgress(expected: LibraryProgressConflict? = nil) async { await resolveProgressConflict(reapply: false, expected: expected) }
    func reapplyLocalProgress(expected: LibraryProgressConflict? = nil) async { await resolveProgressConflict(reapply: true, expected: expected) }
    private func resolveProgressConflict(reapply: Bool, expected: LibraryProgressConflict?) async {
        guard let account = accountSession.current else { return }
        do {
            try await library.resolveProgressConflict(reapply: reapply, expected: expected)
            if accountSession.isCurrent(account) { statusMessage = nil }
        } catch { if accountSession.isCurrent(account) { statusMessage = HomeCopy.progressNotSaved } }
    }

    private func progressKey(medium: String, mediaId: Int) -> MediaKey {
        MediaKey(kind: medium == "manga" ? .manga : .anime, id: mediaId)
    }

    /// Membership changes invalidate cached bodies immediately, including requests in flight.
    func invalidateClubContent() {
        permissionGeneration += 1
        anime = anime?.withoutClubContent()
        manga = manga?.withoutClubContent()
    }

    func libraryDidChange(_ change: LibraryChange) {
        guard accountSession.isCurrent(change.account) else { return }
        guard !change.isProgressOnly else { return }
        let changedMedium = change.key.kind == .manga ? "manga" : "anime"
        applyLocalLibraryChange(change, medium: changedMedium)
        staleMedia.insert(changedMedium)
        // Progress receipts patch locally. Add/remove/status changes need a fresh bounded bundle
        // for whichever medium changed so switching Anime <-> Manga never shows stale shelves.
        if changedMedium == medium {
            requestLibraryRefresh()
        } else {
            requestBackgroundMediumRefresh(changedMedium)
        }
    }

    private func applyLocalLibraryChange(_ change: LibraryChange, medium target: String) {
        let currentBundle = target == "manga" ? manga : anime
        let seed = change.current != nil ? cardSeedLookup?(change.key) : nil
        guard let patched = currentBundle?.applyingLibraryChange(
            mediaId: change.key.id,
            status: change.current?.status,
            progress: change.current?.progress,
            seed: seed
        ) else { return }
        if target == "manga" { manga = patched } else { anime = patched }
    }

    func beginLibraryBatch() { refreshDeferrals += 1 }
    func endLibraryBatch() {
        refreshDeferrals = max(0,refreshDeferrals-1)
        if refreshDeferrals == 0,refreshDeferred {
            refreshDeferred=false
            if staleMedia.contains(medium) { requestLibraryRefresh() }
            let other = medium == "manga" ? "anime" : "manga"
            if staleMedia.contains(other) { requestBackgroundMediumRefresh(other) }
        }
    }
    private func requestLibraryRefresh() {
        if refreshDeferrals > 0 { refreshDeferred=true; return }
        refreshTask?.cancel()
        let account=accountSession.current
        refreshTask=Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            guard let self,!Task.isCancelled,self.accountSession.isCurrent(account) else { return }
            await self.load(silent: true)
        }
    }

    private func requestBackgroundMediumRefresh(_ target: String) {
        if refreshDeferrals > 0 { refreshDeferred = true; return }
        // Only refresh the non-selected medium in the background when it already has a loaded bundle;
        // an unloaded medium stays marked in `staleMedia` and fetches on first selection.
        guard (target == "manga" ? manga : anime) != nil else { return }
        otherMediumRefreshTask?.cancel()
        let account = accountSession.current
        otherMediumRefreshTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self, !Task.isCancelled, self.accountSession.isCurrent(account) else { return }
            await self.refreshOtherMedium(target, for: account)
        }
    }

    private func refreshOtherMedium(_ requested: String, for account: AccountContext?) async {
        guard let account, accountSession.isCurrent(account) else { return }
        let generation = account.generation
        let permissions = permissionGeneration
        #if canImport(Supabase)
        guard let client else { return }
        do {
            let loaded: HomeBundle = try await accountSession.withCredentialLease(for: account) {
                try await client.rpc("home_bundle_v1", params: RPCHomeBundleParams(
                    p_medium: requested,
                    p_window_days: 7,
                    p_active_limit: 12,
                    p_event_limit: 20,
                    p_cursor: nil
                ))
                .execute()
                .value
            }
            guard accountSession.current?.generation == generation,
                  permissions == permissionGeneration else { return }
            let prior = requested == "manga" ? manga : anime
            if loaded.homeRevision >= (prior?.homeRevision ?? 0) {
                if requested == "manga" { manga = loaded } else { anime = loaded }
            }
            staleMedia.remove(requested)
            cachedSnapshotDates[requested] = nil
            await persistPersonalSnapshot(loaded, for: account)
        } catch {
            // Keep `requested` in `staleMedia` so switching to it retries cleanly.
            #if DEBUG
            print("[Home] background \(requested) refresh failed: \(error.localizedDescription)")
            #endif
        }
        #endif
    }

    func restorePendingProjection() async {
        guard let account = accountSession.current else { return }
        do { try await library.restoreProgress() }
        catch { if accountSession.isCurrent(account) { statusMessage = KuroLocale.text("Saved progress couldn't be read.", "Gespeicherter Fortschritt konnte nicht gelesen werden.") } }
    }

    func drain() async { await library.drainProgress() }

    private func configureProgress(storage: ProgressOutbox, sender: (any HomeProgressSending)?, acceptsWrites: @escaping @MainActor @Sendable () -> Bool = { true }) {
        let session = accountSession
        library.configureProgress(outbox: storage, acceptsWrites: acceptsWrites) { intents, account in
            guard let sender else { throw MissingSupabaseConfiguration() }
            // The drain marks intents without a lifecycle/revision invalid before sending. Never invent
            // either value: a skipped intent gets no receipt and takes the drain's unresolved path.
            let mutations = intents.compactMap { item -> RPCProgressMutationsParams.Mutation? in
                guard let lifecycleId = item.lifecycleId, let baseRevision = item.baseRevision else { return nil }
                return RPCProgressMutationsParams.Mutation(mutation_id: item.mutationId.uuidString, medium: item.medium,
                    media_id: item.mediaId, lifecycle_id: lifecycleId.uuidString, base_revision: baseRevision,
                    position: item.writesPosition ? item.position : nil, position_label: item.writesPosition ? item.positionLabel : nil,
                    unit_id: item.writesPosition ? item.unitId?.uuidString : nil,
                    status: item.status.map { value in
                        switch value.lowercased() {
                        case "current", "watching", "reading", "repeating": return item.medium == "manga" ? "READING" : "WATCHING"
                        default: return value.uppercased()
                        }
                    })
            }
            guard !mutations.isEmpty else { return [] }
            let result = try await session.withCredentialLease(for: account) { try await sender.apply(mutations) }
            return result.items.compactMap { item in
                guard let id = UUID(uuidString: item.mutationId) else { return nil }
                return LibraryProgressReceipt(mutationId: id, outcome: item.outcome, position: item.position, revision: item.serverRevision)
            }
        }
    }

    private static func makeOutbox() -> ProgressOutbox? {
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let directory = base.appendingPathComponent("Kuro", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:directory.path)
            #endif
            let url = directory.appendingPathComponent("progress-outbox.sqlite")
            return try ProgressOutbox(path: url.path)
        } catch {
            return nil
        }
    }
}

#if canImport(Supabase)
@MainActor
private struct SupabaseHomeProgressSender: HomeProgressSending {
    let client: SupabaseClient
    func apply(_ mutations: [RPCProgressMutationsParams.Mutation]) async throws -> ProgressMutationResult {
        try await client.rpc("apply_progress_mutations_v1",params: RPCProgressMutationsParams(p_mutations: mutations)).execute().value
    }
}
#endif

/// Home's EN/DE status copy (rulebook §9/§10: short, plain, true; no internal words).
enum HomeCopy {
    static var couldNotLoad: String {
        KuroLocale.text("Couldn't load your Home.", "Dein Home konnte nicht geladen werden.")
    }
    static var offline: String {
        KuroLocale.text("Offline. Connect to load your Home.", "Offline. Verbinde dich, um dein Home zu laden.")
    }
    static var showingSaved: String {
        KuroLocale.text("Showing what you saw last.", "Du siehst den letzten Stand.")
    }
    static var offlineShowingSaved: String {
        KuroLocale.text("Offline. Showing what you saw last.", "Offline. Du siehst den letzten Stand.")
    }
    static var progressNotSaved: String {
        KuroLocale.text("Progress couldn't be saved on this device.", "Fortschritt konnte auf diesem Gerät nicht gespeichert werden.")
    }
    static func chooseNextUnit(medium: String) -> String {
        medium == "manga"
            ? KuroLocale.text("Choose the next chapter on its page.", "Wähle das nächste Kapitel auf der Seite des Titels.")
            : KuroLocale.text("Choose the next episode on its page.", "Wähle die nächste Folge auf der Seite des Titels.")
    }

    /// The raw Library progress message the Undo control keys on (`KuroLibrary/LibraryProgress.swift`).
    static let librarySavedOnDevice = "Saved on this device"

    /// Library's own progress messages arrive in English (`KuroLibrary` has no locale); this is
    /// their display text. Compare against the raw value, never against this result.
    static func display(_ raw: String) -> String {
        switch raw {
        case HomeCopy.librarySavedOnDevice:
            return KuroLocale.text("Saved on this device.", "Auf diesem Gerät gespeichert.")
        case "That progress needs another look.":
            return KuroLocale.text("That progress needs another look.", "Dieser Fortschritt braucht einen zweiten Blick.")
        default:
            // Home's own status lines are already EN/DE and pass through unchanged. Library's state
            // message is only ever one of the two cases above (`KuroLibrary/LibraryProgress.swift`).
            return raw
        }
    }

    /// The message a Library `retryable`/`unavailable` error carries, as EN/DE copy. Wording Home does
    /// not know (for example the internal "Incomplete progress receipts") never reaches the reader.
    static func libraryMessage(_ raw: String) -> String {
        switch raw {
        case "That save is already on its way.":
            return KuroLocale.text("That save is already on its way.", "Diese Speicherung ist schon unterwegs.")
        case "Progress sync is paused.":
            return KuroLocale.text("Progress sync is paused.", "Der Fortschrittsabgleich ist pausiert.")
        case "This title is being changed by an import. Try again after Apply or Undo finishes.":
            return KuroLocale.text("An import is changing this title. Try again when it's done.",
                                   "Ein Import ändert diesen Titel gerade. Versuch es noch einmal, wenn er fertig ist.")
        default:
            return HomeCopy.progressNotSaved
        }
    }

    /// A Library error as Home's EN/DE status line (Library's own text is English and partly internal).
    static func libraryError(_ error: LibraryError) -> String {
        switch error {
        case .notAuthenticated:
            return KuroLocale.text("You're signed out. Sign in and try again.", "Du bist abgemeldet. Melde dich an und versuch es noch einmal.")
        case .notFound:
            return KuroLocale.text("This title is no longer in your list.", "Dieser Titel ist nicht mehr in deiner Liste.")
        case .conflict:
            return KuroLocale.text("This changed on another device. Try again.", "Das wurde auf einem anderen Gerät geändert. Versuch es noch einmal.")
        case .invalidValue:
            return HomeCopy.progressNotSaved
        case .retryable(let message), .unavailable(let message):
            return libraryMessage(message)
        }
    }

    /// A lost or absent connection (not a server or decoding failure).
    static func isOffline(_ error: any Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
             .cannotConnectToHost, .cannotFindHost:
            return true
        default:
            return false
        }
    }
}

