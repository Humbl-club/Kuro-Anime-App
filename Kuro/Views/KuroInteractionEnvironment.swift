import SwiftUI

// Shared UI environment flags for gesture-driven interactions.

private struct KuroSuppressCardTapsKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct KuroPagerTapGateKey: EnvironmentKey {
    static let defaultValue: KuroPagerTapGate? = nil
}

extension EnvironmentValues {
    /// When true, card taps should be ignored to avoid accidental opens while paging/swiping.
    var kuroSuppressCardTaps: Bool {
        get { self[KuroSuppressCardTapsKey.self] }
        set { self[KuroSuppressCardTapsKey.self] = newValue }
    }

    /// Non-observable tap gate read at tap-fire time so paging suppresses stray taps with zero SwiftUI redraws.
    var kuroPagerTapGate: KuroPagerTapGate? {
        get { self[KuroPagerTapGateKey.self] }
        set { self[KuroPagerTapGateKey.self] = newValue }
    }
}

