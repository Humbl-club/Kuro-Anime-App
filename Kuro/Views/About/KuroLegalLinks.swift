import Foundation

// MARK: - Legal and credit links (one place)
// All legal pages are served from `legalSiteBase` (Vercel project kuro-legal). Switch `legalSiteBase`
// once a custom domain is attached, together with `ALLOWED_ORIGINS` in
// `supabase/functions/contact-submit/handler.ts`. Source hosts are fixed per source (spec §3.3a).

enum KuroLegalLinks {
    /// Production legal site hostname (Vercel project kuro-legal).
    static let legalSiteBase = "https://kuro-legal.vercel.app"
    /// Public share / Universal Links hostname.
    static let universalLinkBase = "https://kuro.app"

    static func animeURL(id: Int) -> URL? {
        guard id > 0 else { return nil }
        return URL(string: "\(universalLinkBase)/anime/\(id)")
    }

    static func mangaURL(id: Int) -> URL? {
        guard id > 0 else { return nil }
        return URL(string: "\(universalLinkBase)/manga/\(id)")
    }

    static func clubURL(id: String) -> URL? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "\(universalLinkBase)/club/\(encoded)")
    }

    static func clubInviteURL(code: String) -> URL? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.range(of: "^[A-Za-z0-9]{6,12}$", options: .regularExpression) != nil else { return nil }
        return URL(string: "\(universalLinkBase)/join/\(trimmed)")
    }

    static let privacy = URL(string: legalSiteBase + "/privacy")

    static func privacy(german: Bool) -> URL? {
        URL(string: legalSiteBase + (german ? "/datenschutz#de" : "/datenschutz#en"))
    }

    /// The privacy policy's contact-form section (Art. 13 GDPR information at the point of
    /// collection): the German section for German, the English one otherwise.
    static func privacyContactForm(german: Bool) -> URL? {
        URL(string: legalSiteBase + (german ? "/datenschutz#kontaktformular" : "/datenschutz#contact-form"))
    }

    static let terms: URL? = URL(string: legalSiteBase + "/terms")

    static func terms(german: Bool) -> URL? {
        URL(string: legalSiteBase + (german ? "/nutzungsbedingungen#de" : "/nutzungsbedingungen#en"))
    }

    static func impressum(german: Bool) -> URL? {
        URL(string: legalSiteBase + (german ? "/impressum#de" : "/impressum#en"))
    }
}

/// A catalogue or release source Kuro credits (spec D11, sources.md).
struct KuroDataSource: Identifiable, Equatable {
    let id: String
    let name: String
    let host: String
    let url: URL?
    let englishUse: String
    let germanUse: String

    func use(german: Bool) -> String { german ? germanUse : englishUse }

    /// The sources in the order the screen lists them. Wording stays true while optional intake is
    /// not running: "where available" claims nothing about coverage.
    static let all: [KuroDataSource] = [
        KuroDataSource(
            id: "ann", name: "Anime News Network", host: "animenewsnetwork.com",
            url: URL(string: "https://www.animenewsnetwork.com/encyclopedia/"),
            englishUse: "Anime and manga encyclopedia data, where credited on a title page.",
            germanUse: "Daten der Anime News Network Encyclopedia, sofern auf einer Titelseite genannt."
        ),
        KuroDataSource(
            id: "wikidata", name: "Wikidata", host: "wikidata.org", url: URL(string: "https://www.wikidata.org"),
            englishUse: "Structured catalogue facts under CC0 1.0, where available.",
            germanUse: "Strukturierte Katalogdaten unter CC0 1.0, wo verfügbar."
        ),
        KuroDataSource(
            id: "mangaupdates", name: "MangaUpdates", host: "mangaupdates.com", url: URL(string: "https://www.mangaupdates.com"),
            englishUse: "Manga release information, where available.",
            germanUse: "Informationen zu Manga-Veröffentlichungen, wo verfügbar."
        ),
        KuroDataSource(
            id: "mangadex", name: "MangaDex", host: "mangadex.org", url: URL(string: "https://mangadex.org"),
            englishUse: "Manga chapter information, where available.",
            germanUse: "Informationen zu Manga-Kapiteln, wo verfügbar."
        ),
        KuroDataSource(
            id: "animethemes", name: "AnimeThemes", host: "animethemes.moe", url: URL(string: "https://animethemes.moe"),
            englishUse: "Opening and ending song information, where available.",
            germanUse: "Informationen zu Vor- und Abspannliedern, wo verfügbar."
        ),
        KuroDataSource(
            id: "movieofthenight", name: "Movie of the Night", host: "movieofthenight.com",
            url: URL(string: "https://www.movieofthenight.com/about/api"),
            englishUse: "Country-scoped streaming availability, audio and subtitles, where available.",
            germanUse: "Länderspezifische Streaming-Verfügbarkeit sowie Ton- und Untertitelsprachen, wo verfügbar."
        )
    ]
}
