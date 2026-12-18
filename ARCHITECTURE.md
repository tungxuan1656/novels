# ARCHITECTURE.md — Monorepo (`novels` & `abook`)

> Current topology for agents. Novels docs → `docs/novels/`. ABook docs → `docs/abook/`. Security → [SECURITY.md](SECURITY.md). Decision → [monorepo-app-split.md](docs/abook/decisions/monorepo-app-split.md).

## 1. Monorepo Topology

```text
apps/
  novels/ + novels.xcodeproj + novelsTests/       # ZIP novels + AI rewrite/bilingual + CloudKit sync
  abook/  + abook.xcodeproj  + abookTests/        # Local EPUB & native PDF reader + embedded pi-mobile AI study agent
engines/
  pi-mobile/                                      # Static esbuild bundle (@earendil-works/pi-ai + pi-durable)
docs/
  novels/                                         # Canonical specs, contracts, design, decisions, sample ZIP for novels
  abook/                                          # Canonical specs, contracts, design, decisions for abook
tasks/                                            # Shared roadmap index and task-local records
init.sh                                           # Canonical verification entrypoint (--app novels|abook|all)
```

- **Two independent apps, zero shared Swift package:** `novels` and `abook` have separate Xcode projects, separate bundle IDs (`com.tungxuan.novels` vs `com.tungxuan.abook`), separate `Application Support/<app>/` storage, and separate `UserDefaults`. Small common UI tokens/fonts live independently in each app rather than in a shared framework.
- **Toolchain:** Xcode 26+ with Swift 6.2-capable compiler (`SWIFT_VERSION=5.0` language mode), SwiftLint, and SwiftFormat (Homebrew, required). Node/npm is scoped strictly to `engines/pi-mobile/` and is never required to build or verify `novels`.

---

## 2. App 1: `novels` (ZIP Novel Reader)

- **Scope:** iPhone + native Mac (`iOS 26.0+` / `macOS 26.0+`, device family `1`, Vietnamese UI). Offline-first single reader for catalog-imported ZIP novels with optional AI rewrite/bilingual reading, sentence audio, sequential prefetch, offline whole-book search, and private CloudKit reading-progress sync.
- **Stack:** Pure Apple SDKs only — SwiftUI, Foundation, Observation, system `libsqlite3`, CloudKit, AVFoundation. Zero third-party SwiftPM packages, zero WebKit, zero Keychain.
- **Stores:** Books in `Application Support/novels/books/<slug>/` (`FileManager` + `Codable`); single processed-chapter SQLite cache at `Application Support/novels/cache/processed_chapters.sqlite`; settings/session/typography/progress in `UserDefaults` (`@Observable`); private CloudKit sync for reading checkpoints only. See [docs/novels/contracts/local-data.md](docs/novels/contracts/local-data.md).
- **Integrations:** Unauthenticated remote catalog ZIP download, OpenAI Chat Completions / Responses / Anthropic Messages endpoints (`AIClient`, `stream: false`, max 2 attempts/chunk), optional sentence TTS (`AudioSpeechClient`), explicit Google sentence lookup sheet. See [docs/novels/contracts/ai-service.md](docs/novels/contracts/ai-service.md).

### Code Map (`apps/novels/`)

| Location | Responsibility |
|---|---|
| `apps/novels/NovelsApp.swift`, `apps/novels/App/` | Entry point, dependency composition in `AppRoot`, navigation and session restore in `Router` |
| `apps/novels/Features/Library/`, `apps/novels/Features/Import/` | Local library, book info/delete, catalog and ZIP import view models and screens |
| `apps/novels/Features/Reading/` | ZIP novel reader, body splitter, references, controls, scroll offset, typography, vertical chapter pager, bilingual rows, Apple/API speech, Google sheet |
| `apps/novels/Features/Search/` | Offline whole-book search session, search sheet UI, Kindle-style return bar |
| `apps/novels/Features/Settings/`, `apps/novels/Features/Diagnostics/` | Settings editors, cache management, in-session diagnostic log viewer |
| `apps/novels/Domain/`, `apps/novels/Models/` | Book/chapter/session/settings types, HTML parser, slug validation, hashing |
| `apps/novels/Persistence/` | `FileBookRepository`, ZIP extraction/validation, `SettingsStore`, `SQLiteProcessedChapterCache` |
| `apps/novels/Services/` | `CatalogService`, `AIClient`, `AudioSpeechClient`, `AIReadingService`, `PrefetchManager`, `ReadingProgressStore`, `BookSearchService`, diagnostics |
| `apps/novels/SharedUI/`, `apps/novels/Shared/`, `apps/novels/Resources/` | Reusable sheets/toasts/loading, accessibility helpers, 5 reading themes (`DesignTokens`), bundled fonts |
| `apps/novelsTests/` | Focused unit test suites; hosted test process bypasses `AppRoot` before production stores |

