# Dedicated Local EPUB Reader — Execution Plan

> **Historical record (Novels):** EPUB ownership moved to `abook` per [monorepo-app-split.md](../../abook/decisions/monorepo-app-split.md). Active EPUB decision: [epub-reader.md](../../abook/decisions/epub-reader.md).

Acceptance and task state: [task-epub-reader.md](../../../tasks/task-epub-reader.md).
Constraints: [AGENTS.md](../../../AGENTS.md), [ARCHITECTURE.md](../../../ARCHITECTURE.md), [SECURITY.md](../../../SECURITY.md).

## 1. Scope and Boundaries

Add a dedicated offline-first local EPUB book reader alongside the existing ZIP novel reader in the shared SwiftUI target (`apps/novels.xcodeproj`, scheme `novels`, iOS 26.0+ device family `1` and native macOS 26.0+).

- **Two isolated pipelines:**
  - **ZIP Novels (preserved):** `Application Support/novels/books/<slug>/` + `ReaderView` (`SwiftUI.Text`) + AI Rewrite / Bilingual / TTS / Prefetch / SQLite cache / CloudKit sync. (Only adds a route-activity check in `ReaderView` before `onAppear` writes `onScreen = true` so a late async callback cannot resurrect an unwound session.)
  - **EPUB Books (new):** `Application Support/novels/epubs/<slug>/` (`book.epub`, `metadata.json`, optional `cover.<ext>`) + `EPUBReaderView` (offline script-disabled `WKWebView` + `WKURLSchemeHandler`).
- **SwiftPM dependencies (MIT, pure Swift, iOS + native macOS):**
  - `weichsel/ZIPFoundation` (`>= 0.9.21`) and `scinfu/SwiftSoup` (`>= 2.11.0`), locked in committed `Package.resolved`.
  - *Why not `readium/swift-toolkit`:* `EPUBNavigatorViewController` is UIKit-only and `Package.swift` targets `.iOS("15.0")` only, breaking the native macOS build.
- **Offline & script isolation:**
  - `preferences.allowsContentJavaScript = false` on every load.
  - Strict CSP on chapter HTML: `default-src 'none'; script-src 'none'; style-src novels-epub: 'unsafe-inline'; img-src novels-epub: data:; font-src novels-epub: data:; connect-src 'none'; media-src 'none'; object-src 'none'; frame-src 'none'; base-uri 'none'; form-action 'none';`
  - App bridge (`WKUserScript` + `"novelsBridge"`) runs only in private `WKContentWorld.world(name: "com.tungxuan.novels.epubBridge")`; zero `<script>` tags injected into page HTML.
  - Single-use app-initiated navigation allowlist blocks unexpected auto-navigation (`<meta refresh>`); explicit user-tapped `http`/`https` links open in the system browser.
- **v1 format scope:** static reflowable EPUB 2 & EPUB 3 (HTML/CSS, bold/italic, headings, lists, blockquotes, responsive bordered tables, embedded images/SVG, cover, multi-level TOC, internal & cross-chapter `#anchor` links including `linear="no"` footnotes). No DRM decryption, font de-obfuscation, interactive JS EPUBs, fixed-layout spreads, or EPUB AI/iCloud sync in v1 (keeping `book.epub` + `SwiftSoup` makes future EPUB AI/Bilingual cleanly additive).
- **House rules:** Domain models import `Foundation` only; English for code/docs/comments, Vietnamese for UI strings; strict SwiftFormat + SwiftLint; no book content or raw paths in `DiagnosticsLog`.

## 2. Data Models (`apps/novels/Domain/EPUBModels.swift`, `EPUBError.swift`)

