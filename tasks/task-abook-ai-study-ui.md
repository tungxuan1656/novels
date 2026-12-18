# Task: ABook Adaptive AI Study UI, Settings, "Hỏi AI" & Book-Delete Cleanup (PR 4 / Phase 3b)

- **Status:** done
- **Owner:** agent (partner design review by `pi` `task_011e952a6cd5`; independent impartial `pi` reviewer `structworker_5d12fb09-788d-47c8-8f90-999b4b64588e` `APPROVE` at `b0ff810` via `task_43313cf3d8df`)
- **Branch:** `feat/abook-ai-study-ui` (branched off `main` at `200ccda`)
- **Depends on:** PR 3 (`#56`, merged at `200ccda`, [task-abook-pi-mobile-bridge.md](task-abook-pi-mobile-bridge.md))
- **Canonical docs:** [ai-study-agent.md](../docs/abook/product/ai-study-agent.md), [navigation-and-screens.md](../docs/abook/design/navigation-and-screens.md), [local-data.md](../docs/abook/contracts/local-data.md), [pi-mobile-engine.md](../docs/abook/contracts/pi-mobile-engine.md), [SECURITY.md](../SECURITY.md)

## Scope

1. **Lazy App-Owned Engine Coordinator (`PiEngineCoordinator`):**
   - Lazily boots `PiEngine` on first AI panel open or when book deletion detects persisted study artifacts (`contentsOfDirectory` without `fileExists` preflight).
   - Serializes per-book mutations (`reserveBookMutation` / `releaseBookMutation`) against AI turn admission, enforces owner-scoped Stop and event routing, scopes book-change invalidation by `bookKey`, and defers `providers.sync` while a turn is active.
2. **Adaptive AI Study Panel (`apps/abook/Features/AIStudy/`):**
   - Mounted via SwiftUI `.inspector(isPresented:)` on both `EPUBReaderView` and `PDFReaderView` (trailing split panel on regular iPad/Mac, automatic sheet on compact iPhone) without unmounting `EPUBWebView` or `PDFKitView`.
   - Session switcher/create/delete, read-only banner for prior-revision (`importId` mismatch) sessions, Spoiler Guard switch bound to committed reading unit (never loading/peek), 3-preset selector (`qa_tutor`, `chapter_analysis`, `mcq_quiz`), destination-bound first-send outbound disclosure (`ABOOK_AI_CONSENTED_DESTINATIONS_V2`), separate draft Send vs interrupted-turn Retry, streaming deltas with collapsible thinking, interactive replay-idempotent `QuizCardView`s, and owner-scoped Stop.
3. **`"Hỏi AI"` Passage Selection:**
   - EPUB isolated-world debounced `selectionchange` bridge + PDF single-page user-only selection observer (rejecting multi-page and programmatic search highlight selections).
   - Floating `AskAIPassagePill` stamping `(bookKey, importId, unitIndex, text)`, validated natively via `BookToolService.validatePassageSelection` both on pick and again right before Send, with Spoiler Guard unlock prompt when selecting from a peeked unit past `committedSpoilerUnit`.
4. **AI Settings & Prompt Presets (`apps/abook/Features/Settings/`):**
   - Active model picker (`SelectableModelOption` keyed by `provider.id + model.id`), built-in OpenAI/Anthropic Keychain key management (zero secrets in `UserDefaults`), custom OpenAI-compatible self-hosted server CRUD, and 3 fixed editable prompt presets with per-preset Reset to Default and native guardrail notice.
