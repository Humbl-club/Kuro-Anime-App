import Foundation

// Capability-owned contract. Declaration bodies and wire names are preserved from the shared collection.
// MARK: - Provider Availability Models

nonisolated enum ProviderAvailabilityNoteKind: String, Sendable, Equatable {
    case dub
    case audio
    case subtitles
    case availability
}

nonisolated struct ProviderAvailabilityNote: Sendable, Equatable {
    let kind: ProviderAvailabilityNoteKind
    let languageCode: String?
    let countries: [String]

    var displayText: String {
        let normalizedCountries = countries.sorted()
        switch kind {
        case .availability:
            return "Availability: \(normalizedCountries.joined(separator: ", "))"
        case .dub:
            return "\(displayLanguageCode) dub: \(normalizedCountries.joined(separator: ", "))"
        case .audio:
            return "\(displayLanguageCode) audio: \(normalizedCountries.joined(separator: ", "))"
        case .subtitles:
            return "\(displayLanguageCode) subtitles: \(normalizedCountries.joined(separator: ", "))"
        }
    }

    private var displayLanguageCode: String {
        guard let languageCode, !languageCode.isEmpty else { return "Unknown" }
        return languageCode.uppercased()
    }
}

nonisolated enum ProviderAvailabilityNoteBuilder {
    static func normalizedLanguage(_ raw: String?) -> String {
        let source = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if source.isEmpty || source == "unknown" { return "unknown" }
        if source.contains("german") || source.contains("deutsch") || source == "deu" || source == "ger" { return "de" }
        if source.contains("english") || source == "eng" { return "en" }
        if source.contains("japanese") || source == "jpn" || source == "jp" { return "ja" }
        if source.contains("korean") || source == "kor" || source == "kr" { return "ko" }
        if source.contains("chinese") || source.contains("mandarin") || source == "zho" || source == "chi" || source == "cn" { return "zh" }
        if source.contains("french") || source.contains("français") || source.contains("francais") || source == "fra" || source == "fre" { return "fr" }
        if source.contains("spanish") || source.contains("español") || source.contains("espanol") || source == "spa" { return "es" }
        if source.contains("italian") || source.contains("italiano") || source == "ita" { return "it" }
        if source.contains("portuguese") || source.contains("português") || source.contains("portugues") || source == "por" { return "pt" }
        if source.contains("polish") || source == "pol" { return "pl" }
        if source.contains("russian") || source == "rus" { return "ru" }
        if source.contains("arabic") || source == "ara" { return "ar" }
        if source.contains("dutch") || source.contains("nederlands") || source == "nld" || source == "dut" { return "nl" }
        if source.contains("turkish") || source.contains("türk") || source == "tur" { return "tr" }

        let base = source.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? source
        if base.count == 2, base.allSatisfy({ $0.isASCII && $0.isLetter }) {
            return base
        }
        return "other"
    }

    static func bestNote(
        from providers: [ProviderAvailabilityProvider],
        preferredAudioLang: String?,
        preferredSubtitleLang: String? = nil,
        originalLanguage: String? = nil
    ) -> ProviderAvailabilityNote? {
        let preferredAudio = normalizedLanguage(preferredAudioLang)
        let preferredSubtitle = normalizedLanguage(preferredSubtitleLang ?? preferredAudioLang)
        let normalizedOriginal = normalizedLanguage(originalLanguage)

        func isValidLanguageCode(_ code: String) -> Bool {
            code.count == 2 && code.allSatisfy { $0.isASCII && $0.isLetter }
        }

        func normalizedCountries(for language: String, in map: [String: [String]]) -> [String] {
            guard let countries = map[language], !countries.isEmpty else { return [] }
            return Array(Set(countries)).sorted()
        }

        func audioKind(for language: String) -> ProviderAvailabilityNoteKind {
            if isValidLanguageCode(normalizedOriginal) {
                return normalizedOriginal != language ? .dub : .audio
            }
            return .audio
        }

        func bestNote(for provider: ProviderAvailabilityProvider) -> ProviderAvailabilityNote? {
            func audioNote(for language: String) -> ProviderAvailabilityNote? {
                guard isValidLanguageCode(language) else { return nil }
                let countries = normalizedCountries(for: language, in: provider.countriesByAudioLang)
                guard !countries.isEmpty else { return nil }
                return ProviderAvailabilityNote(
                    kind: audioKind(for: language),
                    languageCode: language,
                    countries: countries
                )
            }

            func subtitleNote(for language: String) -> ProviderAvailabilityNote? {
                guard isValidLanguageCode(language) else { return nil }
                let countries = normalizedCountries(for: language, in: provider.countriesBySubtitleLang)
                guard !countries.isEmpty else { return nil }
                return ProviderAvailabilityNote(kind: .subtitles, languageCode: language, countries: countries)
            }

            func availabilityNote() -> ProviderAvailabilityNote? {
                let audioCountries = provider.countriesByAudioLang.values.flatMap { $0 }
                let subtitleCountries = provider.countriesBySubtitleLang.values.flatMap { $0 }
                let countries = Array(Set(audioCountries + subtitleCountries)).sorted()
                guard !countries.isEmpty else { return nil }
                return ProviderAvailabilityNote(kind: .availability, languageCode: nil, countries: countries)
            }

            let noteCandidates: [ProviderAvailabilityNote?] = [
                audioNote(for: preferredAudio),
                subtitleNote(for: preferredSubtitle),
                audioNote(for: "en"),
                audioNote(for: "de"),
                subtitleNote(for: "en"),
                subtitleNote(for: "de"),
                availabilityNote()
            ]

            return noteCandidates.compactMap { $0 }.first
        }

        for provider in providers {
            if let note = bestNote(for: provider) {
                return note
            }
        }
        return nil
    }
}

