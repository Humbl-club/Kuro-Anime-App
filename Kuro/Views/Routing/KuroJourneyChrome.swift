import SwiftUI
import UIKit

// MARK: - Journey chrome + shrinking header (navigation contract N1–N3, H1–H4)
//
// Every journey page draws its controls with ONE modifier:
//
//     @State private var collapse: CGFloat = 0
//     ScrollView { hero; sections }
//         .kuroCollapseTracking($collapse, distance: heroHeight - 44)   // H1/H3: offset -> 0...1
//         .kuroJourneyChrome(title: anime.displayTitle, collapseProgress: collapse, material: material)
//
// - Back chevron (only when pushed, `JourneyContext.isPushed`) top-left, ✕ top-right, 44 pt each,
//   "Back"/"Zurück" and "Close"/"Schließen" for VoiceOver (N1, N3).
// - Over the artwork they are the round material keys (`ArtworkMaterial.base`, white glyph, ≥ 7:1;
//   neutral paper key with an ink glyph without a material); in the compact bar plain ink glyphs.
//   ONE glyph colour at a time, switched at one threshold (`KuroCollapse.handover`, half way): two
//   glyph colours never cross-fade over a fading backdrop (they would blend into it, H2).
// - The compact bar (paper `kuroPaper`, hairline `kuroLine`) fades in with the progress and is solid
//   by the handover (H1), so the ink glyph and the one-line title (shown from the handover) always
//   sit on solid paper; the controls never scroll away (H2). Reduce Motion: the bar snaps at half way
//   with a short cross-fade (H3).
// - The system bar and back button are hidden and edge swipe-back is restored (N2).
// - A page with no artwork passes `collapseProgress: 1` (the compact bar from the start).
// Outside a journey (a legacy sheet) the chrome shows ✕ only and ✕ dismisses the sheet.

/// The shrinking header's pure rules.
enum KuroCollapse {
    /// Scroll offset -> progress 0...1: 0 until `start`, 1 after `start + distance`.
    nonisolated static func progress(offset: CGFloat, start: CGFloat = 0, distance: CGFloat) -> CGFloat {
        guard distance > 0 else { return offset > start ? 1 : 0 }
        return min(1, max(0, (offset - start) / distance))
    }

    /// The progress the chrome draws: the raw progress, or (Reduce Motion) 0 or 1, switched half way.
    nonisolated static func displayProgress(_ raw: CGFloat, reduceMotion: Bool) -> CGFloat {
        guard reduceMotion else { return min(1, max(0, raw)) }
        return raw >= 0.5 ? 1 : 0
    }

    /// Where the controls hand over from the round keys over the artwork to plain ink glyphs on the bar.
    nonisolated static let handover: CGFloat = 0.5

    /// The controls still sit over the artwork (round key, its own glyph colour).
    nonisolated static func controlsOnArt(_ progress: CGFloat) -> Bool {
        progress < handover
    }

    /// The round key's opacity: whole until the handover, then gone (never a half-transparent disc
    /// under a glyph).
    nonisolated static func keyOpacity(_ progress: CGFloat) -> CGFloat {
        controlsOnArt(progress) ? 1 : 0
    }

    /// The compact bar's opacity: solid by the handover.
    nonisolated static func barOpacity(_ progress: CGFloat) -> CGFloat {
        min(1, max(0, progress / handover))
    }

    /// The compact bar's title: shown from the handover (on solid paper), never faint over artwork.
    nonisolated static func titleOpacity(_ progress: CGFloat) -> CGFloat {
        controlsOnArt(progress) ? 0 : 1
    }
}

