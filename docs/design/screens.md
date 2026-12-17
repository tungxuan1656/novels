# Screens — Novels

> **Scope owner:** This file owns the screen inventory and per-screen behavior. For graph see [navigation.md](./navigation.md), flows see [../product/flows.md](../product/flows.md), overview see [../product/overview.md](../product/overview.md). Shared iPhone and Mac screens, Vietnamese UI — see [ARCHITECTURE.md](../../ARCHITECTURE.md).

## 1. Screen Map

Map → [navigation.md](./navigation.md) §1. Shared container with safe area, header, divider, and content. Footer only on Setting Editor.

## 2. Screen Inventory

| Screen | Purpose | Key Elements | States | Transitions |
|---|---|---|---|---|
| **Home Library** | Browse novels and EPUB books | Header `+` menu ("Từ danh mục" / "Nhập tệp EPUB...") and settings; segmented quick filter ("Tất cả" / "Truyện" / "Sách EPUB"); rows with name/title, optional `EPUB` badge, author, count | Empty, Filter Empty, Content, Refreshing, Importing EPUB, Overwrite Confirm | Tap → Reading or EPUB Reading; iPhone swipe or Mac context menu for Info/Delete; add → Add Book or local EPUB picker |
| **Add Book** | Import book | Header back; remote list; Mac refresh button; blocking import overlay | Loading, Empty, Error (retry), Downloading | Pick → download → unzip → Library |
| **Reading** | Read and navigate | Header index+title+status; raw title (body + 8, bold) above native paragraph text or ordered VI/EN pairs; English paragraph opens sentence learning; back; search (`⌘F`); prev/next; TOC; Kindle return bar while peeking; to-bottom; sheet button | Loading, Content, Error | Prev/Next in place; scroll saves offset; search → Book Search; index → References |
| **References** | Jump chapter | Header back; title list; current bold | Content at current index, Empty | Tap → set chapter → back |
| **EPUB Reading** | Read local EPUB books offline | Header chapter counter+title, back, search (`⌘F`), prev/next linear chapter, TOC button; offline script-disabled `WKWebView` preserving HTML formatting/tables/images; Kindle return bar while peeking; bottom scroll-to-bottom and shared theme/typography sheet button | Loading, Content, Error | Prev/Next in place; scroll saves local position; search → Book Search; TOC → EPUB Contents |
| **EPUB Contents** | Jump EPUB TOC entry | Indented multi-level TOC (or spine fallback); active chapter marked | Content, Empty | Tap → jump to spine item and optional `#anchor` → back |
| **Book Search** | Search raw book/EPUB content offline | Dedicated large sheet (iOS & Mac, system surface matching reader color scheme, trailing system close `✕`) with pill query input, inline `ăá` diacritic-matching toggle (on by default), right-aligned live scan progress/count, 500-result cap notice, and match list with bolded snippet | Prompt, Scanning, Results, No-match | Tap match → close and jump reader in place with Kindle return bar (`↩`, `Kết quả`, `Ở lại đây`) |
| **Settings** | Edit config | Header; grouped list, Audio source with API-only key/model; cards for data | Content | Row → Editor; Data → Cache |
| **Cache Manager** | Inspect and clear saved AI versions | Saved-version/distinct-chapter counts; expandable book → chapter/mode/update time; existing clear actions | Loading, Content, Empty, Error | Clear → confirm → toast |
| **Setting Editor** | Edit one value | Header; description; input; Clear/Save | Content, Error, Success | Save → validate → back |
| **Log** | Diagnose AI-processing runs | Book/chapter/mode rows; source/duration/progress/cause; status/mode filters; request attempts and RAM-only JSON | Content, Empty, No-match | Reading sheet → Log; Log → Cache Manager; back |

## 3. Shared Patterns

**Bottom Sheet.** On iPhone, the sheet slides up and the backdrop dims; drag down or tap the backdrop to close. On Mac, use “Đóng” or Escape. The Reading sheet includes:
- Font picker
- Inline "Chế độ đọc" picker: Bản gốc / Dịch / Song ngữ; "Xử lý lại" applies to the selected processed mode only
- In Song ngữ, row `Ngôn ngữ chính: <Tiếng Việt / Tiếng Anh>` with trailing icon-only swap button (no explanatory text)
- Steppers for size and line height
- Log button ("Nhật ký") below AI section → push Log timeline for the current book. "Xem lỗi" selects failed runs when errors are present. Filters select whole runs and never strip sibling requests or retries.
Gear opens Settings.

