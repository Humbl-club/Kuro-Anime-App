import SwiftUI

// MARK: - Provider links (detail pages)
// Where-to-watch / where-to-read presentation shared by Anime and Manga detail pages:
// - `DetailWhereToWatchSection`: inline editorial "Where to watch." block matching Prototype DetailPage grammar.
// - `ProviderSelectionSheet`: full-screen/detent sheet with Region & Language filtering in the same hairline grammar.

private func resolvedProviderURL(
    for provider: ProviderAvailabilityProvider,
    fallbackLinks: [ProviderSheetItem]
) -> String? {
    let candidate = provider.url
        ?? fallbackLinks.first(where: { providerMatches(site: $0.title, provider: provider) })?.url
    guard let candidate, ProviderAvailabilityStore.validatedOutboundURL(candidate) != nil else {
        return nil
    }
    return candidate
}

private func distinctProviderCountryCount(_ providers: [ProviderAvailabilityProvider]) -> Int {
    var codes = Set<String>()
    for provider in providers where !provider.isStale {
        for arr in provider.countriesByAudioLang.values {
            for cc in arr {
                if let normalized = KuroStreamingRegion.normalize(cc) { codes.insert(normalized) }
            }
        }
        for arr in provider.countriesBySubtitleLang.values {
            for cc in arr {
                if let normalized = KuroStreamingRegion.normalize(cc) { codes.insert(normalized) }
            }
        }
    }
    return codes.count
}

// MARK: - Inline Anime Detail Section ("Where to watch.")

struct DetailWhereToWatchSection: View {
    let globalProviders: [ProviderAvailabilityProvider]
    let fallbackLinks: [ProviderSheetItem]
    let originalLanguage: String?
    let activeRegion: String
    let providerRanking: [String]
    let isStreamingAvailabilityEnabled: Bool
    let onSelectURL: (String, String) -> Void
    let onOpenSheet: (ProviderAvailabilityScope?, String?) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var scope: ProviderAvailabilityScope
    @State private var selectedLanguage: String? = nil
    @State private var didAutoSelectLanguage = false

    init(
        globalProviders: [ProviderAvailabilityProvider],
        fallbackLinks: [ProviderSheetItem],
        originalLanguage: String?,
        activeRegion: String,
        providerRanking: [String],
        isStreamingAvailabilityEnabled: Bool,
        onSelectURL: @escaping (String, String) -> Void,
        onOpenSheet: @escaping (ProviderAvailabilityScope?, String?) -> Void
    ) {
        self.globalProviders = globalProviders
        self.fallbackLinks = fallbackLinks
        self.originalLanguage = originalLanguage
        self.activeRegion = activeRegion
        self.providerRanking = providerRanking
        self.isStreamingAvailabilityEnabled = isStreamingAvailabilityEnabled
        self.onSelectURL = onSelectURL
        self.onOpenSheet = onOpenSheet
        self._scope = State(initialValue: .region(activeRegion))
    }

    private var german: Bool { KuroLocale.isGerman }

    private var hasVerifiedGlobalData: Bool {
        isStreamingAvailabilityEnabled && !globalProviders.isEmpty
    }

    private var selectedRegionCode: String {
        if case .region(let code) = scope {
            return code
        }
        return activeRegion
    }

    private var inlineLanguages: [String] {
        ProviderAvailabilityLanguageFilter.inlineLanguages(
            from: globalProviders,
            activeRegion: selectedRegionCode,
            originalLanguage: originalLanguage,
            locale: KuroLocale.locale,
            limit: 5
        )
    }

    private var normalizedOriginal: String? {
        KuroStreamingLanguage.normalize(originalLanguage)
    }

    private var activeLanguage: String? {
        if let selectedLanguage, inlineLanguages.contains(selectedLanguage) {
            return selectedLanguage
        }
        return ProviderAvailabilityLanguageFilter.defaultLanguage(
            from: globalProviders,
            activeRegion: selectedRegionCode,
            locale: KuroLocale.locale
        ) ?? inlineLanguages.first
    }