extension View {
    /// Tracks a scroll view's vertical offset as collapse progress (`KuroCollapse.progress`).
    func kuroCollapseTracking(_ progress: Binding<CGFloat>, start: CGFloat = 0, distance: CGFloat) -> some View {
        onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top
        } action: { _, offset in
            let next = KuroCollapse.progress(offset: offset, start: start, distance: distance)
            if abs(next - progress.wrappedValue) > 0.001 { progress.wrappedValue = next }
        }
    }

    /// Leaf-isolated collapse tracking into `@Observable DetailCollapseState` so 120 Hz vertical
    /// scroll updates never invalidate the parent scroll content view body.
    func kuroCollapseTracking(_ collapse: DetailCollapseState, start: CGFloat = 0, distance: CGFloat) -> some View {
        onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top
        } action: { _, offset in
            let next = KuroCollapse.progress(offset: offset, start: start, distance: distance)
            if abs(next - collapse.progress) > 0.001 { collapse.progress = next }
        }
    }

    /// The journey page chrome (back chevron when pushed, ✕, shrinking compact bar). See the file header.
    /// - Parameters:
    ///   - title: the page's one-line title for the compact bar.
    ///   - collapseProgress: 0 = the hero is showing (round keys over artwork), 1 = compact bar.
    ///   - material: the artwork material the round keys use (nil: the neutral paper key).
    func kuroJourneyChrome(title: String, collapseProgress: CGFloat = 1, material: ArtworkMaterial? = nil) -> some View {
        modifier(KuroJourneyChromeModifier(title: title, progress: collapseProgress, material: material))
    }

    /// Leaf-isolated journey chrome reading `@Observable DetailCollapseState` only inside the overlay bar.
    func kuroJourneyChrome(title: String, collapse: DetailCollapseState, material: ArtworkMaterial? = nil) -> some View {
        modifier(KuroObservableJourneyChromeModifier(title: title, collapse: collapse, material: material))
    }
}

private struct KuroJourneyChromeModifier: ViewModifier {
    let title: String
    let progress: CGFloat
    let material: ArtworkMaterial?

    func body(content: Content) -> some View {
        content
            .toolbar(.hidden, for: .navigationBar)
            .navigationBarBackButtonHidden(true)
            .background(KuroInteractivePopEnabler())
            .overlay(alignment: .top) {
                KuroJourneyChrome(title: title, progress: progress, material: material)
            }
            .kuroJourneyEscape()
    }
}

private struct KuroObservableJourneyChromeModifier: ViewModifier {
    let title: String
    let collapse: DetailCollapseState
    let material: ArtworkMaterial?

    func body(content: Content) -> some View {
        content
            .toolbar(.hidden, for: .navigationBar)
            .navigationBarBackButtonHidden(true)
            .background(KuroInteractivePopEnabler())
            .overlay(alignment: .top) {
                KuroJourneyChromeObserver(title: title, collapse: collapse, material: material)
            }
            .kuroJourneyEscape()
    }
}

private struct KuroJourneyChromeObserver: View {
    let title: String
    let collapse: DetailCollapseState
    let material: ArtworkMaterial?

    var body: some View {
        KuroJourneyChrome(title: title, progress: collapse.progress, material: material)
    }
}

extension View {
    /// The VoiceOver escape gesture (two-finger Z) on a journey page whose system bar is hidden: Back on
    /// a pushed page (N1), ✕ on the journey's first page (N3); outside a journey it dismisses the sheet.
    func kuroJourneyEscape() -> some View {
        modifier(KuroJourneyEscapeModifier())
    }
}

private struct KuroJourneyEscapeModifier: ViewModifier {
    @Environment(\.kuroJourney) private var journey
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.accessibilityAction(.escape) {
            if let journey {
                if journey.isPushed { journey.pop() } else { journey.closeOrDismiss { dismiss() } }
            } else {
                dismiss()
            }
        }
    }
}

/// The chrome bar itself (also usable directly by a page that lays out its own overlay).
struct KuroJourneyChrome: View {
    let title: String
    let progress: CGFloat
    var material: ArtworkMaterial? = nil

    @Environment(\.kuroJourney) private var journey
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let barHeight: CGFloat = 52

