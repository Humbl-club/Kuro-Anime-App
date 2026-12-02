// W9 journey pages: "Your lists" (visual mosaic gallery + starter templates) and one list showcase
// (hero mosaic, + Add titles multi-picker, Ranked / Poster Grid views, Arrange mode, Share card export,
// Undo, and stale-move recovery). Both are journey pages (.kuroJourneyChrome); tool sheets use
// .kuroLeavesJourney() + .kuroNavigationLayer(...).

import KuroCore
import KuroLibrary
import SwiftUI

// MARK: - Index

struct CustomListsJourneyPage: View {
    static let pageID = "lists:index"

    static var page: JourneyPage {
        .custom(AnyJourneyPage(id: pageID, title: OrganiseCopy.text(.yourLists)) { CustomListsJourneyPage() })
    }

    var forcedGerman: Bool?

    @Environment(CustomListsStore.self) private var lists
    @Environment(NetworkMonitor.self) private var network
    @Environment(CollectionStore.self) private var collection: CollectionStore?
    @Environment(\.kuroRoutes) private var routes
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var collapse: CGFloat = 0
    @State private var nameTarget: NameTarget?
    @State private var seedHidden = false
    @State private var seedMessage: String?
    @State private var isCreatingStarter = false

    private struct NameTarget: Identifiable { let id = UUID() }

    private var german: Bool { forcedGerman ?? KuroLocale.isGerman }
    private func text(_ key: OrganiseCopy.Key) -> String { OrganiseCopy.string(key, german: german) }

    private var starterSuggestions: [String] {
        let taken = Set(lists.lists.map { LibraryTagRules.key($0.name) })
        let candidates = german
            ? ["Allzeit-Favoriten", "Wohlfühl-Rewatches", "Einsteiger-Tipps"]
            : ["All-Time Favorites", "Comfort Rewatches", "Starter Recs"]
        return candidates.filter { !taken.contains(LibraryTagRules.key($0)) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: KuroDesignSpacing.md) {
                HStack(alignment: .top, spacing: KuroDesignSpacing.md) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(text(.yourLists))
                            .font(.kuroEditorial(size: 32, weight: .semibold))
                            .foregroundStyle(Color.kuroInk)
                            .accessibilityAddTraits(.isHeader)
                        if !lists.lists.isEmpty {
                            Text(german
                                 ? "\(lists.lists.count) kuratierte Listen"
                                 : "\(lists.lists.count) curated \(lists.lists.count == 1 ? "shelf" : "shelves")")
                                .font(.kuroMeta())
                                .foregroundStyle(Color.kuroInkSecondary)
                                .monospacedDigit()
                        }
                    }
                    Spacer(minLength: 8)
                    if lists.loadState == .loaded || !lists.lists.isEmpty {
                        Button {
                            KuroAccessibility.impactHaptic(.light)
                            nameTarget = NameTarget()
                        } label: {
                            Text("+ \(text(.newList))")
                                .font(.kuroMeta(weight: .semibold))
                                .foregroundStyle(Color.kuroWhite)
                                .lineLimit(1)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 38)
                                .background(Capsule(style: .continuous).fill(Color.kuroControlInk))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(KuroPressStyle())
                        .accessibilityIdentifier("lists.new")
                    }
                }

