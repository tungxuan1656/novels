# ADR — Dedicated Local EPUB Reader

- **Date:** 2026-12-10
- **Status:** Accepted
- **Scope:** Local EPUB import, storage, and offline reading alongside the existing ZIP novel reader on iPhone (iOS 26.0+) and native Mac (macOS 26.0+).

## Context

Novels renders pre-converted ZIP novels as plain-text paragraphs in `SwiftUI.Text` to support AI Rewrite, Bilingual English learning, TTS, prefetch, and iCloud paragraph sync. Users also want to read general local `.epub` books that contain rich formatting (bold, italic, headings, blockquotes, lists, tables, embedded images/SVG, cover art, internal footnotes, and nested tables of contents) without pre-converting them or risking regressions to the ZIP novel pipeline.

## Decision

Keep the ZIP novel pipeline unchanged and add a dedicated local EPUB reader pipeline:

- **Dependencies (SwiftPM, MIT, pure Swift, iOS + native macOS):** `weichsel/ZIPFoundation` (`>= 0.9.21`) for archive reading/validation and `scinfu/SwiftSoup` (`>= 2.11.0`) for tolerant XML/HTML parsing, pinned in the tracked Xcode lockfile `apps/novels.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
- **Storage:** Store intact `.epub` archives and parsed metadata under `Application Support/novels/epubs/<slug>/` (`book.epub`, `metadata.json`, optional extracted `cover.<ext>`), completely separate from `Application Support/novels/books/`. Persist local EPUB reading positions (`EPUB_POSITIONS_V1`, bound to per-import `importId: UUID`) and active resume session (`EPUB_READING_SESSION`) in `UserDefaults`.
- **Offline script-disabled rendering:** Render EPUB spine chapters in `EPUBReaderView` via cross-platform `WKWebView` + `WKURLSchemeHandler` (`novels-epub://`) with:
  - `preferences.allowsContentJavaScript = false` on every load.
  - Strict explicit-directive CSP (`default-src 'none'; script-src 'none'; style-src novels-epub: 'unsafe-inline'; img-src novels-epub: data:; font-src novels-epub: data:; connect-src 'none'; ...`), `<base>`, `<meta http-equiv="refresh">`, and `<link>` network-hint (`dns-prefetch`/`preconnect`/`prefetch`/`prerender`) stripping in `EPUBHTMLPreparer`, plus a fail-closed `WKContentRuleList` blocking outbound network subresources and child frames before first load.
  - App bridge (`WKUserScript` + `"novelsBridge"`) isolated inside a private `WKContentWorld`.
  - Serialized background archive I/O with strict `WKURLSchemeHandler.stop` cancellation safety (independent cancellation token, no closure retain cycles), spine MIME + HTML extension fallback, and `URLComponents.percentEncodedPath` single-decoding.
  - Single-use app-initiated navigation allowlist blocking unexpected auto-navigation (`<meta refresh>`) and surfacing load errors with retry; explicit user-tapped `http`/`https` links open in the system browser.
- **Archive integrity, TOC bounds & DRM:** Rely on `ZIPFoundation` (`>= 0.9.21`) with a 100 MB pre-copy source cap, 5,000-entry loop cap, path-traversal checks (including directories and hygiene entries), and streaming uncompressed byte + CRC32 verification on all entries yielded by `ZIPFoundation`. We intentionally avoid a custom binary EOCD/ZIP64 parser so real-world EPUBs and future `ZIPFoundation` upgrades are not coupled to library internals (accepted trade-off: if `ZIPFoundation`'s iterator terminates early on a corrupt tail or encrypted ZIP entry, entries after the stop point are not seen). Cap TOC nesting depth (`16`) and item count (`5,000`) with spine fallback. Parse `META-INF/encryption.xml` fail-closed via Foundation `XMLParser` (`shouldResolveExternalEntities = false`), accepting only EPUB OCF IDPF/Adobe font obfuscation on verified non-spine font resources (skipped via 404 fallback in v1) and rejecting empty roots, malformed XML, or other encryption.
- **Overwrite & Library UX:** Local import only (`.fileImporter` + system "Open With" using system `UTType.epub`), prompting `"Ghi đè sách?"` before replacing an existing EPUB via same-volume `FileManager.replaceItem`. `LibraryView` adds a quick filter (`"Tất cả"` / `"Truyện"` / `"Sách EPUB"`).

## Alternatives Considered

| Option | Reason not chosen |
|---|---|
| `readium/swift-toolkit` | `EPUBNavigatorViewController` is UIKit-only (`UIViewController`) and `Package.swift` targets `.iOS("15.0")` only, breaking the native macOS build. |
| `witekbobrowski/EPUBKit` | Transitively depends on unmaintained `marmelroy/Zip` (C `minizip` Swift 6 friction) and focuses primarily on EPUB 2 NCX without HTML rendering. |
| Normalizing EPUB into plain-text ZIP novels | Strips tables, bold/italic, images, and rich book formatting needed for general EPUB reading. |

## Consequences

- ZIP novels remain WebKit-free and unaffected in storage, AI cache, or iCloud sync.
- Keeping original `.epub` archives intact with `SwiftSoup` available leaves future EPUB AI/Bilingual support cleanly additive without re-import.
- Updating `local-persistence.md` scope note and `ARCHITECTURE.md` records the first approved SwiftPM dependencies (`ZIPFoundation`, `SwiftSoup`) and offline EPUB `WKWebView` boundary.

## Links

- Architecture: `../../ARCHITECTURE.md` · Security: `../../SECURITY.md`
- Local data: `../contracts/local-data.md` · Persistence: `local-persistence.md` · Business rules: `../product/business-rules.md`
- Task & plan: `../../tasks/task-epub-reader.md`, `../plans/task-epub-reader.md`
