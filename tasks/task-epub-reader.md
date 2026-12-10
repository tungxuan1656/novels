# Dedicated Local EPUB Reader

- Status: done
- Owner: Coding agent
- Required to start: user approval of [execution plan](../docs/plans/task-epub-reader.md)
- Required to integrate/release: full `./init.sh` verification, lockfile resolution check, and signed iPhone/Mac manual smoke checks

## Scope and Non-Goals

Add a dedicated, offline-first local EPUB book reader for iPhone (iOS 26.0+) and native Mac (macOS 26.0+) alongside the existing ZIP novel pipeline.

- **In scope:**
  - SwiftPM dependencies `weichsel/ZIPFoundation` (`>= 0.9.21`) and `scinfu/SwiftSoup` (`>= 2.11.0`) tracked via committed `Package.resolved` (`.gitignore` negation rule).
  - Local `.epub` import via Library `+` menu (`.fileImporter`) and system "Open With" (`.onOpenURL`, `CFBundleDocumentTypes` using built-in `UTType.epub`, macOS `com.apple.security.files.user-selected.read-only`), leaving source files untouched.
  - Same-volume staging (`epubs/.staging-<uuid>/`), `"Ghi đè sách?"` overwrite confirmation (`"Ghi đè"` / `"Hủy"`), `FileManager.replaceItem` overwrite (matching `FileBookRepository`), and `importId: UUID` revision-bound reading positions.
  - Separate storage under `Application Support/novels/epubs/<slug>/` (`book.epub`, `metadata.json`, optional cover), tolerant EPUB 2/3 parsing (`nav.xhtml`, `toc.ncx`, `linear="no"` links/TOC), 100 MB / 5,000-entry / CRC / path-traversal checks, and fail-closed `META-INF/encryption.xml` DRM rejection (font-only obfuscation skipped cleanly in v1).
  - Offline, script-disabled `EPUBReaderView` (`WKWebView` + serialized `stop`-safe `WKURLSchemeHandler` `novels-epub://` + `allowsContentJavaScript = false` + strict CSP + private `WKContentWorld` bridge + app-initiated load allowlist + document-load-only generation + shared `ReaderBottomSheet(viewModel: nil)` + nested `EPUBContentsView`).
  - Error-isolated `LibraryView` with quick filter (`"Tất cả"` / `"Truyện"` / `"Sách EPUB"`), bidirectional import/modal lock, single-active-session "Open With" coordination (including a route-activity guard against late async ZIP `ReaderView.openReader` callbacks), EPUB info sheet, and independent EPUB delete.
  - Focused unit tests, canonical ADR/doc updates (scoping `BR-01`/`BR-02` to Catalog ZIP), and full `./init.sh` verification.
- **Non-goals:**
  - No changes to ZIP novel storage, AI Rewrite, Bilingual, TTS, Prefetch, SQLite AI cache, or iCloud reading progress sync.
  - No remote catalog EPUB downloads, DRM decryption, font de-obfuscation, interactive JS EPUBs, fixed-layout spreads, EPUB AI/iCloud sync, highlights, bookmarks, or horizontal pagination.
  - No SwiftData, Core Data, Keychain, or local HTTP server.

## Acceptance

- [x] `ZIPFoundation` (`>= 0.9.21`) and `SwiftSoup` (`>= 2.11.0`) resolve from committed `Package.resolved` and build cleanly for iOS Simulator 26.5 and unsigned native macOS.
- [x] Local `.epub` import works from Files/Finder picker and "Open With" without altering the source file, enforces 100 MB / 5,000-entry / CRC / path-traversal / fail-closed DRM checks, and handles real-world EPUB 2 & 3 files cleanly.
- [x] Duplicate-slug import prompts `"Ghi đè sách?"` (`"Ghi đè"` / `"Hủy"`); cancel or failure discards staging and keeps the existing book intact; `importId` prevents old positions from applying to overwritten books.
- [x] "Open With" coordinates safely across cold/warm launches (preserving single-active-session invariant and guarding late async ZIP callbacks), never pops locked `AddBookView`, and respects Library modal locks.
- [x] `LibraryView` provides `"Tất cả"` / `"Truyện"` / `"Sách EPUB"` quick filtering, isolates ZIP vs EPUB load errors, handles identical slugs cleanly, and deletes EPUBs without affecting ZIP novels or caches.
- [x] `EPUBReaderView` disables book JavaScript, isolates its bridge in a private `WKContentWorld`, enforces strict CSP and app-initiated navigation allowlist, serializes archive I/O safely across `stop`, preserves formatting (bold, italic, tables, images, footnotes, nested TOC), shares 5 themes & typography, and saves/restores the last native-received scroll position without breaking on background/TOC return.
- [x] Focused unit tests, canonical docs/ADR, and full `./init.sh` pass; manual device/live-network coverage limits are recorded.

## Sources

- [Architecture map](../ARCHITECTURE.md) · [Security](../SECURITY.md)
- [Local persistence ADR](../docs/decisions/local-persistence.md) · [EPUB reader ADR](../docs/decisions/epub-reader.md) · [Local data contract](../docs/contracts/local-data.md)
- [Business rules](../docs/product/business-rules.md) · [Verification policy](../docs/decisions/verification.md)
- [Navigation](../docs/design/navigation.md) · [Screens](../docs/design/screens.md)

## Plan

[Execution plan](../docs/plans/task-epub-reader.md).

## Verification and Handoff

- **Lockfile check (pass):**
  - `git check-ignore -v --no-index apps/novels.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` matched `.gitignore:32:!apps/novels.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
  - `xcodebuild -resolvePackageDependencies -onlyUsePackageVersionsFromResolvedFile -project apps/novels.xcodeproj -scheme novels` resolved `ZIPFoundation @ 0.9.21` and `SwiftSoup @ 2.14.8`.
- **Full verification after review fixes (`./init.sh`, pass, exit 0):**
  - `swiftformat --lint apps --verbose` — pass.
  - `swiftlint lint --strict` — 0 violations, 0 serious across 136 files.
  - `xcodebuild build -project apps/novels.xcodeproj -scheme novels -destination "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5" -quiet` — pass.
  - `xcodebuild build -project apps/novels.xcodeproj -scheme novels -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO -quiet` — pass.
  - `xcodebuild test -project apps/novels.xcodeproj -scheme novels -destination "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5" -only-testing:novelsTests -parallel-testing-enabled NO -quiet` — pass (all existing suites + 34 EPUB tests across `EPUBPathResolverTests`, `EPUBParserTests`, `EPUBSecurityValidationTests`, `EPUBRepositoryTests`, `EPUBReaderCoreTests`, `LibraryEPUBIntegrationTests`, including live WebKit `WKContentRuleList` compilation).
- **Handoff state:** Initial implementation committed at `ac7c4c3` on branch `task/epub-reader`; review hardening fixes and regression tests are currently uncommitted on top of `ac7c4c3`. No commit or push performed for the fix set.
- **Coverage limits (manual release gate):** Automated simulator checks and the unsigned macOS build do not verify iOS/macOS 26.0 minimum-OS runtime, signed sandboxed Mac Finder/"Open With"/entitlement handoff, live-network (Wi-Fi ON) WebKit isolation (including `dns-prefetch`/`preconnect`), or real-device scroll-to-background position delta. Run the manual smoke checklist in [execution plan §4](../docs/plans/task-epub-reader.md#4-manual-smoke-checklist--coverage-limits) on signed iPhone and Mac builds before release.
