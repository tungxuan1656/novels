# In-Book Full-Text Search

- Status: done
- Owner: Coding agent
- Required to start: user approval of whole-book raw-source search for ZIP novels and EPUB books, dedicated Search screen, case-insensitive default + `Không dấu` toggle, switch ZIP AI mode to `Bản gốc` on jump, Kindle-style return bar (`↩ Quay lại` / `Kết quả` / `Ở lại đây`), no in-page highlight, and no `▲`/`▼` match arrows
- Required to integrate/release: full `./init.sh` verification

## Scope and Non-Goals

Add offline whole-book search to both the ZIP novel reader (`ReaderView`) and the local EPUB reader (`EPUBReaderView`) on iPhone (iOS 26.0+) and native Mac (macOS 26.0+) with Vietnamese UI.

- **In scope:**
  - Shared domain models, Unicode-safe Vietnamese matcher (case-insensitive default + optional `Không dấu` toggle folding combining marks and `đ`/`Đ`), snippet generator, and forward-extended literal witness in `apps/novels/Domain/BookSearchModels.swift`.
  - Streaming, cancellable background raw-source search engine and shared `EPUBTextProjection` in `apps/novels/Services/BookSearchService.swift`:
    - ZIP novels: scan `chapters/chapter-N.html` via `BookRepository` + `HtmlParser.parseChapter` + `ReaderBodySplitter.split` (matching chapter title and exact paragraph offsets, hard 500-result cap).
    - Local EPUB books: open a dedicated read-only `EPUBArchive` instance off-main-actor (no contention with `EPUBSchemeHandler`), scan all readable HTML spine items (including `linear="no"` appendices/notes, skipping binary resources via shared `EPUBSchemeHandler.isHTMLResource`), project prepared HTML via `EPUBHTMLPreparer.prepareChapterHTML` + explicit skip/block tags and ECMAScript whitespace code units, and record exact UTF-16 `(utf16Start, utf16Length, witness)`.
  - Shared Search UI in `apps/novels/Features/Search/` (`BookSearchSession`, `BookSearchScreen`, `SearchReturnBar`):
    - Entry button (`magnifyingglass`) in `ReaderHeader` and `EPUBReaderView`, plus `⌘F` keyboard shortcut when active.
    - Dedicated `.sheet` presentation (`.large` detent on iOS, resizable modal on macOS) with `onDismiss` cancellation so active readers / `WKWebView` stay mounted without triggering `onDisappear`.
    - Keyed `Phase` state machine synchronously invalidating stale results on query change, debouncing only starting the next scan, showing live progress and honest `"Đã đạt giới hạn 500 kết quả"` cap notice.
    - Kindle-style return bar (`↩ Ch.X`, `Kết quả`, `Ở lại đây`) pausing saved-progress overwrites while peeking; returning restores exact pre-search location (including `offset == 0` top) and prior ZIP `aiMode`; staying commits the new location; TOC navigation clears peek safely without flushing unconfirmed previews.
  - EPUB `WKContentWorld` bridge extension (`scrollToLocator`, `scrollToProgress`) in `EPUBBridgeScript.swift` + `EPUBSearchSupport.swift` + `EPUBWebView.swift` using a zero-allocation streaming DOM cursor, literal witness drift verification, start-range + computed `visibility` guard, one last-intent-wins landing slot, and a failure toast (`"Không thể định vị chính xác đoạn này"`) when unmappable.
  - Focused unit & live `WKWebView` bridge tests (`apps/novelsTests/BookSearchTests.swift`, `apps/novelsTests/BookSearchEPUBBridgeTests.swift`) and canonical doc updates (`docs/design/screens.md`, `docs/design/navigation.md`, `docs/product/functional-specs/book-reader.md`, `ARCHITECTURE.md`).
- **Non-goals:**
  - No in-page text highlighting inside reader content.
  - No in-chapter-only find mode or `▲`/`▼` next/previous match arrows.
  - No search over AI-processed (`rewrite`/`bilingual`) SQLite cache, Library book search, or TOC filtering.
  - No persistent search index, new SQLite database, second ZIP paragraph splitter for cross-5,000-char hard cuts, or new third-party dependencies.

## Acceptance

