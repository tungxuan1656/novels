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

- **Pre-review verification (2026-12-17):** Full `./init.sh` PASSED (exit 0, 1m52s): SwiftFormat 0, SwiftLint `--strict` 0 across 209 Swift files (`novels` 119 / `abook` 90), `verify_pi_mobile_bundle` PASS (2.4 MiB bundle, 0 Node built-ins, 0 forbidden packages, `tsc --noEmit` PASS, Node recovery barrier test PASS), all 5 platform builds PASS (0 warnings in `abook`), `novelsTests` PASS, `abookTests` PASS (including `PiEngineCoreServicesTests` and all 5 real `WKWebView` `PiEngineWebViewE2ETests`).
- **Next action:** Impartial read-only review by a fresh `pi` (`effort: high`), fix any findings, re-verify `./init.sh`, and squash-merge PR 3 into `main`.
