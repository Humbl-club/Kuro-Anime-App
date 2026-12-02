import SwiftUI

// MARK: - Provider links (detail pages)
// The watch/read provider presentation shared by the Anime and Manga action bars: the provider
// selection sheet with its explainer and link cards, and the provider brand mark. Which items a page
// shows is resolved by the ProviderAvailability owner as one `ProviderLinkSnapshot`
// (ProviderAvailabilityStore+DetailLinks.swift) from the pure builders in
// Kuro/Providers/ProviderLinkBuilders.swift; the views only render it.

struct ProviderSelectionSheet: View {
    let title: String
    let links: [ProviderSheetItem]
    let statusCaption: String?
    var mediaType: String? = nil
    var mediaId: Int? = nil
    var originalLanguage: String? = nil
    let onSelect: (ProviderSheetItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(ProviderAvailabilityStore.self) private var availability: ProviderAvailabilityStore?
    @Environment(FeatureFlags.self) private var envFlags: FeatureFlags?

    @State private var globalProviders: [ProviderAvailabilityProvider] = []
    @State private var isLoadingGlobal = false
    @State private var scope: ProviderAvailabilityScope = .allCountries
    @State private var selectedLanguage: String? = nil
    @State private var didInitializeFilter = false

    private var isStreamingAvailabilityEnabled: Bool {
        (envFlags ?? availability?.flags)?.isStreamingAvailabilityV1Enabled ?? false
    }

    private var isAnimeInteractiveLookup: Bool {
        mediaType?.uppercased() == "ANIME" && mediaId != nil && isStreamingAvailabilityEnabled
    }

    private var activeRegion: String {
        availability?.effectiveStreamingCountryCode ?? KuroStreamingRegion.deviceCountryCode()
    }

    private var providerRanking: [String] {
        availability?.animeProviderRanking ?? ["crunchyroll", "netflix", "hidive", "disney", "amazon", "hulu", "youtube", "apple", "max"]
    }

    private var availableLanguages: [String] {
        KuroStreamingLanguage.availableLanguages(from: globalProviders, locale: KuroLocale.locale)
    }

    private var filteredMatches: [ProviderLanguageCountryMatch] {
        guard !globalProviders.isEmpty else { return [] }
        return ProviderAvailabilityLanguageFilter.matches(
            providers: globalProviders,
            scope: scope,
            languageCode: selectedLanguage,
            originalLanguage: originalLanguage,
            ranking: providerRanking
        )
    }

    private var globalMatchCountForLanguage: Int {
        guard !globalProviders.isEmpty else { return 0 }
        return ProviderAvailabilityLanguageFilter.matches(
            providers: globalProviders,
            scope: .allCountries,
            languageCode: selectedLanguage,
            originalLanguage: originalLanguage,
            ranking: providerRanking
        ).count
    }

    private var hasVerifiedGlobalData: Bool {
        !globalProviders.isEmpty
    }

    private var isVerifiedOnly: Bool {
        hasVerifiedGlobalData || (!links.isEmpty && links.allSatisfy(\.isVerified))
    }

    private var displayLinkCount: Int {
        hasVerifiedGlobalData ? filteredMatches.count : links.count
    }

    private var explainerTitle: String {
        if hasVerifiedGlobalData {
            return KuroLocale.text("Matched to this title", "Zu diesem Titel passend")
        }
        if links.isEmpty { return KuroLocale.text("No legal links yet", "Noch keine legalen Links") }
        return isVerifiedOnly
            ? KuroLocale.text("Matched to this title", "Zu diesem Titel passend")
            : KuroLocale.text("From the provider's catalogue", "Aus dem Katalog des Anbieters")
    }

    private var explainerBody: String {
        if hasVerifiedGlobalData {
            let regionName = KuroStreamingRegion.localizedName(for: activeRegion, locale: KuroLocale.locale)
            return switch scope {
            case .region:
                KuroLocale.text(
                    "Streaming options in \(regionName). Switch to All countries or filter by audio & subtitles.",
                    "Streaming-Angebote in \(regionName). Wechsle zu Alle Länder oder filtere nach Ton & Untertiteln."
                )
            case .allCountries:
                KuroLocale.text(
                    "Global availability by provider and language. Country availability depends on each provider.",
                    "Weltweite Verfügbarkeit nach Anbieter und Sprache. Die Länderverfügbarkeit hängt vom Anbieter ab."
                )
            }
        }
        if links.isEmpty {
            return KuroLocale.text("There's no legal link for this title yet.", "Für diesen Titel gibt es noch keinen legalen Link.")
        }
        return isVerifiedOnly
            ? KuroLocale.text(
                "These providers carry this title. Language and subtitles may vary by region.",
                "Diese Anbieter führen den Titel. Sprache und Untertitel können je nach Region abweichen.")
            : KuroLocale.text(
                "Legal links from each provider's catalogue. Whether this title is there may vary by region.",
                "Legale Links aus den Katalogen der Anbieter. Ob der Titel dort verfügbar ist, kann je nach Region abweichen.")
    }

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: KuroSpacing.lg) {
                    ProviderSelectionExplainerCard(
                        title: explainerTitle,
                        message: explainerBody,
                        linkCount: displayLinkCount,
                        isVerifiedOnly: isVerifiedOnly,
                        statusCaption: statusCaption,
                        loadingDetailCaption: isLoadingGlobal && !hasVerifiedGlobalData
                            ? KuroLocale.text("Loading countries & languages…", "Lade Länder & Sprachen…")
                            : nil
                    )

                    if hasVerifiedGlobalData {
                        filterControls
                        matchedLinksSection
                    } else {
                        fallbackLinksSection
                    }

                    if isVerifiedOnly && (hasVerifiedGlobalData || !links.isEmpty) {
                        Text(KuroLocale.text(
                            "Streaming availability data by Movie of the Night",
                            "Streaming-Daten von Movie of the Night"
                        ))
                        .font(.kuroCustom(11, weight: .regular, relativeTo: .caption2, maxSize: 16))
                        .foregroundStyle(Color.kuroMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                    }
                }
                .padding(.horizontal, KuroDesignSpacing.padding)
                .padding(.top, KuroSpacing.md)
                .padding(.bottom, KuroSpacing.xl)
            }
            .background(Color.kuroBackground)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    DetailSheetCloseButton { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: mediaId) {
            await loadGlobalAvailability()
        }
    }

    @ViewBuilder
    private var filterControls: some View {
        let regionName = KuroStreamingRegion.localizedName(for: activeRegion, locale: KuroLocale.locale)
        VStack(alignment: .leading, spacing: KuroSpacing.sm) {
            Text(KuroLocale.text("Region & Language", "Region & Sprache"))
                .kuroKicker()
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 8) {
                ProviderFilterPill(
                    label: "\(regionName) (\(activeRegion))",
                    isSelected: scope == .region(activeRegion)
                ) {
                    KuroAccessibility.impactHaptic(.light)
                    scope = .region(activeRegion)
                }

                ProviderFilterPill(
                    label: KuroLocale.text("All countries", "Alle Länder"),
                    isSelected: scope == .allCountries
                ) {
                    KuroAccessibility.impactHaptic(.light)
                    scope = .allCountries
                }
            }

            if !availableLanguages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ProviderFilterPill(
                            label: KuroLocale.text("Any language", "Alle Sprachen"),
                            isSelected: selectedLanguage == nil
                        ) {
                            KuroAccessibility.impactHaptic(.light)
                            selectedLanguage = nil
                        }

                        ForEach(availableLanguages, id: \.self) { code in
                            let langName = KuroStreamingLanguage.localizedName(for: code, locale: KuroLocale.locale)
                            let label = langName.caseInsensitiveCompare(code) == .orderedSame
                                ? code.uppercased()
                                : "\(langName) · \(code.uppercased())"
                            ProviderFilterPill(
                                label: label,
                                isSelected: selectedLanguage == code
                            ) {
                                KuroAccessibility.impactHaptic(.light)
                                selectedLanguage = selectedLanguage == code ? nil : code
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    @ViewBuilder
    private var matchedLinksSection: some View {
        if filteredMatches.isEmpty {
            ProviderEmptyFilteredRegionCard(
                regionName: KuroStreamingRegion.localizedName(for: activeRegion, locale: KuroLocale.locale),
                languageName: selectedLanguage.map { KuroStreamingLanguage.localizedName(for: $0, locale: KuroLocale.locale) },
                globalMatchCount: globalMatchCountForLanguage,
                showsGlobalButton: scope != .allCountries && globalMatchCountForLanguage > 0,
                onShowAllCountries: {
                    KuroAccessibility.impactHaptic(.light)
                    scope = .allCountries
                }
            )
        } else {
            VStack(spacing: KuroSpacing.sm) {
                ForEach(filteredMatches) { match in
                    if let sheetItem = resolvedSheetItem(for: match) {
                        Button {
                            onSelect(sheetItem)
                            dismiss()
                        } label: {
                            ProviderLanguageMatchCard(
                                match: match,
                                languageCode: selectedLanguage,
                                scope: scope,
                                preferredRegion: activeRegion
                            )
                        }
                        .buttonStyle(KuroPressStyle())
                        .accessibilityLabel(sheetItem.accessibilityLabel)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var fallbackLinksSection: some View {
        VStack(spacing: KuroSpacing.sm) {
            ForEach(links) { link in
                Button {
                    onSelect(link)
                    dismiss()
                } label: {
                    ProviderSelectionLinkCard(link: link)
                }
                .buttonStyle(KuroPressStyle())
                .accessibilityLabel(link.accessibilityLabel)
            }
        }
    }

    private func resolvedSheetItem(for match: ProviderLanguageCountryMatch) -> ProviderSheetItem? {
        let candidateURL = match.provider.url
            ?? links.first(where: { providerMatches(site: $0.title, provider: match.provider) })?.url
        guard let candidateURL,
              ProviderAvailabilityStore.validatedOutboundURL(candidateURL) != nil else {
            return nil
        }
        let lines = match.detailLines(
            languageCode: selectedLanguage,
            scope: scope,
            preferredRegion: activeRegion,
            locale: KuroLocale.locale
        )
        return ProviderSheetItem(
            id: "global-\(match.id)",
            title: match.provider.displayName,
            url: candidateURL,
            subtitle: lines.isEmpty ? nil : lines.joined(separator: " · "),
            isVerified: true
        )
    }

    private func loadGlobalAvailability() async {
        guard isAnimeInteractiveLookup, let mediaId, let availability else { return }
        isLoadingGlobal = true
        defer { isLoadingGlobal = false }
        let loaded = await availability.fetchGlobalProviderAvailability(mediaType: "ANIME", mediaId: mediaId)
        guard !Task.isCancelled else { return }
        globalProviders = loaded
        if !didInitializeFilter {
            didInitializeFilter = true
            let regionMatches = ProviderAvailabilityLanguageFilter.matches(
                providers: loaded,
                scope: .region(activeRegion),
                languageCode: nil,
                originalLanguage: originalLanguage,
                ranking: providerRanking
            )
            scope = regionMatches.isEmpty ? .allCountries : .region(activeRegion)
        }
    }
}

private struct ProviderFilterPill: View {
    let label: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.kuroCaption(weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected ? .kuroWhite : .kuroInk)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? Color.kuroInk : Color.kuroCanvasQuiet)
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(isSelected ? Color.kuroInk : Color.kuroHairline, lineWidth: 0.8)
                        )
                )
        }
        .buttonStyle(KuroPressStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ProviderLanguageMatchCard: View {
    let match: ProviderLanguageCountryMatch
    let languageCode: String?
    let scope: ProviderAvailabilityScope
    let preferredRegion: String

    private var lines: [String] {
        match.detailLines(
            languageCode: languageCode,
            scope: scope,
            preferredRegion: preferredRegion,
            locale: KuroLocale.locale
        )
    }

    var body: some View {
        HStack(alignment: .top, spacing: KuroSpacing.md) {
            ProviderBrandMark(
                providerTitle: match.provider.displayName,
                fallbackSystemImage: "play.fill",
                size: 42,
                isAvailable: true
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(match.provider.displayName)
                        .font(.kuroBody(weight: .regular))
                        .foregroundColor(.kuroBlack)
                    Spacer(minLength: KuroSpacing.sm)
                    Text(match.badgeText(languageCode: languageCode))
                        .font(.kuroCaption(weight: .medium))
                        .foregroundColor(.kuroBlack)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(Color.kuroBlack08)
                        )
                }

                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(.kuroMicro(weight: .light))
                        .foregroundColor(.kuroBlack60)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: KuroSpacing.md)

            VStack(spacing: 6) {
                Image(systemName: "arrow.up.right")
                    .font(.kuroCustom(12, weight: .semibold, maxSize: 19))
                    .foregroundColor(.kuroInkQuiet)
                Text(KuroLocale.text("Open", "Öffnen"))
                    .font(.kuroCaption(weight: .medium))
                    .foregroundColor(.kuroBlack60)
            }
            .padding(.top, 2)
        }
        .padding(KuroSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: KuroRadius.md, style: .continuous)
                .fill(Color.kuroBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: KuroRadius.md, style: .continuous)
                        .stroke(Color.kuroBlack08, lineWidth: 1)
                )
        )
    }
}

private struct ProviderEmptyFilteredRegionCard: View {
    let regionName: String
    let languageName: String?
    let globalMatchCount: Int
    let showsGlobalButton: Bool
    let onShowAllCountries: () -> Void

    private var heading: String {
        if let languageName {
            return KuroLocale.text(
                "No \(languageName) stream in \(regionName)",
                "Kein \(languageName)-Stream in \(regionName)"
            )
        }
        return KuroLocale.text(
            "No streams found in \(regionName)",
            "Keine Streams in \(regionName) gefunden"
        )
    }

    private var subtitle: String {
        if showsGlobalButton {
            return KuroLocale.text(
                "Available in other countries. Switch scope to see every provider and region.",
                "In anderen Ländern verfügbar. Wechsle auf Alle Länder, um alle Anbieter und Regionen zu sehen."
            )
        }
        return KuroLocale.text(
            "Try clearing the language filter or switching to All countries.",
            "Entferne den Sprachfilter oder wechsle zu Alle Länder."
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading)
                .font(.kuroMeta(weight: .medium))
                .foregroundColor(.kuroInk)

            Text(subtitle)
                .font(.kuroMeta(weight: .light))
                .foregroundColor(.kuroInkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if showsGlobalButton {
                Button(action: onShowAllCountries) {
                    Text(KuroLocale.text(
                        "Show in all countries (\(globalMatchCount))",
                        "In allen Ländern anzeigen (\(globalMatchCount))"
                    ))
                    .font(.kuroCaption(weight: .semibold))
                    .foregroundColor(.kuroWhite)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.kuroInk)
                    )
                }
                .buttonStyle(KuroPressStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(KuroSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: KuroRadius.md, style: .continuous)
                .fill(Color.kuroCanvasQuiet)
                .overlay(
                    RoundedRectangle(cornerRadius: KuroRadius.md, style: .continuous)
                        .stroke(Color.kuroHairline, lineWidth: 0.8)
                )
        )
    }
}

private struct ProviderSelectionExplainerCard: View {
    let title: String
    let message: String
    let linkCount: Int
    let isVerifiedOnly: Bool
    let statusCaption: String?
    var loadingDetailCaption: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: isVerifiedOnly ? "checkmark.seal.fill" : "rectangle.stack.fill")
                    .font(.kuroCustom(12, weight: .semibold, maxSize: 19))
                    .foregroundColor(isVerifiedOnly ? .kuroBlack : .kuroBlack60)
                Text(title)
                    .font(.kuroMeta(weight: .medium))
                    .foregroundColor(.kuroBlack80)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: KuroSpacing.md)
                if linkCount > 0 {
                    Text(linkCount == 1
                         ? KuroLocale.text("1 link", "1 Link")
                         : KuroLocale.text("\(linkCount) links", "\(linkCount) Links"))
                        .font(.kuroMeta())
                        .foregroundColor(.kuroBlack60)
                }
            }

            Text(message)
                .font(.kuroMeta(weight: .light))
                .foregroundColor(.kuroBlack60)
                .fixedSize(horizontal: false, vertical: true)

            if let caption = loadingDetailCaption ?? statusCaption, !caption.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.kuroCustom(10, weight: .semibold, maxSize: 16))
                        .foregroundColor(.kuroInkQuiet)
                    Text(caption)
                        .font(.kuroMicro(weight: .medium))
                        .foregroundColor(.kuroBlack60)
                }
            }
        }
        .padding(KuroSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: KuroRadius.md, style: .continuous)
                .fill(Color.kuroBlack05)
                .overlay(
                    RoundedRectangle(cornerRadius: KuroRadius.md, style: .continuous)
                        .stroke(Color.kuroBlack08, lineWidth: 0.8)
                )
        )
    }
}

