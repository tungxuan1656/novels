import CoreGraphics
import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif

nonisolated enum VerticalPagerDirection: Equatable, Sendable {
    case prev
    case next
}

nonisolated struct VerticalScrollBoundary: Equatable, Sendable {
    let isAtTop: Bool
    let isAtBottom: Bool
    let isIdle: Bool
    let isZoomed: Bool

    static let middle = Self(isAtTop: false, isAtBottom: false, isIdle: true, isZoomed: false)

    static func from(
        offsetY: CGFloat,
        minY: CGFloat,
        maxY: CGFloat,
        isIdle: Bool,
        isZoomed: Bool = false,
        tolerance: CGFloat = 4
    ) -> Self {
        let clampedMaxY = max(minY, maxY)
        return Self(
            isAtTop: offsetY <= minY + tolerance,
            isAtBottom: offsetY >= clampedMaxY - tolerance,
            isIdle: isIdle,
            isZoomed: isZoomed
        )
    }
}

nonisolated struct ChapterTransitionPageInfo: Equatable, Sendable {
    let label: String
    let counter: String
    let title: String?
}

/// Pure boundary-handoff and TikTok-style paging snap rules — testable without UI.
nonisolated enum VerticalChapterPagerDecision {
    static let verticalDominanceRatio: CGFloat = 1.2
    static let minimumCommitDistance: CGFloat = 16
    static let flickVelocityThreshold: CGFloat = 420
    static let reverseCancelVelocity: CGFloat = -200
    static let distanceCommitRatio: CGFloat = 0.22
    static let velocityProjectionSeconds: CGFloat = 0.22

    static func beginDirection(
        velocity: CGPoint,
        translation: CGPoint,
        boundary: VerticalScrollBoundary,
        canGoPrev: Bool,
        canGoNext: Bool
    ) -> VerticalPagerDirection? {
        guard boundary.isIdle, !boundary.isZoomed else { return nil }
        let useVelocity = abs(velocity.x) > 1 || abs(velocity.y) > 1
        let dx = useVelocity ? velocity.x : translation.x
        let dy = useVelocity ? velocity.y : translation.y
        guard abs(dy) > abs(dx) * verticalDominanceRatio, abs(dy) > 0 else { return nil }
        if dy < 0, boundary.isAtBottom, canGoNext {
            return .next
        }
        if dy > 0, boundary.isAtTop, canGoPrev {
            return .prev
        }
        return nil
    }

    static func clampedOffset(
        translationY: CGFloat,
        direction: VerticalPagerDirection,
        containerHeight: CGFloat
    ) -> CGFloat {
        let limit = max(containerHeight, 1)
        // swiftlint:disable switch_case_alignment
        switch direction {
            case .next:
                return min(0, max(-limit, translationY))
            case .prev:
                return max(0, min(limit, translationY))
        }
        // swiftlint:enable switch_case_alignment
    }

    static func shouldCommit(
        offset: CGFloat,
        totalTranslationY: CGFloat? = nil,
        velocityY: CGFloat,
        direction: VerticalPagerDirection,
        containerHeight: CGFloat
    ) -> Bool {
        guard containerHeight > 0 else { return false }
        let rawDistance = totalTranslationY.map { direction == .next ? -$0 : $0 } ?? 0
        let visualDistance = direction == .next ? -offset : offset
        let distance = max(visualDistance, rawDistance)
        let directedVelocity = direction == .next ? -velocityY : velocityY
        guard distance >= minimumCommitDistance else { return false }
        guard directedVelocity > reverseCancelVelocity else { return false }
        if directedVelocity >= flickVelocityThreshold {
            return true
        }
        let projected = distance + max(0, directedVelocity) * velocityProjectionSeconds
        return projected >= containerHeight * distanceCommitRatio
    }

    static func snapDuration(remainingDistance: CGFloat, directedVelocity: CGFloat) -> TimeInterval {
        let speed = max(abs(directedVelocity), 1200)
        let raw = TimeInterval(abs(remainingDistance) / speed)
        return min(max(raw, 0.18), 0.28)
    }
}

/// Attaches a native UIKit `UIPanGestureRecognizer` directly to the reader's `UIScrollView`
/// so vertical overscroll at top/bottom cleanly preempts inner scroll bounce without SwiftUI gesture conflicts.
@MainActor
final class VerticalPagerGestureDriver: NSObject {
    #if os(iOS)
    static let horizontalSuppressWindow: TimeInterval = 0.35

    private(set) weak var attachedScrollView: UIScrollView?
    private var panRecognizer: UIPanGestureRecognizer?
    private var activeDirection: VerticalPagerDirection?
    private var beganTranslationY: CGFloat = 0
    private(set) var isPanActive = false
    private(set) var lastPanEndTime = Date.distantPast

