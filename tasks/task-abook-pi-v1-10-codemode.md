# Task: ABook Step 0 — Upgrade `pi-mobile` to Upstream `pi v1.10.0` + Portable `pi-codemode` (`quickjs.wasm`)

- **Status:** done
- **Owner:** agent (design sign-off with `pi` `task_e494f84088cd`; independent impartial `pi` reviewer `--effort high` required before merge)
- **Branch:** `feat/abook-pi-v1-10-codemode` (branched off `main` at `64e79f6`)
- **Depends on:** PR #64 (`64e79f6`), locked roadmap ([task-abook-post-v1-roadmap.md](task-abook-post-v1-roadmap.md))
- **Canonical docs:** [pi-mobile-engine.md](../docs/abook/contracts/pi-mobile-engine.md), [pi-mobile-engine ADR](../docs/abook/decisions/pi-mobile-engine.md), [SECURITY.md](../SECURITY.md), [AGENTS.md](../AGENTS.md)

## Scope

1. **Upstream `earendil-works/pi` `v1.10.0` Pin Upgrade (`engines/pi-mobile/`):**
   - Bump `@earendil-works/pi-ai`, `@earendil-works/pi-durable`, `@earendil-works/chord` from `1.5.2` to exact `1.10.0` and add `@earendil-works/pi-codemode` `1.10.0` (with pinned `quickjs-wasi` `3.6.2` asset verified at build time).
   - Set `backgroundTokens: 0` on `DEFAULT_COMPACTION_POLICY` so blocking compaction works while detached background network spend cannot fire outside a turn capability.