private struct ProviderSelectionLinkCard: View {
    let link: ProviderSheetItem

    var body: some View {
        HStack(alignment: .top, spacing: KuroSpacing.md) {
            ProviderBrandMark(
                providerTitle: link.title,
                fallbackSystemImage: link.isVerified ? "play.fill" : "link",
                size: 42,
                isAvailable: true
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(link.title)
                        .font(.kuroBody(weight: .regular))
                        .foregroundColor(.kuroBlack)
                    Spacer(minLength: KuroSpacing.sm)
                    Text(link.badgeText)
                        .font(.kuroCaption(weight: .medium))
                        .foregroundColor(link.isVerified ? .kuroBlack : .kuroBlack60)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(link.isVerified ? Color.kuroBlack08 : Color.kuroBlack05)
                        )
                }

                if let subtitle = link.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.kuroMicro(weight: .light))
                        .foregroundColor(.kuroBlack60)
                        .multilineTextAlignment(.leading)
                }
            }

            Spacer(minLength: KuroSpacing.md)

            VStack(spacing: 6) {
                Image(systemName: "arrow.up.right")
                    .font(.kuroCustom(12, weight: .semibold, maxSize: 19))
                    .foregroundColor(.kuroInkQuiet)
                Text(KuroLocale.text("Open", "Öffnen"))
                    .font(.kuroCaption(weight: .medium))
                    .foregroundColor(.kuroBlack60)
            }
            .padding(.top, 2)
        }
        .padding(KuroSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: KuroRadius.md, style: .continuous)
                .fill(link.isVerified ? Color.kuroBackground : Color.kuroBlack04)
                .overlay(
                    RoundedRectangle(cornerRadius: KuroRadius.md, style: .continuous)
                        .stroke(Color.kuroBlack08, lineWidth: 1)
                )
        )
    }
}

