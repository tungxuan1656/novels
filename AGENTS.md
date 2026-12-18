# AGENTS.md

Monorepo hosting two independent offline-first Apple reading apps (no shared Swift package):
- **`novels`** (`apps/novels`, display name `"Truyện"`, `com.tungxuan.novels`): iPhone + Mac (`iOS 26.0+` / `macOS 26.0+`, device family `1`, Vietnamese UI) — ZIP novel reader with AI rewrite/bilingual, sentence audio, prefetch, whole-book search, and private iCloud reading-progress sync.
- **`abook`** (`apps/abook` + `engines/pi-mobile`, display name `"Sách"`, `com.tungxuan.abook`): iPhone + iPad + Mac (`iOS/iPadOS 26.0+` / `macOS 26.0+`, device family `1,2`, Vietnamese UI via `Localizable.xcstrings`) — local EPUB and native `PDFKit` study reader with embedded static `pi-mobile` AI study agent (`@earendil-works/pi-ai` + `@earendil-works/pi-durable` + portable `@earendil-works/pi-codemode` / `quickjs.wasm`).

## Read When Needed

- Monorepo topology, app boundaries and flows: [ARCHITECTURE.md](ARCHITECTURE.md).
- Shared security policy: [SECURITY.md](SECURITY.md).
- Roadmap and task links: [tasks/index.md](tasks/index.md). Verification commands: `init.sh`.

### Novels (`docs/novels/`)

- Product: [overview](docs/novels/product/overview.md), [domain model](docs/novels/product/domain-model.md), [business rules](docs/novels/product/business-rules.md), [flows](docs/novels/product/flows.md), [glossary](docs/novels/product/glossary.md), [integrations](docs/novels/product/integrations.md), `docs/novels/product/functional-specs/`.
- Design: [navigation](docs/novels/design/navigation.md), [screens](docs/novels/design/screens.md), [design system](docs/novels/design/design-system.md).
- Contracts: [contracts index](docs/novels/contracts/index.md), [local data](docs/novels/contracts/local-data.md), [settings](docs/novels/contracts/settings-schema.md), [AI service](docs/novels/contracts/ai-service.md).
- Decisions: [technical index](docs/novels/decisions/index.md), [product decisions](docs/novels/product/decisions.md), [platform scope](docs/novels/decisions/ios-scope.md), [local persistence](docs/novels/decisions/local-persistence.md), [book identity](docs/novels/decisions/book-identity.md), [reading progress sync](docs/novels/decisions/reading-progress-sync.md), [focused unit verification](docs/novels/decisions/verification.md).

### ABook (`docs/abook/`)

- Product: [overview](docs/abook/product/overview.md), [domain model](docs/abook/product/domain-model.md), [library & reading](docs/abook/product/library-and-reading.md), [AI study agent](docs/abook/product/ai-study-agent.md).
- Design: [navigation & screens](docs/abook/design/navigation-and-screens.md).
- Contracts: [local data](docs/abook/contracts/local-data.md), [pi-mobile engine](docs/abook/contracts/pi-mobile-engine.md).
- Decisions: [decisions index](docs/abook/decisions/index.md), [monorepo app split](docs/abook/decisions/monorepo-app-split.md), [EPUB reader](docs/abook/decisions/epub-reader.md), [PDF & platform](docs/abook/decisions/pdf-and-platform.md), [pi-mobile engine](docs/abook/decisions/pi-mobile-engine.md).

Read the relevant app's spec or decision before changing product behavior or architecture. Do not load the other app's docs unless working across both apps. Ask when evidence conflicts.

## Repository Boundaries

