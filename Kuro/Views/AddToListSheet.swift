import KuroCore
import KuroLibrary
import SwiftUI

// MARK: - Add To List Sheet

struct AddToListSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @Environment(LibraryActions.self) private var libraryActions
    @Environment(NetworkMonitor.self) private var networkMonitor
    @Environment(LibraryTagsStore.self) private var libraryTags: LibraryTagsStore?
    @Environment(CustomListsStore.self) private var customLists: CustomListsStore?
    @State private var actionScope = AccountActionScope()
    let media: any MediaDisplayable
    /// The status a title that is not on the list starts at (`TrackingEditorRequest.initialStatus`).
    /// The baseline stays the plain Planned draft, so a preset counts as unsaved input (N7 guard).
    var initialStatus: ListStatus? = nil
    /// Test seam: renders the editor in one language regardless of the device (nil = the device language).
    var forcedGerman: Bool? = nil
    /// Status, progress, score (1...10, 0 = unrated) and notes as the editor shows them.
    @State private var draft = TrackingDraft(entry: nil)
    /// The draft as the editor was filled: anything else is unsaved input (N7).
    @State private var baseline = TrackingDraft(entry: nil)
    @State private var confirmDiscard = false
    @State private var isEditingProgress = false
    @State private var isExistingEntry: Bool = false
    @State private var isSaving: Bool = false
    @State private var saveError: String? = nil

    // Inline Tags & Custom Lists (unified organization)
    @State private var originalTags: [String] = []
    @State private var originalListIds: Set<UUID> = []
    @State private var editedTags: [String] = []
    @State private var editedListIds: Set<UUID> = []
    @State private var orgSnapshotTaken = false
    @State private var newTagInput = ""
    @State private var orgExpanded = false
    @State private var orgError: OrganiseError? = nil

    private struct EditorIdentity: Equatable {
        let media: MediaKey
        let origin: AccountActionScope.Ticket?
    }

    private var mediaType: String {
        media.kind.rawValue
    }

    private var maxProgress: Int {
        let total = media.episodes ?? media.chapters ?? 0
        return max(0, total)
    }

    private var showsProgress: Bool {
        draft.status == .current
            || draft.status == .repeating
            || (draft.status == .completed && (maxProgress > 0 || draft.progress > 0))
    }

    private var german: Bool { forcedGerman ?? KuroLocale.isGerman }

    /// The repeat count shows for a finished or repeated title, or whenever it already holds a value.
    private var showsRepeat: Bool {
        draft.status == .completed || draft.status == .repeating || draft.repeatCount > 0
    }

    private var progressUnitLabel: String {
        switch (mediaType == "manga", german) {
        case (true, false): return "chapters"
        case (true, true): return "Kapiteln"
        case (false, false): return "episodes"
        case (false, true): return "Folgen"
        }
    }

    private func statusLabel(_ status: ListStatus) -> String {
        if status == .repeating {
            switch (media.kind, german) {
            case (.manga, false): return "Rereading"
            case (.manga, true): return "Lese ich erneut"
            case (.anime, false): return "Rewatching"
            case (.anime, true): return "Schaue ich erneut"
            }
        }
        return FolioStatus(listStatus: status).title(medium: media.kind, german: german)
    }

    private var offlineMutationMessage: String {
        german ? "Du bist offline. Verbinde dich, um deine Liste zu ändern." : "You're offline. Reconnect to update your list."
    }

    private var mutationStatusMessage: String? {
        if !networkMonitor.isConnected { return offlineMutationMessage }
        return saveError
    }

    private var mutationStatusColor: Color {
        networkMonitor.isConnected ? .kuroDestructiveInk : .kuroInkSecondary
    }

    private var scoreLabel: String {
        AddToListCopy.scoreWord(draft.score, german: german)
    }

    private var showsOrganise: Bool {
        libraryTags?.isEnabled == true && customLists?.isEnabled == true
    }

    private var orgDelta: TitleOrganisationDelta {
        .between(
            key: media.libraryKey,
            originalTags: originalTags,
            editedTags: editedTags,
            originalListIds: originalListIds,
            editedListIds: editedListIds
        )
    }

    private var hasPendingTagDraft: Bool {
        !newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Unsaved input (N7): swipe-down is blocked and ✕ asks "Discard changes?" first.
    private var isDirty: Bool {
        draft.hasChanges(from: baseline)
            || (orgSnapshotTaken && (!orgDelta.isEmpty || hasPendingTagDraft))
    }

    /// ✕ / Cancel: a clean editor closes; unsaved input asks first.
    private func cancel() {
        switch KuroDiscardGuard.cancelStep(isDirty: isDirty) {
        case .close: dismiss()
        case .confirm: confirmDiscard = true
        }
    }

    var body: some View {
        let origin = actionScope.capture(session: libraryActions.accountSession)
        return GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    SpreadHeroSection(media: media, containerWidth: geometry.size.width, german: german)

                    SpreadStatusRow(
                        selectedStatus: $draft.status,
                        mediaType: mediaType,
                        statusLabel: statusLabel
                    )

                    EditorialLayout.divider()
                        .padding(.horizontal, KuroSpacing.lg)

                    if showsProgress {
                        SpreadProgressSection(
                            progress: $draft.progress,
                            isEditing: $isEditingProgress,
                            maxProgress: maxProgress,
                            unitLabel: progressUnitLabel,
                            german: german,
                            isManga: media.kind == .manga,
                            hasHalfUnit: $draft.hasHalfUnit,
                            volumesProgress: $draft.volumesProgress
                        )

                        EditorialLayout.divider()
                            .padding(.horizontal, KuroSpacing.lg)
                    }

                    SpreadScoreSection(score: $draft.score, scoreLabel: scoreLabel, german: german)

                    EditorialLayout.divider()
                        .padding(.horizontal, KuroSpacing.lg)

                    SpreadDatesSection(startedOn: $draft.startedOn, finishedOn: $draft.finishedOn, known: draft.datesKnown, german: german)

                    EditorialLayout.divider()
                        .padding(.horizontal, KuroSpacing.lg)

                    if showsRepeat {
                        SpreadRepeatSection(count: $draft.repeatCount, known: draft.datesKnown, medium: media.kind, german: german)

                        EditorialLayout.divider()
                            .padding(.horizontal, KuroSpacing.lg)
                    }

                    SpreadNotesSection(notes: $draft.notes, german: german)

                    if showsOrganise {
                        EditorialLayout.divider()
                            .padding(.horizontal, KuroSpacing.lg)

                        SpreadOrganiseSection(
                            tags: $editedTags,
                            listIds: $editedListIds,
                            newTag: $newTagInput,
                            expanded: $orgExpanded,
                            error: $orgError,
                            lists: customLists?.lists ?? [],
                            german: german,
                            onAddTag: addInlineTag
                        )
                    }

                    Color.clear.frame(height: KuroSpacing.xl)
                }
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                SpreadSaveDock(
                    german: german,
                    isExistingEntry: isExistingEntry,
                    isSaving: isSaving,
                    isOffline: !networkMonitor.isConnected,
                    mutationMessage: mutationStatusMessage,
                    mutationColor: mutationStatusColor,
                    onSave: { saveToList(origin: origin) },
                    onRemove: { removeFromList(origin: origin) }
                )
            }
            .overlay(alignment: .topTrailing) {
                Button {
                    KuroAccessibility.impactHaptic(.light)
                    cancel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.kuroCustom(15, weight: .medium, relativeTo: .body, maxSize: 22))
                        .foregroundStyle(Color.kuroInk)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Color.kuroWhite).overlay(Circle().strokeBorder(Color.kuroHairline, lineWidth: 0.5)))
                }
                .buttonStyle(KuroPressStyle())
                .accessibilityLabel(german ? "Schließen" : "Close")
                .accessibilityIdentifier("addToList.close")
                .padding(.trailing, 12)
                .padding(.top, 12)
            }
        }
        .background(Color.kuroCanvasPage)
        .presentationDragIndicator(.visible)
        .kuroDiscardGuard(isDirty: isDirty, isBusy: isSaving, isConfirming: $confirmDiscard) { dismiss() }
        .onAppear { actionScope.activate(session: libraryActions.accountSession) }
        .onDisappear { actionScope.deactivate(); isSaving = false }
        .task(id: EditorIdentity(media: media.libraryKey, origin: origin)) {
            guard actionScope.capture(session: libraryActions.accountSession) != nil, !Task.isCancelled else { return }
            // The Library projection is authoritative (kept current by the session refresh and
            // realtime hints): fill the editor from it without a network round trip.
            let entry = library.entry(for: media.libraryKey)
            isExistingEntry = entry != nil
            let loaded = library.loadState == .loaded
            baseline = TrackingDraft(entry: entry, projectionLoaded: loaded)
            draft = TrackingDraft(entry: entry, initialStatus: entry == nil ? initialStatus : nil, projectionLoaded: loaded)

            orgSnapshotTaken = false
            orgError = nil
            newTagInput = ""
            if showsOrganise, let libraryTags, let customLists {
                await libraryTags.load()
                await customLists.load()
                guard !Task.isCancelled, actionScope.isCurrent(origin, session: libraryActions.accountSession) else { return }
                let loadedTags = libraryTags.tags(for: media.libraryKey)
                let loadedListIds = Set(customLists.lists.filter { $0.items.contains(media.libraryKey) }.map(\.id))
                originalTags = loadedTags
                editedTags = loadedTags
                originalListIds = loadedListIds
                editedListIds = loadedListIds
                orgSnapshotTaken = true
                orgExpanded = !loadedTags.isEmpty || !loadedListIds.isEmpty
            }
        }
        .onChange(of: library.entry(for: media.libraryKey)?.datesKnown ?? false) { _, known in
            // The stored dates arrived after the editor opened on a cached row: unlock them without touching
            // anything the user already typed.
            guard known, !draft.datesKnown, let entry = library.entry(for: media.libraryKey) else { return }
            draft.adoptDates(from: entry)
            baseline.adoptDates(from: entry)
        }
        .onChange(of: library.loadState) { _, state in
            // The rows arrived while the editor was open on an untracked title: it is new, unlock its dates.
            guard state == .loaded else { return }
            let entry = library.entry(for: media.libraryKey)
            draft.adoptLoadedProjection(entry: entry)
            baseline.adoptLoadedProjection(entry: entry)
        }
        .onChange(of: networkMonitor.isConnected) { _, isConnected in
            if isConnected, saveError == offlineMutationMessage {
                saveError = nil
            }
        }
    }

    @discardableResult
    private func addInlineTag() -> Bool {
        orgError = nil
        guard let tag = LibraryTagRules.normalised(newTagInput) else {
            newTagInput = ""
            return true
        }
        guard LibraryTagRules.length(tag) <= LibraryTagRules.maxLength else {
            orgError = .tagTooLong
            return false
        }
        if editedTags.contains(where: { LibraryTagRules.key($0) == LibraryTagRules.key(tag) }) {
            newTagInput = ""
            return true
        }
        guard editedTags.count < LibraryTagRules.maxTags else {
            orgError = .tagLimit
            return false
        }
        editedTags.append(tag)
        newTagInput = ""
        return true
    }

    private func saveToList(origin: AccountActionScope.Ticket?) {
        guard actionScope.isCurrent(origin, session: libraryActions.accountSession) else { return }
        guard networkMonitor.isConnected else {
            saveError = offlineMutationMessage
            return
        }
        if showsOrganise, hasPendingTagDraft, !addInlineTag() {
            return
        }
        saveError = nil
        isSaving = true

        // One explicit edit of what the editor shows; the verdict is left as stored.
        let key = media.libraryKey
        let edit = draft.edit(maxProgress: maxProgress)
        let createIfMissing = draft.createIfMissing
        let pendingOrg = orgSnapshotTaken
            ? orgDelta
            : TitleOrganisationDelta.between(key: key, originalTags: [], editedTags: [],
                                             originalListIds: [], editedListIds: [])
        let needsLibraryWrite = !isExistingEntry || draft.hasChanges(from: baseline) || pendingOrg.isEmpty

        actionScope.launch(origin: origin, session: libraryActions.accountSession) { ticket in
            if needsLibraryWrite {
                let outcome = await libraryActions.apply(edit, to: key, createIfMissing: createIfMissing)
                guard actionScope.isCurrent(ticket, session: libraryActions.accountSession) else { return }
                if let error = outcome.error {
                    isSaving = false
                    saveError = friendlyListMutationMessage(error, isGerman: german)
                    return
                }
                isExistingEntry = true
                baseline = draft
            }
            if !pendingOrg.isEmpty, let libraryTags {
                let result = await libraryTags.saveOrganisation(pendingOrg)
                guard actionScope.isCurrent(ticket, session: libraryActions.accountSession) else { return }
                if case .failure(let error) = result {
                    isSaving = false
                    orgError = error
                    orgExpanded = true
                    saveError = OrganiseCopy.error(error, german: german)
                    return
                }
                originalTags = editedTags
                originalListIds = editedListIds
            }
            isSaving = false
            KuroAccessibility.successHaptic()
            dismiss()
        }
    }

    private func removeFromList(origin: AccountActionScope.Ticket?) {
        guard actionScope.isCurrent(origin, session: libraryActions.accountSession) else { return }
        guard networkMonitor.isConnected else {
            saveError = offlineMutationMessage
            return
        }
        saveError = nil
        isSaving = true
        let key = media.libraryKey
        actionScope.launch(origin: origin, session: libraryActions.accountSession) { ticket in
            let outcome = await libraryActions.remove(key)
            guard actionScope.isCurrent(ticket, session: libraryActions.accountSession) else { return }
            isSaving = false
            if let error = outcome.error {
                saveError = friendlyListMutationMessage(error, isGerman: german)
                return
            }
            KuroAccessibility.successHaptic()
            dismiss()
        }
    }
}

