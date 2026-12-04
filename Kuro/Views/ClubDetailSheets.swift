import KuroCore
import KuroLibrary
import SwiftUI
import UIKit

// MARK: - Library Quick Picker Helper

/// Pure deduplicated candidate selection for `AddItemToRailSheet`'s "From your Library" state.
nonisolated enum ClubLibraryQuickPick {
    private static let statusPriority: [ListStatus] = [.current, .repeating, .planning, .completed, .paused]

    static func items(
        for medium: MediaKind,
        feedItems: [Media],
        previewByStatus: [ListStatus: [Media]],
        trackedKeys: Set<MediaKey>? = nil,
        limit: Int = 20
    ) -> [Media] {
        guard limit > 0 else { return [] }
        var seen: Set<MediaKey> = []
        var picked: [Media] = []

        func consider(_ media: Media) {
            guard picked.count < limit else { return }
            guard media.kind == medium else { return }
            let key = media.libraryKey
            if let trackedKeys, !trackedKeys.contains(key) { return }
            guard seen.insert(key).inserted else { return }
            picked.append(media)
        }

        for status in statusPriority {
            for media in previewByStatus[status] ?? [] {
                consider(media)
            }
        }
        for media in feedItems {
            consider(media)
        }
        return picked
    }
}

// MARK: - Add Item to Rail Sheet

struct AddItemToRailSheet: View {
    let railId: String
    let clubId: String
    let onAdded: () -> Void

    @Environment(ClubsStore.self) private var clubs
    @Environment(LibraryStore.self) private var library: LibraryStore?
    @Environment(CollectionStore.self) private var collection: CollectionStore?
    @State private var actionScope = AccountActionScope()
    @Environment(SearchStore.self) private var search
    @Environment(\.dismiss) private var dismiss

    @State private var selectedMedia: MediaKind = .anime
    @State private var searchText = ""
    @State private var animeResults: [AnimeCard] = []
    @State private var mangaResults: [MangaCard] = []
    @State private var isSearching = false
    @State private var isAdding = false
    @State private var errorMessage: String? = nil
    @State private var searchTask: Task<Void, Never>? = nil
    @FocusState private var searchFocused: Bool

    private var trimmedQuery: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var libraryQuickPicks: [Media] {
        guard let collection else { return [] }
        let trackedKeys: Set<MediaKey>? = library?.loadState == .loaded
            ? Set(library?.allEntries.map(\.key) ?? [])
            : nil
        return ClubLibraryQuickPick.items(
            for: selectedMedia,
            feedItems: collection.collectionFeedItems,
            previewByStatus: collection.listPreview,
            trackedKeys: trackedKeys
        )
    }

    var body: some View {
        let origin = actionScope.capture(session: clubs.accountSession)
        return NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: KuroDesignSpacing.md) {
                    KuroMediumSwitch(selection: $selectedMedia, size: .compact)

                    HStack(spacing: KuroDesignSpacing.sm) {
                        Image(systemName: "magnifyingglass")
                            .font(.kuroMeta())
                            .foregroundStyle(Color.kuroInkQuiet)
                            .accessibilityHidden(true)
                        TextField("", text: $searchText,
                                  prompt: Text(selectedMedia == .manga
                                               ? KuroLocale.text("Search manga", "Manga suchen")
                                               : KuroLocale.text("Search anime", "Anime suchen"))
                                    .foregroundStyle(Color.kuroInkQuiet))
                            .font(.kuroBody(weight: .regular))
                            .foregroundStyle(Color.kuroInk)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.search)
                            .focused($searchFocused)
                            .accessibilityLabel(KuroLocale.text("Search titles", "Titel suchen"))
                    }
                    .padding(.horizontal, KuroDesignSpacing.md)
                    .frame(minHeight: 48)
                    .background(
                        RoundedRectangle(cornerRadius: KuroRadius.md, style: .continuous)
                            .fill(Color.kuroCanvasQuiet)
                    )

