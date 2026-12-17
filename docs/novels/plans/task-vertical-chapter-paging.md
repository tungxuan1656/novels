# Vertical Chapter Paging — Execution Plan

Acceptance and task state: [task-vertical-chapter-paging.md](../../../tasks/task-vertical-chapter-paging.md).
Constraints: [AGENTS.md](../../../AGENTS.md), [ARCHITECTURE.md](../../../ARCHITECTURE.md), [SECURITY.md](../../../SECURITY.md).

## 1. Scope and UX Contract

Add TikTok-style vertical chapter paging (Y-axis paging with velocity snap) to both the ZIP novel reader (`ReaderView`) and the local EPUB reader (`EPUBReaderView`) on iOS while keeping horizontal edge-swipe chapter navigation (`EdgeSwipeDecision`) and native macOS scrolling unchanged.

- **Boundary handoff:**
  - Normal vertical scrolling inside a chapter remains 100% native (`SwiftUI.ScrollView` for ZIP novels, `WKWebView.scrollView` for EPUBs).
  - Momentum deceleration hitting top or bottom settles at the boundary first and never auto-flips chapters.
  - Pulling up while resting at the bottom (`canGoNext`) or pulling down while resting at the top (`canGoPrev`) hands off the vertical pan to the outer pager without inner scroll double-bounce.
  - Short chapters with no effective vertical scroll range after insets (`contentSize.height + adjustedContentInset.top + adjustedContentInset.bottom <= bounds.height`, i.e., `maxY <= minY` within the `4 pt` boundary tolerance) are simultaneously at top and bottom and allow pulling in either available direction.
- **Adjacent page preview (Option 2 — lightweight theme-matched transition card):**
  - Displays a full-height page matching the active `ReadingTheme` with a subtle hairline boundary (`theme.borderColor`), subtle edge-aligned preview metadata (`padding(.top, 64)` for next chapter, `padding(.bottom, 56)` for previous chapter) in muted small typography (`caption` counter + `subheadline` title from `Book.references` or linear EPUB spine), and a subtle centered `ProgressView` for visual balance while loading.
  - Avoids spawning extra `WKWebView` instances or speculative AI requests while dragging.
- **Paging snap & seamless chapter swap:**
  - Commits when total travel `>= 16 pt` and `directedVelocity > -200 pt/s`, on either a fast flick (`directedVelocity >= 420 pt/s`) or a projected distance past `22%` of viewport height (`distance + max(0, directedVelocity) * 0.22 >= containerHeight * 0.22`).
  - Animates with a critically damped spring (`0.18s–0.28s`), keeps the transition card as a non-interactive cover until the target chapter is ready (with a `0.55s` safety fallback), then fades out (`0.14s`) to prevent flashing the previous chapter.
- **Horizontal swipe coexistence:**
  - Vertical pans only begin when `|dy| > 1.2 * |dx|`.
  - Horizontal `DragGesture` is attached to the stationary outer pager container (never inside `.offset(y:)`) and is suppressed during an active vertical pan, during snap/cover transitions, and for `0.35s` after a vertical pan ends.

## 2. Deliverables

1. **Direct UIKit pan driver & pure decision logic (`apps/novels/Features/Reading/VerticalPagerDriver.swift`):**
   - `VerticalPagerDirection`, `VerticalScrollBoundary`, `ChapterTransitionPageInfo`, and `VerticalChapterPagerDecision` (pure, cross-platform, unit-testable).
   - `VerticalPagerGestureDriver` (`#if os(iOS)`): attaches a single-touch `UIPanGestureRecognizer` directly to the reader's `UIScrollView` with `scrollView.panGestureRecognizer.require(toFail: pan)`, reads live boundary/deceleration/zoom state directly from `UIScrollView`, measures `translation`/`velocity` in `window` coordinates, tracks `beganTranslationY` for fast-flick commit accuracy, and exposes `shouldSuppressHorizontalSwipe(now:)`.
   - `VerticalPagerScrollAnchor` (`#if os(iOS)`): zero-size `UIViewRepresentable` placed inside SwiftUI `ScrollView` to locate its backing `UIScrollView` and safely detach only the owned instance on chapter recreation.
2. **Shared pager container (`apps/novels/Features/Reading/VerticalChapterPager.swift`):**
   - `VerticalChapterPager` + `ChapterTransitionPage` (iOS paging container; macOS transparent passthrough).
   - Hosts the stationary horizontal `DragGesture` callback with vertical-pan suppression.
3. **Reader wiring:**
   - ZIP reader (`ReaderView.swift`, `ScrollOffsetPreference.swift`): wraps `ScrollView` in `VerticalChapterPager`, embeds `VerticalPagerScrollAnchor`, provides `ReaderViewModel.prevPageInfo`/`nextPageInfo` from `Book.references`, and routes horizontal swipe through `onHorizontalSwipe`.
   - EPUB reader (`EPUBReaderView.swift`, `EPUBReaderViewModel.swift`, `EPUBWebView.swift`, `EPUBBridgeScript.swift`): wraps `EPUBWebView` in `VerticalChapterPager`, attaches `pagerDriver` directly to `webView.scrollView` in `EPUBWebViewCoordinator`, provides linear-spine `prevPageInfo`/`nextPageInfo`, and routes horizontal swipe through `onHorizontalSwipe`.
4. **Focused unit tests (`apps/novelsTests/VerticalChapterPagerTests.swift`):**
   - Boundary detection (top, middle, bottom, short content), `beginDirection` guards (axis dominance, boundaries, deceleration, zoom), `shouldCommit` (fast flick with small post-began offset, distance threshold, reverse cancel), clamping & snap duration bounds, `shouldSuppressHorizontalSwipe` window, ZIP & EPUB adjacent page info, and live iOS 26.5 Simulator attachment tests against real `SwiftUI.ScrollView` and `WKWebView.scrollView`.

## 3. Verification & Coverage Limits

- Run `./init.sh` (SwiftFormat, strict SwiftLint, iOS 26.5 Simulator build, unsigned native macOS build, full `novelsTests`).
- Manual device verification covers touch feel, flick sensitivity, horizontal swipe coexistence, and zero-flash transitions on real iPhone hardware (simulator and unsigned Mac builds do not prove minimum iOS 26.0 runtime or signed device behavior).
