import AppIntents
import Foundation
import KuroCore
import KuroWidgetSupport
#if canImport(WidgetKit)
import WidgetKit
#endif

// MARK: - Kuro Discoverable AppIntents & Shortcuts

struct OpenKuroCollectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Kuro Collection"
    static let description = IntentDescription("Opens your tracked anime and manga collection in Kuro.")
    static var supportedModes: IntentModes { .foreground }

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            if let url = URL(string: "kuro://collection") {
                AppComposition.shared.notificationLinks.receive(url)
            }
        }
        return .result()
    }
}

struct OpenKuroDiscoverIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Kuro Discover"
    static let description = IntentDescription("Opens Kuro's editorial Discover issue.")
    static var supportedModes: IntentModes { .foreground }

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            if let url = URL(string: "kuro://discover") {
                AppComposition.shared.notificationLinks.receive(url)
            }
        }
        return .result()
    }
}

struct LogNextEpisodeOrChapterIntent: AppIntent {
    static let title: LocalizedStringResource = "Log Next Episode or Chapter"
    static let description = IntentDescription("Advances your most recent watching or reading title in Kuro by one.")
    static var supportedModes: IntentModes { .background }

    /// Picks the first advanceable `WidgetNowWatchingItem` after overlaying already-queued requests.
    nonisolated static func nextAdvance(
        snapshot: WidgetSnapshot?,
        queued: [WidgetAdvanceRequest],
        now: Date = Date()
    ) -> (item: WidgetNowWatchingItem, request: WidgetAdvanceRequest)? {
        guard let snapshot else { return nil }
        let shown = snapshot.applyingPending(queued)
        for item in shown.nowWatching {
            if let request = item.advanceRequest(account: snapshot.account, now: now) {
                return (item, request)
            }
        }
        return nil
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let store = WidgetSnapshotStore.shared(),
              let queue = WidgetAdvanceQueue.shared(),
              let pick = Self.nextAdvance(snapshot: store.read(), queued: queue.all(), now: Date()) else {
            return .result(dialog: IntentDialog("Start watching or reading a title in Kuro first."))
        }

        if queue.enqueue(pick.request) == .queued {
            CFNotificationCenterPostNotification(
                CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName(KuroAppGroup.advanceQueuedNotification as CFString),
                nil,
                nil,
                true
            )
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadTimelines(ofKind: KuroAppGroup.WidgetKind.nowWatching)
            #endif
        }

        let unitWord = pick.item.medium == .manga ? "chapter" : "episode"
        return .result(dialog: IntentDialog("Logged \(unitWord) \(pick.request.targetUnit) of \(pick.item.title)."))
    }
}

struct KuroAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LogNextEpisodeOrChapterIntent(),
            phrases: [
                "Log next episode in \(.applicationName)",
                "Log next chapter in \(.applicationName)",
            ],
            shortTitle: "Log Next Episode",
            systemImageName: "plus.circle"
        )
        AppShortcut(
            intent: OpenKuroCollectionIntent(),
            phrases: [
                "Open collection in \(.applicationName)",
                "Show my list in \(.applicationName)",
            ],
            shortTitle: "Open Collection",
            systemImageName: "books.vertical"
        )
        AppShortcut(
            intent: OpenKuroDiscoverIntent(),
            phrases: [
                "Open discover in \(.applicationName)",
            ],
            shortTitle: "Open Discover",
            systemImageName: "sparkles"
        )
    }
}
