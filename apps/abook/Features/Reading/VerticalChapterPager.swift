import SwiftUI

/// Wraps a vertically scrollable reader page and enables TikTok-style vertical paging
/// when the user pulls past the top or bottom boundary on iOS.
struct VerticalChapterPager<Content: View, Key: Equatable>: View {
    let height: CGFloat
    let theme: ReadingTheme
    let isEnabled: Bool
    var isExternalIdle = true
    let isNavigationBlocked: () -> Bool
    let contentKey: Key
    let isContentReady: Bool
    let prevPage: ChapterTransitionPageInfo?
    let nextPage: ChapterTransitionPageInfo?
    let onCommit: (VerticalPagerDirection) -> Void
    @ViewBuilder let content: (VerticalPagerGestureDriver) -> Content

    @State private var driver = VerticalPagerGestureDriver()
    #if os(iOS)
    @State private var dragOffset: CGFloat = 0
    @State private var activeDirection: VerticalPagerDirection?
    @State private var isAnimatingSnap = false
    @State private var holdingCard: (direction: VerticalPagerDirection, info: ChapterTransitionPageInfo)?
    @State private var holdingOpacity: Double = 1
    @State private var holdingOriginKey: Key?
    @State private var transitionTask: Task<Void, Never>?
    #endif

    var body: some View {
        #if os(iOS)
        configuredBody()
        #else
        content(driver)
        #endif
    }
}

#if os(iOS)
private extension VerticalChapterPager {
    func configuredBody() -> some View {
        syncDriver()
        return ZStack {
            content(driver)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(y: dragOffset)

            if let direction = activeDirection, let info = pageInfo(for: direction), height > 0 {
                ChapterTransitionPage(
                    direction: direction,
                    info: info,
                    theme: theme,
                    progress: min(1, abs(dragOffset) / max(height * 0.25, 1))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(y: (direction == .next ? height : -height) + dragOffset)
                .allowsHitTesting(false)
            }

            if let holding = holdingCard {
                ChapterTransitionPage(
                    direction: holding.direction,
                    info: holding.info,
                    theme: theme,
                    progress: 1
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(holdingOpacity)
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onChange(of: contentKey) { _, _ in
            dismissHoldingCardIfReady()
        }
        .onChange(of: isContentReady) { _, _ in
            dismissHoldingCardIfReady()
        }
        .onDisappear {
            transitionTask?.cancel()
            transitionTask = nil
            driver.detach()
            dragOffset = 0
            activeDirection = nil
            isAnimatingSnap = false
            holdingCard = nil
            holdingOriginKey = nil
        }
    }

    func syncDriver() {
        driver.isEnabled = isEnabled && !isAnimatingSnap && holdingCard == nil && height > 0
        driver.isExternalIdle = isExternalIdle
        driver.isNavigationBlocked = isNavigationBlocked
        driver.canGoPrev = prevPage != nil
        driver.canGoNext = nextPage != nil
        driver.onBegin = handlePanBegin
        driver.onChange = handlePanChange
        driver.onEnd = handlePanEnd
        driver.onCancel = handlePanCancel
    }

    func pageInfo(for direction: VerticalPagerDirection) -> ChapterTransitionPageInfo? {
        direction == .next ? nextPage : prevPage
    }

    func handlePanBegin(_ direction: VerticalPagerDirection) {
        transitionTask?.cancel()
        transitionTask = nil
        activeDirection = direction
        dragOffset = 0
    }

    func handlePanChange(_ translationY: CGFloat) {
        guard let direction = activeDirection, !isAnimatingSnap else { return }
        guard !isNavigationBlocked() else {
            cancelDragAnimation()
            return
        }
        dragOffset = VerticalChapterPagerDecision.clampedOffset(
            translationY: translationY,
            direction: direction,
            containerHeight: height
        )
    }

    func handlePanEnd(_ visualY: CGFloat, _ totalY: CGFloat, _ velocityY: CGFloat) {
        guard let direction = activeDirection, !isAnimatingSnap else { return }
        guard !isNavigationBlocked() else {
            cancelDragAnimation()
            return
        }
        let clamped = VerticalChapterPagerDecision.clampedOffset(
            translationY: visualY,
            direction: direction,
            containerHeight: height
        )
        let shouldCommit = VerticalChapterPagerDecision.shouldCommit(
            offset: clamped,
            totalTranslationY: totalY,
            velocityY: velocityY,
            direction: direction,
            containerHeight: height
        )
        if shouldCommit, let info = pageInfo(for: direction) {
            let targetOffset = direction == .next ? -height : height
            let remaining = abs(targetOffset - clamped)
            let directedVelocity = direction == .next ? -velocityY : velocityY
            let duration = VerticalChapterPagerDecision.snapDuration(
                remainingDistance: remaining,
                directedVelocity: directedVelocity
            )
            isAnimatingSnap = true
            withAnimation(.spring(duration: duration, bounce: 0)) {
                dragOffset = targetOffset
            }
            transitionTask?.cancel()
            transitionTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(Int(duration * 1000)))
                guard !Task.isCancelled else { return }
                guard !isNavigationBlocked() else {
                    cancelDragAnimation()
                    return
                }
                finishSnapAndCommit(direction: direction, info: info)
            }
        } else {
            cancelDragAnimation()
        }
    }

    func handlePanCancel() {
        guard activeDirection != nil, !isAnimatingSnap else { return }
        cancelDragAnimation()
    }

    func cancelDragAnimation() {
        isAnimatingSnap = true
        withAnimation(.spring(duration: 0.24, bounce: 0)) {
            dragOffset = 0
        }
        transitionTask?.cancel()
        transitionTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(240))
            guard !Task.isCancelled else { return }
            activeDirection = nil
            isAnimatingSnap = false
        }
    }