- Keep `apps/novels` and `apps/abook` completely independent: separate `.xcodeproj` files, separate `Application Support/<app>/` storage, separate Bundle IDs, and **no shared Swift package**.
- **`novels`:** `apps/novels.xcodeproj`, scheme `novels`, unit tests in `apps/novelsTests/`. Keep one processed-chapter SQLite cache, FileManager/Codable for books, UserDefaults for settings/session. No SwiftData, Core Data, Keychain, WebKit, or third-party SwiftPM packages.
- **`abook`:** `apps/abook.xcodeproj`, scheme `abook`, unit tests in `apps/abookTests/`, and explicit gitignored static JS/Wasm bundle built from `engines/pi-mobile/`. Approved SwiftPM deps: `ZIPFoundation` and `SwiftSoup` (for EPUB). Native `PDFKit` for PDF. Keychain for API keys (`UserDefaults` for non-secret settings/presets). Static bundled `pi-codemode` (`quickjs.wasm`) is approved for sandboxed tool-only execution (personal/sideload-first); no SwiftData, Core Data, `esbuild-wasm`, dynamic internet JS extensions, or `Vendor/` shell/Python/llama binaries.
- Write docs, code, and comments in English. Vietnamese is for user-facing strings and quoted UI examples (`abook` uses `Localizable.xcstrings` for future localization).
- Preserve unrelated changes and the tracked sample ZIP (`docs/novels/samples/van-gioi-chi-rut-thuong-he-thong.zip`). Follow [SECURITY.md](SECURITY.md) for secrets and logging.

## Work Scope

- Start only user-approved work. Keep changes inside its scope and acceptance criteria.
- Use no task record for small, clear work or read-only requests. Read only relevant sources.
- Use skill `harness-task` for non-trivial intake; select other installed skills only when relevant.
- Keep durable local work in `tasks/task-<slug>.md`; use descriptive slugs or existing tracker IDs, not global counters.
- Read the selected task and linked sources, not all task history.
- Keep bounded plans inline. Link a separate plan only for sequencing, coordination, or recovery needs.
- Keep durable behavior and decisions in canonical docs/tests, not task history.

## Ownership And Handoff

- Each task owns its status, owner, acceptance, dependencies, evidence, blockers and next action.
- Use `todo`, `active`, `blocked`, or `done`. Independent tasks can be active concurrently.
- Separate dependencies required to start from integration/release gates; do not serialize independent implementation.
- Agree file ownership or integration order before parallel edits. A task record is not a lock.
- `tasks/index.md` owns roadmap/navigation only. Update it when tasks or roadmap scope change, not on status changes.
- Update only the affected task at a material handoff. Do not create a shared root progress log.
- Record baseline failures; repair them only within approved scope. Ask about unclear ownership or repeated verification failures.
- Mark done only when acceptance passes and full verification evidence is recorded. Done does not require PR merge.
- Disclose uncommitted work and share an accessible PR, branch, or commit when handing off.
- Before removing a task, extract durable knowledge and check incoming links, dependents and the retention decision.

## Verification

- Full: `./init.sh` (or `./init.sh --app novels|abook|all`) runs format, strict lint, iOS/iPadOS and unsigned macOS builds, and focused iOS unit tests. Run full `./init.sh` before task completion, commit or push.
- Quick: `./init.sh --quick` (alias `-q`, optional `--app novels|abook`) runs format and lint, explicitly skipping build and unit tests.
- Help: `./init.sh --help`. Checks run sequentially and stop at the first failure.
- SwiftFormat and SwiftLint are required. Missing tools fail; verification never fixes source or installs dependencies.
- Build/test outputs are allowed. Unit tests isolate temporary data and bypass production startup.
- The staged-Swift pre-commit hook is a fast gate, not a substitute for full verification.
- Update `init.sh` and affected canonical docs when check commands or workspace modules change. Keep `novels` verification free of Node/npm.
- Disclose coverage limits: iOS 26.5 / iPadOS 26.2 simulator checks and unsigned Mac builds do not prove minimum-OS (26.0) runtime behavior, signed iCloud sync (`novels`), signed Finder/"Open With" sandboxing (`abook`), live-network EPUB isolation (`abook`), signed macOS Data Protection Keychain (`abook`), or live cloud/LAN Ollama-vLLM end-to-end smoke checks (`abook`).

<!-- harness 2.0.0 | migrated 2026-10-12 | monorepo 2-app split 2026-12-17 -->
