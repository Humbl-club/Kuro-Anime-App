import Foundation
import KuroCore
import KuroLibrary
import Testing
@testable import Kuro

@MainActor
@Suite("Wave 4 UX & polish")
struct Wave4UXTests {
    private static func media(id: Int, kind: MediaKind, title: String) -> Media {
        Media(
            id: id,
            kind: kind,
            title: title,
            imageURL: nil,
            year: "2025",
            displayDescription: "",
            episodes: kind == .anime ? 12 : nil,
            chapters: kind == .manga ? 40 : nil,
            rating: nil,
            genres: nil,
            statusRaw: nil,
            formatRaw: nil,
            popularityValue: nil,
            trendingValue: nil,
            createdAtValue: nil
        )
    }

    @Test("Detail action strip labels cover tracked/untracked media in English and German")
    func detailActionStripCopy() {
        let entry = LibraryEntry(
            key: MediaKey(kind: .anime, id: 1),
            rowId: 1,
            status: .current,
            progress: 3,
            rating: nil,
            notes: nil,
            verdict: .masterpiece,
            createdAt: .distantPast,
            updatedAt: .distantPast
        )
        #expect(DetailActionStripCopy.statusLabel(entry: nil, kind: .anime, german: false) == "Add to list")
        #expect(DetailActionStripCopy.statusLabel(entry: nil, kind: .manga, german: true) == "Zur Liste")
        #expect(DetailActionStripCopy.statusLabel(entry: entry, kind: .anime, german: false) == "Watching")
        #expect(DetailActionStripCopy.advanceLabel(next: 4, kind: .anime, german: false) == "+1 Ep. 4")
        #expect(DetailActionStripCopy.advanceLabel(next: 4, kind: .anime, german: true) == "+1 Flg. 4")
        #expect(DetailActionStripCopy.advanceLabel(next: 9, kind: .manga, german: false) == "+1 Ch. 9")
        #expect(DetailActionStripCopy.advanceLabel(next: 9, kind: .manga, german: true) == "+1 Kap. 9")
        #expect(DetailActionStripCopy.verdictLabel(nil, german: false) == "Verdict")
        #expect(DetailActionStripCopy.verdictLabel(nil, german: true) == "Urteil")
        #expect(DetailActionStripCopy.verdictLabel(.masterpiece, german: false) == Verdict.masterpiece.displayName)
        #expect(DetailActionStripCopy.providersLabel(kind: .anime, german: false) == "Watch")
        #expect(DetailActionStripCopy.providersLabel(kind: .manga, german: true) == "Lesen")
        #expect(DetailActionStripCopy.shareLabel(german: false) == "Share")
        #expect(DetailActionStripCopy.shareLabel(german: true) == "Teilen")
    }

    @Test("HomeClubRoom shows attributed multi-club notes and blocks unattributed/foreign notes")
    func multiClubHomeNotesAttribution() {
        let clubA = ClubSummary(id: "club-a", name: "Club A", lastActivityAt: Date())
        let matched = HomeClubItem(
            commentId: "c1", mediaId: 10, mediaType: "anime", spoilerScope: nil,
            text: "Must watch ep 4", displayName: "Mina", createdAt: "2026-11-20T12:00:00Z", clubId: "club-a"
        )
        let foreign = HomeClubItem(
            commentId: "c2", mediaId: 11, mediaType: "anime", spoilerScope: nil,
            text: "Wrong club", displayName: "Jules", createdAt: "2026-11-20T13:00:00Z", clubId: "club-b"
        )
        let unattributed = HomeClubItem(
            commentId: "c3", mediaId: 12, mediaType: "anime", spoilerScope: nil,
            text: "Legacy slice row", displayName: "Alex", createdAt: "2026-11-20T14:00:00Z", clubId: nil
        )

        let multi = HomeClubRoom.roomNotes([unattributed, foreign, matched], club: clubA, clubCount: 2)
        #expect(multi.map(\.commentId) == ["c1"])

        let single = HomeClubRoom.roomNotes([unattributed, matched], club: clubA, clubCount: 1)
        #expect(single.map(\.commentId) == ["c3", "c1"])
    }