2. **Portable `pi-codemode` (`InlineCodemodeSandbox` + `quickjs.wasm`) Integration:**
   - Copy pinned `quickjs-wasi/quickjs.wasm` into `engines/pi-mobile/dist/quickjs.wasm` alongside `dist/engine.js` and `dist/index.html`, with atomic publish/cleanup and SHA-256 manifest entry.
   - Add `'wasm-unsafe-eval'` ONLY to engine `index.html` CSP `script-src` (never `'unsafe-eval'`, never touch EPUB WebView CSP).
   - Compile `abook-pi://app/quickjs.wasm` once per WebView generation via native browser `fetch` + `WebAssembly.compile` (never via `NetProxy`, never on read-only history open).
   - Install `createCodemodeExtension({ sandbox, models: false })` (no `ExecutionEnv`, no custom globals, no pending namespaces) into `registry` and default `settings.extensions`.
   - Enforce host safety caps on `sandbox.start(...)`: host wall-clock deadline cap (overriding Durable's unbounded `.start()` default), tuned `interruptBudget` (`20_000` polls), `memoryLimitBytes` (`32 MiB`), and nested book tool call/evidence caps; keep `study_present_quiz` model-only (only `book_outline`, `book_read`, `book_search` callable from `codemode`).
   - Close `Harness` before closing `sandbox` on shutdown/recovery.
3. **Swift Host, Xcode Packaging & Verification Gates:**
   - Serve `/quickjs.wasm` (`Content-Type: application/wasm`) in `EngineSchemeHandler`.
   - Verify `quickjs.wasm` presence in `PiEngine` preflight, Xcode copy script (`project.pbxproj`), and `init.sh`.
   - Update `engines/pi-mobile/bundle-gate.mjs` and `init.sh` to allow the audited portable `pi-codemode` + `quickjs-wasi` closure while preserving strict bans on `node:*`, external imports, computed `require()`/`import(expr)`, `esbuild-wasm`, `pi-coding-agent`, `pi-tui`, `pi-mcp`, and adding negative tests.
4. **Tests (Node + Real Hidden `WKWebView` iOS Simulator E2E):**
   - Cross-version `v1.5.2 -> v1.10.0` crash-store migration & non-replay recovery fixture.
   - `v1.10.0` Codemode crash recovery (committed journal entry + pending child tool → zero VM/tool/provider replay on reopen, fresh Send & explicit Retry succeed).
   - Tight-loop Stop + in-flight nested-call Stop (no late side effects, subsequent Send succeeds).
   - Explicit conversation delete purge covering `pi.codemode.run`, `pi.codemode.journal`, and `pi.codemode.store`.
   - Real hidden `WKWebView` E2E test (`PiEngineWebViewE2ETests`) executing `codemode` with `Promise.all([tools.book_search, tools.book_read])` + Spoiler-Guard-blocked next-unit read against loopback mock server.

## Non-Goals

- Do NOT redesign conversations into multi-book / independent sessions yet (that is Phase 4a/4b).
- Do NOT change `apps/novels/` or add any Node dependency to `novels` verification.
- Do NOT enable `models: true`, `ExecutionEnv`, shell/Python/MCP, or dynamic JS downloads.

## Acceptance Criteria

- [x] `engines/pi-mobile` builds cleanly on `v1.10.0` with `dist/{index.html,engine.js,quickjs.wasm}` and updated `bundle-gate.mjs` + `init.sh`.
- [x] `createCodemodeExtension` executes parallel native `book_search` / `book_read` inside hidden `WKWebView` while enforcing Swift Spoiler Guard and rejecting `study_present_quiz` from inside codemode.
- [x] Host wall-clock deadline, poll budget (`20_000`), memory limit (`32 MiB`), and nested-call caps are enforced on `.start()`.
- [x] Cross-version `1.5.2 -> 1.10.0` crash recovery, `1.10.0` Codemode mid-script crash non-replay, tight-loop/in-flight Stop, and full Codemode doc/store purge all pass automated tests.
- [x] Full `./init.sh` (all apps) passes with 0 lint/format violations and 0 warnings in `abook`.
- [x] Independent impartial `pi` reviewer (`--effort high`) approves `main..HEAD` with zero unresolved blockers (`ctx_4337cd449d24`, `APPROVE` at `8a1369c`).

## Verification Evidence

- Full `./init.sh` (all apps — `novels` + `abook`) at `8a1369c` (unified shared per-turn book tool budget across direct & nested calls): **PASS** (1m58s):
  - `swiftformat --lint apps` + `swiftlint lint --strict apps` (0 violations, 0 serious across 231 Swift files).
  - `novels`: iPhone 17 Pro (`iOS 26.5`), unsigned macOS, `novelsTests` all PASS (`apps/novels/` untouched).
  - `engines/pi-mobile`: `npm run typecheck`, `npm run build` (`dist/engine.js` 2,343.8 KiB + `dist/quickjs.wasm` 622.5 KiB + `'wasm-unsafe-eval'` CSP + `bundle-gate.mjs`), and **18/18 Node tests** (`recovery.test.mjs` + `codemode.test.mjs`, including 25-call Durable admission boundary, mixed invalid-nested + direct + nested shared-budget regression, valid-JSON evidence-budget overflow, mid-codemode crash Fresh Send + Retry non-replay, live-crash schema v2 → v3 upgrade, and captured-ID `document_revisions` purge) PASS.
  - `abook`: iPhone 17 Pro (`iOS 26.5`), iPad (`iOS 26.2`), unsigned macOS, and all `abookTests` (including strict `role: "tool"` assertions in real hidden `WKWebView` `PiEngineCodemodeE2ETests`) PASS.
- Independent impartial `pi` review (`--effort high`, `ctx_1114df989038` → `ctx_10be424401fc` → `ctx_4337cd449d24`): **APPROVE** at `8a1369c` with zero remaining blockers.
- Coverage limits: signed-device cloud + keyless LAN smoke tests, minimum-OS `26.0` runtime floor, and real OS WebContent kill remain manual release checks.

## Next Action

Squash-merge PR #65 into `main` and begin Phase 4a ([task-abook-post-v1-roadmap.md](task-abook-post-v1-roadmap.md)).