- [x] Both ZIP and EPUB readers open a dedicated `.sheet` Search screen from the header button or `⌘F` without tearing down the active reader or triggering reader `onDisappear` AI/prefetch cancellation.
- [x] Search scans raw source text across all ZIP chapters and all readable HTML EPUB spine items off the main actor, synchronously invalidates stale rows on query changes, streams progress and results up to the 500-result cap, supports case-insensitive matching by default, and supports Vietnamese diacritic-insensitive matching (including `đ`/`Đ`) when `Không dấu` is toggled on.
- [x] Tapping a result closes Search, jumps to the exact chapter/paragraph (ZIP, temporarily switching to `Bản gốc` when in AI mode) or exact EPUB UTF-16 locator + witness in `epubBridgeWorld` (zero DOM mutation, rejecting drift or CSS-hidden targets with a toast), and shows the Kindle-style return bar (`↩`, `Kết quả`, `Ở lại đây`).
- [x] Tapping `↩` restores the exact pre-search chapter/spine, scroll offset/progress (including `offset == 0` top), and prior ZIP `aiMode`; tapping `Kết quả` reopens the preserved results list without losing the original return anchor; tapping `Ở lại đây` commits the new reading location and dismisses the bar; TOC selection and reader exit while peeking never flush unconfirmed preview progress.
- [x] Focused unit + live `WKWebView` tests, peer review with `pi`, and full `./init.sh` pass.

## Sources

- [Architecture map](../ARCHITECTURE.md) · [Screens](../docs/design/screens.md) · [Navigation](../docs/design/navigation.md)
- [Book reader spec](../docs/product/functional-specs/book-reader.md) · [EPUB reader ADR](../docs/decisions/epub-reader.md)
- [Verification policy](../docs/decisions/verification.md)

## Verification and Handoff

- **Peer review (`pi`, 3 rounds):** Reviewed initial implementation, aligned simplifications, and verified final fixes (shared `EPUBTextProjection` + literal witness, single landing queue + TOC precedence, start-rect + `visibility:hidden` guard, `.sheet` on both platforms, ZIP exact zero-offset restore + chapter-only `.id`, `Phase`/`SearchKey` stale-row invalidation, readable HTML spine filter, hard 500 cap).
- **Full verification (`./init.sh`, pass, exit 0):**
  - `swiftformat --lint apps --verbose` — pass (0 files needed formatting).
  - `swiftlint lint --strict` — pass (0 violations, 0 serious across 150 files).
  - `xcodebuild build -project apps/novels.xcodeproj -scheme novels -destination "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5" -quiet` — pass.
  - `xcodebuild build -project apps/novels.xcodeproj -scheme novels -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO -quiet` — pass.
  - `xcodebuild test -project apps/novels.xcodeproj -scheme novels -destination "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5" -only-testing:novelsTests -parallel-testing-enabled NO -quiet` — pass.
- **Focused suites (`BookSearchTests` + `BookSearchEPUBBridgeTests`):**
  - Matcher (Vietnamese diacritics, `đ`/`Đ`, NFD, snippet), `BookSearchSession` synchronous stale-row invalidation, ZIP title/paragraph mapping + 500 cap, ZIP peek/return at `offset == 0` & stay, EPUB non-linear HTML inclusion + binary PNG exclusion, EPUB peek/TOC flush guard + delayed-ready TOC precedence, and live `WKWebView` end-to-end service-to-bridge tests (`a cat x`/`acatx`, `STRASSE`→`Straße`, NBSP + split `<b>`/`<i>` + `đ`, witness drift, `display:none`, `visibility:hidden`, hidden-start-into-visible-text, zero DOM mutation).
- **Handoff state:** Committed on branch `feat/in-book-search` (version bumped to `1.4.0`).
- **Coverage limits:** iOS 26.5 simulator checks and unsigned macOS build do not verify minimum-OS (iOS/macOS 26.0) runtime behavior, real-device interactive SwiftUI sheet/scroll-restore ergonomics (active ZIP AI + sheet dismiss, Mac `⌘F`/Escape focus), or live iCloud sync. Known documented shortcut: ZIP queries straddling `ReaderBodySplitter`'s 5,000-character hard cut within a single oversized paragraph are not matched.
