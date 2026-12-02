@preconcurrency import CoreSpotlight
import Foundation
import KuroCore
import KuroLibrary
import Observation
import UniformTypeIdentifiers

/// Value record describing one Spotlight-indexed title before `CSSearchableItem` creation.
nonisolated struct SpotlightRecord: Equatable, Sendable {
    let uniqueIdentifier: String
    let domainIdentifier: String
    let title: String
    let contentDescription: String?
    let keywords: [String]
    let contentURL: URL?
}

/// Injectable CoreSpotlight transport so tests never touch the system Spotlight index.
nonisolated protocol SpotlightIndexWriting: Sendable {
    func index(_ records: [SpotlightRecord]) async
    func deleteDomain(_ domainIdentifier: String) async
}

nonisolated struct LiveSpotlightIndexWriter: SpotlightIndexWriting {
    func index(_ records: [SpotlightRecord]) async {
        guard !records.isEmpty else { return }
        let items = records.map { record -> CSSearchableItem in
            let attrs = CSSearchableItemAttributeSet(contentType: .content)
            attrs.title = record.title
            attrs.contentDescription = record.contentDescription
            attrs.keywords = record.keywords
            attrs.contentURL = record.contentURL
            return CSSearchableItem(
                uniqueIdentifier: record.uniqueIdentifier,
                domainIdentifier: record.domainIdentifier,
                attributeSet: attrs
            )
        }
        try? await CSSearchableIndex.default().indexSearchableItems(items)
    }

    func deleteDomain(_ domainIdentifier: String) async {
        try? await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainIdentifier])
    }
}

nonisolated struct NoOpSpotlightIndexWriter: SpotlightIndexWriting {
    func index(_ records: [SpotlightRecord]) async {}
    func deleteDomain(_ domainIdentifier: String) async {}
}

/// Account-scoped CoreSpotlight indexer for tracked library titles.
/// Wipes the `com.kuro.library` Spotlight domain cleanly on sign-out and account switch.
@MainActor
@Observable
final class KuroSpotlightIndexer: AccountScopedState {
    nonisolated static let domainIdentifier = "com.kuro.library"
    nonisolated static let maxIndexedItems = 100

    struct TitleMetadata: Sendable {
        let title: String
        let subtitle: String?
        let genres: [String]
    }

    private let accountSession: AccountSessionCoordinator
    private let writer: any SpotlightIndexWriting
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var lastDigest: String?

    init(
        accountSession: AccountSessionCoordinator,
        writer: any SpotlightIndexWriting = LiveSpotlightIndexWriter()
    ) {
        self.accountSession = accountSession
        self.writer = writer
    }

    // MARK: - Pure Builders & Deep-Link Parsing

