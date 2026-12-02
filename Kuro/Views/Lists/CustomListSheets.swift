// W9 tool sheets: the list name sheet (create / rename) and the tags-and-lists sheet of one title.
// Both are tool sheets: they leave the journey (`.kuroLeavesJourney()` at the presenter), register a
// navigation layer there, and guard unsaved input with `.kuroDiscardGuard`.

import KuroCore
import KuroLibrary
import SwiftUI
import UIKit

// MARK: - Create / rename

struct CustomListNameSheet: View {
    /// nil creates a list; a name renames.
    let initialName: String?
    var forcedGerman: Bool?
    /// Returns the error to show, or nil when saved (the sheet then closes).
    let onSave: (String) async -> OrganiseError?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var error: OrganiseError?
    @State private var isSaving = false
    @State private var confirmDiscard = false
    @FocusState private var focused: Bool

    private var german: Bool { forcedGerman ?? KuroLocale.isGerman }
    private func text(_ key: OrganiseCopy.Key) -> String { OrganiseCopy.string(key, german: german) }
    private var isDirty: Bool { name.trimmingCharacters(in: .whitespacesAndNewlines) != (initialName ?? "") }

    init(initialName: String? = nil, forcedGerman: Bool? = nil, onSave: @escaping (String) async -> OrganiseError?) {
        self.initialName = initialName
        self.forcedGerman = forcedGerman
        self.onSave = onSave
        _name = State(initialValue: initialName ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KuroDesignSpacing.md) {
            Text(text(initialName == nil ? .newList : .rename))
                .font(.kuroTitle())
                .foregroundStyle(Color.kuroInk)
                .accessibilityAddTraits(.isHeader)
            TextField(text(.listName), text: $name)
                .font(.kuroBody(weight: .regular))
                .focused($focused)
                .submitLabel(.done)
                .padding(KuroDesignSpacing.md)
                .frame(minHeight: 44)
                .background(RoundedRectangle(cornerRadius: KuroRadius.sm, style: .continuous).fill(Color.kuroCanvasQuiet))
                .accessibilityIdentifier("lists.name.field")
            if let error {
                Text(OrganiseCopy.error(error, german: german))
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(Color.kuroError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: KuroDesignSpacing.lg) {
                Button(text(.cancel)) { cancel() }
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(Color.kuroInkSecondary)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("lists.name.cancel")
                Spacer(minLength: 0)
                Button(text(.save)) { save() }
                    .font(.kuroMeta(weight: .semibold))
                    .foregroundStyle(Color.kuroInk)
                    .underline(true, color: Color.kuroInk)
                    .frame(minHeight: 44)
                    .disabled(isSaving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("lists.name.save")
            }
            Spacer(minLength: 0)
        }
        .padding(KuroDesignSpacing.padding)
        .kuroReadableWidth()
        .background(Color.kuroCanvasPage)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .kuroDiscardGuard(isDirty: isDirty, isBusy: isSaving, isConfirming: $confirmDiscard) { dismiss() }
        .onAppear { focused = true }
    }

    private func cancel() {
        if isDirty { confirmDiscard = true } else { dismiss() }
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        error = nil
        Task {
            let failure = await onSave(name)
            isSaving = false
            if let failure { error = failure } else { dismiss() }
        }
    }
}

// MARK: - Tags and lists of one title

struct TitleOrganiseSheet: View {
    let media: Media
    var forcedGerman: Bool?

    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryTagsStore.self) private var tags
    @Environment(CustomListsStore.self) private var lists

    /// What the sheet showed when it opened: the base the saved delta is computed from.
    @State private var originalTags: [String] = []
    @State private var originalListIds: Set<UUID> = []
    @State private var editedTags: [String] = []
    @State private var editedListIds: Set<UUID> = []
    @State private var snapshotTaken = false
    @State private var newTag = ""
    @State private var error: OrganiseError?
    @State private var isSaving = false
    @State private var confirmDiscard = false
    @State private var showCreateList = false

    private var german: Bool { forcedGerman ?? KuroLocale.isGerman }
    private func text(_ key: OrganiseCopy.Key) -> String { OrganiseCopy.string(key, german: german) }
    private var key: MediaKey { media.libraryKey }

    private var delta: TitleOrganisationDelta {
        .between(key: key, originalTags: originalTags, editedTags: editedTags,
                 originalListIds: originalListIds, editedListIds: editedListIds)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: KuroDesignSpacing.lg) {
                VStack(alignment: .leading, spacing: KuroDesignSpacing.xs) {
                    Text(OrganiseCopy.string(.tagsAndLists, german: german).replacingOccurrences(of: "…", with: ""))
                        .font(.kuroTitle())
                        .foregroundStyle(Color.kuroInk)
                        .accessibilityAddTraits(.isHeader)
                    Text(media.title)
                        .font(.kuroMeta())
                        .foregroundStyle(Color.kuroInkSecondary)
                        .lineLimit(2)
                }
                tagsSection
                listsSection
                if let error {
                    Text(OrganiseCopy.error(error, german: german))
                        .font(.kuroMeta(weight: .medium))
                        .foregroundStyle(Color.kuroError)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: KuroDesignSpacing.lg) {
                    Button(text(.cancel)) { cancel() }
                        .font(.kuroMeta(weight: .medium))
                        .foregroundStyle(Color.kuroInkSecondary)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("organise.cancel")
                    Spacer(minLength: 0)
                    Button(text(.save)) { save() }
                        .font(.kuroMeta(weight: .semibold))
                        .foregroundStyle(Color.kuroInk)
                        .underline(true, color: Color.kuroInk)
                        .frame(minHeight: 44)
                        .disabled(isSaving || delta.isEmpty)
                        .accessibilityIdentifier("organise.save")
                }
            }
            .padding(KuroDesignSpacing.padding)
            .kuroReadableWidth()
        }
        .background(Color.kuroCanvasPage)
        .presentationDragIndicator(.visible)
        .kuroDiscardGuard(isDirty: snapshotTaken && !delta.isEmpty, isBusy: isSaving, isConfirming: $confirmDiscard) { dismiss() }
        .sheet(isPresented: $showCreateList) {
            CustomListNameSheet(forcedGerman: forcedGerman) { name in
                switch await lists.create(name: name) {
                case .success(let created):
                    editedListIds.insert(created.id)
                    return nil
                case .failure(let failure):
                    return failure
                }
            }
        }
        .task {
            await tags.load()
            await lists.load()
            takeSnapshot()
        }
    }

    // MARK: Sections

    private var tagsSection: some View {
        VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
            KuroSectionHeader(text(.tags), size: .title)
            FlowWords(items: editedTags) { tag in
                Button {
                    editedTags.removeAll { LibraryTagRules.key($0) == LibraryTagRules.key(tag) }
                } label: {
                    HStack(spacing: KuroDesignSpacing.xs) {
                        Text(tag).font(.kuroMeta(weight: .medium)).foregroundStyle(Color.kuroInk)
                        Image(systemName: "xmark").font(.kuroCustom(10, weight: .semibold, relativeTo: .caption1, maxSize: 14))
                            .foregroundStyle(Color.kuroInkQuiet)
                    }
                    .padding(.horizontal, KuroDesignSpacing.sm)
                    .frame(minHeight: 44)
                    .overlay(Capsule().strokeBorder(Color.kuroKeyRim, lineWidth: 1).padding(.vertical, 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(german ? "\(tag) entfernen" : "Remove \(tag)")
            }
            TextField(text(.addTag), text: $newTag)
                .font(.kuroBody(weight: .regular))
                .submitLabel(.done)
                .onSubmit(addTag)
                .padding(KuroDesignSpacing.md)
                .frame(minHeight: 44)
                .background(RoundedRectangle(cornerRadius: KuroRadius.sm, style: .continuous).fill(Color.kuroCanvasQuiet))
                .accessibilityIdentifier("organise.tag.field")
        }
    }

    private var listsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                KuroSectionHeader(text(.lists), size: .title)
                Spacer(minLength: 8)
                Button {
                    KuroAccessibility.impactHaptic(.light)
                    showCreateList = true
                } label: {
                    Text("+ \(text(.newList))")
                        .font(.kuroMeta(weight: .semibold))
                        .foregroundStyle(Color.kuroInk)
                        .underline(true, color: Color.kuroInk)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("organise.newList")
            }
            if lists.lists.isEmpty {
                Text(text(.noLists))
                    .font(.kuroMeta())
                    .foregroundStyle(Color.kuroInkQuiet)
                    .frame(minHeight: 44, alignment: .leading)
            }
            ForEach(lists.lists) { list in
                let isOn = editedListIds.contains(list.id)
                Button {
                    if isOn { editedListIds.remove(list.id) } else { editedListIds.insert(list.id) }
                } label: {
                    HStack(spacing: KuroDesignSpacing.md) {
                        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                            .font(.kuroCustom(20, relativeTo: .title3, maxSize: 28))
                            .foregroundStyle(isOn ? Color.kuroInk : Color.kuroInkQuiet)
                        Text(list.name).font(.kuroBody(weight: .regular)).foregroundStyle(Color.kuroInk)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .accessibilityIdentifier("organise.list.\(list.name)")
            }
        }
    }

    // MARK: Actions

    private func takeSnapshot() {
        guard !snapshotTaken else { return }
        snapshotTaken = true
        originalTags = tags.tags(for: key)
        editedTags = originalTags
        originalListIds = Set(lists.lists.filter { $0.items.contains(key) }.map(\.id))
        editedListIds = originalListIds
    }

    private func addTag() {
        error = nil
        guard let tag = LibraryTagRules.normalised(newTag) else { return }
        newTag = ""
        guard !editedTags.contains(where: { LibraryTagRules.key($0) == LibraryTagRules.key(tag) }) else { return }
        guard LibraryTagRules.length(tag) <= LibraryTagRules.maxLength else { error = .tagTooLong; return }
        guard editedTags.count < LibraryTagRules.maxTags else { error = .tagLimit; return }
        editedTags.append(tag)
    }

    private func cancel() {
        if snapshotTaken && !delta.isEmpty { confirmDiscard = true } else { dismiss() }
    }

    private func save() {
        guard !isSaving, snapshotTaken else { return }
        addTagIfTyped()
        let delta = delta
        isSaving = true
        error = nil
        Task {
            let result = await tags.saveOrganisation(delta)
            isSaving = false
            switch result {
            case .success: dismiss()
            case .failure(let failure): error = failure
            }
        }
    }

    private func addTagIfTyped() {
        if !newTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { addTag() }
    }
}

/// Words that wrap onto several lines.
private struct FlowWords<Item: Hashable, Content: View>: View {
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        WrappingLayout(spacing: KuroDesignSpacing.xs) {
            ForEach(items, id: \.self) { content($0) }
        }
    }
}