                if lists.loadState == .loaded || !lists.lists.isEmpty {
                    seedOffer
                    if !starterSuggestions.isEmpty {
                        starterSection
                    }
                    if lists.lists.isEmpty {
                        KuroStateView(.empty, title: text(.noLists), message: text(.noListsHint), layout: .inline)
                    } else {
                        galleryGrid
                    }
                } else {
                    stateView
                }
            }
            .padding(KuroDesignSpacing.padding)
            .kuroReadableWidth()
        }
        .kuroCollapseTracking($collapse, start: 0, distance: 44)
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: KuroJourneyChrome.barHeight) }
        .background(Color.kuroCanvasPage)
        .tint(Color.kuroInk)
        .task {
            if let collection {
                lists.cacheMedia(collection.displayedFeedItems)
            }
            await lists.load()
            let previewKeys = lists.lists.flatMap { $0.items.prefix(4) }
            await lists.hydrate(previewKeys)
        }
        .task(id: lists.lists) {
            let previewKeys = lists.lists.flatMap { $0.items.prefix(4) }
            await lists.hydrate(previewKeys)
        }
        .sheet(item: $nameTarget) { _ in
            CustomListNameSheet(forcedGerman: forcedGerman) { name in
                switch await lists.create(name: name) {
                case .success(let created):
                    routes.openPage(CustomListJourneyPage.page(listId: created.id, name: created.name))
                    return nil
                case .failure(let error):
                    return error
                }
            }
            .kuroLeavesJourney()
        }
        .kuroNavigationLayer("lists.name", item: $nameTarget)
        .kuroJourneyChrome(title: text(.yourLists), collapseProgress: collapse)
        .presentationDragIndicator(.visible)
    }

    private var starterSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text(.starterIdeas))
                .kuroKicker()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(starterSuggestions, id: \.self) { idea in
                        Button {
                            createStarter(named: idea)
                        } label: {
                            Text("+ \(idea)")
                                .font(.kuroMeta(weight: .medium))
                                .foregroundStyle(Color.kuroInk)
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 36)
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(Color.kuroKeyRim, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                )
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(KuroPressStyle())
                        .disabled(isCreatingStarter)
                    }
                }
            }
        }
    }

    private var galleryGrid: some View {
        let count = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: count)
        return LazyVGrid(columns: columns, spacing: 12) {
            ForEach(lists.lists) { list in
                galleryCard(list)
            }
        }
    }

    private func galleryCard(_ list: CustomList) -> some View {
        let urls = list.items.prefix(4).map { lists.media[$0]?.imageURL }
        let countLine = german ? "\(list.items.count) Titel" : "\(list.items.count) \(list.items.count == 1 ? "title" : "titles")"
        let mix = OrganiseCopy.mediumMix(
            hasAnime: list.items.contains { $0.kind == .anime },
            hasManga: list.items.contains { $0.kind == .manga },
            german: german
        )
        return Button {
            KuroAccessibility.impactHaptic(.light)
            routes.openPage(CustomListJourneyPage.page(listId: list.id, name: list.name))
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                FolioCoverMosaic2x2(urls: urls)
                Text(list.name)
                    .font(.kuroTitleName())
                    .foregroundStyle(Color.kuroInk)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(list.items.isEmpty ? countLine : "\(countLine) · \(mix)")
                    .font(.kuroMeta())
                    .foregroundStyle(Color.kuroInkQuiet)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.kuroCanvasQuiet, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.kuroHairline, lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(KuroPressStyle(pressedScale: 0.985))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(list.name), \(countLine)")
        .accessibilityIdentifier("lists.row.\(list.name)")
    }

    @ViewBuilder
    private var stateView: some View {
        switch lists.loadState {
        case .failed:
            KuroStateView(network.isConnected ? .failed(hasCachedContent: false) : .offline(hasCachedContent: false),
                          title: text(network.isConnected ? .loadFailed : .offline), layout: .inline) {
                Task { await lists.load(force: true) }
            }
        case .unavailable:
            KuroStateView(.empty, title: text(.errUnavailable), layout: .inline)
        default:
            KuroStateView(.loading, layout: .inline)
        }
    }

    @ViewBuilder
    private var seedOffer: some View {
        let wanted = lists.importedListNames()
        if !wanted.isEmpty && !seedHidden {
            VStack(alignment: .leading, spacing: KuroDesignSpacing.xs) {
                Text(german ? "Dein Import enthielt \(wanted.count) Liste\(wanted.count == 1 ? "" : "n")."
                            : "Your import had \(wanted.count) list\(wanted.count == 1 ? "" : "s").")
                    .font(.kuroMeta(weight: .medium))
                    .foregroundStyle(Color.kuroInk)
                HStack(spacing: KuroDesignSpacing.lg) {
                    Button(text(.createTheseLists)) {
                        Task {
                            if case .failure(let error) = await lists.seedFromImport() {
                                seedMessage = OrganiseCopy.error(error, german: german)
                            } else {
                                seedHidden = true
                            }
                        }
                    }
                    .font(.kuroMeta(weight: .semibold))
                    .foregroundStyle(Color.kuroInk)
                    .underline(true, color: Color.kuroInk)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("lists.seed")
                    Button(text(.notNow)) { seedHidden = true }
                        .font(.kuroMeta(weight: .medium))
                        .foregroundStyle(Color.kuroInkSecondary)
                        .frame(minHeight: 44)
                }
                if let seedMessage {
                    Text(seedMessage).font(.kuroMeta()).foregroundStyle(Color.kuroError)
                }
            }
            .padding(12)
            .background(Color.kuroCanvasQuiet, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func createStarter(named name: String) {
        guard !isCreatingStarter else { return }
        isCreatingStarter = true
        Task {
            defer { isCreatingStarter = false }
            if case .success(let created) = await lists.create(name: name) {
                KuroAccessibility.successHaptic()
                routes.openPage(CustomListJourneyPage.page(listId: created.id, name: created.name))
            }
        }
    }
}

// MARK: - One list showcase

struct CustomListJourneyPage: View {
    static func pageID(_ id: UUID) -> String { "lists:\(id.uuidString.lowercased())" }

    static func page(listId: UUID, name: String) -> JourneyPage {
        .custom(AnyJourneyPage(id: pageID(listId), title: name) { CustomListJourneyPage(listId: listId) })
    }

    private enum ViewMode: String { case ranked, grid }

    let listId: UUID
    var forcedGerman: Bool?
    /// Render tests and previews open the page with Arrange on.
    var startsArranging = false
    /// Render tests show the stale-move notice without a server round trip.
    var previewStaleMove: CustomListPendingMove?

    @Environment(CustomListsStore.self) private var lists
    @Environment(LibraryStore.self) private var library: LibraryStore?
    @Environment(LibraryActions.self) private var libraryActions: LibraryActions?
    @Environment(CollectionStore.self) private var collection: CollectionStore?
    @Environment(\.kuroRoutes) private var routes
    @Environment(\.kuroJourney) private var journey
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var collapse: CGFloat = 0
    @State private var arranging: Bool
    @State private var viewMode: ViewMode = .ranked
    @State private var isRanked: Bool = true
    @State private var notice: FolioNotice?
    @State private var staleMove: CustomListPendingMove?
    @State private var removal: CustomListRemoval?
    @State private var confirmDelete = false
    @State private var nameTarget: NameTarget?
    @State private var organiseTarget: OrganiseTarget?
    @State private var showAddTitles = false
    @State private var showShareSheet = false
    @State private var noticeTask: Task<Void, Never>?

    private struct NameTarget: Identifiable { let id = UUID() }
    private struct OrganiseTarget: Identifiable {
        let media: Media
        var id: String { media.stableKey }
    }

    init(listId: UUID, forcedGerman: Bool? = nil, startsArranging: Bool = false, previewStaleMove: CustomListPendingMove? = nil) {
        self.listId = listId
        self.forcedGerman = forcedGerman
        self.startsArranging = startsArranging
        self.previewStaleMove = previewStaleMove
        _arranging = State(initialValue: startsArranging)
        _staleMove = State(initialValue: previewStaleMove)
    }

    private var german: Bool { forcedGerman ?? KuroLocale.isGerman }
    private func text(_ key: OrganiseCopy.Key) -> String { OrganiseCopy.string(key, german: german) }
    private var list: CustomList? { lists.lists.first { $0.id == listId } }

    var body: some View {
        Group {
            if let list {
                content(list)
            } else if lists.loadState == .loaded {
                KuroStateView(.empty, title: text(.errNotFound), layout: .page)
            } else {
                KuroStateView(.loading, layout: .page)
            }
        }
        .background(Color.kuroCanvasPage)
        .tint(Color.kuroInk)
        .safeAreaInset(edge: .bottom, spacing: 0) { noticeBar }
        .confirmationDialog(text(.deleteListConfirm), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(text(.deleteList), role: .destructive) {
                Task {
                    if case .success = await lists.delete(listId) {
                        if journey?.isPushed == true { journey?.pop() }
                        else if let journey { journey.close() }
                        else { routes.openPage(CustomListsJourneyPage.page) }
                    }
                }
            }
            Button(text(.cancel), role: .cancel) {}
        }
        .sheet(item: $nameTarget) { _ in
            CustomListNameSheet(initialName: list?.name, forcedGerman: forcedGerman) { name in
                if case .failure(let error) = await lists.rename(listId, to: name) { return error }
                return nil
            }
            .kuroLeavesJourney()
        }
        .kuroNavigationLayer("lists.rename", item: $nameTarget)
        .sheet(item: $organiseTarget) { target in
            TitleOrganiseSheet(media: target.media, forcedGerman: forcedGerman).kuroLeavesJourney()
        }
        .kuroNavigationLayer("lists.organise", item: $organiseTarget)
        .sheet(isPresented: $showAddTitles) {
            CustomListAddTitlesSheet(listId: listId, forcedGerman: forcedGerman) { added, _, failed in
                if failed == 0, added > 0, let name = list?.name {
                    show(FolioNotice(tone: .confirmation,
                                     message: OrganiseCopy.addedToList(added, name: name, german: german),
                                     actionTitle: nil))
                } else if failed > 0 {
                    show(FolioNotice(tone: .problem, message: OrganiseCopy.error(.failed, german: german), actionTitle: nil))
                }
            }
            .kuroLeavesJourney()
        }
        .kuroNavigationLayer("lists.addTitles", isPresented: $showAddTitles)
        .sheet(isPresented: $showShareSheet) {
            if let list {
                CustomListShareSheet(list: list, media: lists.media, ranked: isRanked, forcedGerman: forcedGerman)
                    .kuroLeavesJourney()
            }
        }
        .kuroNavigationLayer("lists.share", isPresented: $showShareSheet)
        .task(id: "\(listId.uuidString)|\(lists.currentAccountId ?? "anon")") {
            isRanked = CustomListPreferences.isRanked(listId: listId, accountId: lists.currentAccountId)
            if let collection { lists.cacheMedia(collection.displayedFeedItems) }
            await lists.load()
        }
        .onDisappear { noticeTask?.cancel() }
        .kuroJourneyChrome(title: list?.name ?? "", collapseProgress: collapse)
        .presentationDragIndicator(.visible)
    }

    // MARK: Content

    @ViewBuilder
    private func content(_ list: CustomList) -> some View {
        if arranging {
            arrangingList(list)
        } else {
            showcaseScroll(list)
        }
    }

    private func showcaseScroll(_ list: CustomList) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: KuroDesignSpacing.md) {
                if !list.items.isEmpty {
                    heroMosaic(list)
                }
                headerBlock(list)
                actionBar(list)
                Rectangle()
                    .fill(Color.kuroHairline)
                    .frame(height: 0.5)

                if list.items.isEmpty {
                    emptyListState
                } else if viewMode == .grid {
                    posterGrid(list)
                } else {
                    rankedRows(list)
                }
            }
            .padding(KuroDesignSpacing.padding)
            .kuroReadableWidth()
        }
        .kuroCollapseTracking($collapse, start: 0, distance: 44)
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: KuroJourneyChrome.barHeight) }
        .task(id: list.items) {
            if let collection { lists.cacheMedia(collection.displayedFeedItems) }
            await lists.hydrate(list.items)
        }
    }

    private func arrangingList(_ list: CustomList) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
                    headerBlock(list)
                    actionBar(list)
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.kuroCanvasPage)
            }
            if list.items.isEmpty {
                emptyListState
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.kuroCanvasPage)
            }
            ForEach(Array(list.items.enumerated()), id: \.element) { index, key in
                row(key, index: index, listCount: list.items.count)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.kuroCanvasPage)
            }
            .onMove { offsets, destination in
                guard arranging else { return }
                Task { handle(await lists.move(in: listId, fromOffsets: offsets, toOffset: destination)) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(.active))
        .kuroCollapseTracking($collapse, start: 0, distance: 44)
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: KuroJourneyChrome.barHeight) }
        .task(id: list.items) {
            if let collection { lists.cacheMedia(collection.displayedFeedItems) }
            await lists.hydrate(list.items)
        }
    }

    private func heroMosaic(_ list: CustomList) -> some View {
        let slice = (0..<4).map { index -> String? in
            guard !list.items.isEmpty else { return nil }
            let key = list.items[index % list.items.count]
            return lists.media[key]?.imageURL
        }
        return GeometryReader { proxy in
            let slotW = max(1, (proxy.size.width - 6) / 4)
            HStack(spacing: 2) {
                ForEach(0..<4, id: \.self) { index in
                    KuroCachedAsyncImage(url: URL(string: slice[index] ?? ""), maxPixelSize: 280) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fill)
                                .frame(width: slotW, height: 104)
                                .clipped()
                        default:
                            Rectangle().fill(Color.kuroMissingArt)
                                .frame(width: slotW, height: 104)
                        }
                    }
                }
            }
        }
        .frame(height: 104)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.kuroHairline, lineWidth: 0.5)
        )
        .accessibilityHidden(true)
    }

    private func headerBlock(_ list: CustomList) -> some View {
        let countLine = german
            ? "\(list.items.count) Titel"
            : "\(list.items.count) \(list.items.count == 1 ? "title" : "titles")"
        let mix = OrganiseCopy.mediumMix(
            hasAnime: list.items.contains { $0.kind == .anime },
            hasManga: list.items.contains { $0.kind == .manga },
            german: german
        )
        let meta = list.items.isEmpty ? countLine : "\(countLine) · \(mix)"
        return VStack(alignment: .leading, spacing: 4) {
            Text(list.name)
                .font(.kuroEditorial(size: 28, weight: .semibold))
                .foregroundStyle(Color.kuroInk)
                .accessibilityAddTraits(.isHeader)
            Text(isRanked && !list.items.isEmpty ? "\(meta) · \(text(.ranked))" : meta)
                .font(.kuroMeta())
                .foregroundStyle(Color.kuroInkSecondary)
                .monospacedDigit()
        }
    }

    private func actionBar(_ list: CustomList) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if library != nil, !arranging {
                    Button {
                        KuroAccessibility.impactHaptic(.light)
                        showAddTitles = true
                    } label: {
                        Text("+ \(text(.addTitles))")
                            .font(.kuroMeta(weight: .semibold))
                            .foregroundStyle(Color.kuroWhite)
                            .lineLimit(1)
                            .padding(.horizontal, 13)
                            .frame(minHeight: 36)
                            .background(Capsule(style: .continuous).fill(Color.kuroControlInk))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(KuroPressStyle())
                    .accessibilityIdentifier("list.addTitles")
                }

                if !arranging && !list.items.isEmpty {
                    quietActionPill(viewMode == .ranked ? text(.grid) : text(.ranked),
                                    id: "list.viewToggle",
                                    active: false) {
                        withAnimation(KuroMotion.resolve(KuroMotion.contextChange)) {
                            viewMode = viewMode == .ranked ? .grid : .ranked
                        }
                    }
                }

                if !list.items.isEmpty || arranging {
                    quietActionPill(text(arranging ? .done : .arrange),
                                    id: "list.arrange",
                                    active: arranging) {
                        arranging.toggle()
                    }
                }

                if !arranging && !list.items.isEmpty {
                    quietActionPill("\(text(.share)) ↗", id: "list.share", active: false) {
                        showShareSheet = true
                    }
                }

                Menu {
                    Button {
                        nameTarget = NameTarget()
                    } label: {
                        Label(text(.rename), systemImage: "pencil")
                    }
                    .accessibilityIdentifier("list.rename")

                    Button {
                        isRanked.toggle()
                        CustomListPreferences.setRanked(isRanked, listId: listId, accountId: lists.currentAccountId)
                    } label: {
                        Label(text(.rankedNumbers), systemImage: isRanked ? "checkmark" : "list.number")
                    }

                    Divider()

                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Label(text(.deleteList), systemImage: "trash")
                    }
                    .accessibilityIdentifier("list.delete")
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.kuroCustom(14, weight: .semibold, relativeTo: .body, maxSize: 22))
                        .foregroundStyle(Color.kuroInk)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.kuroControlFill))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("list.menu")
            }
        }
    }

    private func quietActionPill(_ label: String, id: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            KuroAccessibility.impactHaptic(.light)
            action()
        } label: {
            Text(label)
                .font(.kuroMeta(weight: .semibold))
                .foregroundStyle(active ? Color.kuroWhite : Color.kuroInk)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(Capsule(style: .continuous).fill(active ? Color.kuroControlInk : Color.kuroControlFill))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(KuroPressStyle())
        .accessibilityIdentifier(id)
    }

    private var emptyListState: some View {
        VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
            KuroStateView(.empty, title: text(.empty), layout: .inline)
            if library != nil {
                Button {
                    KuroAccessibility.impactHaptic(.light)
                    showAddTitles = true
                } label: {
                    Text("+ \(text(.addTitles))")
                        .font(.kuroMeta(weight: .semibold))
                        .foregroundStyle(Color.kuroWhite)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 40)
                        .background(Capsule(style: .continuous).fill(Color.kuroControlInk))
                }
                .buttonStyle(KuroPressStyle())
            }
        }
    }

    private func rankedRows(_ list: CustomList) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(list.items.enumerated()), id: \.element) { index, key in
                row(key, index: index, listCount: list.items.count)
                if index < list.items.count - 1 {
                    Rectangle().fill(Color.kuroHairline).frame(height: 0.5)
                        .padding(.leading, isRanked ? 92 : 60)
                }
            }
        }
    }

    private func posterGrid(_ list: CustomList) -> some View {
        let colCount = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: colCount)
        return LazyVGrid(columns: columns, spacing: 18) {
            ForEach(Array(list.items.enumerated()), id: \.element) { index, key in
                let media = lists.media[key]
                let tracked = lists.isTracked(key)
                Button {
                    KuroAccessibility.impactHaptic(.light)
                    routes.openMedia(MediaRoute(key))
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Color.clear
                            .aspectRatio(KuroCardMetrics.imageAspectRatio, contentMode: .fit)
                            .overlay {
                                KuroCachedAsyncImage(url: URL(string: media?.imageURL ?? ""), maxPixelSize: 400) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image.resizable().aspectRatio(contentMode: .fill)
                                    default:
                                        Rectangle().fill(Color.kuroMissingArt)
                                    }
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.kuroHairline, lineWidth: 0.5)
                            )
                            .overlay(alignment: .topLeading) {
                                if isRanked {
                                    Text(String(format: "%02d", index + 1))
                                        .font(.kuroEditorial(size: 13, weight: .bold))
                                        .foregroundStyle(Color.white)
                                        .monospacedDigit()
                                        .frame(width: 26, height: 26)
                                        .background(Color.kuroControlInk.opacity(0.86), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                        .padding(7)
                                }
                            }
                        Text(media?.title ?? "\(key.kind == .manga ? "Manga" : "Anime") #\(key.id)")
                            .font(.kuroCustom(13.5, weight: .semibold, relativeTo: .subheadline, maxSize: 26))
                            .foregroundStyle(Color.kuroInk)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(metadataLine(for: key, media: media, tracked: tracked))
                            .font(.kuroMeta())
                            .foregroundStyle(Color.kuroInkQuiet)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(KuroPressStyle(pressedScale: 0.985))
                .contextMenu { rowContextMenu(key: key, media: media, tracked: tracked) }
                .accessibilityIdentifier("list.item.\(key.kind.rawValue).\(key.id)")
            }
        }
    }

    private func metadataLine(for key: MediaKey, media: Media?, tracked: Bool) -> String {
        var parts = [key.kind == .manga ? "Manga" : "Anime"]
        if let year = media?.year, !year.isEmpty { parts.append(year) }
        if let entry = library?.entry(for: key) {
            let statusWord = FolioStatus(listStatus: entry.status).title(medium: key.kind, german: german)
            parts.append(statusWord)
            if entry.status == .completed, let verdict = entry.verdict {
                parts.append(verdict.name(german: german))
            } else if entry.status == .current || entry.status == .repeating || entry.status == .paused {
                let total = media.flatMap { FolioPolicy.total(of: $0) }
                if let pos = FolioPolicy.positionLine(medium: key.kind, progress: entry.progress, total: total, german: german) {
                    parts.append(pos)
                }
            }
        } else if !tracked {
            parts.append(text(.notInLibrary))
        }
        return parts.joined(separator: " · ")
    }

    private func row(_ key: MediaKey, index: Int, listCount: Int) -> some View {
        let media = lists.media[key]
        let tracked = lists.isTracked(key)
        return HStack(spacing: 10) {
            Button {
                guard !arranging else { return }
                KuroAccessibility.impactHaptic(.light)
                routes.openMedia(MediaRoute(key))
            } label: {
                HStack(spacing: 11) {
                    if isRanked {
                        Text(String(format: "%02d", index + 1))
                            .font(.kuroEditorial(size: 19, weight: .semibold))
                            .foregroundStyle(index < 3 ? Color.kuroInk : Color.kuroInkQuiet)
                            .monospacedDigit()
                            .frame(width: 26, alignment: .leading)
                    }
                    FolioArtwork(url: media?.imageURL, width: 48, height: 70, cornerRadius: 7, maxPixelSize: 140, topBiased: true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(media?.title ?? "\(key.kind == .manga ? "Manga" : "Anime") #\(key.id)")
                            .font(.kuroTitleName())
                            .foregroundStyle(Color.kuroInk)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(metadataLine(for: key, media: media, tracked: tracked))
                            .font(.kuroMeta())
                            .foregroundStyle(Color.kuroInkQuiet)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 74, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !tracked && !arranging, let libraryActions {
                Button {
                    KuroAccessibility.impactHaptic(.light)
                    Task {
                        _ = await libraryActions.apply(LibraryEdit(status: .set(.planning)), to: key, createIfMissing: .planning)
                    }
                } label: {
                    Text("+ \(text(.addToPlan))")
                        .font(.kuroCustom(11, weight: .semibold, relativeTo: .caption1, maxSize: 18))
                        .foregroundStyle(Color.kuroInk)
                        .padding(.horizontal, 9)
                        .frame(minHeight: 32)
                        .background(Capsule(style: .continuous).fill(Color.kuroCanvasQuiet))
                        .overlay(Capsule(style: .continuous).strokeBorder(Color.kuroKeyRim, lineWidth: 0.75))
                        .frame(minHeight: 44)
                }
                .buttonStyle(KuroPressStyle())
            } else if arranging {
                HStack(spacing: 4) {
                    Button {
                        Task { handle(await lists.move(in: listId, fromOffsets: IndexSet(integer: index), toOffset: index - 1)) }
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.kuroControlFill))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(index == 0)
                    .opacity(index == 0 ? 0.35 : 1)
                    .accessibilityLabel(german ? "Nach oben" : "Move up")

                    Button {
                        Task { handle(await lists.move(in: listId, fromOffsets: IndexSet(integer: index), toOffset: index + 2)) }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.kuroControlFill))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(index >= listCount - 1)
                    .opacity(index >= listCount - 1 ? 0.35 : 1)
                    .accessibilityLabel(german ? "Nach unten" : "Move down")

                    Button {
                        remove(key)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.kuroDestructiveInk)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.kuroControlFill))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(text(.removeFromList))
                }
            }
        }
        .padding(.vertical, 6)
        .contextMenu { rowContextMenu(key: key, media: media, tracked: tracked) }
        .accessibilityIdentifier("list.item.\(key.kind.rawValue).\(key.id)")
    }

    @ViewBuilder
    private func rowContextMenu(key: MediaKey, media: Media?, tracked: Bool) -> some View {
        if tracked, let media {
            Button { organiseTarget = OrganiseTarget(media: media) } label: {
                Label(text(.tagsAndLists), systemImage: "tag.circle")
            }
        }
        Button(role: .destructive) { remove(key) } label: {
            Label(text(.removeFromList), systemImage: "minus.circle")
        }
    }

    // MARK: Notices and actions

    @ViewBuilder
    private var noticeBar: some View {
        if let staleMove {
            FolioNoticeBar(notice: FolioNotice(tone: .problem, message: text(.staleMove),
                                               actionTitle: staleMove.isRetry ? nil : text(.tryAgain))) {
                let pending = staleMove
                self.staleMove = nil
                Task { handle(await lists.retry(pending)) }
            }
            .padding(.bottom, KuroDesignSpacing.sm)
        } else if let notice {
            FolioNoticeBar(notice: notice) { undoRemoval() }
                .padding(.bottom, KuroDesignSpacing.sm)
        }
    }

    private func handle(_ outcome: CustomListMoveOutcome) {
        switch outcome {
        case .moved: break
        case .stale(let pending): staleMove = pending
        case .failed(let error):
            if error == .staleList {
                staleMove = nil
                show(FolioNotice(tone: .problem, message: text(.staleMove), actionTitle: nil))
            } else {
                show(FolioNotice(tone: .problem, message: OrganiseCopy.error(error, german: german), actionTitle: nil))
            }
        }
    }

    private func remove(_ key: MediaKey) {
        Task {
            let receipt = await lists.remove(key, from: listId)
            removal = receipt
            show(FolioNotice(tone: .confirmation, message: text(.removed), actionTitle: receipt == nil ? nil : text(.undo)))
        }
    }

    private func undoRemoval() {
        guard let receipt = removal else { return }
        removal = nil
        notice = nil
        Task { _ = await lists.undo(receipt) }
    }

    private func show(_ next: FolioNotice) {
        notice = next
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(next.actionTitle == nil ? 3 : 6))
            guard !Task.isCancelled else { return }
            notice = nil
        }
    }
}