nonisolated struct ProviderAvailabilityProvider: Decodable, Sendable, Equatable {
    let slug: String
    let displayName: String
    let url: String?
    let languages: [String]
    let audioLanguages: [String]
    let subtitleLanguages: [String]
    let countriesByAudioLang: [String: [String]]
    let countriesBySubtitleLang: [String: [String]]
    let isStale: Bool

    enum CodingKeys: String, CodingKey {
        case slug
        case displayName = "display_name"
        case url
        case languages
        case audioLanguages = "audio_languages"
        case subtitleLanguages = "subtitle_languages"
        case countriesByAudioLang = "countries_by_audio_lang"
        case countriesBySubtitleLang = "countries_by_sub_lang"
        case isStale = "is_stale"
    }

    /// Belt-and-suspenders client country filter so cross-country offers never leak even if a cached or partial payload includes multiple regions.
    nonisolated func filtered(forCountryCode countryCode: String) -> ProviderAvailabilityProvider? {
        guard let normalized = KuroStreamingRegion.normalize(countryCode) else { return self }
        if countriesByAudioLang.isEmpty && countriesBySubtitleLang.isEmpty {
            return self
        }

        func filterMap(_ source: [String: [String]]) -> [String: [String]] {
            var out: [String: [String]] = [:]
            for (lang, countries) in source {
                let matched = countries.filter { KuroStreamingRegion.normalize($0) == normalized }
                if !matched.isEmpty {
                    out[lang] = matched
                }
            }
            return out
        }

        let filteredAudioCountries = filterMap(countriesByAudioLang)
        let filteredSubCountries = filterMap(countriesBySubtitleLang)
        if filteredAudioCountries.isEmpty && filteredSubCountries.isEmpty {
            return nil
        }
        let filteredAudioLanguages = audioLanguages.filter { filteredAudioCountries[$0] != nil }
        let filteredSubtitleLanguages = subtitleLanguages.filter { filteredSubCountries[$0] != nil }
        let effectiveAudio = filteredAudioLanguages.isEmpty ? Array(filteredAudioCountries.keys).sorted() : filteredAudioLanguages
        let effectiveSub = filteredSubtitleLanguages.isEmpty ? Array(filteredSubCountries.keys).sorted() : filteredSubtitleLanguages
        let filteredLanguages = Array(Set(effectiveAudio + effectiveSub)).sorted()
        return ProviderAvailabilityProvider(
            slug: slug,
            displayName: displayName,
            url: url,
            languages: filteredLanguages,
            audioLanguages: effectiveAudio,
            subtitleLanguages: effectiveSub,
            countriesByAudioLang: filteredAudioCountries,
            countriesBySubtitleLang: filteredSubCountries,
            isStale: isStale
        )
    }
}

