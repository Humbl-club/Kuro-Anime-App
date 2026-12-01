import Foundation

/// Preserved pure signal-banner rule tested by `TasteDeckBannerTests`.
@MainActor
enum TasteDeckModel {
    static func signalBanner(needsAttention: Bool, pending: [TasteStore.PendingSignal]) -> String? {
        guard needsAttention else { return nil }
        let retrying = pending.contains { $0.failures >= TasteStore.attentionAfterFailures }
        return retrying ? "Signal didn't save — will retry" : "Signal didn't save"
    }
}