                    if let errorMessage {
                        ClubInlineError(text: errorMessage)
                    }
                }
                .padding(.horizontal, KuroDesignSpacing.padding)
                .padding(.top, KuroDesignSpacing.sm)
                .padding(.bottom, KuroDesignSpacing.md)

                Rectangle().fill(Color.kuroHairline).frame(height: 1)

                results(origin: origin)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .kuroReadableWidth()
            .background(Color.kuroCanvasPage)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(KuroLocale.text("Add a title", "Titel hinzufügen"))
                        .font(.kuroTitleName(weight: .medium))
                        .foregroundStyle(Color.kuroInk)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(KuroLocale.text("Cancel", "Abbrechen")) { dismiss() }
                        .font(.kuroBody(weight: .regular))
                        .tint(Color.kuroInk)
                }
            }
            .onChange(of: searchText) { _, _ in
                debouncedSearch()
            }
            .onChange(of: selectedMedia) { _, _ in
                debouncedSearch()
            }
            .onAppear {
                actionScope.activate(session: clubs.accountSession)
                if libraryQuickPicks.isEmpty {
                    searchFocused = true
                }
            }
            .task {
                guard let collection, libraryQuickPicks.isEmpty else { return }
                await collection.loadListPreview()
            }
            .onDisappear {
                actionScope.deactivate()
                isAdding = false
                isSearching = false
                searchTask?.cancel()
                searchTask = nil
            }
        }
        // A tool over the club page (N7/N8): visible grabber and Cancel; an add in flight is not
        // swiped away.
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isAdding)
    }

    @ViewBuilder
    private func results(origin: AccountActionScope.Ticket?) -> some View {
        let german = KuroLocale.isGerman
        if isAdding {
            KuroStateView(.loading, title: KuroLocale.text("Adding.", "Wird hinzugefügt."), layout: .page)
        } else if trimmedQuery.count < 2 {
            if libraryQuickPicks.isEmpty {
                KuroStateView(.empty,
                              title: KuroLocale.text("Find a title.", "Finde einen Titel."),
                              message: KuroLocale.text("Type at least two letters.", "Gib mindestens zwei Buchstaben ein."),
                              layout: .page)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Text(KuroLocale.text("FROM YOUR LIBRARY", "AUS DEINER BIBLIOTHEK"))
                            .font(.kuroMicro(weight: .semibold))
                            .tracking(1.4)
                            .foregroundStyle(Color.kuroInkQuiet)
                            .padding(.horizontal, KuroDesignSpacing.padding)
                            .padding(.top, KuroDesignSpacing.md)
                            .padding(.bottom, KuroDesignSpacing.xs)
                            .accessibilityAddTraits(.isHeader)

                        ForEach(libraryQuickPicks, id: \.libraryKey) { item in
                            RailSearchResultRow(
                                title: item.title,
                                imageURL: item.imageURL,
                                year: item.year,
                                format: item.formatRaw
                            ) {
                                addItem(
                                    mediaType: selectedMedia == .anime ? "ANIME" : "MANGA",
                                    mediaId: item.id,
                                    origin: origin
                                )
                            }
                        }
                    }
                    .padding(.bottom, KuroDesignSpacing.xxl)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        } else if isSearching && animeResults.isEmpty && mangaResults.isEmpty {
            KuroStateView(.loading, title: KuroLocale.text("Searching.", "Suche läuft."), layout: .page)
        } else if errorMessage == nil,
                  (selectedMedia == .anime ? animeResults.isEmpty : mangaResults.isEmpty), !isSearching {
            KuroStateView(.empty,
                          title: german ? "Keine Titel passen zu „\(trimmedQuery)“." : "No titles match \u{201C}\(trimmedQuery)\u{201D}.",
                          layout: .page)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    if selectedMedia == .anime {
                        ForEach(animeResults) { card in
                            RailSearchResultRow(title: card.title, imageURL: card.coverImageMedium,
                                                year: card.year, format: card.format) {
                                addItem(mediaType: "ANIME", mediaId: card.id, origin: origin)
                            }
                        }
                    } else {
                        ForEach(mangaResults) { card in
                            RailSearchResultRow(title: card.title, imageURL: card.coverImageMedium,
                                                year: card.year, format: card.format) {
                                addItem(mediaType: "MANGA", mediaId: card.id, origin: origin)
                            }
                        }
                    }
                }
                .padding(.bottom, KuroDesignSpacing.xxl)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func debouncedSearch() {
        guard let origin = actionScope.capture(session: clubs.accountSession) else { return }
        searchTask?.cancel()
        errorMessage = nil
        let query = trimmedQuery
        guard query.count >= 2 else {
            animeResults = []
            mangaResults = []
            isSearching = false
            return
        }
        isSearching = true
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, actionScope.isCurrent(origin, session: clubs.accountSession) else { return }
            await performSearch(query: query, origin: origin)
        }
    }

    private func performSearch(query: String, origin: AccountActionScope.Ticket) async {
        guard actionScope.isCurrent(origin, session: clubs.accountSession) else { return }
        let medium = selectedMedia
        do {
            if medium == .anime {
                let results = try await search.fetchSearchAnimePage(
                    query: query, filters: nil, cursorRank: nil,
                    cursorPopularity: nil, cursorId: nil, limit: 20
                )
                guard actionScope.isCurrent(origin, session: clubs.accountSession) else { return }
                animeResults = results
            } else {
                let results = try await search.fetchSearchMangaPage(
                    query: query, filters: nil, cursorRank: nil,
                    cursorPopularity: nil, cursorId: nil, limit: 20
                )
                guard actionScope.isCurrent(origin, session: clubs.accountSession) else { return }
                mangaResults = results
            }
        } catch {
            if actionScope.isCurrent(origin, session: clubs.accountSession), !(error is CancellationError) {
                // Clear stale results so old rows aren't actionable
                if medium == .anime { animeResults = [] } else { mangaResults = [] }
                errorMessage = KuroLocale.text("Search didn't work. Check your connection and try again.",
                                               "Die Suche hat nicht geklappt. Prüf deine Verbindung und versuch es noch einmal.")
                #if DEBUG
                print("[ClubDetail] AddItemToRailSheet search: \(error)")
                #endif
            }
        }
        if actionScope.isCurrent(origin, session: clubs.accountSession) {
            isSearching = false
        }
    }

    private func addItem(mediaType: String, mediaId: Int, origin: AccountActionScope.Ticket?) {
        guard actionScope.isCurrent(origin, session: clubs.accountSession) else { return }
        guard !isAdding else { return }
        isAdding = true
        errorMessage = nil
        searchFocused = false
        actionScope.launch(origin: origin, session: clubs.accountSession) { ticket in
            do {
                _ = try await clubs.addRailItem(
                    railId: railId, mediaType: mediaType, mediaId: mediaId
                )
                guard actionScope.isCurrent(ticket, session: clubs.accountSession) else { return }
                KuroAccessibility.successHaptic()
                onAdded()
                dismiss()
            } catch {
                guard actionScope.isCurrent(ticket, session: clubs.accountSession) else { return }
                isAdding = false
                guard !(error is CancellationError) else { return }
                // The store's typed `ClubError` (structured add_club_rail_item codes, else the SQLSTATE
                // fallback); a transport failure (not a `ClubError`) gets the generic copy.
                let message = ClubCopy.addRailItemError(error as? ClubError, german: KuroLocale.isGerman)
                errorMessage = message
                AccessibilityNotification.Announcement(message).post()
                KuroAccessibility.errorHaptic()
            }
        }
    }
}

struct RailSearchResultRow: View {
    let title: String
    let imageURL: String?
    let year: String
    let format: String?
    let onTap: () -> Void

