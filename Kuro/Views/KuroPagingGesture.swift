import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

// MARK: - Paging swipe exclusions & root directional pan recognizer
// We want "swipe anywhere" paging on whitespace, while vertical ScrollViews own every vertical drag
// at a locked 120 Hz (the root UIPanGestureRecognizer fails immediately in `gestureRecognizerShouldBegin`
// on vertical movement, zero SwiftUI DragGesture evaluation per frame) and horizontal carousels /
// swipeable card stacks own horizontal gestures cleanly across their full bounds.

struct KuroSwipeExclusionZone: ViewModifier {
    @State private var zoneID = UUID()

    func body(content: Content) -> some View {
        content
            .background(
                KuroExclusionAnchorView(zoneID: zoneID)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            )
            .onDisappear {
                KuroGestureCoordinator.shared.unregisterExclusionZone(id: zoneID)
            }
    }
}

#if canImport(UIKit)
/// Pure directional helpers for `KuroRootPagerPanOverlay` (unit-tested in KuroTests).
nonisolated enum KuroRootPanPolicy {
    /// Side-gutter width where horizontal swipes always switch sections cleanly, even over
    /// swipeable cards or horizontal carousels.
    static let sideEdgeGutterWidth: CGFloat = 32
    /// Inner edge band reserved for `UIScreenEdgePanGestureRecognizer` so `panRecognizer`
    /// defers immediately without racing the screen-edge recognizers.
    static let systemEdgeZoneWidth: CGFloat = 16

    static func shouldBeginHorizontalPan(translation: CGPoint, velocity: CGPoint) -> Bool {
        let vx = abs(velocity.x)
        let vy = abs(velocity.y)
        let dx = abs(translation.x)
        let dy = abs(translation.height)
        if vx + vy > 0 {
            return vx > vy * 1.15 && (dx >= dy || vx > 40)
        }
        return dx > max(2, dy * 1.15)
    }

    static func isSideEdgeSwipe(
        localX: CGFloat,
        boundsWidth: CGFloat,
        translationX: CGFloat,
        velocityX: CGFloat,
        edgeWidth: CGFloat = sideEdgeGutterWidth
    ) -> Bool {
        guard boundsWidth > edgeWidth * 2 else { return false }
        let movingRight = translationX > 0 || (translationX == 0 && velocityX > 0)
        let movingLeft = translationX < 0 || (translationX == 0 && velocityX < 0)
        if localX <= edgeWidth && movingRight { return true }
        if localX >= boundsWidth - edgeWidth && movingLeft { return true }
        return false
    }

    static func shouldDeferToScreenEdge(
        localX: CGFloat,
        boundsWidth: CGFloat,
        translationX: CGFloat,
        velocityX: CGFloat,
        edgeWidth: CGFloat = systemEdgeZoneWidth
    ) -> Bool {
        isSideEdgeSwipe(
            localX: localX,
            boundsWidth: boundsWidth,
            translationX: translationX,
            velocityX: velocityX,
            edgeWidth: edgeWidth
        )
    }

    static func normalizedReleaseVelocity(velocityX: CGFloat, remainingDistance: CGFloat) -> CGFloat {
        guard abs(remainingDistance) >= 1 else { return 0 }
        let raw = velocityX / remainingDistance
        guard raw > 0 else { return 0 }
        return min(6.0, raw)
    }

    static func sideEdgeStep(isLeftEdge: Bool) -> Int {
        isLeftEdge ? -1 : 1
    }

    static func effectiveHorizontalTranslation(dx: CGFloat, vx: CGFloat) -> CGFloat {
        let velocityContribution = vx * 0.14
        if (dx >= 0 && velocityContribution >= 0) || (dx <= 0 && velocityContribution <= 0) {
            return dx + velocityContribution
        }
        return abs(velocityContribution) > abs(dx) ? velocityContribution : dx
    }
}

private extension CGPoint {
    var height: CGFloat { y }
}

