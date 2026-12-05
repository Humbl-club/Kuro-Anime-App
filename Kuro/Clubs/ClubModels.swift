import Foundation

// MARK: - Club models
// Wire shapes of the club RPCs (`fetch_club_bundle`, `fetch_club_bundle_loading`,
// `fetch_my_clubs_loading` / `fetch_my_clubs_enriched`, `create_club`, `join_club`, `leave_club`,
// `add_club_rail_item`, `cast_club_vote`, `create_club_rail`, `create_club_poll`,
// `toggle_club_reaction`, `check_club_activity_since`), moved verbatim from the former
// `SupabaseService` nested types (field names are the JSON keys). Owner: `ClubsStore`.
// Every type here is account- and membership-scoped: the bundle carries the caller's role,
// `my_*` fields, other members' statuses and the invite code.

struct ClubInfo: Decodable, Sendable {
    let id: String
    let name: String
    let description: String?
    let sharing_level: String
    let crest: String?
    let max_members: Int
    let is_archived: Bool
    let invite_code: String?
    let created_at: String

    init(
        id: String,
        name: String,
        description: String?,
        sharing_level: String,
        crest: String? = nil,
        max_members: Int,
        is_archived: Bool,
        invite_code: String?,
        created_at: String
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.sharing_level = sharing_level
        self.crest = crest
        self.max_members = max_members
        self.is_archived = is_archived
        self.invite_code = invite_code
        self.created_at = created_at
    }
}

struct ClubMember: Decodable, Sendable {
    let user_id: String
    let display_name: String?
    let role: String
    let sharing_level: String
    let joined_at: String
}

struct ClubRailItem: Decodable, Sendable, Identifiable {
    let id: String
    let media_type: String
    let media_id: Int
    let sort_order: Int
    let note: String?
    let is_spoiler: Bool?
    let spoiler_through_unit: Int?
    /// Nil when the member who added the item has been deleted.
    let added_by: String?
    let title_display: String
    let cover_image_medium: String?
    let average_score: Int?
    let year: Int?
    let format: String?
    let episode_count: Int?
    let chapter_count: Int?
    let my_status: String?
    let my_progress: Int?
    let my_rating: Int?
    let member_status_counts: [String: Int]?
    let member_statuses: [MemberItemStatus]?
    let reactions: [String: Int]?
    let my_reactions: [String]?

    /// Total count for the relevant media type (episodes for anime, chapters for manga).
    var totalCount: Int? {
        media_type.uppercased() == "ANIME" ? episode_count : chapter_count
    }

    func updatingMyProgress(_ nextProgress: Int?) -> ClubRailItem {
        ClubRailItem(
            id: id, media_type: media_type, media_id: media_id, sort_order: sort_order,
            note: note, is_spoiler: is_spoiler, spoiler_through_unit: spoiler_through_unit,
            added_by: added_by, title_display: title_display, cover_image_medium: cover_image_medium,
            average_score: average_score, year: year, format: format,
            episode_count: episode_count, chapter_count: chapter_count,
            my_status: my_status, my_progress: nextProgress, my_rating: my_rating,
            member_status_counts: member_status_counts, member_statuses: member_statuses,
            reactions: reactions, my_reactions: my_reactions
        )
    }

    struct MemberItemStatus: Decodable, Sendable {
        let user_id: String
        let display_name: String?
        let status: String?
        let progress: Int?
        let updated_at: String?
    }
}

struct ClubRail: Decodable, Sendable, Identifiable {
    let id: String
    let title: String
    let description: String?
    let is_locked: Bool
    let sort_order: Int
    /// Nil when the member who created the rail has been deleted.
    let created_by: String?
    let items: [ClubRailItem]

    func patchingProgress(mediaType: String, mediaId: Int, progress: Int?) -> ClubRail {
        ClubRail(
            id: id, title: title, description: description, is_locked: is_locked,
            sort_order: sort_order, created_by: created_by,
            items: items.map { item in
                (item.media_id == mediaId && item.media_type.uppercased() == mediaType)
                    ? item.updatingMyProgress(progress)
                    : item
            }
        )
    }
}