- `EPUBBook` (`Codable, Equatable, Sendable, Identifiable`): `id` (slug via `Book.slugify(title)`), `importId: UUID` (fresh per import), `title`, `author?`, `language?`, `coverPath?`, `coverFileName?`, `opfBasePath`, `spine: [EPUBSpineItem]`, `toc: [EPUBTOCItem]`, `obfuscatedFontPaths: Set<String>` (canonical archive paths), `importedAt`. Helper `linearSpineIndices` (falls back to all indices if all are non-linear) and `chapterCount`.
- `EPUBSpineItem`: `id`, `href` (canonical archive path), `mediaType`, `title?`, `linear: Bool`.
- `EPUBTOCItem`: `id`, `title`, `href?`, `fragment?`, `spineIndex?` (includes `linear == false`), `children: [EPUBTOCItem]`.
- `EPUBReadingPosition`: `bookId`, `importId: UUID`, `spineIndex`, `scrollProgress` (`0...1`), `updatedAt`.
- `EPUBReadingSession`: `bookId`, `onScreen: Bool`.
- `EPUBError`: `.fileNotAccessible`, `.invalidArchive`, `.archiveTooLarge`, `.unsafePath`, `.drmProtected`, `.missingOPF`, `.malformedOPF`, `.emptySpine`, `.invalidSlug`, `.saveFailed`, `.bookNotFound(slug:)` — each mapped to a clear Vietnamese toast.

## 3. Ordered Deliverables

### Task 1: Xcode Project, SwiftPM Lockfile, UTI Registration, and Keys

**Files:** `.gitignore`, `apps/novels.xcodeproj/project.pbxproj`, `apps/novels.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`, `apps/novels/Info.plist`, `apps/novels/Info-macOS.plist`, `apps/novels/novels-macOS.entitlements`, `apps/novels/Persistence/Paths.swift`, `apps/novels/Persistence/DefaultsKeys.swift`.

- Add narrow `.gitignore` negation `!apps/novels.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
- Add SwiftPM packages `ZIPFoundation` (`from: "0.9.21"`) and `SwiftSoup` (`from: "2.11.0"`) to target `novels`, resolve and commit `Package.resolved`.
- Register `CFBundleDocumentTypes` in both `Info.plist` and `Info-macOS.plist` (`CFBundleTypeName = "EPUB Book"`, `CFBundleTypeRole = "Viewer"`, `LSHandlerRank = "Alternate"`, `LSItemContentTypes = ["org.idpf.epub-container"]`, reusing system `UTType.epub` without re-declaring UTI), plus `LSSupportsOpeningDocumentsInPlace = true` on iOS.
- Add `com.apple.security.files.user-selected.read-only = true` to `novels-macOS.entitlements`.
- Add `AppPaths.epubsRoot(...)` and `DefaultsKeys.epubPositions` (`EPUB_POSITIONS_V1`) / `epubReadingSession` (`EPUB_READING_SESSION`).
- **Verify:** `git check-ignore -v --no-index` + `git ls-files --error-unmatch` on `Package.resolved`, `-onlyUsePackageVersionsFromResolvedFile`, and both iOS Simulator & unsigned Mac builds.

### Task 2: Path Resolution, Archive Validation, and Tolerant EPUB Parser

**Files:** `apps/novels/Domain/EPUBModels.swift`, `EPUBError.swift`, `apps/novels/Persistence/EPUB/EPUBPathResolver.swift`, `EPUBArchive.swift`, `EPUBParser.swift`, `apps/novelsTests/EPUBPathResolverTests.swift`, `EPUBParserTests.swift`.

- **`EPUBPathResolver`:**
  - `validateArchiveEntryPath(_ raw:)` (for raw ZIP entry names — no percent-decoding; normalizes `\`, rejects empty, leading `/`, `..`, NUL, drive prefix `C:`).
  - `resolveReference(_ rawHref:relativeToBaseDir:)` (for XML/OPF/TOC/HTML URIs and `URL.percentEncodedPath` — splits `#fragment`, rejects schemes and leading `/`, percent-decodes once, normalizes `\`, re-checks no leading `/`, NUL, or drive prefix after decode, resolves `.`/`..` rejecting root escape).
  - `encodeArchivePathForScheme(_:)` encodes each segment (including literal `%` as `%25`) for lossless `novels-epub://book/...` round-trips.