// MARK: - Hero Section

private struct SpreadHeroSection: View {
    let media: any MediaDisplayable
    let containerWidth: CGFloat
    let german: Bool

    private var heroHeight: CGFloat { min(300, max(200, floor(containerWidth * 0.66))) }

    private var metaText: String {
        var parts: [String] = media.year.isEmpty ? [] : [media.year]
        if let eps = media.episodes, eps > 0 {
            parts.append(german ? "\(eps) Folgen" : "\(eps) episodes")
        } else if let chs = media.chapters, chs > 0 {
            parts.append(german ? "\(chs) Kapitel" : "\(chs) chapters")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            KuroCachedAsyncImage(url: URL(string: media.imageURL ?? ""), maxPixelSize: 1100) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: containerWidth, height: heroHeight)
                        .clipped()
                case .failure, .empty:
                    Rectangle()
                        .fill(Color.kuroInk)
                @unknown default:
                    EmptyView()
                }
            }
            .accessibilityHidden(true)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .clear, location: 0.35),
                    .init(color: Color.kuroInk.opacity(0.78), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: KuroSpacing.xs) {
                Text(media.title)
                    .font(.kuroHeadline())
                    .foregroundStyle(Color.kuroWhite)
                    .lineLimit(3)
                    .accessibilityAddTraits(.isHeader)

                if !metaText.isEmpty {
                    Text(metaText)
                        .font(.kuroMeta())
                        .foregroundStyle(Color.kuroWhite.opacity(0.85))
                }
            }
            .padding(.horizontal, KuroDesignSpacing.padding)
            .padding(.bottom, KuroSpacing.lg)
            .padding(.trailing, 44)
        }
        .frame(height: heroHeight)
        .clipped()
    }
}

