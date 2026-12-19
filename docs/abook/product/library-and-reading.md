# Library and Reading — ABook (`abook`)

> Local `.epub` and `.pdf` import, library management, offline reading, and whole-book search. Overview → [overview.md](./overview.md). Domain → [domain-model.md](./domain-model.md). UI → [navigation-and-screens.md](../design/navigation-and-screens.md).

## 1. Local Import Flow

1. User triggers import from the Library `+` action (`.fileImporter` accepting `UTType.epub` and `UTType.pdf`) or opens an `.epub` / `.pdf` via system "Open With" (`.onOpenURL`). Import is local per device.
2. System blocks concurrent imports and copies the file read-only into same-volume staging.
3. Format validation runs:
   - **EPUB:** Enforces 100 MiB source/uncompressed cap (`100 * 1024 * 1024` bytes), 5,000-entry cap, path-traversal checks, CRC32 verification on all yielded entries, fail-closed `META-INF/encryption.xml` (font-only OCF obfuscation allowed, DRM rejected), and OPF/spine/TOC parsing. See [EPUB ADR](../decisions/epub-reader.md).
   - **PDF:** Enforces a **provisional 200 MiB (`200 * 1024 * 1024` bytes) pre-copy import/disk budget** (revisit with large real-world samples; this is a disk budget, not a PDF memory-safety guarantee), validates `PDFDocument(url:)` opens cleanly, rejects encrypted PDFs that fail unlock (`isLocked == true`), and extracts title/author metadata, page count, and outline without eagerly extracting full text of all pages at import. See [PDF & Platform ADR](../decisions/pdf-and-platform.md).
4. If no book with the same `bookKey` (`<format>:<slug>`) exists, commit immediately, refresh Library, and show confirmation toast.
5. If a matching `bookKey` exists, show overwrite confirmation (`"Ghi đè sách?"` / `"Ghi đè"` / `"Hủy"`) warning that reading progress, saved highlights/notes, and guided study records will be permanently deleted. Confirm replaces via same-volume `replaceItem`, assigns a new `importId`, resets `ReadingPosition`, and marks prior-revision chat attachments read-only; cancel discards staging.

## 2. Library Rules

- Scans `epubs/` and `pdfs/` repositories independently off the main thread. A failure in one repository preserves the other's loaded list.
- Shows a quick filter (`"Tất cả"` / `"EPUB"` / `"PDF"`) when both formats exist and supports `.searchable` filtering by title and author (case- and diacritic-insensitive); each row shows cover/icon, title, author, format badge, and chapter/page count.
- Swipe (iPhone/iPad) or context menu (iPad/Mac) exposes Info and Delete.
- Delete requires confirmation (warning that saved highlights, notes, and guided study records are permanently deleted) and removes the book folder and its `ReadingPosition` after stopping any active AI turn targeting that book; existing study conversations are preserved with a missing-book indicator (`"Sách không còn trên máy"`).

## 3. Reading Behavior

EPUB-only read aloud: [VieNeu-TTS settings, player, and release checks](./epub-read-aloud.md).

### EPUB Reader

- Uses a hardened offline EPUB stack (`ZIPFoundation`, `SwiftSoup`, script-disabled `WKWebView` + `WKURLSchemeHandler` using `abook-epub://`, strict CSP, fail-closed `WKContentRuleList`, isolated `WKContentWorld` bridge).
- Preserves rich HTML formatting, tables, images, internal footnotes, and nested TOC (capped at depth 16, 5,000 items, spine fallback).
- Applies the 5 reading themes (`Sách`, `Xanh dịu`, `Xanh lam`, `Đêm`, `AMOLED`), typography (`font`, `fontSize`, `lineHeight`), and EPUB paragraph alignment (`original`, `left`, `justified`).
- Saves committed `ReadingPosition` `(spineIndex, scrollProgress)` bound to `importId`; external `http`/`https` links open in the system browser after explicit tap.

### PDF Reader