- **`EPUBArchive` (`ZIPFoundation >= 0.9.21`):**
  - Enforces pre-copy source size cap (100 MB), entry-count cap inside loop (5,000), Layer-A path validation, duplicate canonical path rejection, and single-pass streaming extraction verifying actual bytes per entry (<= 25 MB), total actual uncompressed bytes (<= 100 MB), header size match, `returnedCRC == entry.checksum`, and `Task.checkCancellation()`.
  - Unified `lookup(_ path:) -> ArchiveLookupResult` (`.found(entry, canonicalPath)` / `.missing` / `.ambiguous`): exact match first, unambiguous case-insensitive fallback (never picks arbitrarily on collision).
- **`EPUBParser` (`SwiftSoup`):**
  - Fail-closed `META-INF/encryption.xml` check: if present, parse XML; allow only IDPF (`http://www.idpf.org/2008/embedding`) and Adobe (`http://ns.adobe.com/pdf/enc#RC`) font obfuscation on resolved font resources, recording their canonical `entry.path` in `obfuscatedFontPaths`. Reject CSS/XHTML/images, unknown algorithms, or unreadable `encryption.xml` with `.drmProtected`.
  - Locate `.opf` from `META-INF/container.xml` (fallback: single unambiguous `.opf` in archive).
  - Parse `.opf` (BOM-stripped UTF-8 → UTF-16/CP1252/Latin-1 fallback): `dc:title` (fallback filename stem), `dc:creator`, `dc:language`, cover image (EPUB 3 `cover-image` → EPUB 2 `<meta name="cover">` → cover heuristic), manifest, full spine (retaining both `linear == true` and `linear == false`).
  - Parse TOC: EPUB 3 `nav.xhtml` (`<nav epub:type="toc">`) → EPUB 2 `toc.ncx` (`<navMap>`), matching each `href` + `#fragment` to `spineIndex`.
- **Tests:** path traversal, post-decode `%2F`/`%5C`/`%2E%2E`, literal `%` / `%20` round-trip, EPUB 2 & 3 parsing, `linear="no"` retention, missing TOC/title fallbacks, ambiguous case collision, DRM vs font obfuscation (CSS rejected, font allowed), bad CRC, lying size header, > 100 MB total, > 5,000 entries, mid-stream cancellation.

### Task 3: EPUB Repository and Revision-Bound Progress Store

**Files:** `apps/novels/Persistence/EPUB/EPUBRepository.swift`, `EPUBProgressStore.swift`, `apps/novelsTests/EPUBRepositoryTests.swift`.

- **`FileEPUBRepository`:**
  - `stageImport(from sourceURL:)`: checks source size <= 100 MB (with security-scoped access), copies to same-volume `epubsRoot/.staging-<uuid>/book.epub`, validates & parses `EPUBBook` (fresh `importId`), extracts optional cover (<= 5 MB), writes `metadata.json`, checks whether `epubsRoot/<slug>/` already exists (distinguishing `.none`, `.valid(book)`, `.corrupt(slug)` — never silently overwriting a corrupt folder). Cleans staging on any error/cancel.
  - `commitImport(_ staged:)`: moves staging into destination for new books, or uses same-volume `FileManager.replaceItem(at: destination, withItemAt: staging, backupItemName: nil, options: [], resultingItemURL: nil)` for confirmed overwrites (matching `FileBookRepository.save`; keeps destination intact if `replaceItem` fails, discards staging, and documents recovery limits per `docs/contracts/local-data.md`).
  - `discardImport(_ staged:)`, `listBooks()` / `listBooksInBackground()` (ignores hidden `.staging-*` and invalid folders), `book(slug:)`, `archiveURL(slug:)`, `deleteBook(slug:)`.
- **`EPUBProgressStore`:** `UserDefaults`-backed store for `[String: EPUBReadingPosition]` and `EPUBReadingSession?`. Restores saved position only when `saved.importId == book.importId` and `spineIndex` fits `spine.indices`; clears entry on delete and confirmed overwrite.
- **Tests:** stage → commit → list → delete lifecycle; > 100 MB source rejected before copy; valid & corrupt existing folder detection; cancel discards staging and preserves existing book; `EPUBProgressStore` ignores stale `importId`.

### Task 4: Offline Script-Disabled `WKWebView` EPUB Reader (iOS + Native macOS)

