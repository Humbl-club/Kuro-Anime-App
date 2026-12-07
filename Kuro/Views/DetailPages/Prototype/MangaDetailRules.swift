import Foundation
import KuroCore
import KuroLibrary

// MARK: - Manga detail rules (prototype fidelity, Task 7; spec §5.2; ref-detail-manga-390.png)
// Pure rules for the manga page: which chapter rows are real, the bookmark's words, whether the
// "Seen the anime?" card and "Read with the publisher" row have real data behind them, and the
// section input. Nothing here invents a total, a chapter title or an adaptation.

enum MangaDetailSections {
    /// True when the chapter list carries real information. A list whose every row is a bare
    /// placeholder ("Chapter 12", or no title) with no release date is hidden (spec §5.2 D6).
    static func chaptersAreReal(_ chapters: [MangaChapter]) -> Bool {
        guard !chapters.isEmpty else { return false }
        return chapters.contains { !isPlaceholder($0) }
    }

    /// A row with no date and a title that only repeats its number.
    static func isPlaceholder(_ chapter: MangaChapter) -> Bool {
        if chapter.releaseDate != nil || chapter.releaseAt != nil { return false }
        return realTitle(chapter) == nil
    }

    /// The chapter's own title, or nil when it is missing or only repeats "Chapter N".
    nonisolated static func realTitle(_ chapter: MangaChapter) -> String? {
        guard let title = chapter.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
              title.range(of: #"^chapter\s*\d+$"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        return title
    }

    /// The anime adaptation the ladder names: its primary adaptation when that is an anime, else the
    /// first anime among its adaptations. nil without one (the card is hidden, never filled in).
    static func animeAdaptation(in ladder: MediaLadderResponse) -> MediaLadderItem? {
        if let primary = ladder.primaryAdaptation, primary.mediaType.uppercased() == "ANIME" { return primary }
        return ladder.adaptations.first { $0.mediaType.uppercased() == "ANIME" }
    }

    /// The reading service the "Read legally" row (and the chapter rows) open: the first legal read link
    /// whose URL passes the outbound check. nil hides the row. The links carry no publisher marker, so
    /// the row's copy never claims the service is the publisher.
    static func publisherLink(from links: [ProviderSheetItem]) -> ProviderSheetItem? {
        links.first { ProviderAvailabilityStore.validatedOutboundURL($0.url) != nil }
    }

    /// The bookmark's total: only a known, positive chapter count ("Ch. 24 / 25"); otherwise none.
    static func bookmarkTotal(chapterCount: Int?) -> Int? {
        guard let chapterCount, chapterCount > 0 else { return nil }
        return chapterCount
    }

    /// The line under "Your bookmark": the real total, the ongoing note, or nothing.
    static func bookmarkCaption(total: Int?, releasing: Bool, german: Bool) -> String? {
        if let total {
            if german { return "\(total) Kapitel" }
            return total == 1 ? "1 chapter" : "\(total) chapters"
        }
        guard releasing else { return nil }
        return german ? "Laufend · Gesamtzahl unbekannt" : "Ongoing · total unknown"
    }

    /// VoiceOver's reading of the bookmark ("Chapter 24 of 25" / "Chapter 24").
    static func bookmarkSpoken(progress: Int, total: Int?, german: Bool) -> String {
        if let total { return german ? "Kapitel \(progress) von \(total)" : "Chapter \(progress) of \(total)" }
        return german ? "Kapitel \(progress)" : "Chapter \(progress)"
    }

    /// The next chapter to advance to. A known total caps it. A manga not yet released offers none; a
    /// releasing one stops before the next chapter its release schedule lists (`scheduledNext`). With
    /// neither (most releasing manga) the next chapter is offered, as the Home leaf key does — the
    /// catalogue has no other release ceiling.
    static func nextChapter(progress: Int, chapterCount: Int?, status: String? = nil, scheduledNext: Int? = nil) -> Int? {
        var ceiling: Int?
        switch status?.uppercased() {
        case "NOT_YET_RELEASED": ceiling = 0
        case "RELEASING": ceiling = scheduledNext.flatMap { $0 > 0 ? $0 - 1 : nil }
        default: ceiling = nil
        }
        return DetailSectionPolicy.nextUnit(progress: progress, total: bookmarkTotal(chapterCount: chapterCount),
                                            airedThrough: ceiling)
    }

    /// The adaptation's official website among its external links (AniList's "Official Site"), when
    /// its URL passes the outbound check. nil hides "Official anime site ↗".
    static func officialSite(in links: [ExternalLink]) -> URL? {
        links.lazy
            .filter { !$0.isDisabled }
            .filter { ($0.site ?? "").trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("official site") }
            .compactMap { ProviderAvailabilityStore.validatedOutboundURL($0.url) }
            .first
    }

    /// Highest known chapter count across metadata (`chapters`), serialized latest (`latest_chapter`),
    /// and fetched chapter rows. Returns nil when zero or unknown.
    static func knownChapterTotal(chapterCount: Int?, latestChapter: Double?, loadedChapters: [MangaChapter]) -> Int? {
        var best = 0
        if let chapterCount, chapterCount > best { best = chapterCount }
        if let latestChapter, latestChapter >= 1 {
            best = max(best, Int(latestChapter.rounded(.down)))
        }
        if let maxLoaded = loadedChapters.map(\.number).max(), maxLoaded > best {
            best = maxLoaded
        }
        return best > 0 ? best : nil
    }

    /// Deterministic fallback chapter rows for numbered ranges when `public.chapters` has gaps or
    /// placeholder metadata only. Uses negative IDs so synthetic rows never collide with DB primary keys.
    static func syntheticChapters(mangaId: Int, range: ClosedRange<Int>) -> [MangaChapter] {
        guard range.lowerBound <= range.upperBound else { return [] }
        let epoch = Date(timeIntervalSince1970: 0)
        return range.map { number in
            MangaChapter(
                id: -number,
                mangaId: mangaId,
                number: number,
                title: nil,
                titleRomaji: nil,
                description: nil,
                releaseDate: nil,
                releaseAt: nil,
                thumbnail: nil,
                pages: nil,
                createdAt: epoch,
                updatedAt: epoch
            )
        }
    }

    static func input(hasSynopsis: Bool, hasHook: Bool, clubPeople: Int, isTracked: Bool, chapters: [MangaChapter],
                      chapterCount: Int? = nil, latestChapter: Double? = nil,
                      nextChapter: Int?, hasAdaptation: Bool, characterCount: Int, creditRows: Int,
                      hasPublisherLink: Bool, hasClubs: Bool, socialEnabled: Bool = false,
                      clubRailCount: Int = 0) -> DetailInput {
        let resolvedUnitCount = max(
            chapters.count,
            knownChapterTotal(chapterCount: chapterCount, latestChapter: latestChapter, loadedChapters: chapters) ?? 0
        )
        return DetailInput(kind: .manga,
                    hasSynopsis: hasSynopsis,
                    hasHook: hasHook,
                    clubPeopleCount: clubPeople,
                    seasonCount: 0,
                    isTracked: isTracked,
                    // Any known or fetched chapters (including numbered placeholders) keep the list visible
                    // for both signed-in and guest/untracked readers.
                    unitCount: resolvedUnitCount,
                    hasNextUnit: nextChapter != nil,
                    hasSource: hasAdaptation,
                    songCount: 0,
                    characterCount: characterCount,
                    // "Read with the publisher" lives in "Behind the pages.": it keeps the section alive
                    // when no author credit exists (credits_cast_v1 off).
                    creditCount: creditRows + (hasPublisherLink ? 1 : 0),
                    hasClubs: hasClubs,
                    socialEnabled: socialEnabled,
                    clubRailCount: clubRailCount)
    }

    /// The publisher row's caption: the real service name, and how many more there are.
    static func publisherCaption(_ link: ProviderSheetItem, count: Int, german: Bool) -> String {
        guard count > 1 else { return link.title }
        let more = count - 1
        return german ? "\(link.title) und \(more) weitere" : "\(link.title) and \(more) more"
    }
}

enum MangaDetailCopy {
    static func chapter(_ number: Int, german: Bool) -> String { german ? "Kapitel \(number)" : "Chapter \(number)" }
    static func seriesOverview(german: Bool) -> String { german ? "Serienüberblick" : "Series overview" }
    static func bookmark(german: Bool) -> String { german ? "Dein Lesezeichen" : "Your bookmark" }
    static func chapterUnit(german: Bool) -> String { german ? "Kap." : "Ch." }
}

extension DetailCreditRow {
    /// "Behind the pages." rows from the manga's author credits (or `manga_staff` creator fallback
    /// when `manga_authors` is empty): "Story & art", "Story", "Art", or MangaUpdates' "Author".
    /// Rows without a name or outside creator roles are omitted; nothing is invented (the catalogue
    /// has no publisher field, so "English publisher" is not shown).
    static func manga(
        authors: [(author: Author, role: String)],
        staff: [(staff: Staff, role: String)] = [],
        german: Bool
    ) -> [DetailCreditRow] {
        let authorRows = mangaRows(
            items: authors.map { ($0.author, $0.author.nameFull, $0.role) },
            german: german,
            target: { .author($0) }
        )
        if !authorRows.isEmpty { return authorRows }
        return mangaRows(
            items: staff.map { ($0.staff, $0.staff.nameFull, $0.role) },
            german: german,
            target: { .staff($0) }
        )
    }

