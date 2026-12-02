import Foundation
import KuroLibrary

// MARK: - Import copy (EN/DE)
// The words the import screens show for provider, phase and per-title outcome. Raw enum values are
// internal ("finalizing", "myanimelist") and never reach the UI (rulebook §9).

enum ImportCopy {
    /// The MAL account read carries no list comments (the package's `MALAccountList.notesLimitation`,
    /// in EN/DE for the UI).
    static func malNotesLimitation(german: Bool) -> String {
        german
            ? "Die MAL-Liste liefert keine Kommentare. Deine Kuro-Notizen bleiben erhalten; XML-Importe können Notizen enthalten."
            : "The MAL list doesn't include comments. Your Kuro notes are kept; XML imports can include notes."
    }

    static func provider(_ provider: LibraryProviderReference.Provider) -> String {
        switch provider {
        case .anilist: return "AniList"
        case .myanimelist: return "MyAnimeList"
        }
    }

    /// "AniList · username" / "MyAnimeList · file" (strips internal hash/review markers).
    static func source(_ selection: ImportSelection, german: Bool) -> String {
        var identity = selection.sourceIdentity.trimmingCharacters(in: .whitespacesAndNewlines)
        if identity.hasPrefix("review|") {
            return "\(provider(selection.provider)) · " + (german ? "Erneute Prüfung" : "Review retry")
        }
        if selection.sourceKind == .export, let pipe = identity.firstIndex(of: "|") {
            identity = String(identity[..<pipe]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if UUID(uuidString: identity) != nil {
            identity = ""
        }
        let fallback = selection.sourceKind == .export ? (german ? "Datei" : "file") : (german ? "Konto" : "account")
        return "\(provider(selection.provider)) · \(identity.isEmpty ? fallback : identity)"
    }

    static func statusLabel(_ raw: String, german: Bool) -> String {
        switch raw.uppercased() {
        case "CURRENT", "WATCHING":
            return german ? "Aktuell" : "Watching"
        case "READING":
            return german ? "Wird gelesen" : "Reading"
        case "COMPLETED":
            return german ? "Abgeschlossen" : "Completed"
        case "PLANNING", "PLAN_TO_WATCH", "PLAN_TO_READ":
            return german ? "Geplant" : "Planned"
        case "PAUSED", "ON_HOLD":
            return german ? "Pausiert" : "On hold"
        case "DROPPED":
            return german ? "Abgebrochen" : "Dropped"
        case "REPEATING", "REWATCHING", "REREADING":
            return german ? "Wiederholung" : "Repeating"
        default:
            return raw
        }
    }

    static func unavailableFieldLabel(_ raw: String, german: Bool) -> String {
        switch raw {
        case "progress": return german ? "Fortschritt" : "progress"
        case "progress_label": return german ? "Episoden-/Kapitellabel" : "progress label"
        case "volumes_progress": return german ? "Bände" : "volume progress"
        case "score", "score_raw", "score_scale", "normalized_rating": return german ? "Wertung" : "rating"
        case "notes": return german ? "Notizen" : "notes"
        case "private", "privacy": return german ? "Sichtbarkeit" : "privacy"
        case "repeat_count": return german ? "Wiederholungen" : "repeat count"
        case "started_raw", "finished_raw", "dates": return german ? "Start- und Enddatum" : "start and finish dates"
        case "custom_lists": return german ? "Listen" : "list memberships"
        case "hidden_from_status_lists", "source_options": return german ? "Listenoptionen" : "list options"
        case "tags": return german ? "Tags" : "tags"
        default: return raw.replacingOccurrences(of: "_", with: " ")
        }
    }

    static func unavailableFieldsSummary(_ fields: [String], german: Bool) -> String {
        var seen = Set<String>()
        let labels = fields.compactMap { raw -> String? in
            let label = unavailableFieldLabel(raw, german: german)
            return seen.insert(label).inserted ? label : nil
        }
        return labels.joined(separator: ", ")
    }

    static func progressLabel(_ progress: ImportProgress, german: Bool) -> String {
        switch progress.stage {
        case .reading:
            let page = max(1, progress.completed)
            return german ? "Quelle wird gelesen (Seite \(page)) …" : "Reading source (page \(page)) …"
        case .staging:
            if let total = progress.total, total > 0 {
                return german ? "Titel werden geprüft (\(progress.completed)/\(total)) …" : "Preparing titles (\(progress.completed)/\(total)) …"
            }
            return german ? "Titel werden geprüft (\(progress.completed)) …" : "Preparing titles (\(progress.completed)) …"
        case .saving:
            if let total = progress.total, total > 0 {
                return german ? "Wird gespeichert (\(progress.completed)/\(total)) …" : "Saving to Library (\(progress.completed)/\(total)) …"
            }
            return german ? "Wird gespeichert (\(progress.completed)) …" : "Saving to Library (\(progress.completed)) …"
        case .finalizing:
            return german ? "Bibliothek wird aktualisiert …" : "Refreshing your Library …"
        }
    }

    static func activeBusyLine(
        provider: ProfileImportCoordinator.ActiveImportProvider?,
        progress: ImportProgress?,
        german: Bool
    ) -> String {
        if let progress {
            return progressLabel(progress, german: german)
        }
        switch provider {
        case .myanimelist:
            return german ? "MyAnimeList wird importiert …" : "Importing from MyAnimeList …"
        case .anilist:
            return german ? "AniList wird importiert …" : "Importing from AniList …"
        case nil:
            return german ? "Deine Liste wird importiert …" : "Importing your list …"
        }
    }

    /// The state of a job in plain words.
    static func phase(_ phase: ImportPhase, german: Bool) -> String {
        switch (phase, german) {
        case (.preparing, false): return "Reading your source"
        case (.preparing, true): return "Quelle wird gelesen"
        case (.reviewing, false): return "Waiting for your review"
        case (.reviewing, true): return "Wartet auf deine Prüfung"
        case (.applying, false): return "Saving"
        case (.applying, true): return "Wird gespeichert"
        case (.finalizing, false): return "Refreshing your Library"
        case (.finalizing, true): return "Bibliothek wird aktualisiert"
        case (.ready, false): return "Done"
        case (.ready, true): return "Fertig"
        case (.cancelled, false): return "Stopped"
        case (.cancelled, true): return "Angehalten"
        case (.failed, false): return "Needs attention"
        case (.failed, true): return "Braucht deine Aufmerksamkeit"
        case (.undoing, false): return "Undoing"
        case (.undoing, true): return "Wird rückgängig gemacht"
        case (.undone, false): return "Undone"
        case (.undone, true): return "Rückgängig gemacht"
        }
    }

    static func disposition(_ disposition: ImportDisposition, german: Bool) -> String {
        switch (disposition, german) {
        case (.new, false): return "New title"
        case (.new, true): return "Neuer Titel"
        case (.existing, false): return "Already in Kuro"
        case (.existing, true): return "Schon in Kuro"
        case (.changes, false): return "Changes available"
        case (.changes, true): return "Änderungen verfügbar"
        case (.added, false): return "Added"
        case (.added, true): return "Hinzugefügt"
        case (.updated, false): return "Updated"
        case (.updated, true): return "Aktualisiert"
        case (.unchanged, false): return "Kept"
        case (.unchanged, true): return "Beibehalten"
        case (.pending, false): return "Pending"
        case (.pending, true): return "Ausstehend"
        case (.unmatched, false), (.conflict, false), (.invalid, false), (.sourceChanged, false): return "Needs review"
        case (.unmatched, true), (.conflict, true), (.invalid, true), (.sourceChanged, true): return "Zu prüfen"
        }
    }

    static func medium(_ raw: String, german: Bool) -> String {
        raw.lowercased() == "manga" ? "Manga" : "Anime"
    }

    /// "12 saved · 3 to review".
    static func savedSummary(applied: Int, needsReview: Int, german: Bool) -> String {
        german ? "\(applied) gespeichert · \(needsReview) zu prüfen" : "\(applied) saved · \(needsReview) to review"
    }

    static func counts(_ counts: ImportCounts, german: Bool) -> String {
        german
            ? "\(counts.added) hinzugefügt · \(counts.updated) aktualisiert · \(counts.unchanged) beibehalten · \(counts.needsReview) zu prüfen · \(counts.pending) ausstehend"
            : "\(counts.added) added · \(counts.updated) updated · \(counts.unchanged) kept · \(counts.needsReview) to review · \(counts.pending) pending"
    }

    /// W4: the row label for a title Kuro does not list because it is 18+.
    static func adultRowLabel(german: Bool) -> String {
        german ? "18+ — nicht in Kuro gelistet" : "18+ — not listed in Kuro"
    }

    /// W4: the summary line counting those titles separately; `nil` when there are none.
    static func adultCountLine(_ count: Int, german: Bool) -> String? {
        guard count > 0 else { return nil }
        return adultRowLabel(german: german) + ": \(count)"
    }

    /// W4: the share action for the unresolved-titles file.
    static func unresolvedFileAction(german: Bool) -> String {
        german ? "Offene Titel als Datei sichern" : "Save the unresolved titles"
    }

    static func close(german: Bool) -> String { german ? "Schließen" : "Close" }

    /// A failure in the reader's language. Free text from the server stays as sent.
    static func failure(_ failure: ImportFailure, german: Bool) -> String {
        guard german else { return failure.localizedDescription }
        switch failure {
        case .transient(let text), .invalidInput(let text), .limit(let text): return text
        case .uncertainDelivery: return "Die Antwort ging verloren. Setz den Import fort, um gespeicherte Änderungen zu prüfen."
        case .reconnect: return "Verbinde dein Konto beim Anbieter erneut, um fortzufahren."
        case .denied: return "Der Anbieter hat das Lesen dieser Liste nicht erlaubt. Es wird nichts entfernt."
        case .activeJob: return "Ein Import läuft bereits. Setz ihn fort oder halte ihn zuerst an."
        case .pendingTracking: return "Synchronisiere zuerst deine offenen Änderungen."
        }
    }
}