/// Attaches a single UIKit `UIPanGestureRecognizer` to the enclosing hosting view covering the root
/// pager. Vertical drags fail synchronously inside `gestureRecognizerShouldBegin` without touching
/// exclusion closures or SwiftUI state, eliminating 120 Hz vertical-scroll choppiness.
struct KuroRootPagerPanOverlay: UIViewControllerRepresentable {
    var isEnabled: Bool
    var swipeThreshold: CGFloat = 40
    var onSuppressTaps: () -> Void
    var onSwipeEnded: (_ fastFlick: Bool) -> Void
    var onCommitDirection: (_ step: Int, _ velocityX: CGFloat) -> Void
    var onDragChanged: (_ translationX: CGFloat) -> Void = { _ in }
    var onDragCancelled: (_ velocityX: CGFloat) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> HostController {
        let controller = HostController()
        controller.coordinator = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: HostController, context: Context) {
        context.coordinator.parent = self
        uiViewController.coordinator = context.coordinator
        uiViewController.attachIfNeeded()
        context.coordinator.setEnabled(isEnabled)
    }

    static func dismantleUIViewController(_ uiViewController: HostController, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class HostController: UIViewController {
        weak var coordinator: Coordinator?

        override func loadView() {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            self.view = view
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            attachIfNeeded()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attachIfNeeded()
        }

        func attachIfNeeded() {
            guard let coordinator else { return }
            let targetHost = parent?.view ?? nearestHostingView(from: view)
            guard let targetHost else { return }
            coordinator.attach(to: targetHost, boundsView: view, hostController: parent)
        }

        private func nearestHostingView(from leaf: UIView) -> UIView? {
            var current: UIView? = leaf.superview
            var candidate: UIView?
            while let view = current {
                if view is UIWindow { break }
                candidate = view
                if String(describing: type(of: view)).contains("UIHosting") {
                    return view
                }
                current = view.superview
            }
            return candidate
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: KuroRootPagerPanOverlay
        weak var attachedView: UIView?
        weak var boundsView: UIView?
        weak var hostController: UIViewController?
        var panRecognizer: UIPanGestureRecognizer?
        var leftEdgeRecognizer: UIScreenEdgePanGestureRecognizer?
        var rightEdgeRecognizer: UIScreenEdgePanGestureRecognizer?
        private var didSuppressThisGesture = false
        private var isTrackingHorizontalDrag = false
        private var activeGestureIsSideEdge = false
        private weak var activeRecognizer: UIGestureRecognizer?
        private var dragStartOffsetX: CGFloat = 0

        init(parent: KuroRootPagerPanOverlay) {
            self.parent = parent
        }

        func setEnabled(_ enabled: Bool) {
            panRecognizer?.isEnabled = enabled
            leftEdgeRecognizer?.isEnabled = enabled
            rightEdgeRecognizer?.isEnabled = enabled
        }

        private func isEdgeRecognizer(_ recognizer: UIGestureRecognizer) -> Bool {
            recognizer === leftEdgeRecognizer || recognizer === rightEdgeRecognizer
        }

        func attach(to targetView: UIView, boundsView: UIView, hostController: UIViewController?) {
            self.boundsView = boundsView
            self.hostController = hostController
            if attachedView === targetView,
               panRecognizer != nil,
               leftEdgeRecognizer != nil,
               rightEdgeRecognizer != nil {
                return
            }
            detach()

            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.cancelsTouchesInView = false
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            pan.isEnabled = parent.isEnabled
            targetView.addGestureRecognizer(pan)
            panRecognizer = pan

            let leftEdge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            leftEdge.edges = .left
            leftEdge.cancelsTouchesInView = true
            leftEdge.delaysTouchesBegan = false
            leftEdge.delaysTouchesEnded = false
            leftEdge.maximumNumberOfTouches = 1
            leftEdge.delegate = self
            leftEdge.isEnabled = parent.isEnabled
            targetView.addGestureRecognizer(leftEdge)
            leftEdgeRecognizer = leftEdge

            let rightEdge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            rightEdge.edges = .right
            rightEdge.cancelsTouchesInView = true
            rightEdge.delaysTouchesBegan = false
            rightEdge.delaysTouchesEnded = false
            rightEdge.maximumNumberOfTouches = 1
            rightEdge.delegate = self
            rightEdge.isEnabled = parent.isEnabled
            targetView.addGestureRecognizer(rightEdge)
            rightEdgeRecognizer = rightEdge

            attachedView = targetView
        }

        func detach() {
            if let attachedView {
                if let panRecognizer { attachedView.removeGestureRecognizer(panRecognizer) }
                if let leftEdgeRecognizer { attachedView.removeGestureRecognizer(leftEdgeRecognizer) }
                if let rightEdgeRecognizer { attachedView.removeGestureRecognizer(rightEdgeRecognizer) }
            }
            panRecognizer = nil
            leftEdgeRecognizer = nil
            rightEdgeRecognizer = nil
            attachedView = nil
            activeRecognizer = nil
            dragStartOffsetX = 0
        }

        private func hasHorizontalScrollAncestor(startingAt hitView: UIView?, boundBy rootView: UIView) -> Bool {
            var cursor = hitView
            while let view = cursor, view !== rootView {
                if let scroll = view as? UIScrollView,
                   scroll.isScrollEnabled,
                   scroll.contentSize.width > scroll.bounds.width + 2 {
                    return true
                }
                cursor = view.superview
            }
            return false
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard parent.isEnabled,
                  activeRecognizer == nil || activeRecognizer === gestureRecognizer,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let hostView = attachedView,
                  hostController?.presentedViewController == nil else {
                return false
            }

            let translation = pan.translation(in: hostView)
            let velocity = pan.velocity(in: hostView)
            // Vertical scroll check FIRST (O(1) math, zero UIView.convert or hitTest calls).
            guard KuroRootPanPolicy.shouldBeginHorizontalPan(translation: translation, velocity: velocity) else {
                return false
            }

            let globalPoint = pan.location(in: nil)
            if let boundsView, boundsView.window != nil {
                let globalBounds = boundsView.convert(boundsView.bounds, to: nil)
                if !globalBounds.isEmpty && !globalBounds.contains(globalPoint) {
                    return false
                }
            }

            let localPoint = pan.location(in: hostView)
            if gestureRecognizer === panRecognizer,
               KuroRootPanPolicy.shouldDeferToScreenEdge(
                   localX: localPoint.x,
                   boundsWidth: hostView.bounds.width,
                   translationX: translation.x,
                   velocityX: velocity.x
               ) {
                return false
            }

            let sideEdge = isEdgeRecognizer(gestureRecognizer) || KuroRootPanPolicy.isSideEdgeSwipe(
                localX: localPoint.x,
                boundsWidth: hostView.bounds.width,
                translationX: translation.x,
                velocityX: velocity.x
            )

            if !sideEdge {
                if hasHorizontalScrollAncestor(startingAt: hostView.hitTest(localPoint, with: nil), boundBy: hostView) {
                    return false
                }
                if KuroGestureCoordinator.shared.isHorizontalRailDragging
                    || KuroGestureCoordinator.shared.recentlyDraggedRail(withinMs: KuroGesturePolicy.postSwipeTapCooldownMs)
                    || KuroGestureCoordinator.shared.isTouchInExclusionZone(globalPoint) {
                    return false
                }
            }

            activeGestureIsSideEdge = sideEdge
            didSuppressThisGesture = false
            isTrackingHorizontalDrag = false
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if isEdgeRecognizer(gestureRecognizer) || isEdgeRecognizer(otherGestureRecognizer) {
                return false
            }
            // Allow UIKit controls/scroll views to coexist cleanly while vertical drags were already
            // filtered out in `gestureRecognizerShouldBegin`.
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            isEdgeRecognizer(gestureRecognizer) && otherGestureRecognizer !== panRecognizer
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let hostView = attachedView,
                  activeRecognizer == nil || activeRecognizer === pan else { return }
            let translation = pan.translation(in: hostView)
            let velocity = pan.velocity(in: hostView)
            let isEdge = isEdgeRecognizer(pan) || activeGestureIsSideEdge

            switch pan.state {
            case .began, .changed:
                let dx = abs(translation.x)
                let dy = abs(translation.y)
                if !isTrackingHorizontalDrag {
                    let minDx: CGFloat = isEdge ? 4 : 8
                    let ratio: CGFloat = isEdge ? 1.0 : 1.1
                    guard dx > minDx, dx > dy * ratio else { return }
                    guard isEdge || !KuroGestureCoordinator.shared.isHorizontalRailDragging else { return }
                    isTrackingHorizontalDrag = true
                    activeRecognizer = pan
                    dragStartOffsetX = translation.x
                }
                parent.onDragChanged(translation.x - dragStartOffsetX)
                let predictedDx = abs(KuroRootPanPolicy.effectiveHorizontalTranslation(dx: translation.x, vx: velocity.x))
                if !didSuppressThisGesture && (predictedDx > (isEdge ? 6 : 18) || abs(velocity.x) > 180 || dx > (isEdge ? 8 : 20)) {
                    didSuppressThisGesture = true
                    parent.onSuppressTaps()
                }
            case .ended, .cancelled, .failed:
                let dx = translation.x
                let dy = translation.y
                let effectiveDx = KuroRootPanPolicy.effectiveHorizontalTranslation(dx: dx, vx: velocity.x)
                let fastFlick = abs(velocity.x) > 700
                let wasTracking = isTrackingHorizontalDrag
                defer {
                    didSuppressThisGesture = false
                    isTrackingHorizontalDrag = false
                    activeGestureIsSideEdge = false
                    activeRecognizer = nil
                    dragStartOffsetX = 0
                }
                guard pan.state == .ended else {
                    if wasTracking { parent.onDragCancelled(velocity.x) }
                    if didSuppressThisGesture { parent.onSwipeEnded(false) }
                    return
                }
                let railBlocking = !isEdge && (
                    KuroGestureCoordinator.shared.isHorizontalRailDragging
                    || KuroGestureCoordinator.shared.recentlyDraggedRail(withinMs: KuroGesturePolicy.postSwipeTapCooldownMs)
                )
                let meetsThreshold = abs(effectiveDx) >= parent.swipeThreshold || (isEdge && abs(dx) >= 32)
                if (abs(dx) > abs(dy) * 0.85 || abs(velocity.x) > abs(velocity.y) * 1.1),
                   meetsThreshold,
                   !railBlocking {
                    let step: Int = {
                        if pan === leftEdgeRecognizer { return KuroRootPanPolicy.sideEdgeStep(isLeftEdge: true) }
                        if pan === rightEdgeRecognizer { return KuroRootPanPolicy.sideEdgeStep(isLeftEdge: false) }
                        return effectiveDx < 0 ? 1 : -1
                    }()
                    parent.onCommitDirection(step, velocity.x)
                    parent.onSwipeEnded(fastFlick)
                } else {
                    if wasTracking { parent.onDragCancelled(velocity.x) }
                    if didSuppressThisGesture { parent.onSwipeEnded(false) }
                }
            default:
                break
            }
        }
    }
}
#else
nonisolated enum KuroRootPanPolicy {
    static let sideEdgeGutterWidth: CGFloat = 32
    static let systemEdgeZoneWidth: CGFloat = 16
    static func shouldBeginHorizontalPan(translation: CGPoint, velocity: CGPoint) -> Bool { false }
    static func isSideEdgeSwipe(localX: CGFloat, boundsWidth: CGFloat, translationX: CGFloat, velocityX: CGFloat, edgeWidth: CGFloat = sideEdgeGutterWidth) -> Bool { false }
    static func shouldDeferToScreenEdge(localX: CGFloat, boundsWidth: CGFloat, translationX: CGFloat, velocityX: CGFloat, edgeWidth: CGFloat = systemEdgeZoneWidth) -> Bool { false }
    static func normalizedReleaseVelocity(velocityX: CGFloat, remainingDistance: CGFloat) -> CGFloat { 0 }
    static func sideEdgeStep(isLeftEdge: Bool) -> Int { isLeftEdge ? -1 : 1 }
    static func effectiveHorizontalTranslation(dx: CGFloat, vx: CGFloat) -> CGFloat { dx }
}

struct KuroRootPagerPanOverlay: View {
    var isEnabled: Bool
    var swipeThreshold: CGFloat = 40
    var onSuppressTaps: () -> Void
    var onSwipeEnded: (_ fastFlick: Bool) -> Void
    var onCommitDirection: (_ step: Int, _ velocityX: CGFloat) -> Void
    var onDragChanged: (_ translationX: CGFloat) -> Void = { _ in }
    var onDragCancelled: (_ velocityX: CGFloat) -> Void = { _ in }
    var body: some View { Color.clear }
}
#endif

#if canImport(UIKit)
private struct KuroExclusionAnchorView: UIViewRepresentable {
    let zoneID: UUID

    final class AnchorUIView: UIView {
        var zoneID: UUID

        init(zoneID: UUID) {
            self.zoneID = zoneID
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            isOpaque = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let id = zoneID
            if window != nil {
                Task { @MainActor in
                    KuroGestureCoordinator.shared.registerExclusionZone(id: id) { [weak self] in
                        guard let self, self.window != nil, !self.isHidden, self.alpha > 0.01 else {
                            return nil
                        }
                        return self.convert(self.bounds, to: nil)
                    }
                }
            } else {
                Task { @MainActor in
                    KuroGestureCoordinator.shared.unregisterExclusionZone(id: id)
                }
            }
        }
    }

    func makeUIView(context: Context) -> AnchorUIView {
        let view = AnchorUIView(zoneID: zoneID)
        KuroGestureCoordinator.shared.registerExclusionZone(id: zoneID) { [weak view] in
            guard let view, view.window != nil, !view.isHidden, view.alpha > 0.01 else {
                return nil
            }
            return view.convert(view.bounds, to: nil)
        }
        return view
    }

    func updateUIView(_ uiView: AnchorUIView, context: Context) {
        if uiView.zoneID != zoneID {
            let oldID = uiView.zoneID
            uiView.zoneID = zoneID
            KuroGestureCoordinator.shared.unregisterExclusionZone(id: oldID)
            KuroGestureCoordinator.shared.registerExclusionZone(id: zoneID) { [weak uiView] in
                guard let uiView, uiView.window != nil, !uiView.isHidden, uiView.alpha > 0.01 else {
                    return nil
                }
                return uiView.convert(uiView.bounds, to: nil)
            }
        }
    }

    static func dismantleUIView(_ uiView: AnchorUIView, coordinator: ()) {
        KuroGestureCoordinator.shared.unregisterExclusionZone(id: uiView.zoneID)
    }
}
#else
private struct KuroExclusionAnchorView: View {
    let zoneID: UUID
    var body: some View { Color.clear }
}
#endif

extension View {
    /// Marks this view's frame as a "do not page-swipe" zone (used for horizontal carousels).
    func kuroSwipeExclusionZone() -> some View {
        modifier(KuroSwipeExclusionZone())
    }
}

// MARK: - Pager width

private struct KuroPagerWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// The root pager's measured width (set by `KuroMainView`; 0 outside it), in the pager's global
    /// coordinates. Layout sizing always uses container geometry (`onGeometryChange`,
    /// `containerRelativeFrame`, `GeometryReader`).
    var kuroPagerWidth: CGFloat {
        get { self[KuroPagerWidthKey.self] }
        set { self[KuroPagerWidthKey.self] = newValue }
    }
}