    private var matches: [ProviderLanguageCountryMatch] {
        guard hasVerifiedGlobalData else { return [] }
        let raw = ProviderAvailabilityLanguageFilter.matches(
            providers: globalProviders,
            scope: scope,
            languageCode: activeLanguage,
            originalLanguage: originalLanguage,
            ranking: providerRanking
        ).filter { resolvedProviderURL(for: $0.provider, fallbackLinks: fallbackLinks) != nil }

        guard KuroStreamingLanguage.normalize(activeLanguage) != nil else { return raw }
        return raw.enumerated().sorted { lhs, rhs in
            let lt = matchTier(lhs.element)
            let rt = matchTier(rhs.element)
            if lt != rt { return lt < rt }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private var globalMatches: [ProviderLanguageCountryMatch] {
        guard hasVerifiedGlobalData else { return [] }
        let raw = ProviderAvailabilityLanguageFilter.matches(
            providers: globalProviders,
            scope: .allCountries,
            languageCode: activeLanguage,
            originalLanguage: originalLanguage,
            ranking: providerRanking
        ).filter { resolvedProviderURL(for: $0.provider, fallbackLinks: fallbackLinks) != nil }

        guard KuroStreamingLanguage.normalize(activeLanguage) != nil else { return raw }
        return raw.enumerated().sorted { lhs, rhs in
            let lt = matchTier(lhs.element)
            let rt = matchTier(rhs.element)
            if lt != rt { return lt < rt }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private func matchTier(_ match: ProviderLanguageCountryMatch) -> Int {
        if !match.dubCountries.isEmpty && !match.subtitleCountries.isEmpty { return 0 }
        if !match.dubCountries.isEmpty { return 1 }
        return 2
    }

    private var totalCountryCount: Int {
        distinctProviderCountryCount(globalProviders)
    }

    private var regionName: String {
        KuroStreamingRegion.localizedName(for: selectedRegionCode, locale: KuroLocale.locale)
    }

    private var fallbackHeadingNote: String? {
        guard !fallbackLinks.isEmpty else { return nil }
        return fallbackLinks.count == 1
            ? KuroLocale.text("1 link", "1 Link")
            : KuroLocale.text("\(fallbackLinks.count) links", "\(fallbackLinks.count) Links")
    }

    var body: some View {
        let showsGlobalContent = hasVerifiedGlobalData
        let showsFallback = !showsGlobalContent && !fallbackLinks.isEmpty
        if showsGlobalContent || showsFallback {
            VStack(alignment: .leading, spacing: 0) {
                if showsGlobalContent {
                    watchboardHeader
                    compactLanguageStrip
                    watchboardRows
                    watchboardFooter
                } else {
                    DetailSectionHeading(
                        title: KuroLocale.text("Where to watch.", "Wo du schauen kannst."),
                        note: fallbackHeadingNote
                    )
                    .padding(.bottom, 12)
                    fallbackSection
                }
            }
            .padding(.top, 28)
            .accessibilityElement(children: .contain)
            .onAppear { syncWatchboardDefaults() }
            .onChange(of: globalProviders) { _, _ in syncWatchboardDefaults() }
            .onChange(of: scope) { _, newScope in
                let targetRegion = if case .region(let code) = newScope { code } else { activeRegion }
                if let lang = ProviderAvailabilityLanguageFilter.defaultLanguage(
                    from: globalProviders,
                    activeRegion: targetRegion,
                    locale: KuroLocale.locale
                ), !inlineLanguages.contains(selectedLanguage ?? "") {
                    selectedLanguage = lang
                }
            }
            .onChange(of: activeRegion) { oldRegion, newRegion in
                if scope == .region(oldRegion) {
                    scope = .region(newRegion)
                    if let lang = ProviderAvailabilityLanguageFilter.defaultLanguage(
                        from: globalProviders,
                        activeRegion: newRegion,
                        locale: KuroLocale.locale
                    ) {
                        selectedLanguage = lang
                        didAutoSelectLanguage = true
                    }
                }
            }
        }
    }

    private func syncWatchboardDefaults() {
        guard !didAutoSelectLanguage, !globalProviders.isEmpty else { return }
        didAutoSelectLanguage = true
        selectedLanguage = ProviderAvailabilityLanguageFilter.defaultLanguage(
            from: globalProviders,
            activeRegion: selectedRegionCode,
            locale: KuroLocale.locale
        ) ?? inlineLanguages.first
    }

    private var watchboardHeader: some View {
        let heading = Text(KuroLocale.text("Where to watch.", "Wo du schauen kannst."))
            .font(.detailSF(17, .semibold, relativeTo: .title3))
            .tracking(-0.4)
            .foregroundStyle(Color.kuroInk)
            .detailLineHeight(17 * 1.4, size: 17, relativeTo: .title3)
            .accessibilityAddTraits(.isHeader)

        let countryPicker = DetailCountryScopeMenu(
            scope: $scope,
            activeRegion: activeRegion,
            providers: globalProviders
        )
        .kuroSwipeExclusionZone()

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                heading.fixedSize()
                Spacer(minLength: 8)
                countryPicker.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                heading.fixedSize(horizontal: false, vertical: true)
                countryPicker
            }
        }
    }

    @ViewBuilder
    private var compactLanguageStrip: some View {
        let langs = inlineLanguages
        if !langs.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: 16) {
                    ForEach(langs, id: \.self) { code in
                        let label = KuroStreamingLanguage.localizedName(for: code, locale: KuroLocale.locale)
                        let isSelected = activeLanguage == code
                        Button {
                            KuroAccessibility.impactHaptic(.light)
                            selectedLanguage = code
                        } label: {
                            Text(label)
                                .font(.detailSF(11.5, isSelected ? .semibold : .regular, relativeTo: .footnote))
                                .foregroundStyle(isSelected ? Color.kuroIndigo : DetailInk.creditRole)
                                .padding(.top, 8)
                                .padding(.bottom, 9)
                                .overlay(alignment: .bottom) {
                                    if isSelected {
                                        Rectangle().fill(Color.kuroIndigo).frame(height: 1.5)
                                    }
                                }
                                .frame(minHeight: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
            .kuroSwipeExclusionZone()
            .padding(.top, 2)
            .overlay(alignment: .bottom) {
                Rectangle().fill(DetailInk.creditRule).frame(height: 1)
            }
        }
    }

    @ViewBuilder
    private var watchboardRows: some View {
        let currentMatches = matches
        let normalizedLang = activeLanguage.flatMap(KuroStreamingLanguage.normalize)
        let isOrig = (normalizedOriginal != nil && normalizedOriginal == normalizedLang)

        if currentMatches.isEmpty {
            compactEmptyRow(langCode: normalizedLang, globalMatches: globalMatches)
        } else {
            ForEach(currentMatches.prefix(3)) { match in
                if let url = resolvedProviderURL(for: match.provider, fallbackLinks: fallbackLinks) {
                    let hasAudio = !match.dubCountries.isEmpty
                    let badge = compactTrackBadge(match: match, hasLanguage: normalizedLang != nil, isOrig: isOrig)
                    watchboardServiceButton(
                        title: match.provider.displayName,
                        subtitle: compactCountrySubtitle(match: match, isOrig: isOrig),
                        badgeText: badge,
                        badgeEmphasized: hasAudio,
                        url: url
                    )
                }
            }
        }
    }

    private func compactTrackBadge(match: ProviderLanguageCountryMatch, hasLanguage: Bool, isOrig: Bool) -> String? {
        guard hasLanguage else { return nil }
        let hasAudio = !match.dubCountries.isEmpty
        let hasSub = !match.subtitleCountries.isEmpty
        if hasAudio && hasSub {
            return isOrig ? KuroLocale.text("Original & Sub", "Orig. & UT") : KuroLocale.text("Dub & Sub", "Dub & UT")
        }
        if hasAudio {
            return isOrig ? KuroLocale.text("Original", "Original") : "Dub"
        }
        if hasSub {
            return KuroLocale.text("Sub", "UT")
        }
        return nil
    }

    private func compactCountrySubtitle(match: ProviderLanguageCountryMatch, isOrig: Bool) -> String {
        switch scope {
        case .region:
            return regionName
        case .allCountries:
            let hasDub = !match.dubCountries.isEmpty
            let hasSub = !match.subtitleCountries.isEmpty
            if hasDub && hasSub && match.dubCountries != match.subtitleCountries {
                let dubCountries = ProviderAvailabilityLanguageFilter.formatCountries(
                    match.dubCountries,
                    preferredRegion: selectedRegionCode,
                    locale: KuroLocale.locale,
                    maxNamed: 2
                )
                let subCountries = ProviderAvailabilityLanguageFilter.formatCountries(
                    match.subtitleCountries,
                    preferredRegion: selectedRegionCode,
                    locale: KuroLocale.locale,
                    maxNamed: 2
                )
                let dubPrefix = isOrig ? KuroLocale.text("Audio", "Ton") : "Dub"
                let subPrefix = KuroLocale.text("Sub", "UT")
                return "\(dubPrefix): \(dubCountries) · \(subPrefix): \(subCountries)"
            }
            if hasDub {
                return ProviderAvailabilityLanguageFilter.formatCountries(
                    match.dubCountries,
                    preferredRegion: selectedRegionCode,
                    locale: KuroLocale.locale,
                    maxNamed: 3
                )
            }
            if hasSub {
                return ProviderAvailabilityLanguageFilter.formatCountries(
                    match.subtitleCountries,
                    preferredRegion: selectedRegionCode,
                    locale: KuroLocale.locale,
                    maxNamed: 3
                )
            }
            return ProviderAvailabilityLanguageFilter.formatCountries(
                match.allCountries,
                preferredRegion: selectedRegionCode,
                locale: KuroLocale.locale,
                maxNamed: 3
            )
        }
    }

    @ViewBuilder
    private func compactEmptyRow(langCode: String?, globalMatches: [ProviderLanguageCountryMatch]) -> some View {
        let langName = langCode.map { KuroStreamingLanguage.localizedName(for: $0, locale: KuroLocale.locale) }
        let showsWorldwide = scope != .allCountries && !globalMatches.isEmpty
        let heading: String = if scope == .allCountries, let langName {
            KuroLocale.text("No \(langName) streams found", "Keine \(langName)-Streams gefunden")
        } else {
            KuroLocale.text("Not in \(regionName)", "Nicht in \(regionName)")
        }
        let availableCountries = Array(Set(globalMatches.flatMap(\.allCountries)))
        let countriesLine = ProviderAvailabilityLanguageFilter.formatCountries(
            availableCountries,
            preferredRegion: selectedRegionCode,
            locale: KuroLocale.locale,
            maxNamed: 3
        )
        let subText: String? = if showsWorldwide, !countriesLine.isEmpty {
            KuroLocale.text("Available in \(countriesLine)", "Verfügbar in \(countriesLine)")
        } else if scope == .allCountries {
            KuroLocale.text("Try another language.", "Versuche eine andere Sprache.")
        } else {
            nil
        }

        if showsWorldwide {
            Button {
                KuroAccessibility.impactHaptic(.light)
                scope = .allCountries
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(heading)
                            .font(.detailSF(12, .medium, relativeTo: .subheadline))
                            .foregroundStyle(Color.kuroInk)
                        if let subText {
                            Text(subText)
                                .font(.detailSF(10.5, relativeTo: .footnote))
                                .foregroundStyle(DetailInk.creditRole)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        Text(KuroLocale.text("Worldwide", "Weltweit"))
                            .font(.detailSF(11, .semibold, relativeTo: .footnote))
                        Image(systemName: "arrow.right")
                            .font(.detailSF(11.5, .light, relativeTo: .footnote))
                    }
                    .foregroundStyle(Color.kuroInk)
                }
                .padding(.vertical, 10)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .bottom) {
                Rectangle().fill(DetailInk.creditRule).frame(height: 1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(KuroLocale.text(
                "Switches to worldwide availability.",
                "Wechselt zur weltweiten Verfügbarkeit."
            ))
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(heading)
                    .font(.detailSF(12, .medium, relativeTo: .subheadline))
                    .foregroundStyle(Color.kuroInk)
                if let subText {
                    Text(subText)
                        .font(.detailSF(10.5, relativeTo: .footnote))
                        .foregroundStyle(DetailInk.creditRole)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .overlay(alignment: .bottom) {
                Rectangle().fill(DetailInk.creditRule).frame(height: 1)
            }
        }
    }

    private func watchboardServiceButton(
        title: String,
        subtitle: String?,
        badgeText: String?,
        badgeEmphasized: Bool,
        url: String
    ) -> some View {
        Button {
            KuroAccessibility.impactHaptic(.light)
            onSelectURL(title, url)
        } label: {
            inlineWatchRow(
                title: title,
                subtitle: subtitle,
                badgeText: badgeText,
                badgeEmphasized: badgeEmphasized
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(KuroLocale.text("Opens provider link.", "Öffnet den Anbieter-Link."))
    }

    private var watchboardFooter: some View {
        let count = matches.count
        let countryText: String = totalCountryCount == 1
            ? (german ? "1 Land" : "1 country")
            : (german ? "\(totalCountryCount) Länder" : "\(totalCountryCount) countries")
        let leftTitle: String = if count > 3 {
            german
                ? "Alle \(count) Anbieter · \(countryText)"
                : "All \(count) services · \(countryText)"
        } else {
            KuroLocale.text("All countries & languages", "Alle Länder & Sprachen")
        }
        let rightMeta: String? = (count <= 3 && totalCountryCount > 0)
            ? countryText
            : nil

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                KuroAccessibility.impactHaptic(.light)
                onOpenSheet(scope, activeLanguage)
            } label: {
                disclosureRow(title: leftTitle, meta: rightMeta)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(KuroLocale.text(
                "Opens all countries and languages.",
                "Öffnet alle Länder und Sprachen."
            ))

            MovieOfTheNightAttributionLink(compact: true)
                .padding(.top, 6)
        }
    }

    @ViewBuilder
    private var fallbackSection: some View {
        ForEach(fallbackLinks.prefix(3)) { link in
            Button {
                KuroAccessibility.impactHaptic(.light)
                onSelectURL(link.title, link.url)
            } label: {
                inlineWatchRow(
                    title: link.title,
                    subtitle: link.subtitle,
                    badgeText: nil,
                    badgeEmphasized: false
                )
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(KuroLocale.text("Opens provider link.", "Öffnet den Anbieter-Link."))
        }

        if fallbackLinks.count > 3 {
            Button {
                KuroAccessibility.impactHaptic(.light)
                onOpenSheet(nil, nil)
            } label: {
                disclosureRow(
                    title: german ? "Alle \(fallbackLinks.count) Links" : "All \(fallbackLinks.count) links",
                    meta: nil
                )
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
        }

        if fallbackLinks.allSatisfy(\.isVerified) {
            MovieOfTheNightAttributionLink(compact: true)
                .padding(.top, 6)
        }
    }

    private func inlineWatchRow(
        title: String,
        subtitle: String?,
        badgeText: String?,
        badgeEmphasized: Bool
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.detailSF(12.5, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(Color.kuroInk)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.detailSF(10.5, relativeTo: .footnote))
                        .foregroundStyle(DetailInk.creditRole)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if let badgeText, !badgeText.isEmpty {
                    Text(badgeText)
                        .font(.detailSF(10, badgeEmphasized ? .semibold : .medium, relativeTo: .caption2))
                        .foregroundStyle(badgeEmphasized ? Color.kuroIndigo : Color.kuroInkSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(badgeEmphasized ? Color.kuroIndigoWash : Color.kuroControlFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(badgeEmphasized ? Color.kuroIndigo.opacity(0.22) : DetailInk.creditRule, lineWidth: 1)
                        )
                        .lineLimit(1)
                }
                Image(systemName: "arrow.up.right")
                    .font(.detailSF(11.5, .medium, relativeTo: .footnote))
                    .foregroundStyle(Color.kuroInk)
            }
        }
        .padding(.vertical, 10)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            Rectangle().fill(DetailInk.creditRule).frame(height: 1)
        }
    }

    private func disclosureRow(title: String, meta: String?) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(.detailSF(11, relativeTo: .footnote))
                .foregroundStyle(Color.kuroInk)

            Spacer(minLength: 8)

            if let meta, !meta.isEmpty {
                Text(meta)
                    .font(.detailSF(10, relativeTo: .caption1))
                    .foregroundStyle(DetailInk.creditRole)
                    .lineLimit(1)
            }

            Image(systemName: "arrow.right")
                .font(.detailSF(12, .light, relativeTo: .footnote))
                .foregroundStyle(Color.kuroInk)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            Rectangle().fill(DetailInk.creditRule).frame(height: 1)
        }
    }
}

private struct DetailWatchFilterPill: View {
    let label: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.detailSF(11, isSelected ? .semibold : .medium, relativeTo: .footnote))
                .foregroundStyle(isSelected ? Color.kuroWhite : Color.kuroInk)
                .padding(.horizontal, 11)
                .frame(minHeight: 30)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? Color.kuroIndigo : Color.kuroControlFill)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(isSelected ? Color.kuroIndigo : Color.kuroKeyRim, lineWidth: 1)
                )
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(KuroPressStyle())
        .padding(.vertical, -7)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Monochrome Country Scope Dropdown Menu

private struct DetailCountryScopeMenu: View {
    @Binding var scope: ProviderAvailabilityScope
    let activeRegion: String
    let providers: [ProviderAvailabilityProvider]

    private var groups: KuroStreamingRegion.CountryPickerGroups {
        KuroStreamingRegion.pickerGroups(
            activeCountry: activeRegion,
            providers: providers,
            locale: KuroLocale.locale
        )
    }

    private var currentLabel: String {
        switch scope {
        case .allCountries:
            return KuroLocale.text("Worldwide", "Weltweit")
        case .region(let code):
            let name = KuroStreamingRegion.localizedName(for: code, locale: KuroLocale.locale)
            return "\(name) (\(code))"
        }
    }

    private func countryMenuRow(_ code: String) -> some View {
        let name = KuroStreamingRegion.localizedName(for: code, locale: KuroLocale.locale)
        let isSelected = scope == .region(code)
        return Button {
            KuroAccessibility.impactHaptic(.light)
            scope = .region(code)
        } label: {
            if isSelected {
                Label("\(name) (\(code))", systemImage: "checkmark")
            } else {
                Text("\(name) (\(code))")
            }
        }
    }

    var body: some View {
        Menu {
            Button {
                KuroAccessibility.impactHaptic(.light)
                scope = .allCountries
            } label: {
                if scope == .allCountries {
                    Label(KuroLocale.text("Worldwide", "Weltweit"), systemImage: "checkmark")
                } else {
                    Text(KuroLocale.text("Worldwide", "Weltweit"))
                }
            }

            Section(KuroLocale.text("Your Country", "Aktuelles Land")) {
                countryMenuRow(groups.detectedCountry)
            }

            if !groups.majorLibraries.isEmpty {
                Section(KuroLocale.text("Major Libraries", "Wichtigste Kataloge")) {
                    ForEach(groups.majorLibraries, id: \.self) { code in
                        countryMenuRow(code)
                    }
                }
            }

            if !groups.europe.isEmpty {
                Section(KuroLocale.text("Europe & EU", "Europa & EU")) {
                    ForEach(groups.europe, id: \.self) { code in
                        countryMenuRow(code)
                    }
                }
            }

            if !groups.worldwideExtras.isEmpty {
                Section(KuroLocale.text("More Countries", "Weitere Länder")) {
                    ForEach(groups.worldwideExtras, id: \.self) { code in
                        countryMenuRow(code)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(currentLabel)
                    .font(.detailSF(11, .semibold, relativeTo: .footnote))
                    .foregroundStyle(Color.kuroIndigo)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Color.kuroIndigo.opacity(0.8))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.kuroIndigoWash)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.kuroIndigo.opacity(0.18), lineWidth: 0.75)
            )
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(KuroLocale.text("Streaming country: \(currentLabel)", "Streaming-Land: \(currentLabel)"))
        .accessibilityHint(KuroLocale.text("Choose a country or Worldwide.", "Wähle ein Land oder Weltweit."))
    }
}

// MARK: - Full Provider Selection Sheet (Editorial Hairline Grammar)

struct ProviderSelectionSheet: View {
    let title: String
    let links: [ProviderSheetItem]
    let statusCaption: String?
    let mediaType: String?
    let mediaId: Int?
    let originalLanguage: String?
    let onSelect: (ProviderSheetItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(ProviderAvailabilityStore.self) private var availability: ProviderAvailabilityStore?
    @Environment(FeatureFlags.self) private var envFlags: FeatureFlags?

    @State private var globalProviders: [ProviderAvailabilityProvider]
    @State private var isLoadingGlobal = false
    @State private var scope: ProviderAvailabilityScope
    @State private var selectedLanguage: String?
    @State private var didInitializeFilter: Bool

    init(
        title: String,
        links: [ProviderSheetItem],
        statusCaption: String?,
        mediaType: String? = nil,
        mediaId: Int? = nil,
        originalLanguage: String? = nil,
        initialGlobalProviders: [ProviderAvailabilityProvider] = [],
        initialScope: ProviderAvailabilityScope? = nil,
        initialLanguage: String? = nil,
        onSelect: @escaping (ProviderSheetItem) -> Void
    ) {
        self.title = title
        self.links = links
        self.statusCaption = statusCaption
        self.mediaType = mediaType
        self.mediaId = mediaId
        self.originalLanguage = originalLanguage
        self.onSelect = onSelect
        self._globalProviders = State(initialValue: initialGlobalProviders)
        self._scope = State(initialValue: initialScope ?? .allCountries)
        self._selectedLanguage = State(initialValue: initialLanguage)
        self._didInitializeFilter = State(initialValue: initialScope != nil)
    }

    private var isStreamingAvailabilityEnabled: Bool {
        (envFlags ?? availability?.flags)?.isStreamingAvailabilityV1Enabled ?? false
    }

    private var isAnimeInteractiveLookup: Bool {
        mediaType?.uppercased() == "ANIME" && mediaId != nil && isStreamingAvailabilityEnabled
    }

    private var activeRegion: String {
        availability?.effectiveStreamingCountryCode ?? KuroStreamingRegion.automaticCountryCode()
    }

    private var selectedRegionCode: String {
        if case .region(let code) = scope {
            return code
        }
        return activeRegion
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
            let regionName = KuroStreamingRegion.localizedName(for: selectedRegionCode, locale: KuroLocale.locale)
            return switch scope {
            case .region:
                KuroLocale.text(
                    "Streaming options in \(regionName). Switch to Worldwide or filter by audio & subtitles.",
                    "Streaming-Angebote in \(regionName). Wechsle zu Weltweit oder filtere nach Ton & Untertiteln."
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
                VStack(alignment: .leading, spacing: 0) {
                    ProviderSelectionEditorialHeader(
                        eyebrow: explainerTitle,
                        message: explainerBody,
                        linkCount: displayLinkCount,
                        isVerifiedOnly: isVerifiedOnly,
                        statusCaption: statusCaption,
                        loadingDetailCaption: isLoadingGlobal && !hasVerifiedGlobalData
                            ? KuroLocale.text("Loading countries & languages…", "Lade Länder & Sprachen…")
                            : nil
                    )
                    .padding(.bottom, 18)

                    if hasVerifiedGlobalData {
                        filterControls
                            .padding(.bottom, 14)
                        matchedLinksSection
                    } else {
                        fallbackLinksSection
                    }

                    if isVerifiedOnly && (hasVerifiedGlobalData || !links.isEmpty) {
                        MovieOfTheNightAttributionLink(compact: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 16)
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
        VStack(alignment: .leading, spacing: 8) {
            DetailEyebrow(text: KuroLocale.text("Country & Language", "Land & Sprache"), size: 8)
                .accessibilityAddTraits(.isHeader)

            DetailCountryScopeMenu(
                scope: $scope,
                activeRegion: activeRegion,
                providers: globalProviders
            )

            if !availableLanguages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        DetailWatchFilterPill(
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
                            DetailWatchFilterPill(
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
                regionName: KuroStreamingRegion.localizedName(for: selectedRegionCode, locale: KuroLocale.locale),
                languageName: selectedLanguage.map { KuroStreamingLanguage.localizedName(for: $0, locale: KuroLocale.locale) },
                globalMatchCount: globalMatchCountForLanguage,
                showsGlobalButton: scope != .allCountries && globalMatchCountForLanguage > 0,
                onShowAllCountries: {
                    KuroAccessibility.impactHaptic(.light)
                    scope = .allCountries
                }
            )
        } else {
            VStack(spacing: 0) {
                ForEach(filteredMatches) { match in
                    if let sheetItem = resolvedSheetItem(for: match) {
                        Button {
                            onSelect(sheetItem)
                            dismiss()
                        } label: {
                            ProviderLanguageMatchRow(
                                match: match,
                                languageCode: selectedLanguage,
                                scope: scope,
                                preferredRegion: selectedRegionCode
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(sheetItem.accessibilityLabel)
                    }
                }
            }
            .overlay(alignment: .top) {
                Rectangle().fill(DetailInk.creditRule).frame(height: 1)
            }
        }
    }

    @ViewBuilder
    private var fallbackLinksSection: some View {
        if !links.isEmpty {
            VStack(spacing: 0) {
                ForEach(links) { link in
                    Button {
                        onSelect(link)
                        dismiss()
                    } label: {
                        ProviderSelectionLinkRow(link: link)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(link.accessibilityLabel)
                }
            }
            .overlay(alignment: .top) {
                Rectangle().fill(DetailInk.creditRule).frame(height: 1)
            }
        }
    }

    private func resolvedSheetItem(for match: ProviderLanguageCountryMatch) -> ProviderSheetItem? {
        guard let candidateURL = resolvedProviderURL(for: match.provider, fallbackLinks: links) else {
            return nil
        }
        let lines = match.detailLines(
            languageCode: selectedLanguage,
            scope: scope,
            preferredRegion: selectedRegionCode,
            locale: KuroLocale.locale,
            maxNamed: 5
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
        if globalProviders.isEmpty {
            isLoadingGlobal = true
            defer { isLoadingGlobal = false }
            let loaded = await availability.fetchGlobalProviderAvailability(mediaType: "ANIME", mediaId: mediaId)
            guard !Task.isCancelled else { return }
            globalProviders = loaded
        }
        if !didInitializeFilter {
            didInitializeFilter = true
            let regionMatches = ProviderAvailabilityLanguageFilter.matches(
                providers: globalProviders,
                scope: .region(activeRegion),
                languageCode: nil,
                originalLanguage: originalLanguage,
                ranking: providerRanking
            )
            scope = regionMatches.isEmpty ? .allCountries : .region(activeRegion)
        }
    }
}

private struct ProviderSelectionEditorialHeader: View {
    let eyebrow: String
    let message: String
    let linkCount: Int
    let isVerifiedOnly: Bool
    let statusCaption: String?
    var loadingDetailCaption: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: isVerifiedOnly ? "checkmark.seal.fill" : "rectangle.stack.fill")
                    .font(.detailSF(11, .semibold, relativeTo: .caption1))
                    .foregroundStyle(isVerifiedOnly ? Color.kuroInk : DetailInk.disclosure)
                DetailEyebrow(text: eyebrow, size: 8)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                if linkCount > 0 {
                    Text(linkCount == 1
                         ? KuroLocale.text("1 link", "1 Link")
                         : KuroLocale.text("\(linkCount) links", "\(linkCount) Links"))
                        .font(.detailSF(10, relativeTo: .caption2))
                        .foregroundStyle(DetailInk.count)
                }
            }

            Text(message)
                .font(.detailSF(12, relativeTo: .subheadline))
                .foregroundStyle(DetailInk.synopsis)
                .fixedSize(horizontal: false, vertical: true)

            if let caption = loadingDetailCaption ?? statusCaption, !caption.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.detailSF(10, .medium, relativeTo: .caption2))
                        .foregroundStyle(DetailInk.note)
                    Text(caption)
                        .font(.detailSF(10, relativeTo: .caption2))
                        .foregroundStyle(DetailInk.note)
                }
                .padding(.top, 2)
            }
        }
        .padding(.bottom, 14)
        .overlay(alignment: .bottom) {
            Rectangle().fill(DetailInk.creditRule).frame(height: 1)
        }
    }
}

private struct ProviderLanguageMatchRow: View {
    let match: ProviderLanguageCountryMatch
    let languageCode: String?
    let scope: ProviderAvailabilityScope
    let preferredRegion: String

    private var lines: [String] {
        match.detailLines(
            languageCode: languageCode,
            scope: scope,
            preferredRegion: preferredRegion,
            locale: KuroLocale.locale,
            maxNamed: 5
        )
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ProviderBrandMark(
                providerTitle: match.provider.displayName,
                fallbackSystemImage: "play.fill",
                size: 38,
                isAvailable: true
            )

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(match.provider.displayName)
                        .font(.detailSF(14, .semibold, relativeTo: .body))
                        .foregroundStyle(Color.kuroInk)
                    Spacer(minLength: 8)
                    Text(match.badgeText(languageCode: languageCode))
                        .font(.detailSF(10, .medium, relativeTo: .caption2))
                        .foregroundStyle(DetailInk.disclosure)
                }

                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(.detailSF(11, relativeTo: .footnote))
                        .foregroundStyle(DetailInk.creditRole)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            VStack(spacing: 4) {
                Image(systemName: "arrow.up.right")
                    .font(.detailSF(12, .medium, relativeTo: .footnote))
                    .foregroundStyle(Color.kuroInk)
                Text(KuroLocale.text("Open", "Öffnen"))
                    .font(.detailSF(10, relativeTo: .caption2))
                    .foregroundStyle(DetailInk.creditRole)
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 14)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            Rectangle().fill(DetailInk.creditRule).frame(height: 1)
        }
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
                "Available in other countries. Switch to Worldwide to see every provider and country.",
                "In anderen Ländern verfügbar. Wechsle auf Weltweit, um alle Anbieter und Länder zu sehen."
            )
        }
        return KuroLocale.text(
            "Try clearing the language filter or switching to Worldwide.",
            "Entferne den Sprachfilter oder wechsle zu Weltweit."
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(heading)
                .font(.detailSF(13, .semibold, relativeTo: .subheadline))
                .foregroundStyle(Color.kuroInk)

            Text(subtitle)
                .font(.detailSF(12, relativeTo: .footnote))
                .foregroundStyle(DetailInk.creditRole)
                .fixedSize(horizontal: false, vertical: true)

            if showsGlobalButton {
                Button(action: onShowAllCountries) {
                    Text(KuroLocale.text(
                        "Show worldwide (\(globalMatchCount))",
                        "Weltweit anzeigen (\(globalMatchCount))"
                    ))
                    .font(.detailSF(11, .semibold, relativeTo: .footnote))
                    .foregroundStyle(Color.kuroWhite)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 34)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.kuroInk)
                    )
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(KuroPressStyle())
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .overlay(alignment: .top) { Rectangle().fill(DetailInk.creditRule).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(DetailInk.creditRule).frame(height: 1) }
    }
}

private struct ProviderSelectionLinkRow: View {
    let link: ProviderSheetItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ProviderBrandMark(
                providerTitle: link.title,
                fallbackSystemImage: link.isVerified ? "play.fill" : "link",
                size: 38,
                isAvailable: true
            )

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(link.title)
                        .font(.detailSF(14, .semibold, relativeTo: .body))
                        .foregroundStyle(Color.kuroInk)
                    Spacer(minLength: 8)
                    Text(link.badgeText)
                        .font(.detailSF(10, .medium, relativeTo: .caption2))
                        .foregroundStyle(link.isVerified ? Color.kuroInk : DetailInk.disclosure)
                }

                if let subtitle = link.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.detailSF(11, relativeTo: .footnote))
                        .foregroundStyle(DetailInk.creditRole)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            VStack(spacing: 4) {
                Image(systemName: "arrow.up.right")
                    .font(.detailSF(12, .medium, relativeTo: .footnote))
                    .foregroundStyle(Color.kuroInk)
                Text(KuroLocale.text("Open", "Öffnen"))
                    .font(.detailSF(10, relativeTo: .caption2))
                    .foregroundStyle(DetailInk.creditRole)
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 14)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            Rectangle().fill(DetailInk.creditRule).frame(height: 1)
        }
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

/// Tappable Movie of the Night Streaming Availability API attribution link (required by MOTN API terms).
private struct MovieOfTheNightAttributionLink: View {
    let compact: Bool

    var body: some View {
        Link(destination: KuroLegalLinks.movieOfTheNightAPI) {
            HStack(spacing: 4) {
                Text(compact
                    ? KuroLocale.text("Streaming availability: Movie of the Night", "Streaming-Daten: Movie of the Night")
                    : KuroLocale.text("Streaming availability data by Movie of the Night", "Streaming-Daten von Movie of the Night"))
                    .underline()
                Image(systemName: "arrow.up.right")
                    .font(.detailSF(compact ? 8 : 8.5, .medium, relativeTo: .caption2))
            }
            .font(.detailSF(compact ? 9 : 10, relativeTo: .caption2))
            .foregroundStyle(DetailInk.note)
            .frame(minHeight: 32, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(KuroLocale.text(
            "Streaming availability data by Movie of the Night",
            "Streaming-Daten von Movie of the Night"
        ))
        .accessibilityHint(KuroLocale.text(
            "Opens Movie of the Night in your browser.",
            "Öffnet Movie of the Night im Browser."
        ))
    }
}