private struct WrappingLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arranged = arrange(width: bounds.width, subviews: subviews)
        for (index, frame) in arranged.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return (CGSize(width: min(maxX, width.isFinite ? width : maxX), height: y + rowHeight), frames)
    }
}

// MARK: - Add titles from library inside one list

struct CustomListAddTitlesSheet: View {
    let listId: UUID
    var forcedGerman: Bool?
    let onSaved: (Int, Int, Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(CustomListsStore.self) private var lists
    @Environment(LibraryStore.self) private var library

    @State private var originalKeys: Set<MediaKey> = []
    @State private var pickedKeys: Set<MediaKey> = []
    @State private var snapshotTaken = false
    @State private var query = ""
    @State private var mediumFilter: MediaKind? = nil
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var confirmDiscard = false

    private var german: Bool { forcedGerman ?? KuroLocale.isGerman }
    private func text(_ key: OrganiseCopy.Key) -> String { OrganiseCopy.string(key, german: german) }
    private var list: CustomList? { lists.lists.first { $0.id == listId } }
    private var isDirty: Bool { snapshotTaken && pickedKeys != originalKeys }

    private var candidateKeys: [MediaKey] {
        var seen: Set<MediaKey> = []
        var keys: [MediaKey] = []
        for entry in library.allEntries.sorted(by: { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }) {
            if seen.insert(entry.key).inserted { keys.append(entry.key) }
        }
        for key in list?.items ?? [] where seen.insert(key).inserted {
            keys.append(key)
        }
        return keys
    }

    private var filteredKeys: [MediaKey] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return candidateKeys.filter { key in
            if let mediumFilter, key.kind != mediumFilter { return false }
            guard !q.isEmpty else { return true }
            let title = lists.media[key]?.title ?? "\(key.kind == .manga ? "Manga" : "Anime") #\(key.id)"
            return title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            filterControls
            if let errorMessage {
                Text(errorMessage)
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(Color.kuroError)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, KuroDesignSpacing.padding)
                    .padding(.bottom, KuroDesignSpacing.xs)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if filteredKeys.isEmpty {
                        KuroStateView(.empty, title: query.isEmpty ? text(.empty) : FolioCopy.noMatches(query, german: german), layout: .inline)
                            .padding(KuroDesignSpacing.padding)
                    } else {
                        ForEach(filteredKeys, id: \.self) { key in
                            pickerRow(key)
                            Rectangle()
                                .fill(Color.kuroHairline)
                                .frame(height: 0.5)
                                .padding(.leading, KuroDesignSpacing.padding + 54)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .kuroReadableWidth()
        .background(Color.kuroCanvasPage)
        .presentationDragIndicator(.visible)
        .kuroDiscardGuard(isDirty: isDirty, isBusy: isSaving, isConfirming: $confirmDiscard) { dismiss() }
        .task {
            if !snapshotTaken {
                snapshotTaken = true
                let current = Set(list?.items ?? [])
                originalKeys = current
                pickedKeys = current
            }
            await lists.hydrate(Array(candidateKeys.prefix(120)))
        }
    }

    private var header: some View {
        HStack(spacing: KuroDesignSpacing.md) {
            Button(text(.cancel)) {
                if isDirty { confirmDiscard = true } else { dismiss() }
            }
            .font(.kuroMeta(weight: .medium))
            .foregroundStyle(Color.kuroInkSecondary)
            .frame(minHeight: 44)

            Spacer(minLength: 8)

            Text(list?.name ?? text(.addTitles))
                .font(.kuroTitleName())
                .foregroundStyle(Color.kuroInk)
                .lineLimit(1)

            Spacer(minLength: 8)

            Button {
                save()
            } label: {
                if isSaving {
                    KuroBusyMark(width: 24, tint: .kuroInk)
                        .frame(minWidth: 44, minHeight: 44)
                } else {
                    Text("\(text(.save)) (\(pickedKeys.count))")
                        .font(.kuroMeta(weight: .semibold))
                        .foregroundStyle(Color.kuroInk)
                        .underline(true, color: Color.kuroInk)
                        .monospacedDigit()
                        .frame(minHeight: 44)
                }
            }
            .buttonStyle(.plain)
            .disabled(isSaving || !isDirty)
            .accessibilityIdentifier("list.addTitles.save")
        }
        .padding(.horizontal, KuroDesignSpacing.padding)
        .padding(.top, KuroDesignSpacing.sm)
    }

    private var filterControls: some View {
        VStack(alignment: .leading, spacing: KuroDesignSpacing.xs) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.kuroCustom(14, relativeTo: .body, maxSize: 22))
                    .foregroundStyle(Color.kuroInkQuiet)
                    .accessibilityHidden(true)
                TextField(text(.searchLibrary), text: $query)
                    .font(.kuroBody(weight: .regular))
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color.kuroInkQuiet)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.leading, 12)
            .frame(minHeight: 42)
            .background(Color.kuroCanvasQuiet, in: RoundedRectangle(cornerRadius: KuroRadius.sm, style: .continuous))

            HStack(spacing: 8) {
                filterChip(label: german ? "Alle" : "All", target: nil)
                filterChip(label: "Anime", target: .anime)
                filterChip(label: "Manga", target: .manga)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, KuroDesignSpacing.padding)
        .padding(.vertical, KuroDesignSpacing.xs)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.kuroHairline).frame(height: 0.5)
        }
    }

    private func filterChip(label: String, target: MediaKind?) -> some View {
        let selected = mediumFilter == target
        return Button {
            KuroAccessibility.impactHaptic(.light)
            mediumFilter = target
        } label: {
            Text(label)
                .font(.kuroMeta(weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.kuroWhite : Color.kuroInk)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(Capsule(style: .continuous).fill(selected ? Color.kuroControlInk : Color.kuroControlFill))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pickerRow(_ key: MediaKey) -> some View {
        let isOn = pickedKeys.contains(key)
        let media = lists.media[key]
        let entry = library.entry(for: key)
        let title = media?.title ?? "\(key.kind == .manga ? "Manga" : "Anime") #\(key.id)"
        var parts = [key.kind == .manga ? "Manga" : "Anime"]
        if let year = media?.year, !year.isEmpty { parts.append(year) }
        if let entry {
            parts.append(FolioStatus(listStatus: entry.status).title(medium: key.kind, german: german))
        }
        return Button {
            KuroAccessibility.impactHaptic(.light)
            if isOn { pickedKeys.remove(key) } else { pickedKeys.insert(key) }
        } label: {
            HStack(spacing: KuroDesignSpacing.md) {
                FolioArtwork(url: media?.imageURL, width: 42, height: 60, cornerRadius: 6, maxPixelSize: 120, topBiased: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.kuroBody(weight: .medium))
                        .foregroundStyle(Color.kuroInk)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(parts.joined(separator: " · "))
                        .font(.kuroMeta())
                        .foregroundStyle(Color.kuroInkQuiet)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.kuroCustom(22, relativeTo: .title3, maxSize: 30))
                    .foregroundStyle(isOn ? Color.kuroInk : Color.kuroInkQuiet)
            }
            .padding(.horizontal, KuroDesignSpacing.padding)
            .padding(.vertical, 8)
            .frame(minHeight: 68)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("list.addTitles.row.\(key.kind.rawValue).\(key.id)")
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        let desired = pickedKeys
        Task {
            let outcome = await lists.syncListMembership(listId: listId, desired: desired)
            isSaving = false
            if outcome.failed > 0 && outcome.added == 0 && outcome.removed == 0 {
                errorMessage = OrganiseCopy.error(.failed, german: german)
            } else {
                onSaved(outcome.added, outcome.removed, outcome.failed)
                dismiss()
            }
        }
    }
}

// MARK: - Batch add selected Collection titles to a list

struct BatchAddToListSheet: View {
    let keys: [MediaKey]
    var forcedGerman: Bool?
    let onComplete: (String, Int, Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(CustomListsStore.self) private var lists

    @State private var isWorking = false
    @State private var showCreateList = false
    @State private var errorMessage: String?

    private var german: Bool { forcedGerman ?? KuroLocale.isGerman }
    private func text(_ key: OrganiseCopy.Key) -> String { OrganiseCopy.string(key, german: german) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(text(.cancel)) { dismiss() }
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(Color.kuroInkSecondary)
                    .frame(minHeight: 44)
                Spacer()
                Text(OrganiseCopy.string(.addToList, german: german).replacingOccurrences(of: "…", with: ""))
                    .font(.kuroTitleName())
                    .foregroundStyle(Color.kuroInk)
                Spacer()
                Button("+ \(text(.newList))") { showCreateList = true }
                    .font(.kuroMeta(weight: .semibold))
                    .foregroundStyle(Color.kuroInk)
                    .frame(minHeight: 44)
            }
            .padding(.horizontal, KuroDesignSpacing.padding)
            .padding(.top, KuroDesignSpacing.sm)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.kuroHairline).frame(height: 0.5) }

            if let errorMessage {
                Text(errorMessage)
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(Color.kuroError)
                    .padding(KuroDesignSpacing.padding)
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    if lists.lists.isEmpty {
                        KuroStateView(.empty, title: text(.noLists), message: text(.noListsHint), layout: .inline)
                            .padding(KuroDesignSpacing.padding)
                    } else {
                        ForEach(lists.lists) { list in
                            let coverURL = list.items.first.flatMap { lists.media[$0]?.imageURL }
                            let countLine = german
                                ? "\(list.items.count) Titel"
                                : "\(list.items.count) \(list.items.count == 1 ? "title" : "titles")"
                            Button {
                                addToList(list)
                            } label: {
                                HStack(spacing: KuroDesignSpacing.md) {
                                    FolioArtwork(url: coverURL, width: 40, height: 56, cornerRadius: 6, maxPixelSize: 120)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(list.name)
                                            .font(.kuroBody(weight: .medium))
                                            .foregroundStyle(Color.kuroInk)
                                        Text(countLine)
                                            .font(.kuroMeta())
                                            .foregroundStyle(Color.kuroInkQuiet)
                                    }
                                    Spacer(minLength: 8)
                                    Text("+")
                                        .font(.kuroCustom(18, weight: .medium, relativeTo: .title3, maxSize: 26))
                                        .foregroundStyle(Color.kuroInk)
                                }
                                .padding(.horizontal, KuroDesignSpacing.padding)
                                .padding(.vertical, 8)
                                .frame(minHeight: 64)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isWorking)
                            Rectangle().fill(Color.kuroHairline).frame(height: 0.5)
                                .padding(.leading, KuroDesignSpacing.padding + 52)
                        }
                    }
                }
            }
        }
        .kuroReadableWidth()
        .background(Color.kuroCanvasPage)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showCreateList) {
            CustomListNameSheet(forcedGerman: forcedGerman) { name in
                switch await lists.create(name: name) {
                case .success(let created):
                    let outcome = await lists.addItems(keys, to: created.id)
                    onComplete(created.name, outcome.added, outcome.failed)
                    dismiss()
                    return nil
                case .failure(let failure):
                    return failure
                }
            }
        }
    }

    private func addToList(_ list: CustomList) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        Task {
            let outcome = await lists.addItems(keys, to: list.id)
            isWorking = false
            if outcome.failed > 0 && outcome.added == 0 {
                errorMessage = OrganiseCopy.error(.failed, german: german)
            } else {
                onComplete(list.name, outcome.added, outcome.failed)
                dismiss()
            }
        }
    }
}