5. **Cleanup-First Book Deletion & Multiwindow Safety (`LibraryViewModel`):**
   - Reserves per-book mutation, revalidates `expectedImportId` before touching study history (stale multiwindow delete never purges a newer revision's sessions), runs `purgeStudyDataBeforeBookDelete` before removing book files (failing `StudyToolService` on corrupt/unreadable `presented_quizzes.json` and aborting book removal on cleanup failure), and broadcasts `.abookLibraryDidChange` with `bookKey`, `action`, and `importId`.
6. **Localization & Final Docs Cleanup:**
   - All new user-facing Vietnamese strings registered with semantic keys in `apps/abook/Resources/Localizable.xcstrings`.
   - Scrub completed `Target: Phase 3` labels from active docs (`AGENTS.md`, `ARCHITECTURE.md`, `README.md`, `SECURITY.md`, `docs/abook/`) while explicitly retaining remaining manual signed-device release gates.

## Non-Goals

- No shared Swift package with `apps/novels`; `apps/novels` remains untouched and 100% Node-free.
- No session fork UI, short-answer grading cards, automatic study notes/memory tools, filesystem Markdown skills, one-tap citation jumps, PDF color inversion, or scanned-PDF OCR (all deferred beyond v1).
- No dynamic JS extensions, `esbuild-wasm`, or `Vendor/` binaries.

## Acceptance Criteria

- [x] `PiEngineCoordinator` enforces lazy boot, per-book mutation reservation, owner-scoped Stop/events, `bookKey`-scoped invalidation, and deferred `providers.sync`.
- [x] Adaptive AI Study Panel mounts via `.inspector(isPresented:)` on EPUB and PDF readers with toolbar toggle (`⌘\`), session CRUD, read-only prior-revision enforcement, Spoiler Guard toggle bound to committed progress, 3 presets, interactive MCQ `QuizCardView`, streaming + Stop, and distinct interrupted Retry.
- [x] Per-destination first-send outbound data disclosure blocks first send until accepted and persists only the consented destination URL in `UserDefaults`.
- [x] `"Hỏi AI"` captures provenance-stamped EPUB and single-page user PDF selections, validates natively against Spoiler Guard and book text on pick and before Send, and unlocks Spoiler Guard only on explicit user confirmation.
- [x] AI Settings edits Keychain API keys (never `UserDefaults`), manages custom OpenAI-compatible servers, picks active model, and edits/resets all 3 prompt presets.
- [x] Book deletion is cleanup-first with stale-revision protection: cleanup failure aborts deletion without removing book files or claiming success; stale delete never purges a newer revision's study history.
- [x] Focused unit suites (`AIStudyViewModelTests`, `BookDeleteSessionCleanupTests`, `AISettingsAndPresetsTests`) plus all existing `abookTests` and `novelsTests` pass via full `./init.sh`.
- [x] Independent impartial `pi` reviewer (`--effort high`) approves `main..HEAD` with zero unresolved blockers (`APPROVE` at `b0ff810`, `task_43313cf3d8df`).

## Verification Evidence

- Full `./init.sh` (all apps — `novels` + `abook`) at `b0ff810`: **PASS** (1m02s):
  - `swiftformat --lint apps` + `swiftlint lint --strict apps` (0 violations, 0 serious across 224 Swift files).
  - `novels`: iPhone 17 Pro (`iOS 26.5`), unsigned macOS, and `novelsTests` all PASS (`apps/novels/` untouched).
  - `engines/pi-mobile`: `npm run build` + `tsc --noEmit` + 11/11 Node tests (`node --test test/*.mjs`) PASS.
  - `abook`: iPhone 17 Pro (`iOS 26.5`), iPad (`iOS 26.2`), unsigned macOS (0 compiler warnings in `abook`/`abookTests`), and all `abookTests` (including `AIStudyViewModelTests`, `AIStudyRegressionTests`, `AIStudyConcurrencyRegressionTests`, `AIStudyInterleavingTests`, `BookDeleteSessionCleanupTests`, `AISettingsAndPresetsTests`, `PiEngineWebViewE2ETests`) PASS.
- Independent impartial `pi` review (`effort: high`, `structworker_5d12fb09-788d-47c8-8f90-999b4b64588e`): **APPROVE** at `b0ff810` (`task_43313cf3d8df`), independently verifying quick checks, all 11 Node tests, 36 focused simulator tests, and the real WebView interleaving probe with zero remaining blockers.
- Markdown link check: 107 repository `.md` files checked, 0 broken relative links.
- Remaining manual signed-device release gates (disclosed, not proven by simulator/unsigned Mac checks):
  - Minimum OS `26.0` runtime floor (verified on iOS 26.5 / iPadOS 26.2 simulators and unsigned macOS).
  - Signed iCloud sync (`novels`), signed Finder/"Open With" sandboxing (`abook`), live-network Wi-Fi ON EPUB isolation (`abook`), two-window iPad smoke test, real OS WebContent kill, signed macOS Data Protection Keychain, and live cloud + LAN Ollama/vLLM end-to-end smoke check.

## Next Action

Squash-merge PR 4 into `main` and track remaining manual signed-device release smoke checks before external distribution.
