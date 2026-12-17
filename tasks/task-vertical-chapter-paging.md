# Vertical Chapter Paging

- Status: done
- Owner: Coding agent
- Required to start: user approval of Option 2 (TikTok-style Y-axis paging with theme-matched transition card for both ZIP and EPUB readers, keeping horizontal swipe)
- Required to integrate/release: full `./init.sh` verification and real-device touch verification

## Scope and Non-Goals

Add TikTok-style vertical chapter paging on iOS for both ZIP novels (`ReaderView`) and local EPUB books (`EPUBReaderView`), while keeping horizontal chapter swipe (`EdgeSwipeDecision`) and native macOS scrolling unchanged.

- **In scope:**
  - Pure boundary, direction, velocity-snap, and clamping logic (`VerticalChapterPagerDecision`, `VerticalScrollBoundary`) in `apps/novels/Features/Reading/VerticalPagerDriver.swift`.
  - Direct UIKit `UIPanGestureRecognizer` attachment (`VerticalPagerGestureDriver` + `VerticalPagerScrollAnchor`) onto the reader's `UIScrollView` (`SwiftUI.ScrollView` backing scroll view and `WKWebView.scrollView`) using `require(toFail:)` to prevent double-bounce.
  - Shared `VerticalChapterPager` + `ChapterTransitionPage` in `apps/novels/Features/Reading/VerticalChapterPager.swift` showing theme-matched next/previous chapter preview cards (counter and title) and holding the cover card until the new chapter is ready.
  - Stationary horizontal `DragGesture` routing with vertical-pan suppression (`shouldSuppressHorizontalSwipe`) so curved vertical thumb swipes never trigger false horizontal chapter switches.
  - Full finger-travel tracking across `.began` so quick TikTok-style flicks commit reliably.
  - Focused unit + live simulator attachment tests in `apps/novelsTests/VerticalChapterPagerTests.swift`.
- **Non-goals:**
  - No multi-`WKWebView` chapter preloading or speculative AI processing for adjacent chapters.
  - No changes to macOS trackpad/mouse scrolling, ZIP/EPUB storage formats, or iCloud sync.
  - No new third-party dependencies.

## Acceptance

- [x] Pulling up at the bottom of a chapter (`canGoNext`) or down at the top (`canGoPrev`) slides the current page and theme-matched adjacent chapter card together vertically and snaps cleanly with velocity/threshold paging (never stops midway).
- [x] Normal scrolling in the middle of a chapter, momentum deceleration to boundaries, zoom panning, and boundary bounce at first/last chapters remain native without double-bounce.
- [x] Horizontal chapter swipe (`EdgeSwipeDecision`) continues to work on both ZIP and EPUB readers and never misfires during vertical chapter paging.
- [x] macOS builds and keeps native passthrough scrolling without iOS gesture interference.
- [x] Focused unit tests (including live `SwiftUI.ScrollView` and `WKWebView.scrollView` attachment tests) and full `./init.sh` pass.

## Sources

- [Architecture map](../ARCHITECTURE.md) · [Navigation](../docs/novels/design/navigation.md)
- [Book reader spec](../docs/novels/product/functional-specs/book-reader.md) · [EPUB reader ADR](../docs/abook/decisions/epub-reader.md)
- [Verification policy](../docs/novels/decisions/verification.md)

## Plan

[Execution plan](../docs/novels/plans/task-vertical-chapter-paging.md).

## Verification and Handoff

- **Full verification (`./init.sh`, pass, exit 0):**
  - `swiftformat --lint apps --verbose` — pass.
  - `swiftlint lint --strict` — 0 violations, 0 serious across 139 files.
  - `xcodebuild build -project apps/novels.xcodeproj -scheme novels -destination "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5" -quiet` — pass.
  - `xcodebuild build -project apps/novels.xcodeproj -scheme novels -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO -quiet` — pass.
  - `xcodebuild test -project apps/novels.xcodeproj -scheme novels -destination "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5" -only-testing:novelsTests -parallel-testing-enabled NO -quiet` — pass.
- **Focused suite (`VerticalChapterPagerTests`):** 9/9 tests passed, including live `UIHostingController` + `SwiftUI.ScrollView` attachment, `WKWebView.scrollView` attachment, fast-flick commit, and horizontal-swipe suppression.
- **Physical-device manual testing (pass):** Verified by owner on **iPhone 14 Pro (iOS 27)** across both ZIP and EPUB readers — top/bottom vertical chapter paging, fast-flick snaps, preview card presentation, and horizontal swipe coexistence (confirmed no false reverse-chapter jumps).
- **Handoff state:** Branch `feat/vertical-chapter-paging` (PR #50); documentation updates from review feedback are currently uncommitted locally.
- **Coverage limits:** iOS 26.5 simulator checks and unsigned macOS builds do not prove minimum-OS (iOS/macOS 26.0) runtime behavior or real iCloud sync.