    var body: some View {
        let shown = KuroCollapse.displayProgress(progress, reduceMotion: reduceMotion)
        let onArt = KuroCollapse.controlsOnArt(shown)
        HStack(spacing: 8) {
            if journey?.isPushed == true {
                KuroJourneyChromeKey(kind: .back, progress: shown, material: material) { journey?.pop() }
            }
            Text(title)
                .font(.kuroMeta(weight: .medium))
                .foregroundStyle(Color.kuroInk)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: journey?.isPushed == true ? .leading : .center)
                .padding(.leading, journey?.isPushed == true ? 0 : 52)
                .opacity(KuroCollapse.titleOpacity(shown))
                .accessibilityAddTraits(.isHeader)
                .accessibilityHidden(onArt)
            KuroJourneyChromeKey(kind: .close, progress: shown, material: material) {
                if let journey { journey.closeOrDismiss { dismiss() } } else { dismiss() }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.barHeight)
        .background(alignment: .bottom) {
            Color.kuroPaper
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Color.kuroLine).frame(height: 0.5)
                }
                .ignoresSafeArea(edges: .top)
                .opacity(KuroCollapse.barOpacity(shown))
                .allowsHitTesting(false)
        }
        // Back (or the title once shown) first after a push or pop, before the page's content.
        .accessibilityElement(children: .contain)
        .accessibilitySortPriority(1)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : nil, value: shown)
        .kuroAnimation(KuroMotion.settle, value: onArt)
    }
}

/// One chrome control: the round material key over artwork cross-fading to a plain ink glyph.
struct KuroJourneyChromeKey: View {
    enum Kind {
        case back, close

        var symbol: String { self == .back ? "chevron.left" : "xmark" }
        var label: String {
            self == .back ? KuroLocale.text("Back", "Zurück") : KuroLocale.text("Close", "Schließen")
        }
    }

    let kind: Kind
    let progress: CGFloat
    var material: ArtworkMaterial? = nil
    let action: () -> Void

    @Environment(\.kuroJourney) private var journey

    private var isCancelShortcut: Bool {
        switch kind {
        case .back:
            return journey?.isPushed == true
        case .close:
            return journey?.isPushed != true
        }
    }

    /// The glyph colour: white on a material key, ink on the neutral key and on the bar (one at a time).
    nonisolated static func glyphIsWhite(progress: CGFloat, hasMaterial: Bool) -> Bool {
        hasMaterial && KuroCollapse.controlsOnArt(progress)
    }

    var body: some View {
        let white = Self.glyphIsWhite(progress: progress, hasMaterial: material != nil)
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(material?.base.color ?? Color(hex: "EDEEEC"))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0x45 / 255.0), lineWidth: 1))
                    .frame(width: 44, height: 44)
                    .opacity(KuroCollapse.keyOpacity(progress))
                Image(systemName: kind.symbol)
                    .font(.kuroCustom(15, weight: .medium, relativeTo: .body, maxSize: 20))
                    .foregroundStyle(white ? Color.white : Color.kuroInk)
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(KuroPressStyle())
        .modifier(OptionalCancelShortcutModifier(enabled: isCancelShortcut))
        .accessibilityLabel(kind.label)
        // Stable handles for the navigation UI tests (KuroUITests/NavigationContractUITests).
        .accessibilityIdentifier(kind == .back ? "journey.back" : "journey.close")
    }
}

private struct OptionalCancelShortcutModifier: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.keyboardShortcut(.cancelAction)
        } else {
            content
        }
    }
}

// MARK: - Edge swipe-back (N2)

/// Keeps the interactive pop gesture working on pages that hide the system navigation bar or its back
/// button (UIKit disables it then). Installed by `JourneyHost` and `.kuroJourneyChrome`; public UIKit
/// only: the stack's `interactivePopGestureRecognizer` gets a delegate that allows the gesture whenever
/// there is a page to pop to and no transition is running.
struct KuroInteractivePopEnabler: UIViewControllerRepresentable {
    var onResolve: ((UINavigationController) -> Void)? = nil

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.onResolve = onResolve
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onResolve = onResolve
        controller.install()
    }

    final class Controller: UIViewController {
        var onResolve: ((UINavigationController) -> Void)?

        override func loadView() {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            self.view = view
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            install()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            install()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            install()
        }

        func install() {
            guard let navigationController else { return }
            KuroPopGestureDelegate.install(on: navigationController)
            onResolve?(navigationController)
        }
    }
}