**English Learning Sheet.** Tap an English paragraph to choose a sentence. "Nghe" uses configured Apple speech or "Nghe · Online" uses API audio with privacy/cost notice and loading/error feedback; the text-only "Dừng" button cancels loading and stops playback, and is disabled when idle. "Tra cứu" opens Google only after a tap, in an iPhone browser sheet or the Mac default browser. Keep the privacy/cost notice to one short sentence; do not truncate it at accessibility text sizes. See [bilingual-learning](../product/functional-specs/bilingual-learning.md).

**In-Book Search & Kindle Return Bar.** Presented as a dedicated `.sheet` (`.large` detent on iPhone, resizable modal on Mac, using system background/surface colors with `.preferredColorScheme` matching the active reading theme and a trailing system close `✕` button) from Reading or EPUB Reading (`magnifyingglass` button placed left of `< >` and `≡`, or `⌘F`) so the active reader and `WKWebView` stay mounted without triggering disappearance cancellation. Scans raw original text offline across all ZIP chapters and all readable HTML EPUB spine items (case-insensitive by default with an inline `ăá` diacritic-matching button beside the pill search field—on by default for exact diacritics, off to fold Vietnamese diacritics and `đ`/`Đ`, capped at 500 results). Selecting a match jumps in place (switching ZIP novels temporarily to `Bản gốc` for exact paragraph positioning, and scrolling EPUBs via a shared UTF-16 locator + literal witness in `epubBridgeWorld` with no DOM highlight or mutation, showing a brief toast if unmappable) while pausing saved-progress overwrites and showing a bottom return bar (`↩ Ch.X`, `Kết quả`, `Ở lại đây`). Returning restores the pre-search location (including exact top offset 0) and prior ZIP AI mode; staying commits the new position.

**Diagnostic Log.** One row per AI-processing run, newest first: book/chapter/mode, reader/prefetch/manual source, duration, chunk progress and outcome. Cache-only reads and general queue events are omitted. Cancelled is separate from failed; a short cause includes chunk and attempt when available. Expand for one outcome per API attempt, validation failures and shared-request context; retries remain visible. Technical codes, sanitized endpoint and model are available in detail. Search matches whole runs by safe labels/codes, never raw bodies. JSON remains RAM-only. HTTP 200 alone does not mean valid bilingual output.

**Cache Inventory.** The existing Cache Manager reads SQLite metadata, not diagnostics history. Counts distinguish saved chapter/mode versions from distinct chapters. Expand each book title/slug for ordered chapter, mode and update time. Pull to refresh; opening/query/deletion errors are explicit. Existing per-book/all deletes require confirmation and do not delete the original book.

**Book Rows.** Library and Add Book share a row button. On Mac, rows are full-width with a trailing open or download icon. Library offers Info and Delete via the context menu; on iPhone, swipe left to reveal them. Delete requires confirmation.

**Toast.** Top and global. Colors:
- Success uses green
- Error uses red
- Info uses blue
- Warning uses orange
Duration is 3s for <60 chars, 4s for <150 chars, and 5s for long text. Tap to dismiss. Toast shows import, delete, validation, and network errors.

**Loading.** Inline spinner for lists; blocking overlay for download and clear. Reading rules:
- No loading indicator inside the Reading content body and none inside the Reading bottom sheet.
- The only Reading rewrite indicator is a small spinner in the top header, left of the prev/next cluster, visible only while the current chapter itself is being rewritten — never for background prefetch chapters.
- Chapter failure toasts once and renders the raw fallback; prefetch failure is silent in Reading (badge + timeline in Log only).

## 4. Rules

- Chapter is 1-based, clamp 1..total.
- Offset per book, restore only for same `bookId`. New chapter starts at top.
- Delete needs confirm.
- Mode switch reloads in place.
- Prefetch status is read-only.

## 5. Cases

| Case | Result |
|---|---|
| ZIP missing files | Fail, no entry, error |
| Invalid AI headers/body JSON | Ignored, request proceeds without merge |
| Empty Prompt | Fallback to default prompt (BR-12) |
| No network on Add Book | Show error with retry; pull to refresh on iPhone or use Refresh on Mac |
| Empty chapters | Empty state, nav disabled |

## Links

- Navigation: [navigation.md](./navigation.md) · Design System: [design-system.md](./design-system.md) · Flows: [../product/flows.md](../product/flows.md) · Overview: [../product/overview.md](../product/overview.md)