    private var meta: String {
        [year, format?.replacingOccurrences(of: "_", with: " ").capitalized]
            .compactMap { $0?.isEmpty == false ? $0 : nil }
            .joined(separator: " · ")
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: KuroDesignSpacing.md) {
                KuroMediaFrame(
                    url: URL(string: imageURL ?? ""),
                    maxPixelSize: 120,
                    shape: RoundedRectangle(cornerRadius: KuroRadius.xs, style: .continuous)
                ) {
                    Color.kuroMissingArt
                }
                .frame(width: 40, height: 57)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.kuroBody(weight: .medium))
                        .foregroundStyle(Color.kuroInk)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.kuroMeta())
                            .foregroundStyle(Color.kuroInkQuiet)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "plus")
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(Color.kuroInk)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.kuroCanvasQuiet))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, KuroDesignSpacing.padding)
            .padding(.vertical, KuroDesignSpacing.sm)
            .frame(minHeight: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(KuroPressStyle(pressedScale: 0.99))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.kuroHairline).frame(height: 1).padding(.leading, KuroDesignSpacing.padding)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(KuroLocale.text("Add \(title)", "\(title) hinzufügen"))
        .accessibilityValue(meta)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Club Settings Sheet

struct ClubSettingsSheet: View {
    let bundle: ClubBundle
    let clubId: String
    let onDismiss: () -> Void
    /// Called after club settings or member roles succeed so the room reloads right away.
    var onUpdated: (() -> Void)? = nil
    /// Told `true` before the leave request and `false` when it fails (the parent tells a voluntary
    /// leave from a removal).
    var onLeaving: ((Bool) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(IdentityStore.self) private var identity
    @Environment(ClubsStore.self) private var clubs
    @Environment(SocialActivityStore.self) private var social: SocialActivityStore?
    @State private var actionScope = AccountActionScope()

    @State private var liveBundle: ClubBundle
    @State private var editedName: String
    @State private var editedDescription: String
    @State private var editedCrest: ClubCrest
    @State private var editedSharingLevel: String
    @State private var isSavingSettings = false
    @State private var settingsError: String? = nil
    @State private var settingsSavedBanner = false
    @State private var showArchiveConfirm = false
    @State private var isUpdatingRole = false
    @State private var isRemovingMember = false
    @State private var roleError: String? = nil
    @State private var transferCandidate: ClubMember? = nil
    @State private var removeCandidate: ClubMember? = nil
    @State private var blockCandidate: ClubMember? = nil
    @State private var reportContext: String? = nil
    @State private var showReportSheet = false
    @State private var confirmDiscard = false

    @State private var isLeaving = false
    @State private var showLeaveConfirm = false
    @State private var leaveConfirmMessage = ""
    @State private var leaveErrorText: String? = nil
    @State private var didCopyCode = false

    init(
        bundle: ClubBundle,
        clubId: String,
        onDismiss: @escaping () -> Void,
        onUpdated: (() -> Void)? = nil,
        onLeaving: ((Bool) -> Void)? = nil
    ) {
        self.bundle = bundle
        self.clubId = clubId
        self.onDismiss = onDismiss
        self.onUpdated = onUpdated
        self.onLeaving = onLeaving
        _liveBundle = State(initialValue: bundle)
        _editedName = State(initialValue: bundle.club.name)
        _editedDescription = State(initialValue: bundle.club.description ?? "")
        _editedCrest = State(initialValue: ClubCrestStore.resolvedCrest(server: bundle.club.crest, clubId: bundle.club.id))
        _editedSharingLevel = State(initialValue: bundle.club.sharing_level)
    }

    private var isOwner: Bool { liveBundle.my_role == "owner" }
    private var canEditClub: Bool { liveBundle.my_role == "owner" || liveBundle.my_role == "admin" }
    private var trimmedName: String { editedName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedDescription: String { editedDescription.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var baselineDescription: String { (liveBundle.club.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private var baselineCrest: ClubCrest { ClubCrestStore.resolvedCrest(server: liveBundle.club.crest, clubId: liveBundle.club.id) }
    private var isNameValid: Bool { trimmedName.count >= 2 && trimmedName.count <= 60 }
    private var isDescriptionValid: Bool { trimmedDescription.count <= 500 }

    private var isSettingsDirty: Bool {
        guard canEditClub else { return false }
        return trimmedName != liveBundle.club.name
            || trimmedDescription != baselineDescription
            || editedCrest != baselineCrest
            || (isOwner && editedSharingLevel != liveBundle.club.sharing_level)
    }

    private static let isoWithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    var body: some View {
        let origin = actionScope.capture(session: clubs.accountSession)
        let german = KuroLocale.isGerman
        return NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: KuroDesignSpacing.lg) {
                    // Club
                    VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
                        ClubSheetTitle(kicker: ClubsListCardRules.audienceLabel(sharingLevel: liveBundle.club.sharing_level, german: german),
                                       title: liveBundle.club.name)

                        if let desc = liveBundle.club.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                            Text(desc)
                                .font(.kuroBody(weight: .light))
                                .foregroundStyle(Color.kuroInkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Text(ClubCopy.sharingDescription(liveBundle.club.sharing_level, german: german))
                            .font(.kuroMeta())
                            .foregroundStyle(Color.kuroInkQuiet)
                            .fixedSize(horizontal: false, vertical: true)

                        if liveBundle.club.is_archived {
                            Text(KuroLocale.text("Archived — read only until unarchived.",
                                                 "Archiviert — schreibgeschützt bis zur Reaktivierung."))
                                .font(.kuroMeta(weight: .medium))
                                .foregroundStyle(Color.kuroInkSecondary)
                        }
                    }

                    hairline

                    if canEditClub {
                        clubSettingsEditor(origin: origin, german: german)
                        hairline
                    }

                    // Invite code (owner/admin only: the server sends it only to them)
                    if let code = liveBundle.club.invite_code {
                        VStack(alignment: .leading, spacing: KuroDesignSpacing.md) {
                            KuroSectionHeader(KuroLocale.text("Invite", "Einladen"), size: .title)

                            HStack(alignment: .center, spacing: KuroDesignSpacing.md) {
                                Text(verbatim: code)
                                    .font(.kuroCustom(24, weight: .medium, design: .monospaced, relativeTo: .title2, maxSize: 44))
                                    .tracking(3)
                                    .foregroundStyle(Color.kuroInk)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .accessibilityLabel(KuroLocale.text("Invite code", "Einladungscode"))
                                    .accessibilityValue(code.map(String.init).joined(separator: " "))

                                Button {
                                    guard actionScope.isCurrent(origin, session: clubs.accountSession) else { return }
                                    UIPasteboard.general.string = code
                                    KuroAccessibility.successHaptic()
                                    withAnimation(KuroMotion.resolve(KuroMotion.settle)) { didCopyCode = true }
                                    AccessibilityNotification.Announcement(KuroLocale.text("Code copied", "Code kopiert")).post()
                                } label: {
                                    Label(didCopyCode ? KuroLocale.text("Copied", "Kopiert") : KuroLocale.text("Copy", "Kopieren"),
                                          systemImage: didCopyCode ? "checkmark" : "doc.on.doc")
                                        .font(.kuroMeta(weight: .medium))
                                        .foregroundStyle(Color.kuroInk)
                                        .padding(.horizontal, KuroDesignSpacing.md)
                                        .frame(minHeight: 44)
                                        .background(Capsule().fill(Color.kuroCanvasQuiet))
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(KuroPressStyle())
                            }

                            ShareLink(
                                item: ClubInviteCopy.shareText(clubName: liveBundle.club.name, code: code, german: german),
                                subject: Text(ClubInviteCopy.shareSubject(clubName: liveBundle.club.name, german: german)),
                                message: Text(ClubInviteCopy.shareMessage(code: code, german: german))
                            ) {
                                VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
                                    HStack(spacing: KuroDesignSpacing.md) {
                                        Text(KuroLocale.text("Share the invite", "Einladung teilen"))
                                            .font(.kuroButtonLabel(weight: .medium))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Image(systemName: "square.and.arrow.up")
                                            .font(.kuroMeta())
                                            .accessibilityHidden(true)
                                    }
                                    Rectangle().frame(height: 1).accessibilityHidden(true)
                                }
                                .foregroundStyle(Color.kuroInk)
                                .frame(minHeight: 52, alignment: .bottom)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(KuroPressStyle())

                            Button {
                                guard actionScope.isCurrent(origin, session: clubs.accountSession) else { return }
                                KuroAccessibility.impactHaptic(.light)
                                let resolvedCrest = ClubCrestStore.resolvedCrest(server: liveBundle.club.crest, clubId: liveBundle.club.id)
                                KuroShareCardRenderer.presentClubInviteCard(
                                    clubName: liveBundle.club.name,
                                    description: liveBundle.club.description,
                                    inviteCode: code,
                                    crest: resolvedCrest,
                                    german: german
                                )
                            } label: {
                                VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
                                    HStack(spacing: KuroDesignSpacing.md) {
                                        Text(KuroLocale.text("Share invite card", "Einladungskarte teilen"))
                                            .font(.kuroButtonLabel(weight: .medium))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Image(systemName: "rectangle.portrait.on.rectangle.portrait")
                                            .font(.kuroMeta())
                                            .accessibilityHidden(true)
                                    }
                                    Rectangle().frame(height: 1).accessibilityHidden(true)
                                }
                                .foregroundStyle(Color.kuroInk)
                                .frame(minHeight: 52, alignment: .bottom)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(KuroPressStyle())
                        }

                        hairline
                    } else {
                        // Members get no code from the server: say who can invite instead of a dead end.
                        VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
                            KuroSectionHeader(KuroLocale.text("Invite", "Einladen"), size: .title)
                            Text(KuroLocale.text("Ask an owner or admin for the invite code.",
                                                 "Frag Inhaber:in oder Admin nach dem Einladungscode."))
                                .font(.kuroBody(weight: .light))
                                .foregroundStyle(Color.kuroInkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        hairline
                    }

                    // Members
                    VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
                        KuroSectionHeader(
                            ClubsListCardRules.memberCountText(liveBundle.member_count, german: german)
                                ?? KuroLocale.text("Members", "Mitglieder"),
                            size: .title
                        )

                        if let roleError {
                            ClubInlineError(text: roleError)
                        }

                        ForEach(Array(liveBundle.members.enumerated()), id: \.element.user_id) { _, member in
                            memberRow(member, origin: origin)
                        }
                    }

                    hairline

                    // Leave & Report
                    VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
                        if let leaveErrorText {
                            ClubInlineError(text: leaveErrorText)
                        }

                        if !isOwner {
                            KuroInkButton(
                                KuroLocale.text("Report club", "Club melden"),
                                role: .secondary
                            ) {
                                reportContext = Self.clubReportContext(bundle: liveBundle, german: german)
                                showReportSheet = true
                            }
                            .disabled(isLeaving || isSavingSettings || isUpdatingRole || isRemovingMember)
                        }

                        KuroInkButton(KuroLocale.text("Leave club", "Club verlassen"), role: .destructive, isLoading: isLeaving) {
                            leaveConfirmMessage = computeLeaveMessage()
                            showLeaveConfirm = true
                        }
                        .disabled(isLeaving || isSavingSettings || isUpdatingRole || isRemovingMember)
                        .alert(KuroLocale.text("Leave this club?", "Club verlassen?"), isPresented: $showLeaveConfirm) {
                            Button(KuroLocale.text("Leave", "Verlassen"), role: .destructive) { leaveClub(origin: origin) }
                            Button(KuroLocale.text("Cancel", "Abbrechen"), role: .cancel) { }
                        } message: {
                            Text(leaveConfirmMessage)
                        }
                    }
                }
                .padding(.horizontal, KuroDesignSpacing.padding)
                .padding(.top, KuroDesignSpacing.md)
                .padding(.bottom, KuroDesignSpacing.xxl)
                .kuroReadableWidth()
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.kuroCanvasPage)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(KuroLocale.text("Done", "Fertig")) {
                        if isSettingsDirty {
                            confirmDiscard = true
                        } else {
                            onDismiss()
                            dismiss()
                        }
                    }
                    .font(.kuroBody(weight: .semibold))
                    .tint(Color.kuroInk)
                }
            }
            .alert(
                KuroLocale.text("Transfer club ownership?", "Inhaberschaft übertragen?"),
                isPresented: Binding(
                    get: { transferCandidate != nil },
                    set: { if !$0 { transferCandidate = nil } }
                ),
                presenting: transferCandidate
            ) { candidate in
                Button(KuroLocale.text("Transfer Ownership", "Inhaberschaft übertragen"), role: .destructive) {
                    changeRole(candidate, to: "owner", origin: origin)
                }
                Button(KuroLocale.text("Cancel", "Abbrechen"), role: .cancel) {
                    transferCandidate = nil
                }
            } message: { candidate in
                let name = memberDisplayName(candidate)
                Text(KuroLocale.text(
                    "\(name) becomes the owner of this club and you become an admin.",
                    "\(name) wird Inhaber:in dieses Clubs und du wirst Admin."
                ))
            }
            .alert(
                KuroLocale.text("Remove member from club?", "Mitglied aus Club entfernen?"),
                isPresented: Binding(
                    get: { removeCandidate != nil },
                    set: { if !$0 { removeCandidate = nil } }
                ),
                presenting: removeCandidate
            ) { candidate in
                Button(KuroLocale.text("Remove", "Entfernen"), role: .destructive) {
                    removeMember(candidate, origin: origin)
                }
                Button(KuroLocale.text("Cancel", "Abbrechen"), role: .cancel) {
                    removeCandidate = nil
                }
            } message: { candidate in
                let name = memberDisplayName(candidate)
                Text(KuroLocale.text(
                    "\(name) will be removed and prevented from rejoining this club.",
                    "\(name) wird entfernt und kann diesem Club vorerst nicht wieder beitreten."
                ))
            }
            .alert(
                KuroLocale.text("Block user?", "Nutzer blockieren?"),
                isPresented: Binding(
                    get: { blockCandidate != nil },
                    set: { if !$0 { blockCandidate = nil } }
                ),
                presenting: blockCandidate
            ) { candidate in
                Button(KuroLocale.text("Block", "Blockieren"), role: .destructive) {
                    blockMember(candidate, origin: origin)
                }
                Button(KuroLocale.text("Cancel", "Abbrechen"), role: .cancel) {
                    blockCandidate = nil
                }
            } message: { candidate in
                let name = memberDisplayName(candidate)
                Text(KuroLocale.text(
                    "You will no longer see thoughts or activity from \(name).",
                    "Kommentare und Aktivitäten von \(name) werden für dich ausgeblendet."
                ))
            }
            .sheet(isPresented: $showReportSheet) {
                ContactSheet(reportContext: reportContext)
                    .environment(\.shellPageLifetime, nil)
            }
            .kuroNavigationLayer("club.report", isPresented: $showReportSheet)
            .alert(
                liveBundle.club.is_archived
                    ? KuroLocale.text("Unarchive club?", "Club reaktivieren?")
                    : KuroLocale.text("Archive club?", "Club archivieren?"),
                isPresented: $showArchiveConfirm
            ) {
                Button(
                    liveBundle.club.is_archived
                        ? KuroLocale.text("Unarchive", "Reaktivieren")
                        : KuroLocale.text("Archive", "Archivieren"),
                    role: liveBundle.club.is_archived ? nil : .destructive
                ) {
                    toggleArchive(origin: origin)
                }
                Button(KuroLocale.text("Cancel", "Abbrechen"), role: .cancel) {}
            } message: {
                Text(liveBundle.club.is_archived
                     ? KuroLocale.text("Members will be able to post, vote, and add titles again.",
                                       "Mitglieder können wieder Notizen schreiben, abstimmen und Titel hinzufügen.")
                     : KuroLocale.text("Archiving makes the club read-only until unarchived.",
                                       "Durch Archivieren wird der Club schreibgeschützt, bis er wieder aktiviert wird."))
            }
        }
        // A tool over the club page (N7/N8): visible grabber and Done; unsaved settings or busy writes guard dismissal.
        .presentationDragIndicator(.visible)
        .kuroDiscardGuard(
            isDirty: isSettingsDirty,
            isBusy: isLeaving || isSavingSettings || isUpdatingRole || isRemovingMember,
            isConfirming: $confirmDiscard
        ) {
            onDismiss()
            dismiss()
        }
        .onAppear { actionScope.activate(session: clubs.accountSession) }
        .onDisappear { actionScope.deactivate(); isLeaving = false; isSavingSettings = false; isUpdatingRole = false; isRemovingMember = false }
    }