- Uses Apple native `PDFKit` (`PDFView` wrapped for SwiftUI on iOS/iPadOS and macOS) — zero third-party PDF dependencies.
- Supports continuous vertical scroll and fit-width/pinch zoom, native text selection for highlighting and notes, and native `PDFOutline` navigation (falling back to page numbers when no outline exists).
- Keeps PDF page content in its **original rendering**; reading theme/dark mode darkens app chrome only (no PDF color inversion in v1).
- Saves committed `ReadingPosition` `(pageIndex, verticalOffset)` bound to `importId`.

## 4. Whole-Book Offline Search & Return Bar

- Opens from the Reader toolbar or `⌘F` as a sheet without unmounting the active reader.
- Scans offline across the active book:
  - **EPUB:** Reuses `EPUBTextProjection` across readable spine HTML items (same UTF-16 locator bridge for jumping in place).
  - **PDF:** Scans `PDFDocument.page(at:)?.string` sequentially with live progress and cancellation support.
- Case-insensitive by default with the `ăá` diacritic-matching toggle (on by default; off folds Vietnamese diacritics and `đ`/`Đ`), capped at 500 results.
- Selecting a match jumps in place **without committing `ReadingPosition`** (and therefore without advancing Spoiler Guard) and reveals the Kindle-style return bar (`↩`, `Kết quả`, `Ở lại đây`). Returning restores the origin; tapping `"Ở lại đây"` commits the new `ReadingPosition`.

## 5. Offline Highlights & Notes

- **Single-color highlight + optional plain note** stored per book revision in `<epubs|pdfs>/<slug>/annotations.json` (serialized under the repository root lock with atomic writes; never modifies `.epub` or `.pdf` files).
- **Selection actions:** Selecting text in either EPUB or PDF reveals `SelectionActionBar` (`"Đánh dấu"`, `"Ghi chú"`, `"Hỏi AI"`, `"Đóng"`):
  - **EPUB:** Horizontal drags on the reading surface do not turn chapters. Use the chapter buttons or vertical swipes at the chapter boundaries on iOS; text selection suppresses vertical paging. Projects the ordered DOM `Range` against the chapter using `EPUBTextProjection`'s exact walker to record `(unitIndex, utf16Start, utf16Length, witness)` and paints non-overlapping text-node slices with `<mark class="abook-hl">`. Tapping an existing highlight opens its note/delete/Ask-AI sheet; exact duplicates open the existing item and partial overlaps are rejected with a toast.
  - **PDF:** Validates single-page contiguous UTF-16 ranges via `PDFSelection` + `page.selection(for:)` round-trip and renders highlights in-memory via per-line `PDFAnnotation(.highlight)` across all page rotations and cropBoxes. Cross-page or gapped selections clear the actionable selection and display a clear inline cue (`"Chỉ hỗ trợ đánh dấu trong cùng 1 trang"`).
- **Annotations sheet (`Ghi chú & Đánh dấu`):** Opened from the Reader header (`note.text`), lists all highlights/notes sorted by `(unitIndex, utf16Start)`, supports peek jump (reusing the non-committing search peek path so jumping never advances Spoiler Guard), plain-note editing, deletion, `"Hỏi AI"` (attaching both quote and optional note inside `PassageSelection` so Spoiler Guard validates both before anything enters outbound text), and **Markdown export** (`ShareLink` + clipboard copy).

## 6. Acceptance

- [x] Importing valid `.epub` and `.pdf` files works offline per device via Files/Finder and "Open With" (`Info.plist` UTType registration verified for `abook`).
- [x] Overwrite confirmation protects existing `bookKey`s; delete removes book files and reading position after stopping any active turn for that book while preserving independent study conversations.
- [x] EPUB renders offline with zero outbound network requests and passes EPUB security, parser, search, and bridge unit tests in `abookTests`.
- [x] PDF renders original pages with `PDFKit`, restores page position, navigates via outline/page number, and supports text selection.
- [x] Offline whole-book search finds matches in both EPUB and PDF and returns to the pre-search spot via the return bar without advancing committed progress while peeking.

## Links

- Overview: [overview.md](./overview.md) · Domain: [domain-model.md](./domain-model.md)
- EPUB ADR: [epub-reader.md](../decisions/epub-reader.md) · PDF ADR: [pdf-and-platform.md](../decisions/pdf-and-platform.md)
- Local data: [local-data.md](../contracts/local-data.md)