// MARK: - Editorial share preview & PNG export for one list

struct CustomListShareSheet: View {
    let list: CustomList
    let media: [MediaKey: Media]
    let ranked: Bool
    var forcedGerman: Bool?

    @Environment(\.dismiss) private var dismiss
    @State private var style: KuroCustomListShareCardStyle = .top5
    @State private var loadedImages: [MediaKey: UIImage] = [:]

    private var german: Bool { forcedGerman ?? KuroLocale.isGerman }
    private func text(_ key: OrganiseCopy.Key) -> String { OrganiseCopy.string(key, german: german) }

    private var cardItems: [KuroCustomListShareCard.Item] {
        list.items.prefix(9).map { key in
            let item = media[key]
            let title = item?.title ?? "\(key.kind == .manga ? "Manga" : "Anime") #\(key.id)"
            var metaParts = [key.kind == .manga ? "Manga" : "Anime"]
            if let year = item?.year, !year.isEmpty { metaParts.append(year) }
            return KuroCustomListShareCard.Item(
                title: title,
                metadata: metaParts.joined(separator: " · "),
                artwork: loadedImages[key]
            )
        }
    }

    private var subtitleLine: String {
        let countLine = german
            ? "\(list.items.count) Titel"
            : "\(list.items.count) \(list.items.count == 1 ? "title" : "titles")"
        let mix = OrganiseCopy.mediumMix(
            hasAnime: list.items.contains { $0.kind == .anime },
            hasManga: list.items.contains { $0.kind == .manga },
            german: german
        )
        return list.items.isEmpty ? countLine : "\(countLine) · \(mix)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KuroDesignSpacing.md) {
            HStack {
                Button(text(.cancel)) { dismiss() }
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(Color.kuroInkSecondary)
                    .frame(minHeight: 44)
                Spacer()
                Text(text(.share))
                    .font(.kuroTitleName())
                    .foregroundStyle(Color.kuroInk)
                Spacer()
                Button {
                    KuroAccessibility.impactHaptic(.medium)
                    KuroShareCardRenderer.presentCustomListCard(
                        listName: list.name,
                        subtitleLine: subtitleLine,
                        items: cardItems,
                        style: style,
                        ranked: ranked,
                        german: german
                    )
                } label: {
                    Text(text(.exportCard))
                        .font(.kuroMeta(weight: .semibold))
                        .foregroundStyle(Color.kuroWhite)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .background(Capsule(style: .continuous).fill(Color.kuroControlInk))
                        .frame(minHeight: 44)
                }
                .buttonStyle(KuroPressStyle())
                .disabled(list.items.isEmpty)
            }
            .padding(.horizontal, KuroDesignSpacing.padding)
            .padding(.top, KuroDesignSpacing.sm)

            HStack(spacing: 8) {
                styleChip(.top5, title: text(.topFiveEditorial))
                styleChip(.grid3x3, title: text(.posterGrid))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, KuroDesignSpacing.padding)

            ScrollView {
                VStack(alignment: .center, spacing: 12) {
                    KuroCustomListShareCard(
                        listName: list.name,
                        subtitleLine: subtitleLine,
                        items: cardItems,
                        style: style,
                        ranked: ranked,
                        german: german
                    )
                    .shadow(color: Color.black.opacity(0.08), radius: 14, x: 0, y: 6)
                }
                .frame(maxWidth: .infinity)
                .padding(KuroDesignSpacing.padding)
            }
        }
        .kuroReadableWidth()
        .background(Color.kuroCanvasQuiet)
        .presentationDragIndicator(.visible)
        .task(id: list.items) {
            let slice = Array(list.items.prefix(9))
            for key in slice {
                guard !Task.isCancelled else { return }
                guard let raw = media[key]?.imageURL, let url = URL(string: raw) else { continue }
                if let img = await ImagePipeline.shared.image(url: url, maxPixelSize: 400) {
                    loadedImages[key] = img
                }
            }
        }
    }

    private func styleChip(_ target: KuroCustomListShareCardStyle, title: String) -> some View {
        let selected = style == target
        return Button {
            KuroAccessibility.impactHaptic(.light)
            style = target
        } label: {
            Text(title)
                .font(.kuroMeta(weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.kuroWhite : Color.kuroInk)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(Capsule(style: .continuous).fill(selected ? Color.kuroControlInk : Color.kuroCanvasPage))
                .overlay(Capsule(style: .continuous).strokeBorder(selected ? Color.kuroControlInk : Color.kuroHairline, lineWidth: 0.75))
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
    }
}