**Files:** `apps/novels/Features/EPUBReading/EPUBThemeCSS.swift`, `EPUBHTMLPreparer.swift`, `EPUBSchemeHandler.swift`, `EPUBWebView.swift`, `EPUBReaderViewModel.swift`, `EPUBReaderView.swift`, `EPUBContentsView.swift`, `apps/novelsTests/EPUBReaderCoreTests.swift`.

- **`EPUBThemeCSS` & `EPUBHTMLPreparer`:**
  - Generates CSS for all 5 `ReadingTheme` palettes, bundled `@font-face` (`novels-epub://fonts/<Filename>.ttf`) + system fonts, typography sizing, dark-mode text/background overrides, responsive images/SVG, and bordered horizontal-scroll tables (`.novels-table-wrap`).
  - Normalizes self-closing non-void XHTML tags (`<a id="x"/>` → `<a id="x"></a>`, `<div/>` → `<div></div>`, `<span/>` → `<span></span>`), injects only `<meta name="viewport">` + `<style id="novels-epub-theme">` (zero `<script>` tags), serves as `text/html; charset=utf-8` with strict CSP header.
- **`EPUBSchemeHandler`:**
  - Single serial background queue owning `EPUBArchive` (no concurrent file-handle races, no main-thread stalls) + `@MainActor` active-task registry ensuring zero callbacks after `webView(_:stop:)`.
  - Extracts `url.percentEncodedPath`, drops one leading `"/"`, resolves via Layer B → unified `EPUBArchive.lookup`, checks `book.obfuscatedFontPaths.contains(canonicalPath)` on the **resolved** entry (returns `404` so WebKit falls back cleanly regardless of casing).
- **`EPUBWebView` (`UIViewRepresentable` / `NSViewRepresentable`):**
  - `preferences.allowsContentJavaScript = false` on every load.
  - Isolated `WKContentWorld` bridge (`WKUserScript` + weak `WKScriptMessageHandler` `"novelsBridge"`): wraps tables, restores initial scroll/fragment, posts `ready`, then posts rAF-throttled (~16 ms) + `scrollend`/`touchend` scroll updates tagged with `generation`.
  - Single-use `pendingExpectedURL` allowlist cancels uninitiated navigations (including `<meta refresh>` to internal chapters); `didFinish` verifies active `WKNavigation` + `generation` before initializing bridge; `.linkActivated` routes internal `#anchor`/cross-chapter links (including `linear == false`) via ViewModel and opens `http`/`https` links in the system browser.
- **`EPUBReaderViewModel`, `EPUBReaderView`, `EPUBContentsView`:**
  - `loadGeneration` increments **only** on document load (never on background, `onDisappear`, TOC, or Settings).
  - Synchronously caches latest scroll progress received from bridge, debounces disk write (300 ms), and synchronously flushes the last native-received progress on chapter change, `scenePhase != .active`, and `onDisappear`.
  - Reuses `ReaderBottomSheet(settingsStore: settingsStore, viewModel: nil, ...)`. `EPUBContentsView` renders indented hierarchical TOC with fallback to `linearSpineIndices`.
- **Tests:** CSP directives, self-closing XHTML normalization, 5-theme CSS, `EPUBSchemeHandler` `stop` safety + `percentEncodedPath` literal `%`/`%20` + case-insensitive `obfuscatedFontPaths` 404, uninitiated navigation & stale `didFinish` rejection, rapid A → B → A generation gating, return-without-reload continuing to save, and synchronous flush of last received scroll.

### Task 5: Library Quick Filter, Overwrite Dialog, and Safe "Open With" Wiring

**Files:** `apps/novels/App/Router.swift`, `apps/novels/App/AppRoot.swift`, `apps/novels/Features/Import/AddBookView.swift`, `apps/novels/Features/Reading/ReaderView.swift`, `ReaderViewModel.swift`, `apps/novels/Features/Library/LibraryViewModel.swift`, `LibraryView.swift`, `EPUBInfoSheet.swift`, `apps/novelsTests/LibraryEPUBIntegrationTests.swift`.