/// Pure country/storefront normalization helpers for country-scoped streaming availability.
nonisolated enum KuroStreamingRegion {
    static let launchEuropeanRegions: [String] = [
        "DE", "AT", "CH", "GB", "FR", "NL", "ES", "IT", "PL", "BE",
        "SE", "DK", "NO", "FI", "IE", "PT", "CZ", "GR", "RO", "HU",
        "SK", "HR", "BG", "LT", "LV", "EE", "SI", "LU", "CY", "MT", "IS",
    ]
    static let additionalRegions: [String] = ["US", "CA", "AU", "JP"]

    static func normalize(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              trimmed.count == 2,
              trimmed.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return nil
        }
        return trimmed
    }

    static func deviceCountryCode(locale: Locale = .current) -> String {
        normalize(locale.region?.identifier) ?? "DE"
    }

    static func resolve(override: String?, locale: Locale = .current) -> String {
        normalize(override) ?? deviceCountryCode(locale: locale)
    }

    static func localizedName(for code: String, locale: Locale = .current) -> String {
        guard let normalized = normalize(code) else { return code }
        return locale.localizedString(forRegionCode: normalized) ?? normalized
    }
}

/// Pure language normalization and cross-country filter helpers for where-to-watch discovery.
nonisolated enum KuroStreamingLanguage {
    private static let priorityOrder: [String] = ["de", "en", "ja", "fr", "es", "it", "pt", "ko", "zh"]

    static func normalize(_ raw: String?) -> String? {
        let normalized = ProviderAvailabilityNoteBuilder.normalizedLanguage(raw)
        guard normalized.count == 2, normalized.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return nil
        }
        return normalized
    }

    static func localizedName(for code: String, locale: Locale = .current) -> String {
        guard let normalized = normalize(code) else { return code }
        return locale.localizedString(forLanguageCode: normalized)?.localizedCapitalized ?? normalized.uppercased()
    }

    static func availableLanguages(
        from providers: [ProviderAvailabilityProvider],
        locale: Locale = .current
    ) -> [String] {
        var found = Set<String>()
        for provider in providers where !provider.isStale {
            for raw in provider.audioLanguages + provider.subtitleLanguages + provider.languages {
                if let code = normalize(raw) { found.insert(code) }
            }
            for key in provider.countriesByAudioLang.keys {
                if let code = normalize(key) { found.insert(code) }
            }
            for key in provider.countriesBySubtitleLang.keys {
                if let code = normalize(key) { found.insert(code) }
            }
        }
        let deviceLang = normalize(locale.language.languageCode?.identifier)
        var orderedPriority: [String] = []
        if let deviceLang { orderedPriority.append(deviceLang) }
        for code in priorityOrder where !orderedPriority.contains(code) {
            orderedPriority.append(code)
        }
        let head = orderedPriority.filter { found.contains($0) }
        let tail = found.subtracting(head).sorted()
        return head + tail
    }
}

nonisolated enum ProviderAvailabilityScope: Equatable, Sendable {
    case region(String)
    case allCountries
}