    func finishSnapAndCommit(direction: VerticalPagerDirection, info: ChapterTransitionPageInfo) {
        holdingOriginKey = contentKey
        holdingOpacity = 1
        holdingCard = (direction, info)
        var resetTransaction = Transaction()
        resetTransaction.disablesAnimations = true
        withTransaction(resetTransaction) {
            dragOffset = 0
            activeDirection = nil
            isAnimatingSnap = false
        }
        onCommit(direction)
        // Safety fallback so a slow or failed load can never trap the cover card.
        transitionTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            fadeOutHoldingCard()
        }
    }

    func dismissHoldingCardIfReady() {
        guard holdingCard != nil, let origin = holdingOriginKey else { return }
        guard contentKey != origin, isContentReady else { return }
        transitionTask?.cancel()
        fadeOutHoldingCard()
    }

    func fadeOutHoldingCard() {
        guard holdingCard != nil, holdingOriginKey != nil else { return }
        holdingOriginKey = nil
        withAnimation(.easeOut(duration: 0.14)) {
            holdingOpacity = 0
        }
        transitionTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            holdingCard = nil
            holdingOpacity = 1
        }
    }
}

private struct ChapterTransitionPage: View {
    let direction: VerticalPagerDirection
    let info: ChapterTransitionPageInfo
    let theme: ReadingTheme
    let progress: Double

    var body: some View {
        ZStack {
            theme.background

            ProgressView()
                .controlSize(.small)
                .tint(theme.textMuted)
                .opacity(0.45 * progress)

            VStack(spacing: DesignTokens.spacing4) {
                Text(info.counter)
                    .font(info.title == nil ? .subheadline.weight(.medium) : .caption.weight(.medium))
                    .foregroundStyle(info.title == nil ? theme.textPrimary.opacity(0.75) : theme.textMuted)
                if let title = info.title, !title.isEmpty {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.textPrimary.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, DesignTokens.sidePadding)
                }
            }
            .opacity(0.45 + 0.45 * progress)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: direction == .next ? .top : .bottom)
            .padding(.top, direction == .next ? 64 : 0)
            .padding(.bottom, direction == .prev ? 56 : 0)
        }
        .overlay(alignment: direction == .next ? .top : .bottom) {
            Rectangle()
                .fill(theme.borderColor.opacity(0.6))
                .frame(height: 1)
        }
    }
}
#endif
