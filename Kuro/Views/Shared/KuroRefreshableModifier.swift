import KuroCore
import SwiftUI

private struct KuroRefreshableModifier: ViewModifier {
    let surface: KuroSurfaceID
    let isJourneyRootSafe: Bool
    let action: @MainActor () async -> Bool

    @Environment(SurfaceFreshnessLedger.self) private var ledger: SurfaceFreshnessLedger?
    @Environment(\.kuroJourney) private var journey
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.kuroLowPowerMode) private var rootLowPower

    @State private var showUpToDateWhisper = false
    @State private var whisperDismissTask: Task<Void, Never>? = nil

    private var german: Bool { KuroLocale.isGerman }

    private var refreshAllowed: Bool {
        guard isJourneyRootSafe else { return true }
        return JourneyContext.allowsPullToRefresh(inJourney: journey != nil, isPushed: journey?.isPushed ?? false)
    }

    private var playsMotion: Bool {
        KuroMotion.playsMotion(
            reduceMotion: reduceMotion,
            lowPower: rootLowPower ?? ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }

    func body(content: Content) -> some View {
        Group {
            if refreshAllowed {
                content.refreshable {
                    await handleRefresh()
                }
            } else {
                content
            }
        }
        .overlay(alignment: .top) {
            if showUpToDateWhisper {
                Text(german ? "Aktuell" : "Up to date")
                    .font(.kuroCaption(weight: .medium))
                    .tracking(0.8)
                    .foregroundStyle(Color.kuroInk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.kuroPaper.opacity(0.95))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.kuroLine, lineWidth: 0.75)
                    )
                    .padding(.top, 10)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityLabel(german ? "Aktuell" : "Up to date")
            }
        }
        .onDisappear {
            whisperDismissTask?.cancel()
            whisperDismissTask = nil
        }
    }

    @MainActor
    private func handleRefresh() async {
        if let ledger, !ledger.canManualRefresh(surface) {
            try? await Task.sleep(nanoseconds: 220_000_000)
            KuroAccessibility.selectionHaptic()
            showWhisper()
            return
        }
        let succeeded = await action()
        if succeeded {
            ledger?.markLoaded(surface)
        }
    }

    @MainActor
    private func showWhisper() {
        whisperDismissTask?.cancel()
        if playsMotion {
            withAnimation(KuroMotion.settle) { showUpToDateWhisper = true }
        } else {
            showUpToDateWhisper = true
        }
        whisperDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            if playsMotion {
                withAnimation(KuroMotion.settle) { showUpToDateWhisper = false }
            } else {
                showUpToDateWhisper = false
            }
        }
    }
}

extension View {
    /// Pull-to-refresh wrapper backed by `SurfaceFreshnessLedger` cooldowns.
    /// Within the manual cooldown window it performs a quiet 220 ms settle beat + haptic + "Up to date" whisper without hitting the network.
    func kuroRefreshable(
        surface: KuroSurfaceID,
        journeyRootSafe: Bool = false,
        action: @escaping @MainActor () async -> Bool
    ) -> some View {
        modifier(KuroRefreshableModifier(surface: surface, isJourneyRootSafe: journeyRootSafe, action: action))
    }
}