    @Test("HomeClubRoom.bundleNotes attributes members and hides spoiler text")
    func bundleNotesSafety() {
        let club = ClubInfo(
            id: "club-a", name: "Sunday Club", description: nil, sharing_level: "status",
            crest: "torii", max_members: 20, is_archived: false, invite_code: nil, created_at: "2026-01-01T00:00:00Z"
        )
        let member = ClubMember(
            user_id: "u1", display_name: "Mina", role: "owner", sharing_level: "status", joined_at: "2026-01-01T00:00:00Z"
        )
        let cleanItem = ClubRailItem(
            id: "ri-1", media_type: "ANIME", media_id: 1, sort_order: 0, note: "Great pacing",
            is_spoiler: false, spoiler_through_unit: nil, added_by: "u1", title_display: "Frieren",
            cover_image_medium: nil, average_score: nil, year: nil, format: nil, episode_count: nil,
            chapter_count: nil, my_status: nil, my_progress: nil, my_rating: nil,
            member_status_counts: nil, member_statuses: nil, reactions: nil, my_reactions: nil
        )
        let spoilerItem = ClubRailItem(
            id: "ri-2", media_type: "MANGA", media_id: 2, sort_order: 1, note: "Secret villain twist",
            is_spoiler: true, spoiler_through_unit: nil, added_by: "u1", title_display: "Monster",
            cover_image_medium: nil, average_score: nil, year: nil, format: nil, episode_count: nil,
            chapter_count: nil, my_status: nil, my_progress: nil, my_rating: nil,
            member_status_counts: nil, member_statuses: nil, reactions: nil, my_reactions: nil
        )
        let emptyItem = ClubRailItem(
            id: "ri-3", media_type: "ANIME", media_id: 3, sort_order: 2, note: "   ",
            is_spoiler: false, spoiler_through_unit: nil, added_by: "u1", title_display: "Natsume",
            cover_image_medium: nil, average_score: nil, year: nil, format: nil, episode_count: nil,
            chapter_count: nil, my_status: nil, my_progress: nil, my_rating: nil,
            member_status_counts: nil, member_statuses: nil, reactions: nil, my_reactions: nil
        )
        let rail = ClubRail(id: "r1", title: "Picks", description: nil, is_locked: false, sort_order: 0,
                            created_by: "u1", items: [cleanItem, spoilerItem, emptyItem])
        let bundle = ClubBundle(club: club, members: [member], my_role: "owner",
                                my_sharing_level: "status", rails: [rail], polls: [], member_count: 1)

        let notes = HomeClubRoom.bundleNotes(from: bundle)
        #expect(notes.count == 2)
        #expect(notes[0].author == "Mina" && notes[0].text == "Great pacing" && !notes[0].isSpoiler)
        #expect(notes[1].author == "Mina" && notes[1].text == nil && notes[1].isSpoiler)
    }

    @Test("ClubLibraryQuickPick filters medium, deduplicates, prioritizes status order and honors tracked keys")
    func clubQuickPick() {
        let a1 = Self.media(id: 1, kind: .anime, title: "A1 Current")
        let a2 = Self.media(id: 2, kind: .anime, title: "A2 Planned")
        let a3 = Self.media(id: 3, kind: .anime, title: "A3 Dropped or Untracked")
        let m1 = Self.media(id: 10, kind: .manga, title: "M1 Reading")

        let picked = ClubLibraryQuickPick.items(
            for: .anime,
            feedItems: [a2, a3, m1],
            previewByStatus: [.planning: [a2], .current: [a1, a1]],
            trackedKeys: [a1.libraryKey, a2.libraryKey, m1.libraryKey],
            limit: 10
        )
        #expect(picked.map(\.id) == [1, 2])
    }

    @Test("Taste leanings and deck copy are localized cleanly in EN and DE")
    func tasteCopyLocalized() {
        #expect(TasteDeckCopy.skipLabel(german: false) == "Skip")
        #expect(TasteDeckCopy.skipLabel(german: true) == "Überspringen")
        #expect(TasteDeckCopy.skipBadge(german: false) == "SKIP")
        #expect(TasteDeckCopy.skipBadge(german: true) == "ÜBERSPRINGEN")
        #expect(TasteDeckCopy.swipeHint(medium: .anime, german: true).contains("Überspringen"))
        #expect(TasteDeckCopy.swipeHint(medium: .manga, german: false).contains("Reading"))

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(TasteLeaningsCopy.navigationTitle(german: false) == "YOUR LEANINGS")
        #expect(TasteLeaningsCopy.navigationTitle(german: true) == "DEIN GESCHMACK")
        #expect(TasteLeaningsCopy.confidenceLine(confidence: 0.2, german: true) == "Kuro kennt dich: sicher")
        #expect(TasteLeaningsCopy.confidenceLine(confidence: 0.05, german: true) == "Kuro kennt dich: im Entstehen")
        #expect(TasteLeaningsCopy.relativeAge(from: now.addingTimeInterval(-300), now: now, german: true) == "vor 5 Min.")
        #expect(TasteLeaningsCopy.relativeAge(from: now.addingTimeInterval(-300), now: now, german: false) == "5 min ago")
    }
}
