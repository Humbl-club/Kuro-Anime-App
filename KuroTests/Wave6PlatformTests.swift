import Foundation
import KuroCore
import KuroLibrary
import KuroWidgetSupport
import Testing
@testable import Kuro

@MainActor
@Suite("Wave 6 platform & shortcuts")
struct Wave6PlatformTests {
    private actor SpySpotlightWriter: SpotlightIndexWriting {
        var indexedBatches: [[SpotlightRecord]] = []
        var deletedDomains: [String] = []

        func index(_ records: [SpotlightRecord]) async {
            indexedBatches.append(records)
        }

        func deleteDomain(_ domainIdentifier: String) async {
            deletedDomains.append(domainIdentifier)
        }
    }

    @Test("KuroIPadSidebarCopy supplies icons and localized labels for all sections")
    func iPadSidebarCopy() {
        for section in KuroMainView.Section.allCases {
            #expect(!KuroIPadSidebarCopy.icon(for: section).isEmpty)
            #expect(!KuroIPadSidebarCopy.label(for: section, german: false).isEmpty)
            #expect(!KuroIPadSidebarCopy.label(for: section, german: true).isEmpty)
        }
        #expect(KuroIPadSidebarCopy.label(for: .collection, german: true) == "Sammlung")
        #expect(KuroIPadSidebarCopy.label(for: .discover, german: false) == "Discover")
    }

    @Test("KuroSpotlightIndexer builds bounded records, filters deep links, and wipes domain on clearPrivateState")
    func spotlightIndexer() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let older = LibraryEntry(key: MediaKey(kind: .anime, id: 1), rowId: 1, status: .current, progress: 3,
                                 createdAt: now.addingTimeInterval(-600), updatedAt: now.addingTimeInterval(-600))
        let newer = LibraryEntry(key: MediaKey(kind: .manga, id: 2), rowId: 2, status: .planning, progress: 0,
                                 createdAt: now, updatedAt: now)
        let untitled = LibraryEntry(key: MediaKey(kind: .anime, id: 3), rowId: 3, status: .current, progress: 1,
                                    createdAt: now, updatedAt: now)

        let records = KuroSpotlightIndexer.makeRecords(
            entries: [older, newer, untitled],
            titlesByKey: [
                older.key: .init(title: "Frieren", subtitle: "2023", genres: ["Fantasy"]),
                newer.key: .init(title: "Monster", subtitle: "1994", genres: ["Thriller"]),
            ]
        )
        #expect(records.map(\.uniqueIdentifier) == ["kuro://manga/2", "kuro://anime/1"])
        #expect(records.allSatisfy { $0.domainIdentifier == KuroSpotlightIndexer.domainIdentifier })

        #expect(KuroSpotlightIndexer.deepLink(fromSpotlightIdentifier: "kuro://anime/42") == .anime(id: 42))
        #expect(KuroSpotlightIndexer.deepLink(fromSpotlightIdentifier: "kuro://manga/7") == .manga(id: 7))
        #expect(KuroSpotlightIndexer.deepLink(fromSpotlightIdentifier: "kuro://auth/callback?code=x") == nil)
        #expect(KuroSpotlightIndexer.deepLink(fromSpotlightIdentifier: "https://kuro.app/anime/42") == nil)

        let session = AccountSessionCoordinator()
        guard case .started(let account) = session.begin(userId: "user-1") else {
            Issue.record("Expected .started transition")
            return
        }
        let spy = SpySpotlightWriter()
        let indexer = KuroSpotlightIndexer(accountSession: session, writer: spy)
        indexer.sync(entries: [older], titlesByKey: [older.key: .init(title: "Frieren", subtitle: nil, genres: [])], account: account)
        for _ in 0..<20 {
            if !(await spy.indexedBatches).isEmpty { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        let indexed = await spy.indexedBatches
        #expect(indexed.last?.map(\.uniqueIdentifier) == ["kuro://anime/1"])
        let deletesBeforeClear = await spy.deletedDomains.count

        indexer.clearPrivateState()
        for _ in 0..<20 {
            if (await spy.deletedDomains.count) > deletesBeforeClear { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        let deletes = await spy.deletedDomains
        #expect(deletes.count > deletesBeforeClear)
        #expect(deletes.last == KuroSpotlightIndexer.domainIdentifier)
    }

    @Test("LogNextEpisodeOrChapterIntent picks first advanceable item and respects queued advances")
    func appIntentNextAdvance() {
        #expect(LogNextEpisodeOrChapterIntent.nextAdvance(snapshot: nil, queued: []) == nil)

        let hash = WidgetAccountHash(value: "acct-hash")
        let caughtUp = WidgetNowWatchingItem(
            medium: .anime, mediaId: 1, title: "Short Series", progress: 12, total: 12,
            unitPrefix: "Ep. ", lifecycleId: "lc1", revision: 1, artworkURL: nil, thumbnail: nil, deepLink: nil
        )
        let ongoing = WidgetNowWatchingItem(
            medium: .manga, mediaId: 2, title: "Vagabond", progress: 50, total: 327,
            unitPrefix: "Ch. ", lifecycleId: "lc2", revision: 2, artworkURL: nil, thumbnail: nil, deepLink: nil
        )
        let snapshot = WidgetSnapshot(
            account: hash,
            generatedAt: Date(),
            german: false,
            releases: [],
            nowWatching: [caughtUp, ongoing]
        )

        let firstPick = LogNextEpisodeOrChapterIntent.nextAdvance(snapshot: snapshot, queued: [])
        #expect(firstPick?.item.mediaId == 2)
        #expect(firstPick?.request.targetUnit == 51)

        if let req = firstPick?.request {
            let secondPick = LogNextEpisodeOrChapterIntent.nextAdvance(snapshot: snapshot, queued: [req])
            #expect(secondPick?.request.targetUnit == 52)
        }
    }
}