    private static func mangaRows<Entity>(
        items: [(entity: Entity, name: String?, role: String)],
        german: Bool,
        target: (Entity) -> Target
    ) -> [DetailCreditRow] {
        var order: [String] = []
        var byName: [String: (entity: Entity, hasStory: Bool, hasArt: Bool, hasAuthor: Bool)] = [:]
        for item in items {
            guard let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { continue }
            let role = item.role.lowercased()
            let isStory = role.contains("story") || role.contains("original")
            let isArt = role.contains("art") || role.contains("illustration")
            let isAuthor = role.contains("author") || role.contains("writer")
            guard isStory || isArt || isAuthor else { continue }
            if byName[name] == nil {
                order.append(name)
                byName[name] = (item.entity, false, false, false)
            }
            if isStory { byName[name]?.hasStory = true }
            if isArt { byName[name]?.hasArt = true }
            if isAuthor { byName[name]?.hasAuthor = true }
        }
        var rows: [DetailCreditRow] = []
        for name in order {
            guard let bucket = byName[name] else { continue }
            let label: String
            if (bucket.hasStory || bucket.hasAuthor) && bucket.hasArt {
                label = german ? "Story & Zeichnungen" : "Story & art"
            } else if bucket.hasStory {
                label = "Story"
            } else if bucket.hasArt {
                label = german ? "Zeichnungen" : "Art"
            } else {
                label = german ? "Autor" : "Author"
            }
            rows.append(DetailCreditRow(role: label, name: name, target: target(bucket.entity)))
            if rows.count == 3 { break }
        }
        return rows
    }
}
