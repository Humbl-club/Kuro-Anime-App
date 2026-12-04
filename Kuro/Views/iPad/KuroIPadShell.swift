import KuroCore
import SwiftUI

/// Pure localized sidebar labels and icons for the iPad split-view shell.
nonisolated enum KuroIPadSidebarCopy {
    static func icon(for section: KuroMainView.Section) -> String {
        switch section {
        case .home: return "house"
        case .discover: return "sparkles"
        case .taste: return "rectangle.stack"
        case .collection: return "books.vertical"
        case .clubs: return "person.2"
        case .browse: return "square.grid.2x2"
        case .concierge: return "bubble.left.and.text.bubble.right"
        }
    }

    static func label(for section: KuroMainView.Section, german: Bool) -> String {
        switch section {
        case .home: return german ? "Start" : "Home"
        case .discover: return german ? "Entdecken" : "Discover"
        case .taste: return german ? "Geschmack" : "Taste"
        case .collection: return german ? "Sammlung" : "Collection"
        case .clubs: return "Clubs"
        case .browse: return german ? "Katalog" : "Browse"
        case .concierge: return "Concierge"
        }
    }
}

/// Adaptive iPad split-view shell used when `horizontalSizeClass == .regular`.
/// Preserves monochrome editorial tokens and routes all pushes through `JourneyPage`.
struct KuroIPadShell<DetailContent: View>: View {
    @Binding var selection: KuroMainView.Section
    let order: [KuroMainView.Section]
    let hasUnseenClubActivity: Bool
    let backgroundCanvas: Color
    let onSelectSection: (KuroMainView.Section) -> Void
    let onOpenSearch: () -> Void
    let onOpenProfile: () -> Void
    @ViewBuilder let detail: (KuroMainView.Section) -> DetailContent

    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    private var german: Bool { KuroLocale.isGerman }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: "KURO")
                    .font(.kuroCustom(18, weight: .heavy, relativeTo: .title2, maxSize: 28))
                    .tracking(3)
                    .foregroundStyle(Color.kuroInk)
                    .padding(.horizontal, KuroDesignSpacing.md)
                    .padding(.top, KuroDesignSpacing.md)
                    .padding(.bottom, KuroDesignSpacing.lg)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 4) {
                        ForEach(order, id: \.self) { section in
                            let selected = selection == section
                            Button {
                                KuroAccessibility.selectionHaptic()
                                onSelectSection(section)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: KuroIPadSidebarCopy.icon(for: section))
                                        .font(.system(size: 15, weight: selected ? .semibold : .regular))
                                        .frame(width: 22)
                                    Text(KuroIPadSidebarCopy.label(for: section, german: german))
                                        .font(.kuroBody(weight: selected ? .semibold : .regular))
                                    Spacer(minLength: 4)
                                    if section == .clubs && hasUnseenClubActivity {
                                        Circle()
                                            .fill(selected ? Color.white : Color.kuroInk)
                                            .frame(width: 6, height: 6)
                                            .accessibilityLabel(german ? "Neue Aktivität" : "New activity")
                                    }
                                }
                                .foregroundStyle(selected ? Color.white : Color.kuroInk)
                                .padding(.horizontal, 12)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: KuroRadius.sm, style: .continuous)
                                        .fill(selected ? Color.kuroInk : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? [.isSelected] : [])
                            .accessibilityIdentifier("ipad.sidebar.\(section.title.lowercased())")
                        }
                    }
                    .padding(.horizontal, KuroDesignSpacing.sm)
                }

                Spacer(minLength: KuroDesignSpacing.md)

                Rectangle()
                    .fill(Color.kuroHairline)
                    .frame(height: 1)
                    .padding(.horizontal, KuroDesignSpacing.md)

                VStack(spacing: 2) {
                    sidebarToolButton(
                        title: german ? "Suche" : "Search",
                        icon: "magnifyingglass",
                        identifier: "ipad.sidebar.search",
                        action: onOpenSearch
                    )
                    sidebarToolButton(
                        title: german ? "Profil" : "Profile",
                        icon: "person.crop.circle",
                        identifier: "ipad.sidebar.profile",
                        action: onOpenProfile
                    )
                }
                .padding(.horizontal, KuroDesignSpacing.sm)
                .padding(.vertical, KuroDesignSpacing.sm)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.kuroCanvasPage)
            .navigationSplitViewColumnWidth(min: 220, ideal: 248, max: 290)
        } detail: {
            ZStack {
                backgroundCanvas.ignoresSafeArea()
                detail(selection)
                    .environment(\.kuroPagerSection, selection)
                    .environment(\.kuroIsCurrentPagerSection, true)
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    private func sidebarToolButton(
        title: String,
        icon: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            KuroAccessibility.selectionHaptic()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .regular))
                    .frame(width: 22)
                Text(title)
                    .font(.kuroBody(weight: .regular))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.kuroInk)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}