- **Error-isolated `LibraryViewModel`:**
  - Loads ZIP and EPUB repos independently in parallel; an error in one repo preserves the other repo's books.
  - `LibraryFilter` (`"Tất cả"` / `"Truyện"` / `"Sách EPUB"`) and type-qualified `LibraryItem.id` (`"novel:\(id)"` / `"epub:\(id)"`).
  - `EPUBImportPhase` (`.idle`, `.staging`, `.awaitingOverwrite(staged)`, `.committing`) + bidirectional modal guard: blocks new `.onOpenURL` before staging when a Library modal or import is active, disables Library actions/modals while import is busy, and cleans up staging once on any non-confirm alert dismissal.
  - Deleting an EPUB touches only `epubs/<slug>/` and `EPUBProgressStore`, never ZIP books, AI cache, or ZIP sessions.
- **Safe "Open With" & single-active-session invariant (`Router` + `AppRoot` + `ReaderView`):**
  - Opening ZIP clears EPUB `onScreen = false`; opening EPUB clears ZIP `onScreen = false`.
  - `Router.isBlockingZIPImport` prevents `.onOpenURL` from popping locked `AddBookView`.
  - Unified `Router.handleExternalEPUBOpen` handles both cold-launch orders (`.onOpenURL` before or after `restoreInitialRoute()`), unwinding to Library and clearing both `onScreen` flags so a stale ZIP session never wins the next normal relaunch.
  - `ReaderView.openReader()` checks `router.path.contains(.reading(bookId: bookId))` after `await progressOnOpen(...)` before calling `onAppear`, preventing a late async callback from setting ZIP `onScreen = true`.
- **UI (`LibraryView`, `EPUBInfoSheet`):** toolbar `+` menu (`"Từ danh mục"` / `"Nhập tệp EPUB..."`), segmented filter bar, `"EPUB"` row badge, `"Ghi đè sách?"` alert (`"Ghi đè"` / `"Hủy"`), Info sheet (with optional cover) and Delete confirmation.
- **Tests:** same-slug ZIP + EPUB coexistence & delete isolation, single-repo error isolation, quick filter, bidirectional modal lock + single-cleanup alert dismiss, cold/warm "Open With" both arrival orders + late ZIP callback guard + locked `AddBookView` guard + TOC/Settings preserving `onScreen`.

### Task 6: Canonical Docs, ADR, and Full Verification

**Files:** `docs/decisions/epub-reader.md`, `docs/decisions/index.md`, `docs/decisions/local-persistence.md`, `ARCHITECTURE.md`, `SECURITY.md`, `docs/contracts/local-data.md`, `docs/product/business-rules.md` (scope `BR-01` exception & `BR-02` to Catalog ZIP), `docs/design/navigation.md`, `docs/design/screens.md`, `docs/product/overview.md`, `docs/product/functional-specs/book-library.md`, `docs/product/functional-specs/book-import.md`, `tasks/task-epub-reader.md`.

- Format touched Swift files, run `./init.sh --quick`, then full `./init.sh` (format, strict lint, iPhone 17 Pro iOS 26.5 Simulator build, unsigned native macOS build, all `novelsTests`) plus clean lockfile resolution check.

## 4. Manual Smoke Checklist & Coverage Limits

`./init.sh` does not cover iOS/macOS 26.0 runtime, signed sandboxed Mac Finder/entitlement behavior, or live-network WebKit checks. Verify manually on device/signed build before release:

- [ ] **Live-network test (Wi-Fi ON):** EPUB with `<script>`, external `<img>`/`<link>`, local CSS/image/font, and external `<a href="https://...">` → zero scripts run, zero outbound load requests, local assets render, tapped external link opens system browser.
- [ ] **Real EPUBs (iPhone & signed Mac):** EPUB 2, EPUB 3 (bold/italic/tables/images/footnotes), messy web EPUB, DRM EPUB (rejected cleanly).
- [ ] **Overwrite & "Open With":** cold/warm "Open With", locked `AddBookView`, cancel vs confirm overwrite.
- [ ] **Reading UX:** 5 themes + bundled fonts, horizontal table scroll on iPhone, rapid chapter switch, background/TOC return without reload, scroll-to-background position delta, and ZIP novel regression check.
