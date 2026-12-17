# ARCHITECTURE.md — Monorepo (`novels` & `abook`)

> Current topology for agents. Novels docs → `docs/novels/`. ABook docs → `docs/abook/`. Security → [SECURITY.md](SECURITY.md). Decision → [monorepo-app-split.md](docs/abook/decisions/monorepo-app-split.md).

> **Observed transition state (2026-12-17):** The two-app architecture is accepted and documented. In live code today, `apps/novels/` still contains the EPUB module and SwiftPM dependencies (`ZIPFoundation`, `SwiftSoup`), while `apps/abook/` and `engines/pi-mobile/` are not created yet. Phase 1 moves EPUB out of `apps/novels/` into `apps/abook/`.

## 1. Monorepo Topology

```text
apps/
  novels/ + novels.xcodeproj + novelsTests/       # [Observed] ZIP novels + AI rewrite/bilingual (EPUB pending Phase 1 removal)
  abook/  + abook.xcodeproj  + abookTests/        # [Target: Phase 1+] EPUB + PDF + embedded pi-mobile study reader
engines/
  pi-mobile/                                      # [Target: Phase 3] Static esbuild bundle (@earendil-works/pi-ai + pi-durable)
docs/
  novels/                                         # Canonical specs, contracts, design, decisions, sample ZIP for novels
  abook/                                          # Canonical specs, contracts, design, decisions for abook
tasks/                                            # Shared roadmap index and task-local records
init.sh                                           # Canonical verification entrypoint
```

- **Two independent apps, zero shared Swift package:** `novels` and `abook` have separate Xcode projects, separate bundle IDs (`com.tungxuan.novels` vs `com.tungxuan.abook`), separate `Application Support/<app>/` storage, and separate `UserDefaults`. Small common UI tokens/fonts are copied rather than coupled via a shared framework.
- **Toolchain:** Xcode 26+ with Swift 6.2-capable compiler (`SWIFT_VERSION=5.0` language mode in `novels`), SwiftLint, and SwiftFormat (Homebrew, required). Node/npm is scoped strictly to `engines/pi-mobile/` (Phase 3) and is never required to build or verify `novels`.

---

## 2. App 1: `novels` (ZIP Novel Reader)

- **Scope:** iPhone + native Mac (`iOS 26.0+` / `macOS 26.0+`, device family `1`, Vietnamese UI). Offline-first single reader for catalog-imported ZIP novels with optional AI rewrite/bilingual reading, sentence audio, sequential prefetch, offline whole-book search, and private CloudKit reading-progress sync.
- **Target Stack (post-Phase 1 EPUB removal):** Pure Apple SDKs only — SwiftUI, Foundation, Observation, system `libsqlite3`, CloudKit, AVFoundation. Zero third-party SwiftPM packages, zero WebKit. *(Observed today: `ZIPFoundation`, `SwiftSoup`, and `WebKit` remain attached until Phase 1 moves EPUB to `abook`.)*
- **Stores:** Books in `Application Support/novels/books/<slug>/` (`FileManager` + `Codable`); single processed-chapter SQLite cache at `Application Support/novels/cache/processed_chapters.sqlite`; settings/session/typography/progress in `UserDefaults` (`@Observable`); private CloudKit sync for reading checkpoints only. No Keychain. See [docs/novels/contracts/local-data.md](docs/novels/contracts/local-data.md).
- **Integrations:** Unauthenticated remote catalog ZIP download, OpenAI Chat Completions / Responses / Anthropic Messages endpoints (`AIClient`, `stream: false`, max 2 attempts/chunk), optional sentence TTS (`AudioSpeechClient`), explicit Google sentence lookup sheet. See [docs/novels/contracts/ai-service.md](docs/novels/contracts/ai-service.md).

### Observed Code Map (`apps/novels/`)

| Location | Responsibility |
|---|---|
| `apps/novels/NovelsApp.swift`, `apps/novels/App/` | Entry point, dependency composition in `AppRoot`, navigation and session restore in `Router` |
| `apps/novels/Features/Library/`, `apps/novels/Features/Import/` | Local library, book info/delete, catalog and ZIP import view models and screens |
| `apps/novels/Features/Reading/` | ZIP novel reader, body splitter, references, controls, scroll offset, typography, bilingual rows, Apple/API speech, Google sheet |
| `apps/novels/Features/EPUBReading/` *(moving to `abook` in Phase 1)* | Offline script-disabled `WKWebView` EPUB reader, `WKURLSchemeHandler`, theme CSS/HTML preparer, navigation policy, hierarchical TOC |
| `apps/novels/Features/Search/` | Offline whole-book search session, search sheet UI, Kindle-style return bar |
| `apps/novels/Features/Settings/`, `apps/novels/Features/Diagnostics/` | Settings editors, cache management, in-session diagnostic log viewer |
| `apps/novels/Domain/`, `apps/novels/Models/` | Book/chapter/session/settings types, HTML parser, slug validation, hashing |
| `apps/novels/Persistence/` | `FileBookRepository`, `EPUB/` *(moving to `abook`)*, ZIP extraction/validation, `SettingsStore`, `SQLiteProcessedChapterCache` |
| `apps/novels/Services/` | `CatalogService`, `AIClient`, `AudioSpeechClient`, `AIReadingService`, `PrefetchManager`, `ReadingProgressStore`, `BookSearchService`, diagnostics |
| `apps/novels/SharedUI/`, `apps/novels/Shared/`, `apps/novels/Resources/` | Reusable sheets/toasts/loading, accessibility helpers, 5 reading themes (`DesignTokens`), bundled fonts |
| `apps/novelsTests/` | Focused unit test suites; hosted test process bypasses `AppRoot` before production stores |

