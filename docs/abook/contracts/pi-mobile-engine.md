# Contract — Embedded `pi-mobile` Engine (`abook`)

> Architecture and bridge contract between Swift `PiEngineKit` (`apps/abook`) and the static JavaScript bundle (`engines/pi-mobile`). Adapted selectively from MIT-licensed `Reindeer-AI/pi-ios` (pinned baseline commit `5cc3b7f2a12d5e8daa14cc6e27f0f22e638526fe`), stripping shell/Python/llama.cpp and dynamic extensions. Decision → [pi-mobile-engine ADR](../decisions/pi-mobile-engine.md). Behavior → [ai-study-agent.md](../product/ai-study-agent.md).

> **Verification status:** Static `pi-mobile` bridge, recovery barrier, native tool services, and adaptive AI Study UI are live and verified by automated Node `pi-durable` tests, focused unit tests, and real hidden `WKWebView` E2E tests against a local loopback mock server (built on iPhone, iPad, and unsigned macOS). Live real-device cloud + LAN Ollama/vLLM, real OS WebContent kill, and signed macOS Data Protection Keychain smoke tests remain manual release gates.

## 1. Runtime Topology

```text
SwiftUI (iPhone / iPad / Mac)
  │ commands / streaming events
  ▼
PiEngineKit (Swift @MainActor)
  ├── Hidden 1×1 WKWebView (inactiveSchedulingPolicy = .none, scheme abook-pi://)
  ├── EngineSchemeHandler ──► serves static dist/{index.html,engine.js,quickjs.wasm} from app bundle (never exposed to EPUB WebView)
  ├── SQLiteService       ──► fixed path Application Support/abook/sessions/pi_sessions.sqlite (rollback on lost engine)
  ├── NetProxy            ──► streaming URLSession fetch + native cancellation, scoped to active provider endpoint
  ├── BookToolService     ──► read-only EPUB/PDF outline, read, search (enforces Spoiler Guard + importId bound)
  └── StudyToolService    ──► replay-idempotent MCQ quiz presentation
  ▲ WKScriptMessageHandler ("pi") + custom scheme RPC
  │
engines/pi-mobile/dist/{engine.js,quickjs.wasm} (static esbuild bundle + pinned quickjs-wasi Wasm, platform: browser, target: safari17)
  ├── @earendil-works/pi-ai       (pinned lockfile; multi-provider streaming/tool-calling + app-local CustomProvider via createProvider)
  ├── @earendil-works/pi-durable  (pinned lockfile; durable SQLite sessions, auto-compaction with backgroundTokens: 0, event stream, codemode)
  ├── @earendil-works/pi-codemode (portable InlineCodemodeSandbox + quickjs.wasm; models: false, no ExecutionEnv, bounded host caps)
  └── Book/Study tool definitions + native-enforced system wrapper around editable prompt preset
```

## 2. Explicit Build & Packaging Contract (`engines/pi-mobile/`)

- Source lives outside `apps/` at `engines/pi-mobile/` (TypeScript + `esbuild`, pinned `package-lock.json`).
- **Explicit build outside Xcode (gitignored `dist/`):**
  1. Run `cd engines/pi-mobile && npm ci && npm run build` explicitly before opening or archiving `apps/abook.xcodeproj`.
  2. `engines/pi-mobile/dist/` (`engine.js`, `index.html`, `quickjs.wasm`) is gitignored.
  3. Xcode copies `dist/{index.html,engine.js,quickjs.wasm}` as read-only bundle resources and **fails the build with a clear error message** if any artifact is missing (Xcode never invokes `npm`/`node` implicitly).
  4. `init.sh --app abook` checks Node/bundle prerequisites and verifies the built bundle without installing dependencies; `init.sh --app novels` never touches Node/npm.
- **Hard exclusions (personal/sideload-first minimalism):**
  - Static bundled `@earendil-works/pi-codemode/portable` + pinned `quickjs.wasm` is permitted under engine-only CSP `'wasm-unsafe-eval'` (`models: false`, no `ExecutionEnv`, bounded host memory/poll/wall-clock/nested-call caps; only read-only book tools callable from codemode).
  - MUST NOT bundle `esbuild-wasm`, dynamic internet extension loaders, `pi-coding-agent`, `pi-tui`, or `pi-mcp`.
  - MUST NOT bundle `Vendor/` binaries (a-Shell, dash, CPython, llama.cpp), Crabbox, GitHub tools, or browser automation.
  - Any unguarded Node built-in import, external import, or computed `require()`/`import(expr)` remaining in `dist/engine.js` fails `npm run build`.

## 3. Native Book & Study Tools (`defineTool` — v1 Set of 4)