---

## 3. App 2: `abook` (EPUB + PDF + Embedded `pi-mobile` Study Reader)

- **Scope:** iPhone + iPad (`TARGETED_DEVICE_FAMILY = "1,2"`) + native Mac (`iOS/iPadOS 26.0+` / `macOS 26.0+`), display name `"ABook"`, bundle ID `com.tungxuan.abook`. Vietnamese base UI localized via `Localizable.xcstrings`. Includes local EPUB and native `PDFKit` readers, unified whole-book offline search, 5 reading themes, embedded `pi-mobile` AI study workspace (adaptive SwiftUI `.inspector` split panel on regular iPad/Mac and sheet on compact iPhone), AI provider/preset settings, and `abookTests`. See [docs/abook/product/overview.md](docs/abook/product/overview.md).
- **Stack:** SwiftUI, Foundation, Observation, `WebKit` (script-disabled `abook-epub://` WebView + separate hidden `1×1` `abook-pi://` WebView), MIT SwiftPM packages `ZIPFoundation` and `SwiftSoup` for EPUB, native `PDFKit` for PDF, Apple Keychain, and system `libsqlite3`.
- **Embedded Engine (`engines/pi-mobile/`):** Static `esbuild` bundle (`platform: "browser"`) of `@earendil-works/pi-ai` and `@earendil-works/pi-durable`, built explicitly before opening/archiving Xcode (gitignored `dist/`; Xcode copies only and fails clearly if missing). Native Swift `PiEngine` + `PiEngineCoordinator` bridge fixed-path `SQLiteService` (rollback on lost engine, disposable read-only snapshot reopen), provider-scoped streaming `NetProxy`, `BookToolService` (Spoiler-Guarded outline/read/search + passage validation), and `StudyToolService` (replay-idempotent MCQ quiz cards). Zero `Vendor/` binaries and zero `esbuild-wasm`/dynamic JS extensions. See [docs/abook/contracts/pi-mobile-engine.md](docs/abook/contracts/pi-mobile-engine.md).
- **Stores:** Under `Application Support/abook/`: `epubs/<slug>/`, `pdfs/<slug>/`, `sessions/pi_sessions.sqlite`, and `sessions/presented_quizzes.json`; `UserDefaults` for unified reading positions (`ABOOK_POSITIONS_V1` keyed by `epub:<slug>`/`pdf:<slug>`), active session (`ABOOK_ACTIVE_SESSION`), typography, per-destination outbound consent (`ABOOK_AI_CONSENTED_DESTINATIONS_V2`), non-secret provider metadata, and 3 editable prompt presets; Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) for API keys. See [docs/abook/contracts/local-data.md](docs/abook/contracts/local-data.md).

### Code Map (`apps/abook/`)

