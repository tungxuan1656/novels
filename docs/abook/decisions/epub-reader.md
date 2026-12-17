# ADR — Dedicated Local EPUB Reader (`abook`)

- **Date:** 2026-12-10
- **Status:** Accepted
- **Scope:** Local EPUB import, storage, offline reading, and text extraction for search/AI tools in `abook` on iPhone, iPad (iOS/iPadOS 26.0+), and native Mac (macOS 26.0+).

## Context

General `.epub` books contain rich formatting (bold, italic, headings, blockquotes, lists, tables, embedded images/SVG, cover art, internal footnotes, and nested tables of contents) and are a primary format for active reading and study alongside PDFs.

## Decision

Use a dedicated, offline-first EPUB pipeline inside `abook`:

- **Dependencies (SwiftPM, MIT, pure Swift, iOS + iPadOS + native macOS):** `weichsel/ZIPFoundation` (`>= 0.9.21`) for archive reading/validation and `scinfu/SwiftSoup` (`>= 2.11.0`) for tolerant XML/HTML parsing and `EPUBTextProjection`, pinned in `apps/abook.xcodeproj`'s `Package.resolved`.
- **Storage:** Store intact `.epub` archives and parsed metadata under `Application Support/abook/epubs/<slug>/` (`book.epub`, `metadata.json`, optional extracted `cover.<ext>`). Persist local reading positions bound to per-import `importId: UUID` in `UserDefaults` (`ABOOK_POSITIONS_V1`).
- **Offline script-disabled rendering:** Render EPUB spine chapters in `EPUBReaderView` via cross-platform `WKWebView` + `WKURLSchemeHandler` (`abook-epub://`) with:
  - `preferences.allowsContentJavaScript = false` on every load.
  - Strict explicit-directive CSP (`default-src 'none'; script-src 'none'; style-src abook-epub: 'unsafe-inline'; img-src abook-epub: data:; font-src abook-epub: data:; connect-src 'none'; ...`), `<base>`, `<meta http-equiv="refresh">`, and `<link>` network-hint (`dns-prefetch`/`preconnect`/`prefetch`/`prerender`) stripping in `EPUBHTMLPreparer`, plus a fail-closed `WKContentRuleList` blocking outbound network subresources and child frames before first load.
  - App bridge (`WKUserScript`) isolated inside a private `WKContentWorld` (`com.tungxuan.abook.epubBridge`).
  - Serialized background archive I/O (`com.tungxuan.abook.epub.scheme-io`) with strict `WKURLSchemeHandler.stop` cancellation safety, spine MIME + HTML extension fallback, and single percent-decoding.
  - Single-use app-initiated navigation allowlist blocking unexpected auto-navigation; explicit user-tapped `http`/`https` links open in the system browser.
- **Archive integrity, TOC bounds & DRM:** Enforce a 100 MiB (`100 * 1024 * 1024` bytes) pre-copy source/uncompressed cap, 5,000-entry cap, path-traversal checks, and streaming uncompressed byte + CRC32 verification on all entries yielded by `ZIPFoundation`. Cap TOC nesting depth (`16`) and item count (`5,000`) with spine fallback. Parse `META-INF/encryption.xml` fail-closed (`shouldResolveExternalEntities = false`), accepting only EPUB OCF IDPF/Adobe font obfuscation on non-spine font resources (skipped via 404 fallback) and rejecting DRM or malformed XML.
- **Text extraction for Search & AI Tools:** Reuse `EPUBTextProjection` (`SwiftSoup`) so offline whole-book search and `pi-mobile` read tools (`book_read`, `book_search`) see exact, deterministic plain text per spine chapter.

## Alternatives Considered

| Option | Reason not chosen |
|---|---|
| `readium/swift-toolkit` | `EPUBNavigatorViewController` is UIKit-only (`UIViewController`) and breaks native macOS support |
| `witekbobrowski/EPUBKit` | Unmaintained transitive ZIP dependency and lacks HTML rendering |
| Custom HTML parser / renderer | High risk for malformed EPUB 2/3 XHTML compared to `SwiftSoup` + hardened script-disabled `WKWebView` |

## Consequences

- `abook` ships a hardened, test-covered offline EPUB reader across iPhone, iPad, and native macOS.
- The EPUB WebView (`abook-epub://`, script-disabled) remains strictly separate from the hidden `pi-mobile` WebView (`abook-pi://`).

## Manual Release Smoke Checklist

Automated simulator tests and unsigned macOS builds do not cover signed sandboxing or live-network WebKit checks. Before release, verify on signed iPhone/iPad and Mac builds:

- **Live-network isolation (Wi-Fi ON):** Load an EPUB containing `<script>`, external `<img>`/`<link>` (including `dns-prefetch`/`preconnect`), local CSS/image/font, and external `<a href="https://...">` — confirm zero scripts run, zero outbound subresource requests fire, local assets render, and tapping the external link opens the system browser.
- **Real EPUB corpus:** Open EPUB 2, EPUB 3 (bold/italic/tables/images/footnotes), messy web EPUB, and DRM EPUB (rejected cleanly).
- **Overwrite & "Open With":** Verify cold and warm "Open With" (including signed sandboxed Mac Finder handoff) plus cancel vs confirm overwrite behavior.
- **Two-window iPad:** Open two scenes side by side, import/overwrite/delete in Window B while Window A is at Library or reading, and verify Window A refreshes cleanly without mixing EPUB revisions or clearing Window B's resume session.
- **Reading UX:** Check all 5 themes and bundled fonts, horizontal table scrolling on iPhone, rapid chapter switches, background/TOC return without reload, and real-device scroll-to-background position delta.

## Links

- Monorepo boundaries: [monorepo-app-split.md](./monorepo-app-split.md)
- Reading spec: [library-and-reading.md](../product/library-and-reading.md)
- Local data: [local-data.md](../contracts/local-data.md)
- Security: [SECURITY.md](../../../SECURITY.md)