All tools execute in Swift via `PiEngine` bridge and use the same locator/bounds captured at turn start `(bookKey, importId, maxAllowedUnit)`:

| Tool | Input | Output | Guardrails |
|---|---|---|---|
| `book_outline` | `{}` (active book) | Ordered TOC / PDF outline list (`index`, `title`, `depth`, `unitIndex`) | Scoped to active `(bookKey, importId)`; **Spoiler Guard:** omits entries with `unitIndex > maxAllowedUnit`; capped at 500 items |
| `book_read` | `{ unitIndex: Int, offsetChars?: Int, maxChars?: Int }` | `{ unitIndex, title, text, hasMore, nextOffset }` | **Spoiler Guard:** rejects `unitIndex > maxAllowedUnit` with structured `spoiler_blocked` error naming `maxAllowedUnit`; `maxChars` capped (default 8,000, max 16,000) |
| `book_search` | `{ query: String, ignoreDiacritics?: Bool, maxResults?: Int }` | Matches `[ { unitIndex, title, snippet } ]` | Reuses offline EPUB/PDF search; **Spoiler Guard:** filters out `unitIndex > maxAllowedUnit`; cap 20 results per call |
| `study_present_quiz` | `{ quizId: String, questions: [ { id, question, options: [String], correctIndex: Int, explanation: String, citation?: String } ] }` | `{ presented: true, count }` | **MCQ only** (1–5 items per call). **Replay-idempotent** by `quizId` so transcript reload/recovery never duplicates cards or triggers side effects |

*(Notes tools `study_notes_read` / `study_notes_write` and short-answer grading cards are deferred beyond v1.)*

## 4. Provider, Streaming `NetProxy` & Storage Details

- **Custom providers:** Define an app-local `CustomProvider` TypeScript type (not a `pi-ai` export) and register user-configured OpenAI-compatible servers via `pi-ai`'s `createProvider(...)`.
- **Streaming `NetProxy`:** Implement streaming HTTP/SSE fetch over the custom scheme with native `URLSession` task cancellation (buffered fetch is insufficient for streaming). Scope `NetProxy` strictly to the active configured provider endpoint/host (including redirects); reject any unrelated destination. Observe ABook's ATS policy and iOS Local Network permission (`NSLocalNetworkUsageDescription` for LAN self-hosted endpoints).
- **Credentials:** Store API keys in Apple Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`). Prefer injecting auth headers inside native `NetProxy` where pinned `pi-ai` adapters allow; if keys must pass into trusted `engine.js` RAM for a provider adapter, document that boundary and test that keys never appear in persisted config, SQLite transcripts, or logs.
- **Fixed-path `SQLiteService`:** Implement the portable `pi-durable` `SqliteDatabase` adapter with one explicit owner, a single fixed DB path (`Application Support/abook/sessions/pi_sessions.sqlite`, no caller-selected paths), queued serialization, and **automatic rollback of any open transaction if the hidden WebView terminates or is replaced**.

## 5. Lifecycle, Recovery & Release Verification Gates

- **Startup:** App opens Library immediately without blocking on `WKWebView` boot; `PiEngine` boots lazily on first AI Panel open or book-delete cleanup when persisted study artifacts exist.
- **No silent paid retries on recovery:** On app relaunch or `onTermination` WebView rebuild, reopen committed session history from SQLite **read-only** (using a disposable snapshot if a live WAL exists), mark unfinished turns `interrupted`, and require explicit user Retry. Do NOT blindly invoke upstream `Harness.resume()` if it could reschedule an interrupted paid API call.
- **Stale event invalidation:** Stop, engine restart, book overwrite (`importId` change), or book deletion MUST invalidate any in-flight turn ID for the affected book and discard late events.
- **Release verification gates:**
  1. Automated (live in `./init.sh --app abook`): pinned `@earendil-works/pi-ai` and `@earendil-works/pi-durable` bundle gate (no Node built-ins / computed imports), Node `pi-durable` crash-snapshot non-replay proof (fresh Send & explicit Retry), and real hidden `WKWebView` streaming / Stop / recovery E2E against loopback mock server.
  2. Manual signed-device gate: smoke-test one cloud provider (Keychain API key) AND one keyless local OpenAI-compatible server (Ollama/vLLM) on signed iPhone and Mac, plus real OS process kill / relaunch.

## Links

- Engine ADR: [pi-mobile-engine.md](../decisions/pi-mobile-engine.md)
- Agent behavior: [ai-study-agent.md](../product/ai-study-agent.md)
- Local data: [local-data.md](./local-data.md)
- Security: [SECURITY.md](../../../SECURITY.md)
