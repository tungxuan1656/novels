# ABook Native PDF Reader & Unified Offline Search (PR 2)

- Status: done
- Owner: Coding agent (designed with partner `pi`, impartial review by separate `pi` at `effort: high`)
- Required to start: PR 1 (#54) merged to `main`
- Required to integrate/release: full `./init.sh` passing both `novels` and `abook` (iPhone, iPad, unsigned macOS, unit tests); signed-device smoke checks for Files/Finder `.pdf` "Open With" and rotated/cropped/resized PDF scroll restore

## Scope

PR 2 delivers Phase 2 of ABook on branch `feat/abook-pdf-reader`:
- Native `PDFKit` import (`FilePDFRepository`, 200 MiB provisional cap, password-locked & empty PDF rejection, local-only bounded outline extraction, bounded 360px `cover.png` thumbnail, `importId` revision safety, same-volume hard-linked `PinnedPDFHandle` + abandoned `.staging-*`/`.pins` cleanup).
- Unified `@MainActor` `ReadingPositionStore` (`ABOOK_POSITIONS_V1` keyed by `epub:<slug>` & `pdf:<slug>`, backwards-compatible legacy EPUB decoding, format-qualified `ABOOK_ACTIVE_SESSION` with multiwindow `ownerId`).
- Cross-platform `PDFReaderView` / `PDFKitView` / `PDFOutlineView` (original page rendering, theme chrome only, rotated/cropped page-space anchor restore via `PDFPageAnchorMath`, peek save suppression).
- Unified offline whole-book search (`BookSearchService` worker-local `PDFDocument` over `PinnedPDFHandle`, diacritic-insensitive matching, `PDFSelection` landing, Kindle `SearchReturnBar`, scanned image-only PDF distinction).
- `com.adobe.pdf` registration in `Info.plist` & `Info-macOS.plist`, parallel independent EPUB/PDF library loading with quick format filter (`Tất cả` / `EPUB` / `PDF`), `PDFInfoSheet`, and semantic `Localizable.xcstrings` keys.

## Acceptance

- [x] `.pdf` import, overwrite confirmation, delete with `expectedImportId`, and coexistence with same-slug `.epub` work offline with zero data loss.
- [x] Native `PDFKit` reader renders original pages, restores page-space viewport anchors across rotations/crops, navigates outline/pages, and suppresses saves while search-peeking until Stay commits.
- [x] Unified whole-book search finds matches in PDFs (including diacritic-insensitive search and scanned-PDF no-text distinction) and survives sibling overwrite/delete via `PinnedPDFHandle`.
- [x] Full `./init.sh` passes across `novels` and `abook` (iPhone, iPad, macOS, unit tests), and an impartial `pi` reviewer signs off before merge.

## Sources

- [ABook overview](../docs/abook/product/overview.md) · [Library & reading](../docs/abook/product/library-and-reading.md) · [PDF & platform ADR](../docs/abook/decisions/pdf-and-platform.md) · [Local data contract](../docs/abook/contracts/local-data.md)

## Verification and Handoff

- **Pre-review verification (2026-12-17):** Full `./init.sh` PASSED (exit 0, 1m50s): SwiftFormat 0, SwiftLint `--strict` 0 across 195 Swift files (`novels` 119 / `abook` 76), all 5 platform builds PASS (0 warnings in `abook`/`abookTests`), `novelsTests` PASS, `abookTests` PASS (including `PDFRepositoryTests`, `PDFReaderAndSearchTests`, `MultiWindowEPUBTests`, `TestHostTests`).
- **Impartial review fixes (2026-12-17):** Addressed all 6 findings from impartial `pi` review (`task_108edda3439e`): (1) registered `pinURL` in `PDFTempRegistry` before hard-linking and serialized `cleanupAbandonedTemporaryFiles()` via `PDFRootLockTable`, (2) preserved pre-resize page-space anchor across `PDFView` frame/bounds reflows without overwriting saved progress, (3) kept `navigateTo(pageIndex:)` (Next/Prev/Outline) in peek without committing `searchOrigin` or saving, (4) anchored 90°/270° rotated pages to the visual left edge (`minY`/`maxY`), (5) reset `LibraryViewModel` format filter via `effectiveFilter` and synchronous deletion updates when removing the last book of a format, and (6) scoped PDF `U+00D0` (Eth) normalization to PDF search so shared `BookSearchMatcher` preserves Icelandic Eth in EPUB. Added 4 regression tests and re-ran full `./init.sh` — PASSED (exit 0, 1m48s, 195 Swift files, 0 warnings in `abook`/`abookTests`).
- **Impartial re-review fixes (2026-12-17):** Addressed all 4 findings from impartial re-review (`task_fa43c834395e`): (1) attached scroll observers (`NSView.boundsDidChangeNotification` on macOS clip view, `UIScrollView.contentOffset` + `PDFView.bounds` KVO on iOS) and replaced `PDFView.currentDestination` (which returned viewport bottom on iOS) with direct viewport-top `pdfView.convert(_:to:)` anchor sampling so intra-page scroll survives resize identically on iOS and macOS, (2) kept `anchorLockedUntilUserScroll` active across post-resize layout clamps until genuine user scroll (>1pt) so narrowing a window never overwrites saved progress on exit, (3) added `resizeGeneration` cancellation in `applyCommandIfNeeded` so explicit navigation always wins over queued resize restores, and (4) preserved native Unicode matching first in `BookSearchService.matchPDFPageRanges` (keeping exact Icelandic `ÞAÐ`/`það` intact and `ÞAÐ` vs `ÞAĐ` distinct) while running PDF `U+00D0 -> U+0110` fallback only in diacritic-insensitive mode without mutating source text. Re-ran full `./init.sh` — PASSED (exit 0, 1m44s, 195 Swift files, 0 warnings in `abook`/`abookTests`).
- **Final review fixes (2026-12-17):** Resolved both remaining edge cases from `task_078470b3b034`: (1) tracked vertical-only `settledScrollY` so horizontal-only AppKit scrollbar-style re-tiling never unlocks the post-resize vertical anchor or overwrites saved progress on exit, and (2) removed the literal query-character prefilter in `BookSearchService.matchPDFPageRanges` so diacritic-folded queries like `ḋocnhatv1` hit the PDF `U+00D0` fallback while exact mode continues to skip repair completely. Added regression assertions and re-ran full `./init.sh` — PASSED (exit 0, 1m47s, 195 Swift files, 0 warnings in `abook`/`abookTests`).
- **Impartial sign-off (2026-12-17):** Separate impartial `pi` (`task_2edcbdb0821a`, `effort: high`) re-verified `66584eb..9b75cd2` with native macOS PDFKit probes and iOS simulator XCResult (86 passed, 0 failed) and returned **APPROVE**.
- **Release coverage limits:** iOS 26.5 / iPadOS 26.2 simulator checks and unsigned macOS builds do not prove minimum-OS (26.0) runtime behavior, signed Files/Finder `.pdf` "Open With" sandboxing, or live iPad split-view manual testing.
