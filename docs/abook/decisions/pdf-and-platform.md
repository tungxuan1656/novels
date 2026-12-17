# ADR — Native PDF Reader, Platform Scope, and Localization (`abook`)

- **Date:** 2026-12-17
- **Status:** Accepted
- **Scope:** PDF stack, Apple device families, bundle identity, and UI localization baseline for `abook`.

## Context

`abook` targets active study of `.epub` and `.pdf` books alongside an AI chat/quiz panel. Reading technical PDFs and using a side-by-side AI panel are primary workflows on iPad and Mac as well as iPhone. The app launches with Vietnamese UI but must stay easy to localize into English or other languages later without rewriting views.

## Decision

- **Bundle & signing identity:** Bundle ID `com.tungxuan.abook`, display name `"ABook"`, Apple development team `B52J6U3Y4P`.
- **Platforms & layout:** Single native SwiftUI app target for **iPhone, iPad, and Mac**:
  - `IPHONEOS_DEPLOYMENT_TARGET = 26.0`, `MACOSX_DEPLOYMENT_TARGET = 26.0`.
  - `TARGETED_DEVICE_FAMILY = "1,2"` (iPhone + iPad), native macOS (no Mac Catalyst).
  - Regular-width iPad and macOS share one split-view layout (reader canvas + collapsible AI Study `.inspector` using standard SwiftUI sizing, no hardcoded pixel widths; TOC / Outline opens as a pushed route in the navigation stack). Compact iPhone and narrow iPad windows present the AI Study `.inspector` as a sheet and push TOC / Outline onto the navigation stack.
- **Native PDF (`PDFKit`):** Use Apple's built-in `PDFKit` (`PDFDocument`, `PDFView`, `PDFOutline`) for import validation, original-page rendering (chrome darkens with theme; no page color inversion in v1), zoom, text selection, outline navigation, and on-demand plain-text extraction for offline search and `pi-mobile` tools. Add zero third-party PDF dependencies. Reject password-locked PDFs and enforce a provisional 200 MiB (`200 * 1024 * 1024` bytes) pre-copy import/disk budget (revisit with large real samples; not a PDF memory-safety guarantee).
- **Localization-ready Vietnamese UI:** Author all UI copy in Vietnamese as the base language inside Xcode String Catalog (`apps/abook/Resources/Localizable.xcstrings`) using semantic keys rather than scattered raw string literals. Code, comments, logs, and docs stay in English.

## Alternatives

| Option | Reason not chosen |
|---|---|
| iPhone + Mac only | Excludes iPad, the most natural form factor for split-screen PDF/EPUB reading + AI study |
| Third-party PDF SDK (PDFium, PSPDFKit) | Heavy binary size, licensing/maintenance cost; `PDFKit` already covers rendering, selection, outline, and text extraction natively on iOS/iPadOS/macOS |
| Hardcoded Vietnamese literals in SwiftUI views | Cheap upfront but painful to extract later when adding English localization |

## Consequences

- `abook` requires zero third-party dependencies for PDF handling.
- Scanned image-only PDFs without an embedded text layer remain readable visually, while text search and `book_read` explicitly report no extractable text (OCR out of scope in v1).
- Verification in `init.sh` covers iOS Simulator (iPhone/iPad) and unsigned native macOS builds.

## Links

- Overview: [overview.md](../product/overview.md)
- Reading spec: [library-and-reading.md](../product/library-and-reading.md)
- UI & Layout: [navigation-and-screens.md](../design/navigation-and-screens.md)
