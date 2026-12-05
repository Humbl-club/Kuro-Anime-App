import Foundation
import KuroCore

#if canImport(Supabase)

// MARK: - Detail page provider links (watch / read)
// The one resolution behind the Anime and Manga detail action bars (formerly duplicated as
// `ActionButtons.refreshLinks` and `MangaActionButtons.refreshLinks`): the legal catalog links, and
// behind `streaming_availability_v1` the availability status (one read per media id within
// `detailAvailabilityTTL`), the provider v2 fetch (skipped when fetched within the same TTL) and the
// refresh-enqueue server write (cooldown-gated, decided from that same status read); then the
// verified-vs-catalog item lists (verified when any survive, otherwise the catalog fallback), the
// preferred primary, the note and the status caption. Every item passes `validatedOutboundURL(_:)`.
//
// Keys (kept from the pages): Anime is keyed on the viewer's progress, because its primary link is
// the provider of the next episode's stream link. A progress change therefore re-runs the resolution,
// but only the next episode's two-column stream link is new: the external links (CatalogStore), the
// status and the provider v2 answer come from their caches. Manga is keyed on the manga id, and its primary is
// the first item. The Manga chapter rows open `getBestLegalReadLink` (the first legal catalog link)
// instead of this snapshot; that divergence is preserved as found (a product question, not changed).
//
// Supersession: the pages call these from `.task(id:)`. SwiftUI cancels a superseded run, and a
// cancelled resolution returns nil, so the caller never publishes a stale link set.

/// The provider links one detail page renders.
struct ProviderLinkSnapshot: Equatable {
    /// The link the action button opens directly when `all` has one item.
    let primary: ProviderSheetItem?
    /// The verified items when any survive, otherwise the catalog fallback.
    let all: [ProviderSheetItem]
    /// The availability line under the action bar.
    let note: String
    /// Availability freshness ("Checked 2 days ago.", "Checking where to find it now.").
    let statusCaption: String?
}

extension ProviderAvailabilityStore {

    /// Normalizes common catalog/Iso original-language strings (e.g. `"JP"`, `"japanese"`, `"ja"`)
    /// to lowercase ISO-639-1 audio codes used by verified provider rows.
    nonisolated static func normalizedAudioLanguageCode(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else { return nil }
        switch trimmed {
        case "ja", "jp", "jpn", "japanese": return "ja"
        case "ko", "kr", "kor", "korean": return "ko"
        case "zh", "cn", "zho", "chinese": return "zh"
        case "en", "eng", "english": return "en"
        case "de", "deu", "ger", "german": return "de"
        default:
            let prefix = trimmed.prefix(2)
            if prefix.count == 2, prefix.allSatisfy({ $0.isASCII && $0.isLetter }) {
                return String(prefix)
            }
            return nil
        }
    }

    /// The watch links of an anime detail page, keyed on the viewer's `progress`: the primary is the
    /// item matching the stream site of episode `progress + 1` (else the first item). Returns nil when
    /// the calling task was cancelled (a superseded `.task(id:)` run must not publish).
    func resolveWatchLinks(
        animeId: Int,
        originalLanguage: String?,
        progress: Int?,
        locale: String = Locale.current.identifier
    ) async -> ProviderLinkSnapshot? {
        let localeLang = locale.lowercased().hasPrefix("de") ? "de" : "en"
        let explicitVariant: String? = accountSession.current.flatMap { context in
            let key = "com.kuro.releaseNotifications.audioVariant.\(context.userId.lowercased())"
            return userDefaults.string(forKey: key)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
        }
        let preferredAudio: String
        let preferredSubtitle: String?
        let rpcAudioFilter: String?
        if explicitVariant == "sub" {
            preferredAudio = Self.normalizedAudioLanguageCode(originalLanguage) ?? "ja"
            preferredSubtitle = localeLang
            rpcAudioFilter = preferredAudio
        } else if explicitVariant == "dub" {
            preferredAudio = localeLang
            preferredSubtitle = nil
            rpcAudioFilter = localeLang
        } else {
            preferredAudio = localeLang
            preferredSubtitle = localeLang
            rpcAudioFilter = nil
        }
        let nextEpisode = max(1, (progress ?? 0) + 1)
        let episodeLink = await catalog.getStreamLinkForEpisode(animeId: animeId, episodeNumber: nextEpisode)
        let links = await fetchLegalWatchLinks(mediaId: animeId, locale: locale)
        return await resolveDetailLinks(
            mediaType: "ANIME",
            mediaId: animeId,
            links: links,
            ranking: animeProviderRanking,
            preferredAudio: preferredAudio,
            preferredSubtitle: preferredSubtitle,
            rpcAudioFilter: rpcAudioFilter,
            originalLanguage: originalLanguage,
            catalogSubtitle: KuroLocale.text("From the provider's catalogue. Availability may vary by region.", "Aus dem Katalog des Anbieters. Die Verfügbarkeit kann je nach Region abweichen."),
            unverifiedNote: KuroLocale.text("Availability, audio and subtitles may vary by region.", "Verfügbarkeit, Ton und Untertitel können je nach Region abweichen."),
            preferredSite: episodeLink?.site
        )
    }