struct ClubPollOption: Decodable, Sendable, Identifiable {
    let id: String
    let label: String
    let media_type: String?
    let media_id: Int?
    let sort_order: Int
    let vote_count: Int
}

struct ClubPoll: Decodable, Sendable, Identifiable {
    let id: String
    let question: String
    let is_closed: Bool
    let closes_at: String?
    /// Nil when the member who asked the question has been deleted.
    let created_by: String?
    let created_at: String
    let options: [ClubPollOption]
    let my_vote_option_id: String?
}

struct ClubBundle: Decodable, Sendable {
    let club: ClubInfo
    let members: [ClubMember]
    let my_role: String
    let my_sharing_level: String
    let rails: [ClubRail]
    let polls: [ClubPoll]
    let member_count: Int

    func patchingProgress(mediaType: String, mediaId: Int, progress: Int?) -> ClubBundle {
        ClubBundle(
            club: club, members: members, my_role: my_role, my_sharing_level: my_sharing_level,
            rails: rails.map { $0.patchingProgress(mediaType: mediaType, mediaId: mediaId, progress: progress) },
            polls: polls, member_count: member_count
        )
    }
}

struct ClubLoadingState: Decodable, Sendable {
    let state: String
    let visibility: String
}

struct ClubBundleLoading: Decodable, Sendable {
    let club: ClubInfo
    let members: [ClubMember]
    let my_role: String
    let my_sharing_level: String
    let rails: [ClubRail]
    let polls: [ClubPoll]
    let member_count: Int
    let rail_count: Int?
    let poll_count: Int?
    let last_activity_at: String?
    let activity_preview: String?
    let loading_state: ClubLoadingState?
}

struct CreateClubResponse: Decodable, Sendable {
    let club_id: String
    let invite_code: String
    let name: String
}

struct JoinClubResponse: Decodable, Sendable {
    let club_id: String
    let club_name: String
    let role: String
}

struct SimpleSuccessResponse: Decodable, Sendable {
    let success: Bool
}

struct AddRailItemResponse: Decodable, Sendable {
    let item_id: String
    let sort_order: Int
}

struct CreateRailResponse: Decodable, Sendable {
    let rail_id: String
    let title: String
}

struct CreatePollResponse: Decodable, Sendable {
    let poll_id: String
    let question: String
}

// Lightweight row for "My Clubs" list (fetched via enriched RPC)
struct ClubListRow: Decodable, Sendable, Identifiable {
    let id: String
    let name: String
    let sharing_level: String
    let crest: String?
    let is_archived: Bool
    let created_at: String
    let member_count: Int?
    let rail_count: Int?
    let poll_count: Int?
    let last_activity_at: String?
    let activity_preview: String?
    let cover_images: [String]?
    let member_names: [String]?
    let loading_state: ClubLoadingState?

    init(
        id: String,
        name: String,
        sharing_level: String,
        crest: String? = nil,
        is_archived: Bool,
        created_at: String,
        member_count: Int?,
        rail_count: Int?,
        poll_count: Int?,
        last_activity_at: String?,
        activity_preview: String?,
        cover_images: [String]?,
        member_names: [String]?,
        loading_state: ClubLoadingState?
    ) {
        self.id = id
        self.name = name
        self.sharing_level = sharing_level
        self.crest = crest
        self.is_archived = is_archived
        self.created_at = created_at
        self.member_count = member_count
        self.rail_count = rail_count
        self.poll_count = poll_count
        self.last_activity_at = last_activity_at
        self.activity_preview = activity_preview
        self.cover_images = cover_images
        self.member_names = member_names
        self.loading_state = loading_state
    }
}

