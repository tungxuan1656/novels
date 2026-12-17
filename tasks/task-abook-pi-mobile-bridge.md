# ABook Embedded `pi-mobile` Static Bridge Proof (PR 3 / Phase 3a)

- Status: active
- Owner: Coding agent (designed with partner `pi`, impartial review by separate `pi` at `effort: high`)
- Required to start: PR 2 (#55) merged to `main`
- Required to integrate/release: full `./init.sh` passing both `novels` (100% Node-free) and `abook` (iPhone, iPad, unsigned macOS, `verify_pi_mobile_bundle`, Node recovery barrier test, and `abookTests` including real `WKWebView` E2E tests); real-device live cloud + LAN Ollama/vLLM smoke test remains a release gate for Phase 3b

## Scope

PR 3 delivers Phase 3a of ABook on branch `feat/abook-pi-mobile-bridge` (tested static bridge, NO production AI Chat/Settings UI yet):
- **`engines/pi-mobile/`:** Pinned `@earendil-works/pi-ai` (`1.5.2`), `@earendil-works/pi-durable` (`1.5.2`), `@earendil-works/chord` (`1.5.2`), `typebox` (`1.3.27`), devDeps `esbuild` (`0.28.2`), `typescript` (`7.0.2`). Browser-only overrides eliminate Node built-in imports/loaders; `build.mjs` hard-fails on any Node built-in import or forbidden package (`esbuild-wasm`, `quickjs-wasi`, `pi-codemode`, `pi-coding-agent`, `pi-tui`, `pi-mcp`). Outputs gitignored `dist/{engine.js,index.html,bundle-manifest.json}` (~2.4 MiB).
- **Non-replay recovery barrier (`StudyEngineRuntime`):** Opens SQLite read-only (`readOnly: true`) with transport & tools disarmed; projects unfinished runs as interrupted; before the first writable Send/Retry, reopens writable (paused), aborts stale queued submissions (`abortSubmission`) and live tasks (`abortTask`) while paused, drains abort finalizers with transport & tools disarmed until `inspect()` is empty (bounded, fail-closed).
- **Native Swift host (`apps/abook/Services/PiEngine/`):**
  - `PiEngine` + `PiEngine+Bridge` + `PiEngine+Parsing`: lazy hidden 1×1 `WKWebView` (`inactiveSchedulingPolicy = .none`), dedicated `abook-pi://` `EngineSchemeHandler` strictly isolated from `abook-epub://`, main-frame & owning-WebView bridge checks, external navigation blocking, `webViewWebContentProcessDidTerminate` recovery without silent paid retries.
  - `SQLiteService`: single fixed path `Application Support/abook/sessions/pi_sessions.sqlite`, `sqlite3_set_authorizer` blocking `ATTACH`/`DETACH`/`load_extension`/disallowed pragmas + blocking `VACUUM INTO`, generation-bound transaction tokens + automatic rollback on engine loss.
  - `NetProxy`: streaming `URLSessionDataDelegate` over `abook-pi://app/net`, strict turn capability & active provider origin/port/base-path allowlist, redirect blocking (`willPerformHTTPRedirection`), native Keychain auth header injection (`KeychainService`, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`), native cancellation on Stop.
  - `BookToolService` & `StudyToolService`: atomic EPUB/PDF revision pinning, native Spoiler Guard across `book_outline`, `book_read`, `book_search`, and passage selection witness checks, scanned PDF `noExtractableText` signal, and persistent replay-idempotent MCQ quizzes (`study_present_quiz`) with conflict rejection.
  - Non-secret AI settings & 3 editable prompt presets (`qa_tutor`, `chapter_analysis`, `mcq_quiz`) in `SettingsStore` (`UserDefaults`) with per-preset reset.
- **Packaging & Verification:** Explicit copy-only Xcode Run Script phase with declared input/output paths failing clearly if `dist/` is missing; `com.apple.security.network.client` in `abook-macOS.entitlements`; `NSLocalNetworkUsageDescription` + `NSAllowsLocalNetworking` in `apps/abook/Info.plist`; `init.sh --app abook` checks `dist/` + typecheck + Node recovery test without running `npm install`, while `init.sh --app novels` stays 100% Node-free.

## Acceptance

- [x] Static `engines/pi-mobile/dist/engine.js` builds cleanly with zero Node built-ins and zero forbidden packages (`esbuild-wasm`, `quickjs-wasi`, `pi-codemode`, etc.), and Xcode copies it read-only without invoking Node/npm.
- [x] Node recovery test and real hidden `WKWebView` E2E tests prove streaming SSE, native Keychain auth without leaking secrets to SQLite, tool-calling + replay-idempotent MCQ quiz, mid-stream Stop cancellation, redirect blocking, and kill/reopen non-replay safety.
- [x] `SQLiteService` enforces single fixed path, authorizer restrictions, and transaction rollback on engine loss; `BookToolService` enforces native Spoiler Guard across outline, read, search, and passage selection.
- [ ] Full `./init.sh` passes across `novels` and `abook` (0 warnings in `abook`/`abookTests`), and an impartial `pi` reviewer signs off before merge.

## Sources

- [pi-mobile engine contract](../docs/abook/contracts/pi-mobile-engine.md) · [pi-mobile engine ADR](../docs/abook/decisions/pi-mobile-engine.md) · [AI Study Agent](../docs/abook/product/ai-study-agent.md) · [Local data contract](../docs/abook/contracts/local-data.md)

## Verification and Handoff

- **Pre-review verification (2026-12-17):** Full `./init.sh` PASSED (exit 0, 1m52s) at `1a46175`.
- **Impartial review (`task_89bf4193ebc4`, `HOLD` — 13 findings) fixes verified (2026-12-17):**
  - P1 #1: True zero-write `SQLITE_OPEN_READONLY` reopen (no DB creation on absent path; pure `SELECT` + `@earendil-works/chord/delta` projection without running Chord migration writes).
  - P1 #2: Durable physical SQLite purge of `document_revisions`/`documents`/`entries`/`submissions`/`tasks`/`conversations` rows + verification `COUNT(*) == 0` on session/book deletion, plus `StudyToolService.deleteQuizzes(forBookKey:)`.
  - P1 #3: Abrupt-crash SQLite+WAL+SHM snapshot tests in Node (`recovery.test.mjs`) and real production `webViewWebContentProcessDidTerminate` recovery E2E test proving zero-write reopen + non-replay on both Fresh Send and Explicit Retry (`continueInterrupted: true`).
  - P2 #4–#11 & P3 #12–#13: Early synchronous turn reservation & Stop cancellation + `stoppingTurnTask` ordering; double-crash durable `interruptedTurn` marker; host-only SQLite generation authority + authorizer blocking raw JS `BEGIN`/`SAVEPOINT` and `load_extension` (`arg2`) + separated native pragmas; `NetProxy` userinfo/dot-segment/encoded-traversal rejection, reflected secret redaction on upstream 4xx/5xx, weak delegate + `invalidate()`; macOS `kSecUseDataProtectionKeychain`; `StudyToolService` session/bookKey binding + duplicate `quiz_presented` suppression; atomic `build.mjs` staging + dynamic `import()` gate + fail-closed `init.sh` Node/dep check; single-flight `bootTask` + nav-fail/timeout settling + `defer` cleanup before throwing `arm`; PDF `maxUnitIndex` scan bound + stale post-disarm discard; latched gated SSE & binary secret scan in tests.
  - Full `./init.sh` PASSED (exit 0, 1m52s): SwiftFormat 0, SwiftLint `--strict` 0 across 209 Swift files (`novels` 119 / `abook` 90), `verify_pi_mobile_bundle` PASS (2435.7 KiB bundle, 0 Node built-ins, 0 forbidden packages, `tsc --noEmit` PASS, 2/2 Node recovery tests PASS), all 5 platform builds PASS (0 warnings in `abook`/`abookTests`), `novelsTests` PASS, `abookTests` PASS.
- **Impartial re-review (`task_f15a6c387c12`, `HOLD`) fixes verified (2026-12-18):**
  - P1 #2 (Retryable durable purge): `StudySessionsDoc.pendingPurges` durably retains deleted session IDs until physical SQLite purge + 4-table `COUNT(*) == 0` verification succeeds (fault-injected retry test in `recovery.test.mjs`). `StudyToolService` persists atomically before updating in-memory `records` (disk-failure retry test in `PiEngineCoreServicesTests`).
  - P2 #8 (Streaming byte-level secret redaction): `SecretStreamRedactor` performs byte-level streaming redaction across arbitrary callback & UTF-8 scalar boundaries on ALL upstream responses (2xx + 4xx/5xx) with zero latency on non-matching SSE chunks; verified by unit test + split-chunk 401 & 200 SSE E2E tests + binary disk scan.
  - P2 #4 (Early Stop & quiesce): Synchronous pre-submit & post-submit cancellation checks in `sessions.ts` (`onBeforeSubmitAdmission` test + immediate next Send); `stopTurn` refuses `conversation.abort` while unverified (`!recoveryVerified`); `PiEngine` separates `activeEventTurnId` (immediate delta cutoff on Stop) from `activeTurnId` and awaits `waitForTurnToQuiesce` before releasing `stoppingTurnTask`.
  - P2 #1 (WAL read-only reopen): Checkpointed DB with no live `-wal` opens with `SQLITE_OPEN_READONLY | SQLITE_OPEN_URI` (`immutable=1`, zero sidecar writes); live `-wal` without `-shm` falls back to `PRAGMA query_only = ON` + strict read-only C authorizer (`isReadOnly = true`). Both cases tested directly in `PiEngineCoreServicesTests`.
  - P2 #11 (Recovery failure un-wedging): `beginWebContentTerminationRecovery` clears matching `recoveryTask` on both success and failure, notifies `onContentProcessTerminated(nil)` on failure, and scopes readiness timeout/cancellation to `readyGeneration` (tested in `testFailedWebContentRecoveryClearsTaskAndAllowsSubsequentStart`).
  - P2 #10 (Computed `require` gate): Extracted `bundle-gate.mjs` rejecting esbuild dynamic-require warnings and emitted `__require(` / `require(expr)` / `import(expr)` calls (unit-tested in `recovery.test.mjs`).
  - P2 #6 (Scalar PRAGMA setter ban): `SQLiteAuthorizerPolicy` enforces `arg2 == nil` on scalar read-only pragmas (`user_version`, `schema_version`, etc.), denying `PRAGMA user_version = 42` while permitting reads.
  - P3 #3, #5, #13: Clarified delegate simulation vs real OS process kill + tested independent Retry and Fresh Send after separate simulated terminations; strengthened double-crash test to snapshot inside hook and assert persisted `interrupted-<ts>` ID; `MockOpenAILoopbackServer` cancels `startContinuation` on `stop()` and scopes chunk timeouts per waiter ID.
  - Full `./init.sh` PASSED (exit 0, 1m01s): SwiftFormat 0, SwiftLint `--strict` 0 across 209 Swift files, `verify_pi_mobile_bundle` PASS (2437.8 KiB bundle, `tsc --noEmit` PASS, 5/5 Node tests PASS), all 5 platform builds PASS (0 warnings in `abook`/`abookTests`), `novelsTests` PASS, `abookTests` PASS.
- **Next action:** Final re-check with impartial `pi` reviewer (`dispatch:ctx_1d9bdec84f11`, `effort: high`) for `APPROVE`, then squash-merge PR 3 into `main`.