    /// The read links of a manga detail page, keyed on the manga id; the primary is the first item.
    /// Returns nil when the calling task was cancelled.
    func resolveReadLinks(
        mangaId: Int,
        locale: String = Locale.current.identifier
    ) async -> ProviderLinkSnapshot? {
        let preferredAudio = locale.lowercased().hasPrefix("de") ? "de" : "en"
        let links = await fetchLegalReadLinks(mediaId: mangaId, locale: locale)
        return await resolveDetailLinks(
            mediaType: "MANGA",
            mediaId: mangaId,
            links: links,
            ranking: mangaProviderRanking,
            preferredAudio: preferredAudio,
            preferredSubtitle: nil,
            rpcAudioFilter: nil,
            originalLanguage: nil,
            catalogSubtitle: KuroLocale.text("From the provider's catalogue. Reading rights may vary by region and publisher.", "Aus dem Katalog des Anbieters. Leserechte können je nach Region und Verlag abweichen."),
            unverifiedNote: KuroLocale.text("Reading availability may vary by region and publisher.", "Die Verfügbarkeit zum Lesen kann je nach Region und Verlag abweichen."),
            preferredSite: nil
        )
    }

    /// The shared middle of both resolutions. The flag is read once per resolution.
    private func resolveDetailLinks(
        mediaType: String,
        mediaId: Int,
        links: [ExternalLink],
        ranking: [String],
        preferredAudio: String,
        preferredSubtitle: String?,
        rpcAudioFilter: String?,
        originalLanguage: String?,
        catalogSubtitle: String,
        unverifiedNote: String,
        preferredSite: String?
    ) async -> ProviderLinkSnapshot? {
        let isStreamingAvailabilityEnabled = flags.isStreamingAvailabilityV1Enabled
        let regionCode = flags.isStreamingAvailabilityCountryV3Enabled ? effectiveStreamingCountryCode : nil
        var availabilityStatus: MediaAvailabilityStatus? = nil
        var requestedRefresh = false
        if isStreamingAvailabilityEnabled {
            let isAuthenticated = accountSession.current != nil
            // One status read per media id (and country when v3 enabled) within `detailAvailabilityTTL`
            // (the anime page re-resolves on every progress change); the enqueue decision reuses it
            // instead of reading it again, and a requested refresh is reported by `requestedRefresh`
            // (the caption keeps saying "Checking" also on later resolutions within the cooldown).
            let statusRows: [MediaAvailabilityStatus]? = isAuthenticated
                ? await detailAvailabilityStatusRows(mediaType: mediaType, mediaId: mediaId, countryCode: regionCode)
                : nil
            availabilityStatus = statusRows?.first
            if shouldFetchDetailProviderAvailability(mediaType: mediaType, mediaId: mediaId, audio: rpcAudioFilter, countryCode: regionCode) {
                let loaded = await loadProviderAvailabilityV2(
                    items: [(mediaType: mediaType, mediaId: mediaId)],
                    preferredAudioLang: rpcAudioFilter,
                    preferredSubLang: nil,
                    includeUnknown: true
                )
                if loaded {
                    markDetailProviderAvailabilityFetched(mediaType: mediaType, mediaId: mediaId, audio: rpcAudioFilter, countryCode: regionCode)
                }
            }
            if isAuthenticated, let statusRows {
                let enqueued = await enqueueAvailabilityRefresh(
                    mediaType: mediaType,
                    mediaId: mediaId,
                    reason: "detail_open",
                    knownStatusRows: statusRows
                )
                // The cached status predates a refresh enqueued within the cooldown: while it still
                // looks stale, the refresh is still pending, so the caption keeps saying "Checking"
                // on the next resolution (a progress change or a reopen) instead of falling back to
                // "Last checked <old date>".
                requestedRefresh = enqueued || (
                    isAvailabilityRefreshCoolingDown(mediaType: mediaType, mediaId: mediaId, countryCode: regionCode)
                        && Self.shouldQueueAvailabilityRefresh(statusRows.first)
                )
            }
        }
        let verifiedAvailability = isStreamingAvailabilityEnabled
            ? providerAvailability(mediaId: mediaId, mediaType: mediaType)
            : []
        let verifiedItems = makeVerifiedProviderItems(
            providers: verifiedAvailability.filter { !$0.isStale },
            fallbackLinks: links,
            ranking: ranking,
            preferredAudioLang: preferredAudio,
            preferredSubtitleLang: preferredSubtitle,
            originalLanguage: originalLanguage
        ).filter { Self.validatedOutboundURL($0.url) != nil }
        let catalogItems = makeCatalogProviderItems(
            from: links,
            ranking: ranking,
            fallbackSubtitle: catalogSubtitle
        ).filter { Self.validatedOutboundURL($0.url) != nil }
        let availabilityNote = isStreamingAvailabilityEnabled
            ? bestProviderAvailabilityNote(
                mediaId: mediaId,
                mediaType: mediaType,
                preferredAudioLang: preferredAudio,
                preferredSubtitleLang: preferredSubtitle,
                originalLanguage: originalLanguage
            )
            : nil
        let displayedItems = verifiedItems.isEmpty ? catalogItems : verifiedItems
        let primary = preferredPrimaryProviderItem(
            from: displayedItems,
            preferredSite: preferredSite
        ) ?? displayedItems.first
        let note: String
        if !verifiedItems.isEmpty {
            note = availabilityNote?.displayText ?? KuroLocale.text("Providers matched to this title.", "Anbieter, die zu diesem Titel passen.")
        } else if isStreamingAvailabilityEnabled {
            note = KuroLocale.text("Provider catalogue links for now. Still checking this title.", "Vorerst Links aus Anbieterkatalogen. Dieser Titel wird noch geprüft.")
        } else {
            note = unverifiedNote
        }
        // A superseded run (the page's `.task(id:)` moved on or the page went away) publishes nothing.
        guard !Task.isCancelled else { return nil }
        return ProviderLinkSnapshot(
            primary: primary,
            all: displayedItems,
            note: note,
            statusCaption: providerAvailabilityStatusCaption(
                status: availabilityStatus,
                requestedRefresh: requestedRefresh,
                hasVerifiedProviders: !verifiedItems.isEmpty
            )
        )
    }
}
#endif
