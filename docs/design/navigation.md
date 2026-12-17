# Navigation — Novels

> **Scope owner:** This file owns the screen graph and navigation rules. For screen details see [screens.md](./screens.md), flows see [../product/flows.md](../product/flows.md), overview see [../product/overview.md](../product/overview.md). Shared iPhone and Mac navigation, Vietnamese UI — see [ARCHITECTURE.md](../../ARCHITECTURE.md) and [../decisions/ios-scope.md](../decisions/ios-scope.md).

## 1. Navigation Map

Single stack, no tabs. Home Library is root. Reading can be first screen on resume. Overlays (toast, bottom sheet, loading) sit above stack.

```
[Startup] --> Home Library
Home Library --> Add Book
Home Library --> Reading (bookId)
Home Library --> EPUB Reading (bookId)
Home Library --> Settings
Reading --> References
Reading --search--> Book Search (modal)
EPUB Reading --> EPUB Contents (bookId)
EPUB Reading --search--> Book Search (modal)
Reading --> Log (AI-processing timeline, in-session only)
Log --> Cache Manager
Reading --> Settings (via sheet shortcut)
Reading --English paragraph--> English Learning sheet
English Learning --explicit lookup--> Google browser
Settings --> Cache Manager
Settings --> Setting Editor (settingKey)
Add Book --back--> Home Library
References --select--> Reading
```

## 2. Entry and Startup Resume

Startup restores session and settings from local store. Show splash while fonts load.

- If `onScreen = true` and `bookId` is valid → push Reading with that `bookId`, restore saved scroll offset after content loads. Otherwise if `EPUB_READING_SESSION.onScreen = true` and the EPUB exists → push EPUB Reading and restore its saved spine index and scroll progress. An external `.epub` "Open With" launch stays on Library and clears both `onScreen` flags.
- If `onScreen = false` or no session → show Home Library.
- Startup routing is local. On opening a book, Reader may consult iCloud without requiring a connection. Invalid or missing values use defaults.

## 3. Stack Structure

Abstract stack:

- Root: Home Library. Back at root exits app.
- Push: Add Book, Reading, References, EPUB Reading, EPUB Contents, Settings, Cache Manager, Setting Editor, Log (diagnostic timeline from Reading).
- Pop: header back or system back goes one level up. Mac destinations provide a visible toolbar Back button and support `Command-[`. Reading and EPUB Reading use their own Back action for both and clear `onScreen`.
- Reading and EPUB Reading disable swipe-back to avoid loss of position. Others allow it.
- The Reading settings sheet is not a route. On Mac, close it with “Đóng” or Escape. The gear closes it before pushing Settings; Back from Settings returns to its caller.
- English learning is an item-driven Reader sheet, not a stack route. Google opens a nested browser sheet on iPhone or the default browser on Mac. Reader exit, backgrounding and content/mode/chapter changes dismiss learning and stop speech.
- Book Search is a dedicated `.sheet` (`.large` detent on iPhone, resizable modal on Mac) rather than a stack route or full-screen cover so Reading AI/prefetch and EPUB `WKWebView` stay mounted without firing reader `onDisappear`. Selecting a match updates the reader in place and reveals a Kindle-style return bar (`↩`, `Kết quả`, `Ở lại đây`) until the user returns to their origin, confirms staying, picks a TOC chapter, or exits the reader.

## 4. Route Params

- **Reading:** requires `bookId: string`. Chapter comes from book state, not URL. Offset is per book.
- **References:** receives the book ID and the chapter visible in the Reader.
- **Setting Editor:** requires `settingKey`, `label`, `placeholder`. Optional `description`, `multiple=true` for multi-line.
- **Log:** optional `bookId` scopes runs; optional error-focused entry initially selects failed runs.
- Others have no params. Missing required param shows toast and stays on current screen.

## 5. Navigation Rules

- Home tap row → Reading, sets `onScreen=true` and saves `bookId`.
- Reading back → Home, sets `onScreen=false` and saves offset.
- Chapter change stays in Reading. Scroll resets to top. New chapter uses its own offset.
- References tap → update current chapter for that `bookId` → pop to Reading. Back without a selection keeps the current chapter and position.
- Opening Log covers Reading but keeps its current-chapter AI and prefetch running; popping Log does not reload the same chapter. Actual Reader exit still cancels its consumer and prefetch.
- Add Book blocks Back during download and extraction. On success, refresh Library and pop only if that Add Book presentation is still on top.
- Settings edit → persist at once. Invalid input blocks save and shows error.
- Swipe on a Library row on iPhone or open its context menu on Mac to see book actions.

## 6. Cases

| Case | Result |
|---|---|
| Killed on Reading | Next launch resumes same book |
| Invalid `bookId` | Error toast, return to Home |
| Rapid double push | Ignore second until first done |
| Missing param | Reject, toast, no navigation |
| Deep link to unknown route | Stay on current, toast |

## Links

- Screens: [screens.md](./screens.md) · Flows: [../product/flows.md](../product/flows.md) · Overview: [../product/overview.md](../product/overview.md) · Domain: [../product/domain-model.md](../product/domain-model.md)