    var isEnabled = false
    var isExternalIdle = true
    var canGoPrev = false
    var canGoNext = false
    var onBegin: (VerticalPagerDirection) -> Void = { _ in }
    var onChange: (CGFloat) -> Void = { _ in }
    var onEnd: (CGFloat, CGFloat, CGFloat) -> Void = { _, _, _ in }
    var onCancel: () -> Void = {}

    var isAttached: Bool {
        attachedScrollView != nil && panRecognizer != nil
    }

    func shouldSuppressHorizontalSwipe(now: Date = Date()) -> Bool {
        isPanActive || now.timeIntervalSince(lastPanEndTime) < Self.horizontalSuppressWindow
    }

    func recordPanLifecycle(active: Bool, now: Date = Date()) {
        isPanActive = active
        if !active {
            lastPanEndTime = now
        }
    }

    func attach(to scrollView: UIScrollView) {
        if attachedScrollView === scrollView, panRecognizer != nil {
            return
        }
        detach()
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        scrollView.addGestureRecognizer(pan)
        scrollView.panGestureRecognizer.require(toFail: pan)
        attachedScrollView = scrollView
        panRecognizer = pan
    }

    func detach(from scrollView: UIScrollView) {
        guard attachedScrollView === scrollView else { return }
        detach()
    }

    func detach() {
        if let pan = panRecognizer {
            attachedScrollView?.removeGestureRecognizer(pan)
        }
        panRecognizer = nil
        attachedScrollView = nil
        activeDirection = nil
        beganTranslationY = 0
        isPanActive = false
    }

    func currentBoundary() -> VerticalScrollBoundary {
        guard let scrollView = attachedScrollView else { return .middle }
        let inset = scrollView.adjustedContentInset
        let minY = -inset.top
        let maxY = scrollView.contentSize.height - scrollView.bounds.height + inset.bottom
        return VerticalScrollBoundary.from(
            offsetY: scrollView.contentOffset.y,
            minY: minY,
            maxY: maxY,
            isIdle: !scrollView.isDecelerating && isExternalIdle,
            isZoomed: scrollView.zoomScale > 1.01
        )
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        let referenceView = attachedScrollView?.window ?? attachedScrollView
        let totalY = pan.translation(in: referenceView).y
        // swiftlint:disable switch_case_alignment
        switch pan.state {
            case .began:
                if let direction = activeDirection {
                    beganTranslationY = totalY
                    recordPanLifecycle(active: true)
                    onBegin(direction)
                }
            case .changed:
                onChange(totalY - beganTranslationY)
            case .ended:
                let visualY = totalY - beganTranslationY
                let velocityY = pan.velocity(in: referenceView).y
                activeDirection = nil
                beganTranslationY = 0
                recordPanLifecycle(active: false)
                onEnd(visualY, totalY, velocityY)
            case .cancelled, .failed:
                activeDirection = nil
                beganTranslationY = 0
                recordPanLifecycle(active: false)
                onCancel()
            default:
                break
        }
        // swiftlint:enable switch_case_alignment
    }
    #endif
}

#if os(iOS)
extension VerticalPagerGestureDriver: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard isEnabled,
              let pan = gestureRecognizer as? UIPanGestureRecognizer,
              let referenceView = attachedScrollView?.window ?? attachedScrollView
        else { return false }
        let direction = VerticalChapterPagerDecision.beginDirection(
            velocity: pan.velocity(in: referenceView),
            translation: pan.translation(in: referenceView),
            boundary: currentBoundary(),
            canGoPrev: canGoPrev,
            canGoNext: canGoNext
        )
        activeDirection = direction
        return direction != nil
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard let scrollView = attachedScrollView else { return false }
        return otherGestureRecognizer === scrollView.panGestureRecognizer
    }
}

/// Zero-size UIKit anchor placed inside a SwiftUI `ScrollView` to locate its backing `UIScrollView`.
struct VerticalPagerScrollAnchor: UIViewRepresentable {
    let driver: VerticalPagerGestureDriver

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.driver = driver
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        uiView.driver = driver
        uiView.attachIfPossible()
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: ()) {
        uiView.detachIfOwned()
    }

    final class AnchorView: UIView {
        weak var driver: VerticalPagerGestureDriver?
        private weak var ownedScrollView: UIScrollView?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            attachIfPossible()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attachIfPossible()
        }

        func attachIfPossible() {
            guard window != nil else { return }
            var cursor = superview
            while let view = cursor {
                if let scrollView = view as? UIScrollView {
                    ownedScrollView = scrollView
                    driver?.attach(to: scrollView)
                    return
                }
                cursor = view.superview
            }
        }

        func detachIfOwned() {
            if let scrollView = ownedScrollView {
                driver?.detach(from: scrollView)
            }
            ownedScrollView = nil
        }
    }
}
#endif