---

## 3. App 2: `abook` (EPUB + PDF + Embedded `pi-mobile` Study Reader) *[Target]*

- **Scope:** iPhone + iPad (`TARGETED_DEVICE_FAMILY = "1,2"`) + native Mac (`iOS/iPadOS 26.0+` / `macOS 26.0+`), display name `"ABook"`, bundle ID `com.tungxuan.abook`. Vietnamese base UI localized via `Localizable.xcstrings`. iPad (`regular`) and Mac share the same split-view workspace (reader + collapsible AI/TOC/Notes inspector); iPhone uses compact sheets. See [docs/abook/product/overview.md](docs/abook/product/overview.md).
- **Stack:** SwiftUI, Foundation, Observation, system `libsqlite3`, `WebKit` (two strictly isolated WebViews: script-disabled `abook-epub://` for EPUB content, hidden `1×1` `abook-pi://` for `pi-mobile`), `PDFKit` (native PDF, zero third-party PDF libs), plus MIT SwiftPM packages `ZIPFoundation` and `SwiftSoup` for EPUB.
- **Embedded Engine (`engines/pi-mobile/`):** Static `esbuild` bundle (`platform: "browser"`) of `@earendil-works/pi-ai` and `@earendil-works/pi-durable`, built explicitly before opening/archiving Xcode (gitignored `dist/`; Xcode copies only and fails clearly if missing). Native Swift `PiEngineKit` bridges fixed-path `SQLiteService` (rollback on lost engine), provider-scoped streaming `NetProxy`, `BookToolService` (Spoiler-Guarded outline/read/search), and `StudyToolService` (replay-idempotent MCQ quiz cards). Zero `Vendor/` binaries and zero `esbuild-wasm`/dynamic JS extensions. Bridge remains unproven until the Phase 3 spike passes. See [docs/abook/contracts/pi-mobile-engine.md](docs/abook/contracts/pi-mobile-engine.md).
- **Stores:** Under `Application Support/abook/`: `epubs/<slug>/`, `pdfs/<slug>/`, `sessions/pi_sessions.sqlite`; `UserDefaults` for reading positions, typography, non-secret provider metadata, and 3 editable prompt presets; Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) for API keys. See [docs/abook/contracts/local-data.md](docs/abook/contracts/local-data.md).

---

## 4. Boundaries

- **Cross-app isolation:** `apps/novels` MUST NOT import or read `apps/abook` or `engines/pi-mobile`, and vice versa. Storage roots (`Application Support/novels/` vs `Application Support/abook/`) never overlap.
- **Within each app:** Domain models do not import SwiftUI, UIKit, AppKit, WebKit, or PDFKit. Persistence and services do not depend on feature views. Actors return results to UI coordination on `@MainActor`.
- **`novels` specific:** `AIReadingService` and `PrefetchManager` share one `SQLiteProcessedChapterCache` (no second AI cache). No SwiftData, Core Data, Keychain, or persisted Network Logger.
- **`abook` specific:** EPUB `WKWebView` (`abook-epub://`, script-disabled) MUST remain strictly isolated from `pi-mobile` `WKWebView` (`abook-pi://`). Spoiler Guard MUST be enforced in Swift across every book-derived model input (outline, read, search, and passage selection), never by prompt text alone. `NetProxy` MUST stay scoped to the active configured provider destination (including redirects), never acting as a general-purpose proxy.

---

## 5. Verification and Maintenance

- **Verification:** `./init.sh` is canonical (format → lint → iOS + unsigned macOS build → focused iOS unit tests). Once `apps/abook` exists, extend `init.sh` with `--app novels|abook` while keeping `./init.sh` checking all active apps and keeping `novels` free of Node/npm.
- **Runtime limits:** Simulator runs on iOS 26.5, not the 26.0 floor; unsigned macOS builds do not exercise provisioning or iCloud sync.
- **Maintenance:** Update this map when app boundaries, code maps, or verification commands change. Preserve `docs/novels/samples/van-gioi-chi-rut-thuong-he-thong.zip`.