nonisolated struct ProviderLanguageCountryMatch: Identifiable, Equatable, Sendable {
    let id: String
    let provider: ProviderAvailabilityProvider
    let dubCountries: [String]
    let subtitleCountries: [String]
    let allCountries: [String]
    let isAudioDub: Bool

    func badgeText(languageCode: String?) -> String {
        if KuroStreamingLanguage.normalize(languageCode) != nil {
            let hasAudio = !dubCountries.isEmpty
            let hasSub = !subtitleCountries.isEmpty
            if hasAudio && hasSub {
                return isAudioDub
                    ? KuroLocale.text("Dub & Sub", "Dub & UT")
                    : KuroLocale.text("Audio & Sub", "Ton & UT")
            }
            if hasAudio {
                return isAudioDub
                    ? KuroLocale.text("Dub", "Dub")
                    : KuroLocale.text("Audio", "Ton")
            }
            if hasSub {
                return KuroLocale.text("Subtitles", "Untertitel")
            }
        }
        return KuroLocale.text("Matched", "Passend")
    }

    func detailLines(
        languageCode: String?,
        scope: ProviderAvailabilityScope,
        preferredRegion: String,
        locale: Locale = .current
    ) -> [String] {
        let effectivePreferred = switch scope {
        case .region(let cc): cc
        case .allCountries: preferredRegion
        }
        if let lang = KuroStreamingLanguage.normalize(languageCode) {
            let langUpper = lang.uppercased()
            var lines: [String] = []
            if !dubCountries.isEmpty {
                let kind = isAudioDub ? "dub" : "audio"
                let formatted = ProviderAvailabilityLanguageFilter.formatCountries(
                    dubCountries,
                    preferredRegion: effectivePreferred,
                    locale: locale
                )
                lines.append("\(langUpper) \(kind): \(formatted)")
            }
            if !subtitleCountries.isEmpty {
                let formatted = ProviderAvailabilityLanguageFilter.formatCountries(
                    subtitleCountries,
                    preferredRegion: effectivePreferred,
                    locale: locale
                )
                lines.append("\(langUpper) subtitles: \(formatted)")
            }
            if lines.isEmpty && !allCountries.isEmpty {
                let formatted = ProviderAvailabilityLanguageFilter.formatCountries(
                    allCountries,
                    preferredRegion: effectivePreferred,
                    locale: locale
                )
                lines.append("Availability: \(formatted)")
            }
            return lines
        }

        var lines: [String] = []
        if !allCountries.isEmpty {
            let formatted = ProviderAvailabilityLanguageFilter.formatCountries(
                allCountries,
                preferredRegion: effectivePreferred,
                locale: locale
            )
            lines.append("Availability: \(formatted)")
        }
        let scopedAudio = Array(Set(provider.audioLanguages.compactMap(KuroStreamingLanguage.normalize))).sorted().map { $0.uppercased() }
        let scopedSubs = Array(Set(provider.subtitleLanguages.compactMap(KuroStreamingLanguage.normalize))).sorted().map { $0.uppercased() }
        if !scopedAudio.isEmpty && !scopedSubs.isEmpty {
            lines.append("Audio: \(scopedAudio.prefix(4).joined(separator: ", ")) · Sub: \(scopedSubs.prefix(4).joined(separator: ", "))")
        } else if !scopedAudio.isEmpty {
            lines.append("Audio: \(scopedAudio.prefix(6).joined(separator: ", "))")
        } else if !scopedSubs.isEmpty {
            lines.append("Subtitles: \(scopedSubs.prefix(6).joined(separator: ", "))")
        }
        return lines
    }
}

