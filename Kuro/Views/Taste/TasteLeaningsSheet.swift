import KuroCore
import SwiftUI

/// Localized EN/DE copy table for `TasteLeaningsSheet`.
nonisolated enum TasteLeaningsCopy {
    static func navigationTitle(german: Bool) -> String {
        german ? "DEIN GESCHMACK" : "YOUR LEANINGS"
    }

    static func done(german: Bool) -> String {
        german ? "Fertig" : "Done"
    }

    static func realmsEyebrow(german: Bool) -> String {
        german ? "DEINE WELTEN" : "YOUR REALMS"
    }

    static func genresEyebrow(german: Bool) -> String { "GENRES" }

    static func tagsEyebrow(german: Bool) -> String {
        german ? "THEMEN" : "TAGS"
    }

    static func avoidedEyebrow(german: Bool) -> String {
        german ? "DU MEIDEST EHER" : "YOU STEER AWAY FROM"
    }

    static func confidenceLine(confidence: Double, german: Bool) -> String {
        if confidence >= 0.15 {
            return german ? "Kuro kennt dich: sicher" : "Kuro knows you: confident"
        }
        return german ? "Kuro kennt dich: im Entstehen" : "Kuro knows you: emerging"
    }

    static func relativeAge(from date: Date, now: Date = Date(), german: Bool) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return german ? "gerade eben" : "just now" }
        let minutes = Int(seconds / 60)
        if minutes < 60 {
            return german ? "vor \(minutes) Min." : (minutes == 1 ? "1 min ago" : "\(minutes) min ago")
        }
        let hours = minutes / 60
        if hours < 24 {
            return german ? "vor \(hours) Std." : (hours == 1 ? "1 hr ago" : "\(hours) hr ago")
        }
        let days = hours / 24
        if german {
            return days == 1 ? "vor 1 Tag" : "vor \(days) Tagen"
        }
        return days == 1 ? "1 day ago" : "\(days) days ago"
    }

    static func updatedEyebrow(from date: Date, now: Date = Date(), german: Bool) -> String {
        let age = relativeAge(from: date, now: now, german: german).uppercased()
        return german ? "AKTUALISIERT \(age)" : "UPDATED \(age)"
    }

    static func thinkingNote(german: Bool) -> String {
        german
            ? "Kuro wertet deine letzten Swipes noch aus."
            : "Kuro is still thinking about your latest swipes."
    }

    static func emptyTitle(german: Bool) -> String {
        german ? "Noch nicht genug Signale." : "Not enough signals yet."
    }

    static func emptySubtitle(german: Bool) -> String {
        german
            ? "Nach ein paar Karten im Deck lernt Kuro deinen Geschmack kennen."
            : "A little time with the deck and Kuro begins to learn your taste."
    }
}

struct TasteLeaningsSheet: View {
    @Environment(TasteStore.self) private var taste
    @Environment(\.dismiss) private var dismiss

    /// The deck's most recent signal. When newer than the profile's `computed_at`,
    /// a quiet note says Kuro hasn't folded the latest swipes in yet.
    var latestSignalAt: Date? = nil
    var forcedGerman: Bool? = nil

    @State private var profile: TasteProfile? = nil
    @State private var realmMeta: [String: RealmMeta] = [:]
    @State private var realmBarsVisible = false
    @State private var didLoad = false

    private var german: Bool { forcedGerman ?? KuroLocale.isGerman }

