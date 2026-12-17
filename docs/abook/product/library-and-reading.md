# Library and Reading — ABook (`abook`)

> Local `.epub` and `.pdf` import, library management, offline reading, and whole-book search. Overview → [overview.md](./overview.md). Domain → [domain-model.md](./domain-model.md). UI → [navigation-and-screens.md](../design/navigation-and-screens.md).

## 1. Local Import Flow

1. User triggers import from the Library `+` action (`.fileImporter` accepting `UTType.epub` and `UTType.pdf`) or opens an `.epub` / `.pdf` via system "Open With" (`.onOpenURL`). Import is local per device.
2. System blocks concurrent imports and copies the file read-only into same-volume staging.
3. Format validation runs:
   - **EPUB:** Enforces 100 MiB source/uncompressed cap (`100 * 1024 * 1024` bytes), 5,000-entry cap, path-traversal checks, CRC32 verification on all yielded entries, fail-closed `META-INF/encryption.xml` (font-only OCF obfuscation allowed, DRM rejected), and OPF/spine/TOC parsing. See [EPUB ADR](../decisions/epub-reader.md).
   - **PDF:** Enforces a **provisional 200 MiB (`200 * 1024 * 1024` bytes) pre-copy import/disk budget** (revisit with large real-world samples; this is a disk budget, not a PDF memory-safety guarantee), validates `PDFDocument(url:)` opens cleanly, rejects encrypted PDFs that fail unlock (`isLocked == true`), and extracts title/author metadata, page count, and outline without eagerly extracting full text of all pages at import. See [PDF & Platform ADR](../decisions/pdf-and-platform.md).
4. If no book with the same `bookKey` (`<format>:<slug>`) exists, commit immediately, refresh Library, and show confirmation toast.
5. If a matching `bookKey` exists, show overwrite confirmation (`"Ghi đè sách?"` / `"Ghi đè"` / `"Hủy"`). Confirm replaces via same-volume `replaceItem`, assigns a new `importId`, resets `ReadingPosition`, and marks prior-revision chat sessions read-only; cancel discards staging.

## 2. Existing Novels EPUB Cutover Boundary

- `abook` NEVER reads `Application Support/novels/epubs/`. Users import `.epub` files directly into `abook`.
- Single-owner install: Phase 1 cleanly removes EPUB support from `novels` without in-app migration notices or export flows (reinstall/re-import into `abook` is sufficient). This section is scrubbed at Phase 1 closure.

## 3. Library Rules

- Scans `epubs/` and `pdfs/` repositories independently off the main thread. A failure in one repository preserves the other's loaded list.
- Shows a quick filter (`"Tất cả"` / `"EPUB"` / `"PDF"`) when both formats exist; each row shows cover/icon, title, author, format badge, and chapter/page count.
- Swipe (iPhone/iPad) or context menu (iPad/Mac) exposes Info and Delete.
- Delete requires confirmation and removes the book folder, `ReadingPosition`, and linked `StudySession` rows. If session cleanup fails, surface an explicit error rather than claiming deletion completed cleanly.

## 4. Reading Behavior

### EPUB Reader

- Migrated directly from `novels`'s hardened EPUB stack (`ZIPFoundation`, `SwiftSoup`, offline script-disabled `WKWebView` + `WKURLSchemeHandler` using `abook-epub://`, strict CSP, fail-closed `WKContentRuleList`, isolated `WKContentWorld` bridge).
- Preserves rich HTML formatting, tables, images, internal footnotes, and nested TOC (capped at depth 16, 5,000 items, spine fallback).
- Applies the 5 reading themes (`Sách`, `Xanh dịu`, `Xanh lam`, `Đêm`, `AMOLED`), typography (`font`, `fontSize`, `lineHeight`), and EPUB paragraph alignment (`original`, `left`, `justified`).
- Saves committed `ReadingPosition` `(spineIndex, scrollProgress)` bound to `importId`; external `http`/`https` links open in the system browser after explicit tap.

### PDF Reader

- Uses Apple native `PDFKit` (`PDFView` wrapped for SwiftUI on iOS/iPadOS and macOS) — zero third-party PDF dependencies.
- Supports continuous vertical scroll and fit-width/pinch zoom, native text selection (with `"Hỏi AI"` action subject to Spoiler Guard), and native `PDFOutline` navigation (falling back to page numbers when no outline exists).
- Keeps PDF page content in its **original rendering**; reading theme/dark mode darkens app chrome only (no PDF color inversion in v1).
- Saves committed `ReadingPosition` `(pageIndex, verticalOffset)` bound to `importId`.

## 5. Whole-Book Offline Search & Return Bar

- Opens from the Reader toolbar or `⌘F` as a sheet without unmounting the active reader.
- Scans offline across the active book:
  - **EPUB:** Reuses `EPUBTextProjection` across readable spine HTML items (same UTF-16 locator bridge for jumping in place).
  - **PDF:** Scans `PDFDocument.page(at:)?.string` sequentially with live progress and cancellation support.
- Case-insensitive by default with the `ăá` diacritic-matching toggle (on by default; off folds Vietnamese diacritics and `đ`/`Đ`), capped at 500 results.
- Selecting a match jumps in place **without committing `ReadingPosition`** (and therefore without advancing Spoiler Guard) and reveals the Kindle-style return bar (`↩`, `Kết quả`, `Ở lại đây`). Returning restores the origin; tapping `"Ở lại đây"` commits the new `ReadingPosition`.

## 6. Acceptance

- [ ] Importing valid `.epub` and `.pdf` files works offline per device via Files/Finder and "Open With" (`Info.plist` UTType registration verified for `abook`; EPUB UTType removed from `novels`).
- [ ] Overwrite confirmation protects existing `bookKey`s; delete removes book files, position, and linked study sessions after confirmation (or surfaces cleanup failure explicitly).
- [ ] EPUB renders offline with zero outbound network requests and passes migrated EPUB security/parser/bridge tests; mixed ZIP/EPUB search tests are cleanly split between `novelsTests` and `abookTests`.
- [ ] PDF renders original pages with `PDFKit`, restores page position, navigates via outline/page number, and supports text selection.
- [ ] Offline whole-book search finds matches in both EPUB and PDF and returns to the pre-search spot via the return bar without advancing committed progress while peeking.

## Links

- Overview: [overview.md](./overview.md) · Domain: [domain-model.md](./domain-model.md)
- EPUB ADR: [epub-reader.md](../decisions/epub-reader.md) · PDF ADR: [pdf-and-platform.md](../decisions/pdf-and-platform.md)
- Local data: [local-data.md](../contracts/local-data.md)