    private var hairline: some View {
        Rectangle().fill(Color.kuroHairline).frame(height: 1)
    }

    private func memberRow(_ member: ClubMember, origin: AccountActionScope.Ticket?) -> some View {
        let label = memberDisplayName(member)
        let isYou = member.user_id == identity.currentUserId
        let role = roleLabel(member.role)
        let busy = isUpdatingRole || isRemovingMember
        let canManageRoles = isOwner && !isYou && !busy
        let canRemove = !isYou && !busy && ((isOwner && member.role != "owner") || (liveBundle.my_role == "admin" && member.role == "member"))
        let isBlocked = social?.isBlocked(member.user_id) == true
        let summary = HStack(spacing: KuroDesignSpacing.md) {
            Text(String(label.prefix(1)).uppercased())
                .font(.kuroCustom(13, weight: .semibold, relativeTo: .footnote, maxSize: 22))
                .foregroundStyle(Color.kuroInk)
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.kuroCanvasQuiet))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(isYou ? KuroLocale.text("\(label) (you)", "\(label) (du)") : label)
                    .font(.kuroBody(weight: .medium))
                    .foregroundStyle(Color.kuroInk)
                if let joined = joinedLabel(member.joined_at) {
                    Text(joined)
                        .font(.kuroMeta())
                        .foregroundStyle(Color.kuroInkQuiet)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let role {
                Text(role)
                    .font(.kuroMeta(weight: member.role == "owner" ? .semibold : .regular))
                    .foregroundStyle(member.role == "owner" ? Color.kuroInk : Color.kuroInkSecondary)
            }
        }
        .accessibilityElement(children: .combine)