| Location | Responsibility |
|---|---|
| `apps/abook/ABookApp.swift`, `apps/abook/App/` | Entry point (with unit-test host guard), `AppRoot` dependency composition, `Router` navigation and external `.epub`/`.pdf` open handoff |
| `apps/abook/Features/Library/` | Local library view/model (parallel EPUB/PDF loading, format filter, `.fileImporter` & "Open With" overwrite flow, cleanup-first book delete), `EPUBInfoSheet`, `PDFInfoSheet` |
| `apps/abook/Features/EPUBReading/` | Offline script-disabled `WKWebView` EPUB reader, `abook-epub://` `WKURLSchemeHandler`, theme CSS/HTML preparer, navigation policy, passage selection bridge, hierarchical TOC |
| `apps/abook/Features/PDFReading/` | Native `PDFKit` reader (`PDFKitView`, `PDFReaderView`, `PDFReaderViewModel`, `PDFOutlineView`, `PDFPageAnchorMath`, single-page user selection for `"Hỏi AI"`) |
| `apps/abook/Features/Reading/` | Shared reading appearance bottom sheet, vertical chapter pager, reader helpers |
| `apps/abook/Features/Search/` | Unified offline whole-book search session (EPUB & PDF), search sheet UI, Kindle-style return bar |
| `apps/abook/Features/AIStudy/` | Adaptive AI Study inspector panel (`AIStudyPanelView`, `AIStudyTranscriptViews`, `AIStudyViewModel`), interactive MCQ `QuizCardView`, floating `"Hỏi AI"` `AskAIPassagePill` |
| `apps/abook/Features/Settings/` | AI provider & Keychain key editor, custom OpenAI-compatible server CRUD, active model selector, and 3 editable prompt presets (`AISettingsView`, `AISettingsViewModel`) |
| `apps/abook/Domain/` | EPUB, PDF, AI study/provider/preset/quiz, search, reading theme, typography, and slug validation models |
| `apps/abook/Persistence/` | `EPUB/`, `PDF/` (`FilePDFRepository`, `PinnedPDFHandle`), unified `ReadingPositionStore`, `KeychainService`, `Paths`, `DefaultsKeys`, `SettingsStore` |
| `apps/abook/Services/` | `BookSearchService` (offline EPUB projection + worker-local pinned `PDFDocument` search) and `PiEngine/` (`PiEngineCoordinator`, `PiEngine`, `EngineSchemeHandler`, `SQLiteService`, `NetProxy`, `BookToolService`, `StudyToolService`) |
| `apps/abook/SharedUI/`, `apps/abook/Shared/`, `apps/abook/Resources/` | Reusable sheets/toasts, accessibility helpers, 5 reading themes (`DesignTokens`), bundled fonts, `Localizable.xcstrings` |
| `apps/abookTests/` | Focused unit & E2E suites (`EPUB*`, `PDF*`, search, vertical pager, multiwindow, library integration, `PiEngine*` WebView E2E, `AIStudyViewModelTests`, `BookDeleteSessionCleanupTests`, `AISettingsAndPresetsTests`) |

---

## 4. Boundaries

- **Cross-app isolation:** `apps/novels` MUST NOT import or read `apps/abook` or `engines/pi-mobile`, and vice versa. Storage roots (`Application Support/novels/` vs `Application Support/abook/`) never overlap.
- **Within each app:** Domain models do not import SwiftUI, UIKit, AppKit, WebKit, or PDFKit. Persistence and services do not depend on feature views. Actors return results to UI coordination on `@MainActor`.
- **`novels` specific:** `AIReadingService` and `PrefetchManager` share one `SQLiteProcessedChapterCache` (no second AI cache). No SwiftData, Core Data, Keychain, WebKit, or persisted Network Logger.
- **`abook` specific:** EPUB `WKWebView` (`abook-epub://`, script-disabled) MUST remain strictly isolated from `pi-mobile` `WKWebView` (`abook-pi://`). Spoiler Guard MUST be enforced in Swift across every book-derived model input (outline, read, search, and passage selection), never by prompt text alone. `NetProxy` MUST stay scoped to the active configured provider destination (including redirects), never acting as a general-purpose proxy.

---

## 5. Verification and Maintenance

- **Verification:** `./init.sh` is canonical (`./init.sh [--app novels|abook|all] [--quick]`), running SwiftFormat, strict SwiftLint, iOS/iPadOS + unsigned macOS builds, and focused iOS unit tests while keeping `novels` free of Node/npm.
- **Runtime limits:** Simulator runs on iOS 26.5 (iPhone) and iOS 26.2 (iPad), not the 26.0 floor; unsigned macOS builds do not exercise provisioning, iCloud sync (`novels`), signed Finder/"Open With" sandboxing (`abook`), or live-network EPUB isolation (`abook`).
- **Maintenance:** Update this map when app boundaries, code maps, or verification commands change. Preserve `docs/novels/samples/van-gioi-chi-rut-thuong-he-thong.zip`.
