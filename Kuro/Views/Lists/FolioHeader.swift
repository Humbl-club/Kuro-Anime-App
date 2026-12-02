import KuroCore
import KuroLibrary
import SwiftUI

// MARK: - Folio header: status strip, density, sort, search, select
// Typographic controls only (rulebook §7): words with an ink underline, quiet ink when unselected,
// no colored chips, every target at least 44 pt.

/// "Watching 12 · Planned 40 · Completed 85 · Paused 3 · Dropped 1" as one scrollable word strip.
struct FolioStatusStrip: View {
    @Binding var selection: FolioStatus
    let counts: [FolioStatus: Int]
    let medium: MediaKind
    var gutter: CGFloat = KuroDesignSpacing.padding
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var underlineNamespace

    var body: some View {
        let german = KuroLocale.isGerman
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .firstTextBaseline, spacing: KuroDesignSpacing.lg) {
                    ForEach(FolioStatus.allCases) { status in
                        word(status, german: german)
                            .id(status)
                    }
                }
                .padding(.horizontal, gutter)
            }
            .kuroTrailingOverflowFade()
            .kuroSwipeExclusionZone()
            .onChange(of: selection) { _, value in
                if reduceMotion { proxy.scrollTo(value, anchor: .center) }
                else { withAnimation(KuroMotion.resolve(KuroMotion.contextChange)) { proxy.scrollTo(value, anchor: .center) } }
            }
        }
    }

    private func word(_ status: FolioStatus, german: Bool) -> some View {
        let selected = selection == status
        let count = counts[status] ?? 0
        let title = status.title(medium: medium, german: german)
        return Button {
            guard !selected else { return }
            KuroAccessibility.impactHaptic(.light)
            if reduceMotion {
                selection = status
            } else {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    selection = status
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(title)
                        .font(.kuroCustom(16, weight: selected ? .semibold : .regular, relativeTo: .subheadline, maxSize: 30))
                    Text("\(count)")
                        .font(.kuroCustom(13, weight: .regular, relativeTo: .footnote, maxSize: 26))
                        .monospacedDigit()
                }
                .foregroundStyle(selected ? Color.kuroInk : Color.kuroInkQuiet)
                .lineLimit(1)
                ZStack {
                    Color.clear.frame(height: 2)
                    if selected {
                        Rectangle()
                            .fill(Color.kuroInk)
                            .frame(height: 2)
                            .matchedGeometryEffect(id: "folio-status-underline", in: underlineNamespace)
                    }
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(KuroPressStyle())
        .accessibilityLabel(german ? "\(title), \(count) Titel" : "\(title), \(count) \(count == 1 ? "title" : "titles")")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Clean single-row Collection masthead: medium switch on the left, search + view cycler + `•••` options
/// menu on the right. Collapses cleanly at accessibility sizes without shrinking hit targets below 44 pt.
struct FolioMastheadRow: View {
    @Binding var medium: MediaKind
    @Binding var density: FolioDensity
    @Binding var sort: FolioSort
    let tags: [String]
    let selectedTag: String?
    let isSearching: Bool
    let isSelecting: Bool
    let canSelect: Bool
    var gutter: CGFloat = KuroDesignSpacing.padding
    var groupSeasons: Binding<Bool>? = nil
    let onToggleSearch: () -> Void
    let onToggleSelect: () -> Void
    let onSelectTag: (String?) -> Void
    var onImport: (() -> Void)? = nil

    var body: some View {
        let german = KuroLocale.isGerman
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: KuroDesignSpacing.sm) {
                KuroMediumSwitch(selection: $medium, size: .compact)
                Spacer(minLength: KuroDesignSpacing.xs)
                trailingTools(german: german)
            }
            VStack(alignment: .leading, spacing: KuroDesignSpacing.xs) {
                KuroMediumSwitch(selection: $medium, size: .compact)
                HStack {
                    trailingTools(german: german)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, gutter)
        .padding(.top, KuroDesignSpacing.sm)
    }

    private func trailingTools(german: Bool) -> some View {
        HStack(spacing: 6) {
            Button {
                KuroAccessibility.impactHaptic(.light)
                onToggleSearch()
            } label: {
                Image(systemName: isSearching ? "xmark" : "magnifyingglass")
                    .font(.kuroCustom(14, weight: .semibold, relativeTo: .body, maxSize: 22))
                    .foregroundStyle(isSearching ? Color.kuroWhite : Color.kuroInk)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(isSearching ? Color.kuroControlInk : Color.kuroControlFill))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(KuroPressStyle())
            .accessibilityLabel(isSearching
                                ? (german ? "Suche schließen" : "Close search")
                                : (german ? "In der Liste suchen" : "Search this list"))

            Button {
                KuroAccessibility.impactHaptic(.light)
                withAnimation(KuroMotion.resolve(KuroMotion.contextChange)) {
                    density = density.next
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: density.systemImage)
                        .font(.kuroCustom(12, weight: .semibold, relativeTo: .caption1, maxSize: 18))
                        .accessibilityHidden(true)
                    Text(density.title(german: german))
                        .font(.kuroCustom(12, weight: .semibold, relativeTo: .caption1, maxSize: 20))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.kuroInk)
                .padding(.horizontal, 11)
                .frame(height: 34)
                .background(Capsule(style: .continuous).fill(Color.kuroControlFill))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(KuroPressStyle())
            .accessibilityLabel(german ? "Ansicht: \(density.title(german: true))" : "View: \(density.title(german: false))")
            .accessibilityHint(german ? "Wechselt zwischen Regal, Szenen und Liste" : "Cycles between Shelf, Scenes and Index")

            optionsMenu(german: german)
        }
    }

    private func optionsMenu(german: Bool) -> some View {
        Menu {
            Picker(selection: $sort) {
                ForEach(FolioSort.allCases) { option in
                    Text(option.title(german: german)).tag(option)
                }
            } label: {
                Label(german ? "Sortieren" : "Sort by", systemImage: "arrow.up.arrow.down")
            }

            if let groupSeasons {
                Button {
                    KuroAccessibility.impactHaptic(.light)
                    withAnimation(KuroMotion.resolve(KuroMotion.contextChange)) {
                        groupSeasons.wrappedValue.toggle()
                    }
                } label: {
                    Label(FolioGroupCopy.switchTitle(german: german),
                          systemImage: groupSeasons.wrappedValue ? "checkmark.circle.fill" : "square.stack")
                }
            }

            if canSelect || isSelecting {
                Button {
                    KuroAccessibility.impactHaptic(.light)
                    onToggleSelect()
                } label: {
                    Label(isSelecting
                          ? (german ? "Auswahl beenden" : "Done selecting")
                          : (german ? "Titel auswählen…" : "Select titles…"),
                          systemImage: isSelecting ? "checkmark.circle" : "checkmark.circle.badge.plus")
                }
            }

            if !tags.isEmpty {
                Menu {
                    if selectedTag != nil {
                        Button(OrganiseCopy.string(.allLists, german: german)) { onSelectTag(nil) }
                        Divider()
                    }
                    ForEach(tags, id: \.self) { tag in
                        let isSelected = selectedTag.map { LibraryTagRules.key($0) == LibraryTagRules.key(tag) } ?? false
                        Button {
                            onSelectTag(isSelected ? nil : tag)
                        } label: {
                            Label(tag, systemImage: isSelected ? "checkmark" : "tag")
                        }
                    }
                } label: {
                    Label(selectedTag.map { "#\($0)" } ?? OrganiseCopy.string(.tags, german: german), systemImage: "tag")
                }
            }

            if let onImport, !isSelecting {
                Divider()
                Button {
                    KuroAccessibility.impactHaptic(.light)
                    onImport()
                } label: {
                    Label(german ? "Liste importieren…" : "Import list…", systemImage: "square.and.arrow.down")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.kuroCustom(14, weight: .semibold, relativeTo: .body, maxSize: 22))
                .foregroundStyle(Color.kuroInk)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.kuroControlFill))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(KuroPressStyle())
        .accessibilityLabel(german ? "Weitere Optionen" : "More options")
    }
}

/// Density words, the sort menu, search and select in one quiet row (two rows when it does not fit).
struct FolioControlsRow: View {
    @Binding var density: FolioDensity
    @Binding var sort: FolioSort
    let isSearching: Bool
    let isSelecting: Bool
    let canSelect: Bool
    let onToggleSearch: () -> Void
    let onToggleSelect: () -> Void
    var gutter: CGFloat = KuroDesignSpacing.padding
    /// W6: the "Group seasons" word switch; nil hides it (flag off, or no reviewed group in this medium).
    var groupSeasons: Binding<Bool>? = nil
    var onImport: (() -> Void)? = nil

    var body: some View {
        let german = KuroLocale.isGerman
        ViewThatFits(in: .horizontal) {
            HStack(spacing: KuroDesignSpacing.md) {
                densityWords(german: german)
                groupSwitch(german: german)
                Spacer(minLength: KuroDesignSpacing.sm)
                sortMenu(german: german)
                importButton(german: german)
                searchButton(german: german)
                selectButton(german: german)
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: KuroDesignSpacing.md) {
                    densityWords(german: german)
                    groupSwitch(german: german)
                    Spacer(minLength: 0)
                }
                HStack(spacing: KuroDesignSpacing.md) {
                    sortMenu(german: german)
                    Spacer(minLength: 0)
                    importButton(german: german)
                    searchButton(german: german)
                    selectButton(german: german)
                }
            }
        }
        .padding(.horizontal, gutter)
    }

    private func densityWords(german: Bool) -> some View {
        HStack(spacing: KuroDesignSpacing.md) {
            ForEach(FolioDensity.allCases) { option in
                let selected = density == option
                Button {
                    guard !selected else { return }
                    KuroAccessibility.impactHaptic(.light)
                    withAnimation(KuroMotion.resolve(KuroMotion.contextChange)) { density = option }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(option.title(german: german))
                            .font(.kuroMeta(weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.kuroInk : Color.kuroInkQuiet)
                            .lineLimit(1)
                        Rectangle()
                            .fill(selected ? Color.kuroInk : Color.clear)
                            .frame(width: 16, height: 1.5)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(KuroPressStyle())
                .accessibilityLabel(option.title(german: german))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(german ? "Ansicht" : "View")
    }

    /// A word in the density-word style: selected underline, `.isSelected` trait, value "On"/"Off".
    @ViewBuilder
    private func groupSwitch(german: Bool) -> some View {
        if let groupSeasons {
            let on = groupSeasons.wrappedValue
            Button {
                KuroAccessibility.impactHaptic(.light)
                withAnimation(KuroMotion.resolve(KuroMotion.contextChange)) { groupSeasons.wrappedValue.toggle() }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(FolioGroupCopy.switchTitle(german: german))
                        .font(.kuroMeta(weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Color.kuroInk : Color.kuroInkQuiet)
                        .lineLimit(1)
                    Rectangle()
                        .fill(on ? Color.kuroInk : Color.clear)
                        .frame(width: 16, height: 1.5)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(KuroPressStyle())
            .accessibilityLabel(FolioGroupCopy.switchTitle(german: german))
            .accessibilityValue(FolioGroupCopy.switchValue(on: on, german: german))
            .accessibilityAddTraits(on ? [.isSelected] : [])
        }
    }

    private func sortMenu(german: Bool) -> some View {
        Menu {
            Picker(selection: $sort) {
                ForEach(FolioSort.allCases) { option in
                    Text(option.title(german: german)).tag(option)
                }
            } label: {
                Text(german ? "Sortieren" : "Sort")
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(sort.title(german: german))
                    .font(.kuroMeta(weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.kuroCustom(10, weight: .medium, relativeTo: .caption2, maxSize: 16))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Color.kuroInk)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(german ? "Sortieren: \(sort.title(german: true))" : "Sort: \(sort.title(german: false))")
    }

    @ViewBuilder
    private func importButton(german: Bool) -> some View {
        if let onImport, !isSelecting {
            Button {
                KuroAccessibility.impactHaptic(.light)
                onImport()
            } label: {
                Image(systemName: "square.and.arrow.down")
                    .font(.kuroCustom(15, weight: .regular, relativeTo: .body, maxSize: 24))
                    .foregroundStyle(Color.kuroInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(KuroPressStyle())
            .accessibilityLabel(german ? "Liste importieren" : "Import list")
        }
    }

    private func searchButton(german: Bool) -> some View {
        Button {
            KuroAccessibility.impactHaptic(.light)
            onToggleSearch()
        } label: {
            Image(systemName: isSearching ? "xmark" : "magnifyingglass")
                .font(.kuroCustom(15, weight: .regular, relativeTo: .body, maxSize: 24))
                .foregroundStyle(Color.kuroInk)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(KuroPressStyle())
        .accessibilityLabel(isSearching
                            ? (german ? "Suche schließen" : "Close search")
                            : (german ? "In der Liste suchen" : "Search this list"))
    }

    @ViewBuilder
    private func selectButton(german: Bool) -> some View {
        if canSelect || isSelecting {
            Button {
                KuroAccessibility.impactHaptic(.light)
                onToggleSelect()
            } label: {
                Text(isSelecting ? (german ? "Fertig" : "Done") : (german ? "Auswählen" : "Select"))
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(Color.kuroInk)
                    .lineLimit(1)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(KuroPressStyle())
        }
    }
}

/// The in-list search field (filters every loaded row; the host loads the rest of the list).
struct FolioSearchField: View {
    @Binding var text: String
    let medium: MediaKind
    var focused: FocusState<Bool>.Binding
    var gutter: CGFloat = KuroDesignSpacing.padding

    var body: some View {
        let german = KuroLocale.isGerman
        HStack(spacing: KuroDesignSpacing.sm) {
            Image(systemName: "magnifyingglass")
                .font(.kuroCustom(14, relativeTo: .body, maxSize: 22))
                .foregroundStyle(Color.kuroInkQuiet)
                .accessibilityHidden(true)
            TextField(FolioCopy.searchPlaceholder(medium: medium, german: german), text: $text)
                .font(.kuroBody())
                .foregroundStyle(Color.kuroInk)
                .textFieldStyle(.plain)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .focused(focused)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.kuroCustom(15, relativeTo: .body, maxSize: 22))
                        .foregroundStyle(Color.kuroInkQuiet)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(german ? "Suche löschen" : "Clear search")
            }
        }
        .padding(.leading, KuroDesignSpacing.md)
        .frame(minHeight: 44)
        .background(Color.kuroCanvasQuiet, in: RoundedRectangle(cornerRadius: KuroRadius.sm, style: .continuous))
        .padding(.horizontal, gutter)
    }
}

/// Completed-only verdict words, with the honest nudge when titles still need one.
struct FolioVerdictWords: View {
    @Binding var selection: FolioVerdictFilter
    let unsortedCount: Int
    var gutter: CGFloat = KuroDesignSpacing.padding

    var body: some View {
        let german = KuroLocale.isGerman
        VStack(alignment: .leading, spacing: 2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: KuroDesignSpacing.md) {
                    ForEach(FolioVerdictFilter.allCases) { option in
                        let selected = selection == option
                        Button {
                            KuroAccessibility.impactHaptic(.light)
                            selection = option
                        } label: {
                            Text(option.title(german: german))
                                .font(.kuroMeta(weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? Color.kuroInk : Color.kuroInkQuiet)
                                .underline(selected, color: Color.kuroInk)
                                .lineLimit(1)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                    }
                }
                .padding(.horizontal, gutter)
            }
            .kuroTrailingOverflowFade()
            .kuroSwipeExclusionZone()
            if unsortedCount > 0 {
                Text(german
                     ? "\(unsortedCount) abgeschlossene Titel haben noch kein Urteil."
                     : "\(unsortedCount) completed \(unsortedCount == 1 ? "title still needs" : "titles still need") a verdict.")
                    .font(.kuroMeta())
                    .foregroundStyle(Color.kuroInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, gutter)
            }
        }
    }
}

/// The batch bar: count, Add to list…, a status menu that includes Dropped, and Remove (red: destructive).
struct FolioBatchBar: View {
    let count: Int
    let medium: MediaKind
    let onChangeStatus: (FolioStatus) -> Void
    let onRemove: () -> Void
    var onAddToList: (() -> Void)? = nil

    var body: some View {
        let german = KuroLocale.isGerman
        ViewThatFits(in: .horizontal) {
            HStack(spacing: KuroDesignSpacing.sm) {
                countText(german: german)
                Spacer(minLength: 4)
                actionButtons(german: german)
            }
            VStack(alignment: .leading, spacing: KuroDesignSpacing.xs) {
                countText(german: german)
                HStack(spacing: KuroDesignSpacing.xs) {
                    actionButtons(german: german)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, KuroDesignSpacing.padding)
        .padding(.vertical, KuroDesignSpacing.sm)
        .background(
            Color.kuroCanvasPage
                .overlay(alignment: .top) { Rectangle().fill(Color.kuroHairline).frame(height: 0.5) }
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func countText(german: Bool) -> some View {
        Text(FolioCopy.selectedCount(count, german: german))
            .font(.kuroMeta(weight: .semibold))
            .foregroundStyle(Color.kuroInk)
            .monospacedDigit()
            .lineLimit(1)
    }

    @ViewBuilder
    private func actionButtons(german: Bool) -> some View {
        if let onAddToList {
            Button {
                KuroAccessibility.impactHaptic(.light)
                onAddToList()
            } label: {
                Text(OrganiseCopy.string(.addToList, german: german))
                    .font(.kuroMeta(weight: .semibold))
                    .foregroundStyle(Color.kuroWhite)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(Capsule(style: .continuous).fill(Color.kuroControlInk))
                    .contentShape(Capsule())
            }
            .buttonStyle(KuroPressStyle())
            .accessibilityIdentifier("folio.batch.addToList")
        }
        Menu {
            ForEach(FolioStatus.allCases) { status in
                Button(status.title(medium: medium, german: german)) { onChangeStatus(status) }
            }
        } label: {
            Text(german ? "Status" : "Status")
                .font(.kuroMeta(weight: .semibold))
                .foregroundStyle(Color.kuroInk)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .overlay(Capsule(style: .continuous).strokeBorder(Color.kuroKeyRim, lineWidth: 1))
                .contentShape(Capsule())
        }
        Button {
            KuroAccessibility.impactHaptic(.medium)
            onRemove()
        } label: {
            Text(german ? "Entfernen" : "Remove")
                .font(.kuroMeta(weight: .semibold))
                .foregroundStyle(Color.kuroDestructiveInk)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .overlay(Capsule(style: .continuous).strokeBorder(Color.kuroDestructiveInk.opacity(0.4), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(KuroPressStyle())
    }
}

/// One short notice at the bottom of the list with an optional action ("Ep. 8 marked." · Undo).
/// The action is a real 44 pt button, reachable with VoiceOver; the notice is announced once.
struct FolioNotice: Equatable, Identifiable {
    enum Tone: Equatable { case confirmation, problem }
    let id = UUID()
    let tone: Tone
    let message: String
    let actionTitle: String?
    /// Which Undo the action runs; nil with an `actionTitle` is the legacy +1 Undo (`.advance`).
    var undo: FolioNoticeUndo? = nil

    static func == (lhs: FolioNotice, rhs: FolioNotice) -> Bool { lhs.id == rhs.id }
}

/// The Undo a notice action performs (W10 adds the two Up next Undos next to the +1 Undo).
enum FolioNoticeUndo: Equatable {
    case advance
    case upNextPlan(UpNextPlanReceipt)
    case upNextDismiss(DiscoverFeedbackReceipt)
    case statusChange(key: MediaKey, previousStatus: ListStatus, previousProgress: Int)
}

struct FolioNoticeBar: View {
    let notice: FolioNotice
    let onAction: () -> Void

    var body: some View {
        HStack(spacing: KuroDesignSpacing.md) {
            if notice.tone == .problem {
                Image(systemName: "exclamationmark.circle")
                    .font(.kuroCustom(15, relativeTo: .body, maxSize: 24))
                    .foregroundStyle(Color.kuroError)
                    .accessibilityHidden(true)
            }
            Text(notice.message)
                .font(.kuroMeta(weight: .medium))
                .foregroundStyle(Color.kuroInk)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let title = notice.actionTitle {
                Button(action: onAction) {
                    Text(title)
                        .font(.kuroMeta(weight: .semibold))
                        .foregroundStyle(Color.kuroInk)
                        .underline(true, color: Color.kuroInk)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(KuroPressStyle())
            }
        }
        .padding(.horizontal, KuroDesignSpacing.md)
        .frame(minHeight: 52)
        .background(
            RoundedRectangle(cornerRadius: KuroRadius.sm, style: .continuous)
                .fill(Color.kuroCanvasPage)
                .overlay(RoundedRectangle(cornerRadius: KuroRadius.sm, style: .continuous)
                    .strokeBorder(Color.kuroKeyRim, lineWidth: 1))
        )
        .padding(.horizontal, KuroDesignSpacing.padding)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Overflow cue

/// A soft trailing fade on a sideways word strip while more of it lies past the trailing edge, so a
/// clipped last word ("Paused (") reads as "scroll for more" (visual QA). No fade once the end is
/// reached or when everything fits.
private struct KuroTrailingOverflowFade: ViewModifier {
    var width: CGFloat = 28
    @State private var hasMore = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxX < geometry.contentSize.width - 1
            } action: { _, more in
                hasMore = more
            }
            .mask {
                HStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(
                        colors: [.black, hasMore ? .clear : .black],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: width)
                }
            }
    }
}

extension View {
    /// Fades the trailing edge of a horizontal `ScrollView` while it has more content past that edge.
    func kuroTrailingOverflowFade() -> some View {
        modifier(KuroTrailingOverflowFade())
    }
}