/// The pop gesture's delegate (one per navigation controller, held by it).
final class KuroPopGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    private weak var navigationController: UINavigationController?
    private weak var rootEdgeDismissGesture: UIPanGestureRecognizer?
    private weak var activeDismissView: UIView?
    private weak var activeDimmingView: UIView?
    private var initialDimmingAlpha: CGFloat = 1
    private var rootDismissStartX: CGFloat = 0
    private static var key: UInt8 = 0
    nonisolated static let rootDismissEdgeWidth: CGFloat = 36

    private init(_ navigationController: UINavigationController) {
        self.navigationController = navigationController
    }

    static func install(on navigationController: UINavigationController) {
        let delegate: KuroPopGestureDelegate
        if let existing = objc_getAssociatedObject(navigationController, &key) as? KuroPopGestureDelegate {
            delegate = existing
        } else {
            delegate = KuroPopGestureDelegate(navigationController)
            objc_setAssociatedObject(navigationController, &key, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        if let gesture = navigationController.interactivePopGestureRecognizer {
            if gesture.delegate !== delegate { gesture.delegate = delegate }
            gesture.isEnabled = true
        }
        if delegate.rootEdgeDismissGesture == nil, let navView = navigationController.view {
            let dismissPan = UIPanGestureRecognizer(target: delegate, action: #selector(handleRootEdgeDismiss(_:)))
            dismissPan.cancelsTouchesInView = true
            dismissPan.delaysTouchesBegan = false
            dismissPan.delaysTouchesEnded = false
            dismissPan.maximumNumberOfTouches = 1
            dismissPan.delegate = delegate
            navView.addGestureRecognizer(dismissPan)
            delegate.rootEdgeDismissGesture = dismissPan
        }
    }

    /// The pure rule: a page to pop to and no transition running.
    nonisolated static func allowsPop(stackCount: Int, isTransitioning: Bool) -> Bool {
        stackCount > 1 && !isTransitioning
    }

    /// Left-to-right side swipe on a journey's root page dismisses back to the originating page
    /// (works along the full left side on both phone sheets and centered iPad modal sheets).
    nonisolated static func allowsRootEdgeDismiss(
        stackCount: Int,
        isTransitioning: Bool,
        hasPresentedSheet: Bool,
        isModalInPresentation: Bool
    ) -> Bool {
        stackCount == 1 && !isTransitioning && !hasPresentedSheet && !isModalInPresentation
    }

    nonisolated static func isRootLeftEdgeStart(localX: CGFloat, edgeWidth: CGFloat = rootDismissEdgeWidth) -> Bool {
        localX >= 0 && localX <= edgeWidth
    }

    nonisolated static func shouldCommitRootEdgeDismiss(translationX: CGFloat, velocityX: CGFloat) -> Bool {
        translationX >= 68 || (translationX >= 28 && velocityX >= 360)
    }

    nonisolated static func rootEdgeDismissDuration(remainingDistance: CGFloat, velocityX: CGFloat) -> TimeInterval {
        let distance = max(0, remainingDistance)
        guard distance > 0 else { return 0.14 }
        let speed = max(900, velocityX)
        return min(0.26, max(0.14, TimeInterval(distance / speed)))
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let navigationController else { return false }
        if gestureRecognizer === rootEdgeDismissGesture,
           let pan = gestureRecognizer as? UIPanGestureRecognizer,
           let navView = navigationController.view {
            let modalBlocked = navigationController.isModalInPresentation
                || (navigationController.topViewController?.isModalInPresentation ?? false)
            guard Self.allowsRootEdgeDismiss(
                stackCount: navigationController.viewControllers.count,
                isTransitioning: navigationController.transitionCoordinator != nil,
                hasPresentedSheet: navigationController.presentedViewController != nil,
                isModalInPresentation: modalBlocked
            ) else {
                return false
            }
            let startX = pan.location(in: navView).x
            guard Self.isRootLeftEdgeStart(localX: startX) else { return false }
            let translation = pan.translation(in: navView)
            let velocity = pan.velocity(in: navView)
            let movingRight = velocity.x > 0 || translation.x > 0
            return movingRight && abs(velocity.x) > abs(velocity.y) * 1.15
        }
        return Self.allowsPop(stackCount: navigationController.viewControllers.count,
                              isTransitioning: navigationController.transitionCoordinator != nil)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === rootEdgeDismissGesture {
            return false
        }
        return false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === rootEdgeDismissGesture
            || gestureRecognizer === navigationController?.interactivePopGestureRecognizer
    }

    @objc private func handleRootEdgeDismiss(_ pan: UIPanGestureRecognizer) {
        guard let navigationController, let navView = navigationController.view else { return }

        if pan.state == .began {
            let candidate = navigationController.presentationController?.presentedView
            let targetView: UIView
            if let candidate, !(candidate is UIWindow), candidate.superview != nil {
                targetView = candidate
            } else {
                targetView = navView
            }
            activeDismissView = targetView
            activeDimmingView = targetView.superview?.subviews.first { sibling in
                sibling !== targetView
                    && sibling.alpha > 0.01
                    && abs(sibling.frame.width - (sibling.superview?.bounds.width ?? 0)) <= 2
                    && abs(sibling.frame.height - (sibling.superview?.bounds.height ?? 0)) <= 2
            }
            initialDimmingAlpha = activeDimmingView?.alpha ?? 1
            let initialRef = targetView.superview ?? targetView.window ?? navView
            rootDismissStartX = pan.translation(in: initialRef).x
        }

        let targetView = activeDismissView ?? navView
        let referenceView = targetView.superview ?? targetView.window ?? navView
        let dx = max(0, pan.translation(in: referenceView).x - rootDismissStartX)
        let vx = pan.velocity(in: referenceView).x
        let width = max(1, targetView.bounds.width)
        let progress = min(1, dx / width)

        switch pan.state {
        case .began, .changed:
            targetView.transform = CGAffineTransform(translationX: dx, y: 0)
            activeDimmingView?.alpha = initialDimmingAlpha * (1 - progress)
        case .ended:
            let dimming = activeDimmingView
            let savedAlpha = initialDimmingAlpha
            activeDismissView = nil
            activeDimmingView = nil
            rootDismissStartX = 0
            if Self.shouldCommitRootEdgeDismiss(translationX: dx, velocityX: vx) {
                let remaining = max(1, width - dx)
                let duration = Self.rootEdgeDismissDuration(remainingDistance: remaining, velocityX: vx)
                let initialVel: CGFloat = min(6, max(0, vx / remaining))
                UIView.animate(
                    withDuration: duration,
                    delay: 0,
                    usingSpringWithDamping: 1.0,
                    initialSpringVelocity: initialVel,
                    options: [.allowUserInteraction]
                ) {
                    targetView.transform = CGAffineTransform(translationX: width, y: 0)
                    dimming?.alpha = 0
                } completion: { _ in
                    targetView.alpha = 0
                    navigationController.dismiss(animated: false) {
                        targetView.alpha = 1
                        targetView.transform = .identity
                        dimming?.alpha = savedAlpha
                    }
                    if navigationController.presentingViewController == nil {
                        targetView.alpha = 1
                        targetView.transform = .identity
                        dimming?.alpha = savedAlpha
                    }
                }
            } else {
                let initialVel: CGFloat = dx > 1 ? min(3, max(0, -vx / dx)) : 0
                UIView.animate(
                    withDuration: 0.28,
                    delay: 0,
                    usingSpringWithDamping: 0.90,
                    initialSpringVelocity: initialVel
                ) {
                    targetView.transform = .identity
                    dimming?.alpha = savedAlpha
                }
            }
        case .cancelled, .failed:
            let dimming = activeDimmingView
            let savedAlpha = initialDimmingAlpha
            activeDismissView = nil
            activeDimmingView = nil
            rootDismissStartX = 0
            UIView.animate(withDuration: 0.20) {
                targetView.transform = .identity
                dimming?.alpha = savedAlpha
            }
        default:
            break
        }
    }
}