    nonisolated static func makeRecords(
        entries: [LibraryEntry],
        titlesByKey: [MediaKey: TitleMetadata],
        limit: Int = maxIndexedItems
    ) -> [SpotlightRecord] {
        guard limit > 0 else { return [] }
        let sorted = entries.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            if lhs.key.kind != rhs.key.kind { return lhs.key.kind.rawValue < rhs.key.kind.rawValue }
            return lhs.key.id < rhs.key.id
        }
        var records: [SpotlightRecord] = []
        for entry in sorted {
            guard let meta = titlesByKey[entry.key] else { continue }
            let cleanTitle = meta.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else { continue }
            let urlString = "kuro://\(entry.key.kind.rawValue)/\(entry.key.id)"
            let subtitle = meta.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            let keywords = [entry.key.kind.rawValue, entry.status.rawValue] + meta.genres
            records.append(
                SpotlightRecord(
                    uniqueIdentifier: urlString,
                    domainIdentifier: Self.domainIdentifier,
                    title: cleanTitle,
                    contentDescription: (subtitle?.isEmpty == false ? subtitle : nil),
                    keywords: keywords,
                    contentURL: URL(string: urlString)
                )
            )
            if records.count >= limit { break }
        }
        return records
    }

    nonisolated static func deepLink(fromSpotlightIdentifier identifier: String?) -> DeepLink? {
        guard let identifier,
              let url = URL(string: identifier),
              url.scheme?.lowercased() == "kuro",
              let link = DeepLink.from(url: url) else { return nil }
        switch link {
        case .anime, .manga:
            return link
        default:
            return nil
        }
    }

    // MARK: - Account-Scoped Indexing

    #if canImport(Supabase)
    func syncFromCurrentGraph(
        library: LibraryStore,
        collection: CollectionStore,
        home: HomeStore,
        catalog: CatalogStore
    ) {
        guard let account = accountSession.current,
              library.loadState == .loaded else { return }

        func recordMetadata(title: String, year: String?, genres: [String]?) -> TitleMetadata {
            let trimmedYear = year?.trimmingCharacters(in: .whitespacesAndNewlines)
            let subtitle = (trimmedYear?.isEmpty == false && trimmedYear != "TBA") ? trimmedYear : nil
            return TitleMetadata(title: title, subtitle: subtitle, genres: genres ?? [])
        }

        var titlesByKey: [MediaKey: TitleMetadata] = [:]
        for media in collection.collectionFeedItems {
            titlesByKey[media.libraryKey] = recordMetadata(title: media.title, year: media.year, genres: media.genres)
        }
        for group in collection.listPreview.values {
            for media in group where titlesByKey[media.libraryKey] == nil {
                titlesByKey[media.libraryKey] = recordMetadata(title: media.title, year: media.year, genres: media.genres)
            }
        }
        for card in home.anime?.active ?? [] {
            let key = MediaKey(kind: .anime, id: card.mediaId)
            if titlesByKey[key] == nil {
                titlesByKey[key] = recordMetadata(title: card.title, year: nil, genres: nil)
            }
        }
        for card in home.manga?.active ?? [] {
            let key = MediaKey(kind: .manga, id: card.mediaId)
            if titlesByKey[key] == nil {
                titlesByKey[key] = recordMetadata(title: card.title, year: nil, genres: nil)
            }
        }
        for (id, anime) in catalog.animeDetailCache where titlesByKey[MediaKey(kind: .anime, id: id)] == nil {
            titlesByKey[MediaKey(kind: .anime, id: id)] = recordMetadata(
                title: anime.displayTitle,
                year: anime.year,
                genres: anime.genreList
            )
        }
        for (id, manga) in catalog.mangaDetailCache where titlesByKey[MediaKey(kind: .manga, id: id)] == nil {
            titlesByKey[MediaKey(kind: .manga, id: id)] = recordMetadata(
                title: manga.displayTitle,
                year: manga.year,
                genres: manga.genreList
            )
        }

        sync(entries: library.allEntries, titlesByKey: titlesByKey, account: account)
    }
    #endif

    func sync(
        entries: [LibraryEntry],
        titlesByKey: [MediaKey: TitleMetadata],
        account: AccountContext
    ) {
        guard accountSession.isCurrent(account) else { return }
        let records = Self.makeRecords(entries: entries, titlesByKey: titlesByKey)
        let digest = records.map { "\($0.uniqueIdentifier)|\($0.title)" }.joined(separator: "\n")
        guard digest != lastDigest else { return }
        lastDigest = digest

        syncTask?.cancel()
        let writer = self.writer
        syncTask = Task { [weak self] in
            await writer.deleteDomain(Self.domainIdentifier)
            guard let self, !Task.isCancelled, self.accountSession.isCurrent(account) else { return }
            await writer.index(records)
        }
    }

    // MARK: - AccountScopedState

    func cancelAccountWork() {
        syncTask?.cancel()
        syncTask = nil
    }

    func clearPrivateState() {
        cancelAccountWork()
        lastDigest = nil
        let writer = self.writer
        Task {
            await writer.deleteDomain(Self.domainIdentifier)
        }
    }
}