nonisolated enum ProviderAvailabilityLanguageFilter {
    static func formatCountries(
        _ countries: [String],
        preferredRegion: String,
        locale: Locale = .current,
        maxNamed: Int = 3,
        maxCodes: Int = 6
    ) -> String {
        let normalizedUnique = Array(Set(countries.compactMap(KuroStreamingRegion.normalize))).sorted()
        guard !normalizedUnique.isEmpty else { return "" }

        let preferred = KuroStreamingRegion.normalize(preferredRegion)
        var ordered: [String] = []
        if let preferred, normalizedUnique.contains(preferred) {
            ordered.append(preferred)
        }
        ordered.append(contentsOf: normalizedUnique.filter { $0 != preferred })

        if maxNamed > 0 {
            let shown = ordered.prefix(maxNamed).map { KuroStreamingRegion.localizedName(for: $0, locale: locale) }
            let extra = ordered.count - shown.count
            return extra > 0
                ? "\(shown.joined(separator: ", ")) +\(extra)"
                : shown.joined(separator: ", ")
        }

        let limit = max(1, maxCodes)
        let shown = Array(ordered.prefix(limit))
        let extra = ordered.count - shown.count
        return extra > 0
            ? "\(shown.joined(separator: ", ")) +\(extra)"
            : shown.joined(separator: ", ")
    }

    static func matches(
        providers: [ProviderAvailabilityProvider],
        scope: ProviderAvailabilityScope,
        languageCode: String?,
        originalLanguage: String?,
        ranking: [String]
    ) -> [ProviderLanguageCountryMatch] {
        let targetLang = KuroStreamingLanguage.normalize(languageCode)
        let normalizedOriginal = KuroStreamingLanguage.normalize(originalLanguage)
        let isAudioDub = targetLang.flatMap { lang in
            normalizedOriginal.map { $0 != lang }
        } ?? false

        func uniqueCountries(in map: [String: [String]], language: String?) -> [String] {
            if let language {
                return Array(Set((map[language] ?? []).compactMap(KuroStreamingRegion.normalize))).sorted()
            }
            return Array(Set(map.values.flatMap { $0 }.compactMap(KuroStreamingRegion.normalize))).sorted()
        }

        return providers
            .filter { !$0.isStale }
            .compactMap { rawProvider -> ProviderLanguageCountryMatch? in
                let scopedProvider: ProviderAvailabilityProvider? = switch scope {
                case .region(let cc):
                    rawProvider.filtered(forCountryCode: cc)
                case .allCountries:
                    rawProvider
                }
                guard let provider = scopedProvider else { return nil }

                let dubCountries = uniqueCountries(in: provider.countriesByAudioLang, language: targetLang)
                let subCountries = uniqueCountries(in: provider.countriesBySubtitleLang, language: targetLang)
                let allCountries = Array(Set(dubCountries + subCountries)).sorted()

                if targetLang != nil && dubCountries.isEmpty && subCountries.isEmpty {
                    return nil
                }

                return ProviderLanguageCountryMatch(
                    id: provider.slug,
                    provider: provider,
                    dubCountries: dubCountries,
                    subtitleCountries: subCountries,
                    allCountries: allCountries,
                    isAudioDub: isAudioDub
                )
            }
            .sorted { lhs, rhs in
                let leftRank = providerRankingIndex(for: lhs.provider.displayName, slug: lhs.provider.slug, ranking: ranking)
                let rightRank = providerRankingIndex(for: rhs.provider.displayName, slug: rhs.provider.slug, ranking: ranking)
                if leftRank != rightRank { return leftRank < rightRank }
                return lhs.provider.displayName.localizedCaseInsensitiveCompare(rhs.provider.displayName) == .orderedAscending
            }
    }
}

struct ProviderAvailabilityBatchItem: Decodable, Sendable {
    let mediaType: String
    let mediaId: Int
    let providers: [ProviderAvailabilityProvider]

    enum CodingKeys: String, CodingKey {
        case mediaType = "media_type"
        case mediaId = "media_id"
        case providers
    }
}

struct MediaAvailabilityStatus: Decodable, Sendable {
    let hasRows: Bool
    let status: String
    let lastRefreshedAt: Date?
    let nextRefreshAt: Date?
    let staleDays: Int?

    enum CodingKeys: String, CodingKey {
        case hasRows = "has_rows"
        case status
        case lastRefreshedAt = "last_refreshed_at"
        case nextRefreshAt = "next_refresh_at"
        case staleDays = "stale_days"
    }
}