// MARK: - Status Pill Row

private struct SpreadStatusRow: View {
    @Binding var selectedStatus: ListStatus
    let mediaType: String
    let statusLabel: (ListStatus) -> String

    var body: some View {
        FlowLayout(spacing: KuroSpacing.sm) {
            ForEach(ListStatus.allCases, id: \.self) { status in
                let selected = selectedStatus == status
                Button {
                    selectedStatus = status
                    KuroAccessibility.impactHaptic(.light)
                } label: {
                    Text(statusLabel(status))
                        .font(.kuroMeta(weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.kuroWhite : Color.kuroInk)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(Capsule().fill(selected ? Color.kuroInk : Color.clear))
                        .overlay(Capsule().strokeBorder(selected ? Color.kuroInk : Color.kuroKeyRim, lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(KuroPressStyle())
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(.horizontal, KuroSpacing.lg)
        .padding(.vertical, KuroSpacing.lg)
    }
}

// MARK: - Progress Section

private struct SpreadProgressSection: View {
    @Binding var progress: Int
    @Binding var isEditing: Bool
    let maxProgress: Int
    let unitLabel: String
    let german: Bool
    let isManga: Bool
    @Binding var hasHalfUnit: Bool
    @Binding var volumesProgress: Int
    @FocusState private var fieldFocused: Bool

    private var canHalfUnit: Bool {
        isManga && (maxProgress == 0 || progress < maxProgress)
    }

    private var displayedProgress: String {
        if hasHalfUnit && canHalfUnit {
            return "\(progress).5"
        }
        return "\(progress)"
    }

    private var maxEditableProgress: Int {
        maxProgress > 0 ? maxProgress : 99_999
    }

    private var canIncrementProgress: Bool {
        progress < maxEditableProgress
    }

    private var progressRangeSummary: String {
        if maxProgress > 0 {
            return german ? "von \(maxProgress) \(unitLabel)" : "of \(maxProgress) \(unitLabel)"
        }
        return unitLabel
    }

    private var progressAccessibilityLabel: String {
        if maxProgress > 0 {
            return german ? "Fortschritt: \(displayedProgress) von \(maxProgress)" : "Progress: \(displayedProgress) of \(maxProgress)"
        }
        return german ? "Fortschritt: \(displayedProgress) \(unitLabel)" : "Progress: \(displayedProgress) \(unitLabel)"
    }

    var body: some View {
        VStack(spacing: KuroSpacing.sm) {
            if isEditing {
                TextField("", value: $progress, format: .number)
                    .font(.kuroCustom(34, weight: .light, design: .serif, relativeTo: .largeTitle, maxSize: 56))
                    .foregroundStyle(Color.kuroInk)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.center)
                    .frame(minWidth: 80)
                    .fixedSize()
                    .focused($fieldFocused)
                    .onAppear { fieldFocused = true }
                    .accessibilityLabel(german ? "Fortschritt" : "Progress")

                Button {
                    progress = min(max(0, progress), maxEditableProgress)
                    hasHalfUnit = false
                    isEditing = false
                } label: {
                    Text(german ? "Fertig" : "Done")
                        .font(.kuroMeta(weight: .semibold))
                        .foregroundStyle(Color.kuroInk)
                        .padding(.horizontal, KuroSpacing.md)
                        .frame(minHeight: 44)
                        .overlay(Capsule().strokeBorder(Color.kuroKeyRim, lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(KuroPressStyle())
            } else {
                Button {
                    isEditing = true
                } label: {
                    Text(displayedProgress)
                        .font(.kuroCustom(34, weight: .light, design: .serif, relativeTo: .largeTitle, maxSize: 56))
                        .foregroundStyle(Color.kuroInk)
                        .monospacedDigit()
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(progressAccessibilityLabel)
                .accessibilityHint(german ? "Zum Eingeben tippen" : "Tap to type a number")
            }

            HStack(spacing: 6) {
                Text(progressRangeSummary)
                if isManga && volumesProgress > 0 {
                    Text(verbatim: "·")
                    Text(german ? "Bd. \(volumesProgress)" : "Vol. \(volumesProgress)")
                        .monospacedDigit()
                }
            }
            .font(.kuroMeta())
            .foregroundStyle(Color.kuroInkSecondary)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.kuroHairline)
                        .frame(height: 2)
                    Capsule()
                        .fill(Color.kuroInk)
                        .frame(
                            width: maxProgress > 0
                                ? geo.size.width * CGFloat(min(progress, maxProgress)) / CGFloat(maxProgress)
                                : 0,
                            height: 2
                        )
                        .animation(KuroAnimation.fast, value: progress)
                }
            }
            .frame(height: 2)
            .padding(.horizontal, KuroSpacing.xxl)

            HStack(spacing: isManga ? KuroSpacing.lg : KuroSpacing.xxl) {
                Button {
                    progress = max(0, progress - 1)
                    hasHalfUnit = false
                    KuroAccessibility.impactHaptic(.light)
                } label: {
                    Image(systemName: "minus")
                        .font(.kuroCustom(15, weight: .medium, relativeTo: .body, maxSize: 22))
                        .foregroundStyle(Color.kuroInk)
                        .frame(width: 44, height: 44)
                        .overlay(Circle().strokeBorder(Color.kuroKeyRim, lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(KuroPressStyle())
                .disabled(progress <= 0)
                .accessibilityLabel(german ? "Eins weniger" : "One less")

                if isManga {
                    let halfActive = hasHalfUnit && canHalfUnit
                    Button {
                        hasHalfUnit.toggle()
                        KuroAccessibility.impactHaptic(.light)
                    } label: {
                        Text(verbatim: ".5")
                            .font(.kuroMeta(weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(halfActive ? Color.kuroWhite : Color.kuroInk)
                            .padding(.horizontal, 14)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(Capsule().fill(halfActive ? Color.kuroInk : Color.clear))
                            .overlay(Capsule().strokeBorder(halfActive ? Color.kuroInk : Color.kuroKeyRim, lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(KuroPressStyle())
                    .disabled(!canHalfUnit)
                    .opacity(canHalfUnit ? 1.0 : 0.35)
                    .accessibilityLabel(german ? "Halbes Kapitel (.5)" : "Half chapter (.5)")
                    .accessibilityAddTraits(halfActive ? [.isSelected] : [])
                }

                Button {
                    progress = min(maxEditableProgress, progress + 1)
                    hasHalfUnit = false
                    KuroAccessibility.impactHaptic(.light)
                } label: {
                    Image(systemName: "plus")
                        .font(.kuroCustom(15, weight: .medium, relativeTo: .body, maxSize: 22))
                        .foregroundStyle(Color.kuroInk)
                        .frame(width: 44, height: 44)
                        .overlay(Circle().strokeBorder(Color.kuroKeyRim, lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(KuroPressStyle())
                .disabled(!canIncrementProgress)
                .accessibilityLabel(german ? "Eins mehr" : "One more")
            }
            .padding(.top, KuroSpacing.xs)

            if isManga {
                volumeStepper
                    .padding(.top, KuroSpacing.xs)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, KuroSpacing.lg)
        .padding(.vertical, KuroSpacing.lg)
    }

    private var volumeStepper: some View {
        let title = german ? "Bände" : "Volumes"
        let controls = HStack(spacing: KuroSpacing.sm) {
            Button {
                volumesProgress = max(0, volumesProgress - 1)
                KuroAccessibility.impactHaptic(.light)
            } label: {
                Image(systemName: "minus")
                    .font(.kuroCustom(13, weight: .medium, relativeTo: .body, maxSize: 20))
                    .foregroundStyle(Color.kuroInk)
                    .frame(width: 44, height: 44)
                    .overlay(Circle().strokeBorder(Color.kuroKeyRim, lineWidth: 1))
                    .contentShape(Circle())
            }
            .buttonStyle(KuroPressStyle())
            .disabled(volumesProgress <= 0)
            .accessibilityLabel(german ? "Ein Band weniger" : "One volume less")

            Text("\(volumesProgress)")
                .font(.kuroMeta(weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.kuroInk)
                .frame(minWidth: 28)

            Button {
                volumesProgress = min(99999, volumesProgress + 1)
                KuroAccessibility.impactHaptic(.light)
            } label: {
                Image(systemName: "plus")
                    .font(.kuroCustom(13, weight: .medium, relativeTo: .body, maxSize: 20))
                    .foregroundStyle(Color.kuroInk)
                    .frame(width: 44, height: 44)
                    .overlay(Circle().strokeBorder(Color.kuroKeyRim, lineWidth: 1))
                    .contentShape(Circle())
            }
            .buttonStyle(KuroPressStyle())
            .accessibilityLabel(german ? "Ein Band mehr" : "One volume more")
        }

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: KuroSpacing.md) {
                Text(title)
                    .font(.kuroMeta())
                    .foregroundStyle(Color.kuroInkSecondary)
                controls
            }
            VStack(spacing: KuroSpacing.xs) {
                Text(title)
                    .font(.kuroMeta())
                    .foregroundStyle(Color.kuroInkSecondary)
                controls
            }
        }
    }
}

// MARK: - Score Section

private struct SpreadScoreSection: View {
    @Binding var score: Int
    let scoreLabel: String
    let german: Bool

    var body: some View {
        VStack(spacing: KuroSpacing.sm) {
            Text(score > 0 ? "\(score)" : "—")
                .font(.kuroCustom(44, weight: .light, design: .serif, relativeTo: .largeTitle, maxSize: 64))
                .foregroundStyle(Color.kuroInk)
                .contentTransition(.numericText())
                .kuroAnimation(KuroMotion.contact, value: score)

            Text(scoreLabel)
                .font(.kuroMeta(weight: .medium))
                .foregroundStyle(Color.kuroInkSecondary)

            // Ten dots in two rows of five, each a full 44 x 44 pt target (220 pt wide, fits 320 pt);
            // VoiceOver adjusts the score as one control instead.
            VStack(spacing: 0) {
                ForEach([1, 6], id: \.self) { first in
                    HStack(spacing: 0) {
                        ForEach(first..<(first + 5), id: \.self) { dot in
                            Button {
                                score = score == dot ? 0 : dot
                                KuroAccessibility.impactHaptic(.light)
                            } label: {
                                Circle()
                                    .fill(dot <= score ? Color.kuroInk : Color.kuroHairline)
                                    .frame(width: 10, height: 10)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, KuroSpacing.lg)
        .padding(.vertical, KuroSpacing.lg)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(german ? "Wertung" : "Score")
        .accessibilityValue(score > 0 ? "\(score), \(scoreLabel)" : scoreLabel)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: score = min(10, score + 1)
            case .decrement: score = max(0, score - 1)
            @unknown default: break
            }
        }
    }
}

// MARK: - Dates Section

/// Started / Finished: two rows; tapping one expands an inline picker (never a sheet over the sheet).
private struct SpreadDatesSection: View {
    @Binding var startedOn: PartialDate?
    @Binding var finishedOn: PartialDate?
    /// `false`: the stored dates were never read, so the rows say so and cannot be edited.
    let known: Bool
    let german: Bool
    private enum Field { case started, finished }
    @State private var expanded: Field?

    var body: some View {
        VStack(spacing: 0) {
            row(.started, title: TrackingDateCopy.started(german: german), value: $startedOn)
            EditorialLayout.divider()
            row(.finished, title: TrackingDateCopy.finished(german: german), value: $finishedOn)
        }
        .padding(.horizontal, KuroSpacing.lg)
        .padding(.vertical, KuroSpacing.sm)
    }

    private func row(_ field: Field, title: String, value: Binding<PartialDate?>) -> some View {
        VStack(spacing: KuroSpacing.sm) {
            Button {
                withAnimation(KuroAnimation.fast) { expanded = expanded == field ? nil : field }
                KuroAccessibility.impactHaptic(.light)
            } label: {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text(title).font(.kuroTitle()).foregroundStyle(Color.kuroInk)
                        Spacer(minLength: KuroSpacing.md)
                        valueText(value.wrappedValue)
                    }
                    VStack(alignment: .leading, spacing: KuroSpacing.xs) {
                        Text(title).font(.kuroTitle()).foregroundStyle(Color.kuroInk)
                        valueText(value.wrappedValue)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!known)
            .accessibilityLabel(known ? TrackingDateCopy.rowLabel(title, value.wrappedValue, german: german)
                                      : "\(title), \(TrackingDateCopy.unknown(german: german).lowercased())")
            .accessibilityAddTraits(expanded == field ? [.isSelected] : [])

            if known, expanded == field {
                PartialDatePicker(value: value, label: title, german: german)
                if value.wrappedValue != nil {
                    Button {
                        value.wrappedValue = nil
                        KuroAccessibility.impactHaptic(.light)
                    } label: {
                        Text(TrackingDateCopy.clear(german: german))
                            .font(.kuroMeta(weight: .medium))
                            .foregroundStyle(Color.kuroInk)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(Capsule().strokeBorder(Color.kuroKeyRim, lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(KuroPressStyle())
                }
            }
        }
    }

    private func valueText(_ date: PartialDate?) -> some View {
        Text(!known ? TrackingDateCopy.unknown(german: german)
             : date.map { TrackingDateCopy.display($0, german: german) } ?? TrackingDateCopy.noDate(german: german))
            .font(.kuroMeta())
            .foregroundStyle(date == nil || !known ? Color.kuroInkQuiet : Color.kuroInkSecondary)
            .multilineTextAlignment(.trailing)
    }
}

// MARK: - Repeat Section

private struct SpreadRepeatSection: View {
    @Binding var count: Int
    /// `false`: the stored count was never read; it is shown as unknown and cannot be changed.
    let known: Bool
    let medium: MediaKind
    let german: Bool

    var body: some View {
        let label = known ? TrackingDateCopy.repeatCount(count, medium: medium, german: german)
            : TrackingDateCopy.unknown(german: german)
        Stepper(value: $count, in: 0...LibraryEdit.maxRepeatCount) {
            Text(label)
                .font(.kuroTitle())
                .foregroundStyle(known ? Color.kuroInk : Color.kuroInkQuiet)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!known)
        .accessibilityLabel(label)
        .padding(.horizontal, KuroSpacing.lg)
        .padding(.vertical, KuroSpacing.md)
        .frame(minHeight: 44)
    }
}

// MARK: - Notes Section (Pull-Quote)

private struct SpreadNotesSection: View {
    @Binding var notes: String
    let german: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: KuroSpacing.sm) {
            Text(german ? "Deine Notiz" : "Your take")
                .font(.kuroTitle())
                .foregroundStyle(Color.kuroInk)
                .accessibilityAddTraits(.isHeader)

            HStack(alignment: .top, spacing: KuroSpacing.md) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Color.kuroKeyRim)
                    .frame(width: 2)
                    .accessibilityHidden(true)

                ZStack(alignment: .topLeading) {
                    if notes.isEmpty {
                        Text(german ? "Was würdest du einer Freundin oder einem Freund erzählen?" : "What would you tell a friend?")
                            .font(.kuroCustom(15, weight: .light, design: .serif, relativeTo: .body))
                            .foregroundStyle(Color.kuroInkQuiet)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }

                    TextEditor(text: $notes)
                        .font(.kuroCustom(15, weight: .light, design: .serif, relativeTo: .body))
                        .foregroundStyle(Color.kuroInk)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 60)
                        .accessibilityLabel(german ? "Notiz" : "Note")
                }
            }
        }
        .padding(.horizontal, KuroSpacing.lg)
        .padding(.vertical, KuroSpacing.lg)
    }
}

// MARK: - Inline Tags & Custom Lists

private struct SpreadOrganiseSection: View {
    @Binding var tags: [String]
    @Binding var listIds: Set<UUID>
    @Binding var newTag: String
    @Binding var expanded: Bool
    @Binding var error: OrganiseError?
    let lists: [CustomList]
    let german: Bool
    let onAddTag: () -> Bool

    private var title: String {
        OrganiseCopy.string(.tagsAndLists, german: german).replacingOccurrences(of: "…", with: "")
    }

    private var summary: String? {
        guard !tags.isEmpty || !listIds.isEmpty else { return nil }
        var parts: [String] = []
        if !tags.isEmpty {
            parts.append(german ? "\(tags.count) Schlagw." : "\(tags.count) \(tags.count == 1 ? "tag" : "tags")")
        }
        if !listIds.isEmpty {
            parts.append(german ? "\(listIds.count) \(listIds.count == 1 ? "Liste" : "Listen")"
                              : "\(listIds.count) \(listIds.count == 1 ? "list" : "lists")")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KuroSpacing.md) {
            Button {
                withAnimation(KuroAnimation.fast) { expanded.toggle() }
                KuroAccessibility.selectionHaptic()
            } label: {
                HStack(spacing: KuroSpacing.sm) {
                    Text(title)
                        .font(.kuroTitle())
                        .foregroundStyle(Color.kuroInk)
                    Spacer(minLength: KuroSpacing.sm)
                    if let summary, !expanded {
                        Text(summary)
                            .font(.kuroMeta())
                            .foregroundStyle(Color.kuroInkSecondary)
                    }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.kuroMeta(weight: .medium))
                        .foregroundStyle(Color.kuroInkQuiet)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("addToList.organiseToggle")

            if expanded {
                VStack(alignment: .leading, spacing: KuroSpacing.md) {
                    // Tags
                    VStack(alignment: .leading, spacing: KuroSpacing.xs) {
                        Text(OrganiseCopy.string(.tags, german: german))
                            .font(.kuroMeta(weight: .medium))
                            .foregroundStyle(Color.kuroInkSecondary)

                        if !tags.isEmpty {
                            FlowLayout(spacing: KuroSpacing.xs) {
                                ForEach(tags, id: \.self) { tag in
                                    Button {
                                        tags.removeAll { LibraryTagRules.key($0) == LibraryTagRules.key(tag) }
                                        KuroAccessibility.impactHaptic(.light)
                                    } label: {
                                        HStack(spacing: 5) {
                                            Text(tag)
                                                .font(.kuroMeta(weight: .medium))
                                                .foregroundStyle(Color.kuroInk)
                                            Image(systemName: "xmark")
                                                .font(.kuroCustom(10, weight: .semibold, relativeTo: .caption2, maxSize: 14))
                                                .foregroundStyle(Color.kuroInkQuiet)
                                        }
                                        .padding(.horizontal, KuroSpacing.sm)
                                        .frame(minHeight: 36)
                                        .overlay(Capsule().strokeBorder(Color.kuroKeyRim, lineWidth: 1))
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(german ? "\(tag) entfernen" : "Remove \(tag)")
                                }
                            }
                        }

                        HStack(spacing: KuroSpacing.xs) {
                            TextField(OrganiseCopy.string(.addTag, german: german), text: $newTag)
                                .font(.kuroBody(weight: .regular))
                                .foregroundStyle(Color.kuroInk)
                                .submitLabel(.done)
                                .onSubmit { _ = onAddTag() }
                                .padding(.horizontal, KuroSpacing.md)
                                .frame(minHeight: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: KuroRadius.sm, style: .continuous)
                                        .fill(Color.kuroCanvasQuiet)
                                )
                                .accessibilityIdentifier("addToList.tagField")

                            Button {
                                _ = onAddTag()
                                KuroAccessibility.selectionHaptic()
                            } label: {
                                Image(systemName: "plus")
                                    .font(.kuroCustom(14, weight: .medium, relativeTo: .body, maxSize: 20))
                                    .foregroundStyle(Color.kuroInk)
                                    .frame(width: 44, height: 44)
                                    .background(
                                        RoundedRectangle(cornerRadius: KuroRadius.sm, style: .continuous)
                                            .fill(Color.kuroCanvasQuiet)
                                    )
                            }
                            .buttonStyle(KuroPressStyle())
                            .disabled(newTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .opacity(newTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
                            .accessibilityLabel(OrganiseCopy.string(.addTag, german: german))
                        }
                    }

                    // Custom Lists
                    VStack(alignment: .leading, spacing: 0) {
                        Text(OrganiseCopy.string(.lists, german: german))
                            .font(.kuroMeta(weight: .medium))
                            .foregroundStyle(Color.kuroInkSecondary)
                            .padding(.bottom, KuroSpacing.xs)

                        if lists.isEmpty {
                            Text(OrganiseCopy.string(.noLists, german: german))
                                .font(.kuroMeta())
                                .foregroundStyle(Color.kuroInkQuiet)
                                .frame(minHeight: 36, alignment: .leading)
                        } else {
                            ForEach(lists) { list in
                                let isOn = listIds.contains(list.id)
                                Button {
                                    if isOn { listIds.remove(list.id) } else { listIds.insert(list.id) }
                                    KuroAccessibility.selectionHaptic()
                                } label: {
                                    HStack(spacing: KuroSpacing.md) {
                                        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                            .font(.kuroCustom(20, relativeTo: .title3, maxSize: 26))
                                            .foregroundStyle(isOn ? Color.kuroInk : Color.kuroInkQuiet)
                                        Text(list.name)
                                            .font(.kuroBody(weight: .regular))
                                            .foregroundStyle(Color.kuroInk)
                                            .multilineTextAlignment(.leading)
                                        Spacer(minLength: 0)
                                    }
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(isOn ? .isSelected : [])
                            }
                        }
                    }

                    if let error {
                        Text(OrganiseCopy.error(error, german: german))
                            .font(.kuroMeta(weight: .medium))
                            .foregroundStyle(Color.kuroError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.horizontal, KuroSpacing.lg)
        .padding(.vertical, KuroSpacing.lg)
    }
}

// MARK: - Pinned Save Dock

private struct SpreadSaveDock: View {
    let german: Bool
    let isExistingEntry: Bool
    let isSaving: Bool
    let isOffline: Bool
    var mutationMessage: String?
    var mutationColor: Color
    let onSave: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(spacing: KuroSpacing.xs) {
            KuroInkButton(isExistingEntry ? (german ? "Sichern" : "Save") : (german ? "Zur Liste hinzufügen" : "Add to list"),
                          isLoading: isSaving, action: onSave)
                .disabled(isSaving || isOffline)
                .opacity(isOffline ? 0.45 : 1)

            if isExistingEntry {
                Button(action: onRemove) {
                    Text(german ? "Aus der Liste entfernen" : "Remove from list")
                        .font(.kuroMeta(weight: .medium))
                        .foregroundStyle(Color.kuroDestructiveInk)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(KuroPressStyle())
                .disabled(isSaving || isOffline)
                .opacity(isSaving || isOffline ? 0.45 : 1)
            }

            if let message = mutationMessage {
                Text(message)
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(mutationColor)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, KuroDesignSpacing.padding)
        .padding(.top, KuroSpacing.md)
        .padding(.bottom, KuroSpacing.sm)
        .background(
            Color.kuroCanvasPage
                .overlay(alignment: .top) { Rectangle().fill(Color.kuroHairline).frame(height: 0.5) }
                .ignoresSafeArea()
        )
    }
}

// MARK: - Copy

/// EN/DE words of the tracking editor (pure).
enum AddToListCopy {
    static func scoreWord(_ score: Int, german: Bool) -> String {
        let english = ["Tap to rate", "Skip", "Weak", "Flat", "Meh", "Decent", "Good", "Standout", "Must-see", "Brilliant", "Canon"]
        let deutsch = ["Zum Bewerten tippen", "Auslassen", "Schwach", "Flach", "Naja", "Ordentlich", "Gut", "Herausragend", "Pflicht", "Brillant", "Kanon"]
        let index = (1...10).contains(score) ? score : 0
        return german ? deutsch[index] : english[index]
    }
}

// MARK: - Quick List Actions

struct QuickVerdictBadge: View {
    let verdict: Verdict?
    let isGermanLocale: Bool

    private var title: String {
        guard let verdict else { return isGermanLocale ? "Ohne Urteil" : "Unsorted" }
        return isGermanLocale ? verdict.displayNameDE : verdict.displayName
    }

    var body: some View {
        Text(title)
            .font(.kuroMeta(weight: .medium))
            .foregroundStyle(verdict == nil ? Color.kuroInkSecondary : Color.kuroInk)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(verdict == nil ? Color.kuroBlack04 : Color.kuroBlack08)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(verdict == nil ? Color.kuroBlack10 : Color.kuroBlack20, lineWidth: 0.8)
            )
    }
}
