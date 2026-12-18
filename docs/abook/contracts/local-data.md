# Contract — Local Data (`abook`)

> Physical storage boundaries for `abook` under `Application Support/abook/`, app-private `UserDefaults`, and Apple Keychain. Domain → [domain-model.md](../product/domain-model.md). Engine → [pi-mobile-engine.md](./pi-mobile-engine.md).

## Stores

| Boundary | Physical Store | Root / Key | API / Owner |
|---|---|---|---|
| Local EPUB Repository | File system (`FileManager` + `Codable`) | `Application Support/abook/epubs/<slug>/` (`book.epub`, `metadata.json`, optional `cover.<ext>`, optional `annotations.json`) | `FileEPUBRepository` (`ZIPFoundation`, `SwiftSoup`) & `AnnotationStore` |
| Local PDF Repository | File system (`FileManager` + `Codable`) | `Application Support/abook/pdfs/<slug>/` (`book.pdf`, `metadata.json`, optional `cover.png`, optional `annotations.json`) | `FilePDFRepository` (`PDFKit`) & `AnnotationStore` |
| `pi-durable` Session & Quiz Store | SQLite (system `libsqlite3`) + JSON | `Application Support/abook/sessions/pi_sessions.sqlite` (single fixed path; no caller-selected paths) and `sessions/presented_quizzes.json` | `SQLiteService` & `StudyToolService` (exclusive owners on behalf of `pi-mobile`) |
| Reading Positions & Resume | `UserDefaults` | `ABOOK_POSITIONS_V1` (keyed by `<format>:<slug>`, revision-bound to `importId`), `ABOOK_ACTIVE_SESSION` | `ReadingPositionStore` |
| App Settings, Typography & Prompt Presets | `UserDefaults` via `@Observable` | `readingTheme`, `font`, `fontSize`, `lineHeight`, `epubTextAlignment`, `aiActiveModel`, `aiProvidersV2` / `aiCustomProviders` (non-secret metadata only), `aiThinkingLevel`, `aiPromptQaTutor`, `aiPromptChapterAnalysis`, `aiPromptMcqQuiz`, `ABOOK_AI_CONSENTED_DESTINATIONS_V2` | `SettingsStore` |
| Provider API Keys | Apple `Keychain` (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) | Service `com.tungxuan.abook`, keyed by provider ID (device-local, foreground access) | `KeychainService` |

## Rules

- Store all `abook` data under `Application Support/abook/` and `com.tungxuan.abook` defaults/Keychain; never read or write outside `abook`'s storage root.
- Use format-qualified `bookKey` (`epub:<slug>`, `pdf:<slug>`) for positions and sessions so an `.epub` and `.pdf` sharing a title never collide.
- Keep `pi_sessions.sqlite` owned exclusively by `SQLiteService` with one fixed path; Swift UI reads transcripts and session lists via `PiEngine` commands rather than mutating `pi-durable` tables directly.
- Never write API keys into `UserDefaults`, `pi_sessions.sqlite`, transcripts, or logs.
- **Book deletion & overwrite vs. annotations and conversations:** Confirmed book delete removes the book folder (`epubs/<slug>/` or `pdfs/<slug>/` — permanently deleting its revision-bound `annotations.json`) and its `ReadingPosition`, after invalidating any active AI turn targeting that book. Overwriting replaces the book folder with a new `importId` and permanently removes prior-revision highlights and notes. Study conversations and session-owned quizzes (`presented_quizzes.json`) remain intact and show a missing-book badge (`"Sách không còn trên máy"`) until explicitly detached or deleted by the user.
- **Per-revision `annotations.json` integrity:** `AnnotationStore` performs live-revision verification, sidecar reload, ID-scoped mutation, and atomic write under the same per-root lock as repository commit/delete (`EPUBRootLockTable` / `PDFRootLockTable`). Only an absent `annotations.json` means empty; unreadable, corrupt, unsupported-version, or mismatched-`importId` files fail closed without destructive overwrite, and stale readers never recreate a deleted book directory.
- **Explicit conversation deletion & quiz sidecar integrity:** Explicit conversation delete retains an ID-only retryable pending-purge marker until SQLite rows, `presented_quizzes.json` entries for that `sessionId`, and read-only snapshots all succeed. Unreadable/corrupt `presented_quizzes.json` refuses destructive writes on both `presentQuiz` and `deleteSession` without blocking ordinary chat or book deletion.

## Avoid

- Do not introduce `SwiftData` or `Core Data`.
- Do not store raw `.epub`/`.pdf` text duplicates in SQLite when files are already local (extract on demand via `EPUBTextProjection` / `PDFKit`).
- Do not add a filesystem Markdown skills store (prompt presets stay in `UserDefaults`) or mutate original `.epub`/`.pdf` archives when saving highlights.

## Links

- Monorepo boundaries: [monorepo-app-split.md](../decisions/monorepo-app-split.md)
- EPUB ADR: [epub-reader.md](../decisions/epub-reader.md)
- PDF ADR: [pdf-and-platform.md](../decisions/pdf-and-platform.md)
- Engine contract: [pi-mobile-engine.md](./pi-mobile-engine.md)
- Security: [SECURITY.md](../../../SECURITY.md)