        return HStack(spacing: KuroDesignSpacing.xs) {
            summary
            if !isYou && !busy {
                Menu {
                    if canManageRoles {
                        if member.role == "member" {
                            Button(KuroLocale.text("Promote to Admin", "Zum Admin ernennen")) {
                                changeRole(member, to: "admin", origin: origin)
                            }
                        } else if member.role == "admin" {
                            Button(KuroLocale.text("Demote to Member", "Zu Mitglied herabstufen")) {
                                changeRole(member, to: "member", origin: origin)
                            }
                        }
                        Button(KuroLocale.text("Transfer Ownership", "Inhaberschaft übertragen"), role: .destructive) {
                            transferCandidate = member
                        }
                        Divider()
                    }
                    if canRemove {
                        Button(KuroLocale.text("Remove from club", "Aus Club entfernen"), role: .destructive) {
                            removeCandidate = member
                        }
                        Divider()
                    }
                    Button {
                        reportContext = Self.memberReportContext(
                            bundle: liveBundle,
                            member: member,
                            displayName: label,
                            german: KuroLocale.isGerman
                        )
                        showReportSheet = true
                    } label: {
                        Label(KuroLocale.text("Report member", "Mitglied melden"), systemImage: "flag")
                    }
                    if social != nil {
                        if isBlocked {
                            Button {
                                unblockMember(member, origin: origin)
                            } label: {
                                Label(KuroLocale.text("Unblock user", "Blockierung aufheben"), systemImage: "hand.raised.slash")
                            }
                        } else {
                            Button(role: .destructive) {
                                blockCandidate = member
                            } label: {
                                Label(KuroLocale.text("Block user", "Nutzer blockieren"), systemImage: "hand.raised")
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.kuroMeta(weight: .semibold))
                        .foregroundStyle(Color.kuroInkSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(KuroLocale.text("Manage \(label)", "\(label) verwalten"))
            }
        }
        .frame(minHeight: 44)
    }

    @ViewBuilder
    private func clubSettingsEditor(origin: AccountActionScope.Ticket?, german: Bool) -> some View {
        VStack(alignment: .leading, spacing: KuroDesignSpacing.md) {
            KuroSectionHeader(KuroLocale.text("Club settings", "Club-Einstellungen"), size: .title)

            VStack(alignment: .leading, spacing: 6) {
                Text(KuroLocale.text("Name", "Name"))
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(Color.kuroInkSecondary)
                TextField(KuroLocale.text("Club name", "Clubname"), text: $editedName)
                    .font(.kuroBody(weight: .regular))
                    .foregroundStyle(Color.kuroInk)
                    .padding(.horizontal, KuroDesignSpacing.md)
                    .frame(minHeight: 44)
                    .background(
                        RoundedRectangle(cornerRadius: KuroRadius.sm, style: .continuous)
                            .fill(Color.kuroCanvasQuiet)
                    )
                    .accessibilityIdentifier("club.settings.name")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(KuroLocale.text("Description", "Beschreibung"))
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(Color.kuroInkSecondary)
                TextField(KuroLocale.text("Optional description", "Optionale Beschreibung"), text: $editedDescription, axis: .vertical)
                    .font(.kuroBody(weight: .regular))
                    .foregroundStyle(Color.kuroInk)
                    .lineLimit(2...5)
                    .padding(KuroDesignSpacing.md)
                    .frame(minHeight: 44)
                    .background(
                        RoundedRectangle(cornerRadius: KuroRadius.sm, style: .continuous)
                            .fill(Color.kuroCanvasQuiet)
                    )
                    .accessibilityIdentifier("club.settings.description")
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(KuroLocale.text("Club emblem", "Club-Emblem"))
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(Color.kuroInkSecondary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(ClubCrest.allCases) { crest in
                            let selected = editedCrest == crest
                            Button {
                                KuroAccessibility.selectionHaptic()
                                editedCrest = crest
                            } label: {
                                VStack(spacing: 5) {
                                    ZStack {
                                        Circle()
                                            .fill(selected ? Color.kuroControlInk : Color.kuroControlFill)
                                            .frame(width: 44, height: 44)
                                        if let symbol = crest.symbolName {
                                            Image(systemName: symbol)
                                                .font(.system(size: 15, weight: .medium))
                                                .foregroundStyle(selected ? Color.white : Color.kuroControlInk)
                                        } else {
                                            ClubKnot()
                                                .stroke(selected ? Color.white : Color.kuroControlInk, lineWidth: 1.0)
                                                .frame(width: 22, height: 22)
                                                .rotationEffect(.degrees(-12))
                                        }
                                    }
                                    Text(crest.label(german: german))
                                        .font(.kuroCustom(11, weight: selected ? .semibold : .regular, relativeTo: .caption2, maxSize: 18))
                                        .foregroundStyle(selected ? Color.kuroInk : Color.kuroInkSecondary)
                                }
                                .frame(minWidth: 52, minHeight: 60)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(KuroPressStyle(pressedScale: 0.95))
                            .accessibilityLabel(crest.label(german: german))
                            .accessibilityAddTraits(selected ? [.isSelected] : [])
                        }
                    }
                }
                .kuroSwipeExclusionZone()
            }

            if isOwner {
                VStack(alignment: .leading, spacing: 6) {
                    Text(KuroLocale.text("Sharing", "Teilen"))
                        .font(.kuroMeta(weight: .medium))
                        .foregroundStyle(Color.kuroInkSecondary)

                    HStack(spacing: 8) {
                        ForEach(["private", "status", "progress"], id: \.self) { level in
                            let selected = editedSharingLevel == level
                            Button {
                                KuroAccessibility.selectionHaptic()
                                editedSharingLevel = level
                            } label: {
                                Text(ClubsListCardRules.audienceLabel(sharingLevel: level, german: german))
                                    .font(.kuroMeta(weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? Color.white : Color.kuroInk)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 36)
                                    .background(Capsule().fill(selected ? Color.kuroInk : Color.kuroCanvasQuiet))
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(KuroPressStyle(pressedScale: 0.96))
                            .accessibilityAddTraits(selected ? [.isSelected] : [])
                        }
                    }

                    Text(ClubCopy.sharingDescription(editedSharingLevel, german: german))
                        .font(.kuroMeta())
                        .foregroundStyle(Color.kuroInkQuiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !isNameValid {
                Text(KuroLocale.text("Club name must be 2 to 60 characters.", "Clubname muss 2 bis 60 Zeichen lang sein."))
                    .font(.kuroMeta())
                    .foregroundStyle(Color.kuroError)
            } else if !isDescriptionValid {
                Text(KuroLocale.text("Description must be 500 characters or fewer.", "Beschreibung darf höchstens 500 Zeichen haben."))
                    .font(.kuroMeta())
                    .foregroundStyle(Color.kuroError)
            }

            if let settingsError {
                ClubInlineError(text: settingsError)
            } else if settingsSavedBanner {
                Text(KuroLocale.text("Saved.", "Gespeichert."))
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(Color.kuroInkSecondary)
            }

            KuroInkButton(
                KuroLocale.text("Save changes", "Änderungen sichern"),
                isLoading: isSavingSettings
            ) {
                saveSettings(origin: origin)
            }
            .disabled(!isSettingsDirty || !isNameValid || !isDescriptionValid || isSavingSettings)
            .opacity(!isSettingsDirty || !isNameValid || !isDescriptionValid ? 0.45 : 1)

            if isOwner {
                KuroInkButton(
                    liveBundle.club.is_archived
                        ? KuroLocale.text("Unarchive club", "Club reaktivieren")
                        : KuroLocale.text("Archive club", "Club archivieren"),
                    role: liveBundle.club.is_archived ? .primary : .destructive
                ) {
                    showArchiveConfirm = true
                }
                .disabled(isSavingSettings || isUpdatingRole)
            }
        }
    }

    private func saveSettings(origin: AccountActionScope.Ticket?) {
        guard actionScope.isCurrent(origin, session: clubs.accountSession),
              canEditClub, isSettingsDirty, isNameValid, isDescriptionValid, !isSavingSettings else { return }
        let nameArg = trimmedName != liveBundle.club.name ? trimmedName : nil
        let descArg: String? = trimmedDescription != baselineDescription ? trimmedDescription : nil
        let crestArg = editedCrest != baselineCrest ? editedCrest.rawValue : nil
        let sharingArg = (isOwner && editedSharingLevel != liveBundle.club.sharing_level) ? editedSharingLevel : nil

        isSavingSettings = true
        settingsError = nil
        settingsSavedBanner = false

        actionScope.launch(origin: origin, session: clubs.accountSession) { ticket in
            do {
                try await clubs.updateClubSettings(
                    clubId: clubId,
                    name: nameArg,
                    description: descArg,
                    sharingLevel: sharingArg,
                    crest: crestArg,
                    isArchived: nil
                )
                let refreshed = try? await clubs.refreshClubBundle(clubId: clubId)
                guard actionScope.isCurrent(ticket, session: clubs.accountSession) else { return }
                if let refreshed {
                    liveBundle = refreshed
                    editedName = refreshed.club.name
                    editedDescription = refreshed.club.description ?? ""
                    editedCrest = ClubCrestStore.resolvedCrest(server: refreshed.club.crest, clubId: refreshed.club.id)
                    editedSharingLevel = refreshed.club.sharing_level
                }
                settingsSavedBanner = true
                KuroAccessibility.successHaptic()
                onUpdated?()
            } catch {
                guard actionScope.isCurrent(ticket, session: clubs.accountSession) else { return }
                guard !(error is CancellationError) else { return }
                settingsError = KuroLocale.text(
                    "Couldn't save club settings. Try again.",
                    "Einstellungen konnten nicht gespeichert werden. Versuch es noch einmal."
                )
                KuroAccessibility.errorHaptic()
            }
            if actionScope.isCurrent(ticket, session: clubs.accountSession) {
                isSavingSettings = false
            }
        }
    }

    private func toggleArchive(origin: AccountActionScope.Ticket?) {
        guard actionScope.isCurrent(origin, session: clubs.accountSession), isOwner, !isSavingSettings else { return }
        let targetArchived = !liveBundle.club.is_archived
        isSavingSettings = true
        settingsError = nil
        actionScope.launch(origin: origin, session: clubs.accountSession) { ticket in
            do {
                try await clubs.updateClubSettings(clubId: clubId, isArchived: targetArchived)
                let refreshed = try? await clubs.refreshClubBundle(clubId: clubId)
                guard actionScope.isCurrent(ticket, session: clubs.accountSession) else { return }
                if let refreshed {
                    liveBundle = refreshed
                }
                KuroAccessibility.successHaptic()
                onUpdated?()
            } catch {
                guard actionScope.isCurrent(ticket, session: clubs.accountSession) else { return }
                guard !(error is CancellationError) else { return }
                settingsError = KuroLocale.text(
                    "Couldn't update club status. Try again.",
                    "Club-Status konnte nicht geändert werden. Versuch es noch einmal."
                )
                KuroAccessibility.errorHaptic()
            }
            if actionScope.isCurrent(ticket, session: clubs.accountSession) {
                isSavingSettings = false
            }
        }
    }

    private func changeRole(_ member: ClubMember, to role: String, origin: AccountActionScope.Ticket?) {
        transferCandidate = nil
        guard actionScope.isCurrent(origin, session: clubs.accountSession), isOwner, !isUpdatingRole else { return }
        isUpdatingRole = true
        roleError = nil
        actionScope.launch(origin: origin, session: clubs.accountSession) { ticket in
            do {
                try await clubs.updateMemberRole(clubId: clubId, targetUserId: member.user_id, role: role)
                let refreshed = try? await clubs.refreshClubBundle(clubId: clubId)
                guard actionScope.isCurrent(ticket, session: clubs.accountSession) else { return }
                if let refreshed {
                    liveBundle = refreshed
                }
                KuroAccessibility.successHaptic()
                onUpdated?()
            } catch {
                guard actionScope.isCurrent(ticket, session: clubs.accountSession) else { return }
                guard !(error is CancellationError) else { return }
                roleError = KuroLocale.text(
                    "Couldn't update member role. Try again.",
                    "Rolle konnte nicht geändert werden. Versuch es noch einmal."
                )
                KuroAccessibility.errorHaptic()
            }
            if actionScope.isCurrent(ticket, session: clubs.accountSession) {
                isUpdatingRole = false
            }
        }
    }

    private func removeMember(_ member: ClubMember, origin: AccountActionScope.Ticket?) {
        removeCandidate = nil
        guard actionScope.isCurrent(origin, session: clubs.accountSession), !isRemovingMember else { return }
        isRemovingMember = true
        roleError = nil
        actionScope.launch(origin: origin, session: clubs.accountSession) { ticket in
            do {
                try await clubs.removeClubMember(clubId: clubId, userId: member.user_id)
                let refreshed = try? await clubs.refreshClubBundle(clubId: clubId)
                guard actionScope.isCurrent(ticket, session: clubs.accountSession) else { return }
                if let refreshed {
                    liveBundle = refreshed
                }
                KuroAccessibility.successHaptic()
                onUpdated?()
            } catch {
                guard actionScope.isCurrent(ticket, session: clubs.accountSession) else { return }
                guard !(error is CancellationError) else { return }
                roleError = KuroLocale.text(
                    "Couldn't remove member. Try again.",
                    "Mitglied konnte nicht entfernt werden. Versuch es noch einmal."
                )
                KuroAccessibility.errorHaptic()
            }
            if actionScope.isCurrent(ticket, session: clubs.accountSession) {
                isRemovingMember = false
            }
        }
    }

    private func blockMember(_ member: ClubMember, origin: AccountActionScope.Ticket?) {
        blockCandidate = nil
        guard let social, actionScope.isCurrent(origin, session: clubs.accountSession) else { return }
        roleError = nil
        actionScope.launch(origin: origin, session: clubs.accountSession) { ticket in
            do {
                try await social.blockUser(userId: member.user_id, displayName: member.display_name)
                guard actionScope.isCurrent(ticket, session: clubs.accountSession) else { return }
                KuroAccessibility.successHaptic()
            } catch {
                guard actionScope.isCurrent(ticket, session: clubs.accountSession), !(error is CancellationError) else { return }
                roleError = KuroLocale.text(
                    "Couldn't block user. Try again.",
                    "Nutzer konnte nicht blockiert werden. Versuch es noch einmal."
                )
                KuroAccessibility.errorHaptic()
            }
        }
    }

    private func unblockMember(_ member: ClubMember, origin: AccountActionScope.Ticket?) {
        guard let social, actionScope.isCurrent(origin, session: clubs.accountSession) else { return }
        roleError = nil
        actionScope.launch(origin: origin, session: clubs.accountSession) { ticket in
            do {
                try await social.unblockUser(userId: member.user_id)
                guard actionScope.isCurrent(ticket, session: clubs.accountSession) else { return }
                KuroAccessibility.successHaptic()
            } catch {
                guard actionScope.isCurrent(ticket, session: clubs.accountSession), !(error is CancellationError) else { return }
                roleError = KuroLocale.text(
                    "Couldn't unblock user. Try again.",
                    "Blockierung konnte nicht aufgehoben werden. Versuch es noch einmal."
                )
                KuroAccessibility.errorHaptic()
            }
        }
    }

    private static func memberReportContext(
        bundle: ClubBundle,
        member: ClubMember,
        displayName: String,
        german: Bool
    ) -> String {
        if german {
            return "Meldung zu einem Club-Mitglied:\nClub: \(bundle.club.name) (\(bundle.club.id))\nMitglied: \(displayName) (\(member.user_id))\n\nGrund:"
        }
        return "Report about a club member:\nClub: \(bundle.club.name) (\(bundle.club.id))\nMember: \(displayName) (\(member.user_id))\n\nReason:"
    }

    private static func clubReportContext(bundle: ClubBundle, german: Bool) -> String {
        if german {
            return "Meldung zu einem Club:\nClub: \(bundle.club.name) (\(bundle.club.id))\n\nGrund:"
        }
        return "Report about a club:\nClub: \(bundle.club.name) (\(bundle.club.id))\n\nReason:"
    }

    private func roleLabel(_ role: String) -> String? {
        switch role {
        case "owner": return KuroLocale.text("Owner", "Inhaber")
        case "admin": return KuroLocale.text("Admin", "Admin")
        default: return nil
        }
    }

    private func computeLeaveMessage() -> String {
        ClubLeaveCopy.message(clubName: liveBundle.club.name, myRole: liveBundle.my_role,
                              memberCount: liveBundle.member_count, members: liveBundle.members,
                              german: KuroLocale.isGerman)
    }

    private func leaveClub(origin: AccountActionScope.Ticket?) {
        guard actionScope.isCurrent(origin, session: clubs.accountSession) else { return }
        isLeaving = true
        leaveErrorText = nil
        onLeaving?(true)
        actionScope.launch(origin: origin, session: clubs.accountSession) { ticket in
            do {
                try await clubs.leaveClub(clubId: clubId)
                guard actionScope.isCurrent(ticket, session: clubs.accountSession) else { return }
                KuroAccessibility.successHaptic()
                dismiss()
            } catch {
                guard actionScope.isCurrent(ticket, session: clubs.accountSession) else { return }
                onLeaving?(false)
                if (error as? ClubError) == .notAMember {
                    leaveErrorText = KuroLocale.text("You're no longer a member of this club.", "Du bist nicht mehr Mitglied dieses Clubs.")
                } else {
                    leaveErrorText = KuroLocale.text("Couldn't leave the club. Try again.", "Der Club konnte nicht verlassen werden. Versuch es noch einmal.")
                }
                KuroAccessibility.errorHaptic()
            }
            if actionScope.isCurrent(ticket, session: clubs.accountSession) { isLeaving = false }
        }
    }

    private func memberDisplayName(_ member: ClubMember) -> String {
        let trimmed = member.display_name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? KuroLocale.text("Member", "Mitglied") : trimmed
    }

    private func joinedLabel(_ raw: String) -> String? {
        guard let date = Self.isoWithFractional.date(from: raw) ?? Self.iso.date(from: raw) else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.locale = KuroLocale.locale
        let relative = formatter.localizedString(for: date, relativeTo: Date())
        return KuroLocale.text("Joined \(relative)", "Beigetreten \(relative)")
    }
}