/// A provider's short name for its chip; brand colours are not used (monochrome, rulebook §13.2).
private func providerChipLabel(for title: String) -> String {
    switch normalizedProviderKey(title) {
    case "crunchyroll": return "Crunchyroll"
    case "netflix": return "Netflix"
    case "amazon prime video", "prime video": return "Prime"
    case "hulu": return "Hulu"
    case "youtube": return "YouTube"
    case "disney plus", "disneyplus": return "Disney+"
    default:
        let letters = title
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .prefix(2)
            .compactMap { $0.first.map { String($0).uppercased() } }
            .joined()
        return letters
    }
}

/// The provider chip: a neutral quiet-canvas tile with the provider's name in ink (no brand palette),
/// or a symbol when the title gives no letters.
private struct ProviderBrandMark: View {
    let providerTitle: String?
    let fallbackSystemImage: String
    let size: CGFloat
    let isAvailable: Bool

    private var label: String? {
        guard let providerTitle else { return nil }
        let label = providerChipLabel(for: providerTitle)
        return label.isEmpty ? nil : label
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: KuroRadius.md, style: .continuous)
                .fill(Color.kuroCanvasQuiet)
                .frame(minWidth: label == nil ? size : 64, minHeight: size)
                .overlay(
                    RoundedRectangle(cornerRadius: KuroRadius.md, style: .continuous)
                        .stroke(Color.kuroBlack08, lineWidth: 0.8)
                )

            if let label {
                Text(label)
                    .font(.kuroCaption(weight: .semibold))
                    .foregroundColor(.kuroInk)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
            } else {
                Image(systemName: fallbackSystemImage)
                    .font(.kuroCustom(14, weight: .semibold, maxSize: 22))
                    .foregroundColor(isAvailable ? .kuroInk : .kuroInkQuiet)
            }
        }
        .accessibilityHidden(true)
    }
}