    /// `seededProfile` skips the network fetch — used by previews and tests.
    init(latestSignalAt: Date? = nil, seededProfile: TasteProfile? = nil, forcedGerman: Bool? = nil) {
        self.latestSignalAt = latestSignalAt
        self.forcedGerman = forcedGerman
        _profile = State(initialValue: seededProfile)
        _didLoad = State(initialValue: seededProfile != nil)
    }

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: KuroDesignSpacing.lg) {
                    if !didLoad {
                        leaningsSkeleton
                    } else if let profile {
                        leaningsContent(profile)
                    } else {
                        noProfileContent
                    }
                }
                .padding(.horizontal, KuroDesignSpacing.padding)
                .padding(.top, KuroDesignSpacing.md)
                .padding(.bottom, KuroDesignSpacing.xxl)
                .kuroReadableWidth()
            }
            .background(Color.kuroBackground)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(TasteLeaningsCopy.navigationTitle(german: german))
                        .font(.kuroNavigation(weight: .regular))
                        .tracking(1.5)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(TasteLeaningsCopy.done(german: german)) { dismiss() }
                        .font(.kuroBody(weight: .light))
                }
            }
        }
        .presentationDragIndicator(.visible)
        .task {
            guard !didLoad else { return }
            async let metaFetch = taste.fetchRealmMeta()
            profile = await taste.refreshMyTasteProfileIfDirty()
            realmMeta = Dictionary(uniqueKeysWithValues: await metaFetch.map { ($0.realm, $0) })
            didLoad = true
        }
    }

    @ViewBuilder
    private func leaningsContent(_ profile: TasteProfile) -> some View {
        freshnessNote(profile)
        if !profile.realms.isEmpty {
            realmsSection(Array(profile.topRealms.prefix(6)))
        }
        if !profile.genres.isEmpty {
            weightSection(title: TasteLeaningsCopy.genresEyebrow(german: german), entries: Array(profile.topGenres.prefix(6)))
        }
        if !profile.tags.isEmpty {
            weightSection(title: TasteLeaningsCopy.tagsEyebrow(german: german), entries: Array(profile.topTags.prefix(6)))
        }
        if !profile.avoidedTags.isEmpty {
            VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
                sectionEyebrow(TasteLeaningsCopy.avoidedEyebrow(german: german))
                Text(profile.avoidedTags.map(TasteProfileVector.humanizeTagKey).joined(separator: " · "))
                    .font(.kuroBody(weight: .light))
                    .foregroundColor(.kuroTextSecondary)
            }
        }
        VStack(alignment: .leading, spacing: KuroDesignSpacing.xs) {
            Rectangle()
                .fill(Color.kuroBlack08)
                .frame(height: 0.5)
            Text(TasteLeaningsCopy.confidenceLine(confidence: profile.confidence, german: german))
                .font(.kuroTitle(weight: .light))
                .italic()
                .foregroundColor(.kuroBlack80)
        }
        .padding(.top, KuroDesignSpacing.sm)
    }

    @ViewBuilder
    private func freshnessNote(_ profile: TasteProfile) -> some View {
        let computedAt = profile.computedAt ?? profile.updatedAt
        let hasFreshSignals: Bool = {
            guard let latestSignalAt else { return false }
            guard let computedAt else { return true }
            return latestSignalAt > computedAt
        }()
        if computedAt != nil || hasFreshSignals {
            VStack(alignment: .leading, spacing: KuroDesignSpacing.xs) {
                if let computedAt {
                    Text(TasteLeaningsCopy.updatedEyebrow(from: computedAt, german: german))
                        .font(.kuroMicro(weight: .medium))
                        .tracking(1.6)
                        .foregroundColor(.kuroTextTertiary)
                }
                if hasFreshSignals {
                    Text(TasteLeaningsCopy.thinkingNote(german: german))
                        .font(.kuroCaption(weight: .light))
                        .italic()
                        .foregroundColor(.kuroTextSecondary)
                }
            }
        }
    }

    private var noProfileContent: some View {
        VStack(spacing: KuroDesignSpacing.sm + 2) {
            Spacer(minLength: KuroDesignSpacing.xxl)
            Text(TasteLeaningsCopy.emptyTitle(german: german))
                .font(.kuroHeadline(weight: .light))
                .foregroundColor(.kuroBlack80)
                .multilineTextAlignment(.center)
            Text(TasteLeaningsCopy.emptySubtitle(german: german))
                .font(.kuroCaption(weight: .light))
                .foregroundColor(.kuroTextSecondary)
                .multilineTextAlignment(.center)
            Spacer(minLength: KuroDesignSpacing.xxl)
        }
        .frame(maxWidth: .infinity)
    }

    private var leaningsSkeleton: some View {
        VStack(alignment: .leading, spacing: KuroDesignSpacing.md) {
            ForEach(0..<4, id: \.self) { _ in
                RoundedRectangle(cornerRadius: KuroRadius.xs, style: .continuous)
                    .fill(Color.kuroSecondaryBackground)
                    .frame(height: 28)
                    .kuroShimmer()
            }
        }
        .padding(.top, KuroDesignSpacing.sm)
    }

    private func sectionEyebrow(_ title: String) -> some View {
        Text(title)
            .font(.kuroMicro(weight: .medium))
            .tracking(2.2)
            .foregroundColor(.kuroTextTertiary)
    }

    private func realmsSection(_ realms: [TasteRealm]) -> some View {
        let maxWeight = realms.map(\.weight).max() ?? 1
        return VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
            sectionEyebrow(TasteLeaningsCopy.realmsEyebrow(german: german))
            VStack(spacing: 0) {
                ForEach(Array(realms.enumerated()), id: \.offset) { index, realm in
                    VStack(alignment: .leading, spacing: KuroDesignSpacing.xs) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(realmDisplayName(realm))
                                .font(.kuroTitle(weight: .regular))
                                .foregroundColor(.kuroBlack80)
                            Spacer(minLength: KuroDesignSpacing.md)
                            Text(realm.humanizedFamily)
                                .font(.kuroCaption(weight: .light))
                                .foregroundColor(.kuroTextTertiary)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule(style: .continuous)
                                    .fill(Color.kuroBlack06)
                                Capsule(style: .continuous)
                                    .fill(Color.kuroBlack20)
                                    .frame(width: max(2, geo.size.width * (realmBarsVisible ? realm.weight / max(maxWeight, 0.0001) : 0)))
                            }
                        }
                        .frame(height: 2)
                    }
                    .padding(.vertical, KuroDesignSpacing.sm + 2)
                    if index < realms.count - 1 {
                        Rectangle()
                            .fill(Color.kuroBlack08)
                            .frame(height: 0.5)
                    }
                }
            }
        }
        .onAppear {
            withAnimation(KuroMotion.resolve(KuroMotion.settle)) {
                realmBarsVisible = true
            }
        }
    }

    private func realmDisplayName(_ realm: TasteRealm) -> String {
        realmMeta[realm.realm]?.displayName ?? realm.humanizedRealm
    }

    private func weightSection(title: String, entries: [(name: String, weight: Double)]) -> some View {
        let maxWeight = entries.map(\.weight).max() ?? 1
        return VStack(alignment: .leading, spacing: KuroDesignSpacing.sm) {
            sectionEyebrow(title)
            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                    HStack(spacing: KuroDesignSpacing.md) {
                        Text(entry.name)
                            .font(.kuroBody(weight: .light))
                            .foregroundColor(.kuroBlack80)
                        Spacer()
                        ZStack(alignment: .leading) {
                            Capsule(style: .continuous)
                                .fill(Color.kuroBlack06)
                            Capsule(style: .continuous)
                                .fill(Color.kuroBlack45)
                                .frame(width: max(2, 96 * (entry.weight / max(maxWeight, 0.0001))))
                        }
                        .frame(width: 96, height: 2)
                    }
                    .padding(.vertical, KuroDesignSpacing.sm + 2)
                    if index < entries.count - 1 {
                        Rectangle()
                            .fill(Color.kuroBlack08)
                            .frame(height: 0.5)
                    }
                }
            }
        }
    }
}