/// The state of the current account's my-clubs read (`ClubsStore.myClubsPhase`). Account-scoped:
/// it returns to `.idle` on every account transition and on a disclosure reset.
nonisolated indirect enum MyClubsPhase: Equatable, Sendable {
    /// Nothing read yet for this account (or the rows were dropped and a reload is pending).
    case idle
    /// A read is in flight; `previous` is the settled phase before it.
    case loading(previous: MyClubsPhase)
    /// The last read succeeded at `at`.
    case loaded(at: Date)
    /// The last read failed. `transport`: a connectivity failure (no connection, connection lost,
    /// data not allowed); a timeout or a bad server answer while online is not one.
    case failed(transport: Bool)

    /// Whether a read error means the device could not reach the network (shown as offline). The
    /// same codes `ClubDetailIssue.forLoadError` treats as offline.
    static func isConnectivityFailure(_ error: any Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return true
        default:
            return false
        }
    }

    /// The phase without an in-flight read.
    var settled: MyClubsPhase {
        if case let .loading(previous) = self { return previous.settled }
        return self
    }

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    /// Whether the Clubs page should ask the server: no successful read yet, the last read failed,
    /// or it is older than `staleness`. A read already in flight is not repeated.
    static func needsRefresh(_ phase: MyClubsPhase, now: Date, staleness: TimeInterval) -> Bool {
        switch phase {
        case .loading:
            return false
        case .idle, .failed:
            return true
        case let .loaded(at):
            return now.timeIntervalSince(at) >= staleness || now < at
        }
    }
}

struct ToggleReactionResponse: Decodable, Sendable {
    let action: String // "added" | "removed"
    let emoji: String
}

struct ClubMediaActivityMatch: Sendable {
    let rail: ClubRail
    let item: ClubRailItem
}

struct ClubMediaActivity: Sendable {
    let club: ClubInfo
    let memberCount: Int
    let sharingLevel: String
    let members: [ClubMember]
    let matchingItems: [ClubMediaActivityMatch]
}

struct ClubActivityCheckResponse: Decodable, Sendable {
    let has_new_activity: Bool
    let latest_activity_at: String?
}

/// Parses inline/server spoiler metadata on club rail item notes and computes
/// progress-gated reveal prompts so members are never spoiled ahead of their progress.
nonisolated enum ClubSpoilerGate {
    struct ParsedNote: Equatable, Sendable {
        let cleanText: String
        let isSpoiler: Bool
        let unitGate: Int?
    }

    static func parse(note: String?, serverIsSpoiler: Bool?, serverThroughUnit: Int?) -> ParsedNote {
        var working = (note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var sawSpoilerTag = false
        var tagUnit: Int? = nil

        while working.hasPrefix("[") {
            guard let closeIdx = working.firstIndex(of: "]") else { break }
            let innerStart = working.index(after: working.startIndex)
            let token = String(working[innerStart..<closeIdx])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()

            var matched = false
            if token == "spoiler" {
                sawSpoilerTag = true
                matched = true
            } else if token.hasPrefix("ep:") || token.hasPrefix("ch:") {
                let rawNum = token.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
                if let value = Int(rawNum), value >= 0 {
                    tagUnit = value
                    matched = true
                }
            }

            guard matched else { break }
            let afterClose = working.index(after: closeIdx)
            working = String(working[afterClose...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return ParsedNote(
            cleanText: working,
            isSpoiler: (serverIsSpoiler ?? false) || sawSpoilerTag,
            unitGate: serverThroughUnit ?? tagUnit
        )
    }

    static func maskReason(
        item: ClubRailItem,
        viewerStatus: String?,
        viewerProgress: Int?,
        german: Bool
    ) -> String? {
        if viewerStatus?.uppercased() == "COMPLETED" {
            return nil
        }

        let parsed = parse(
            note: item.note,
            serverIsSpoiler: item.is_spoiler,
            serverThroughUnit: item.spoiler_through_unit
        )

        if let gate = parsed.unitGate {
            let current = max(0, viewerProgress ?? 0)
            if current >= gate {
                return nil
            }
            let isManga = item.media_type.uppercased() == "MANGA"
            let unit = isManga ? (german ? "Kap." : "Ch.") : (german ? "F." : "Ep.")
            if german {
                return "Spoiler bis \(unit) \(gate) · Du bist bei \(current) — Tippen zum Öffnen"
            }
            return "Spoiler through \(unit) \(gate) · You're at \(current) — Tap to reveal"
        }

        if parsed.isSpoiler {
            return german
                ? "Kann Spoiler enthalten — Tippen zum Öffnen"
                : "May contain spoilers — Tap to reveal"
        }

        return nil
    }
}
