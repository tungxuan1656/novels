# SECURITY.md — Monorepo (`novels` & `abook`)

> Shared security posture and per-app trust boundaries. Do not invent unapproved encryption, telemetry, or log-retention mechanisms here.

## Shared Rules

- **Single user, local-first:** Neither app has user accounts, multi-user auth, or a hosted app backend.
- **No secrets in repo:** Docs, fixtures, and examples MUST NOT contain real API keys, tokens, or credentials. Use redacted placeholders (`{"Authorization":"Bearer ..."}`).
- **Transport:** Prefer HTTPS for remote LLM/API endpoints. Local self-hosted endpoints (e.g., `localhost`, LAN Ollama/vLLM/proxy) over plain HTTP transmit prompts and keys unencrypted on that network.
- **No secret logging:** Never log raw API keys, `Authorization`, `x-api-key`, or credential headers to OSLog, crash logs, or disk.

---

## `novels` Boundaries

- **Data & sync:** Private iCloud shares only reading checkpoints between the user's Apple devices; it never uploads books, chapter text, settings, caches, or credentials.
- **Catalog auth:** None (read-only public listing and `exportUrl`). See [catalog-api.md](docs/novels/contracts/catalog-api.md).
- **AI & audio credentials:** `AI_API_KEY`, `AUDIO_API_KEY`, and `AI_CUSTOM_HEADERS` are stored in `UserDefaults` via `@Observable` (no Keychain per [local-persistence.md](docs/novels/decisions/local-persistence.md)). Masked in Settings UI; auth headers redacted in in-session diagnostics.
- **Diagnostics:** In-session RAM ring buffer (500 entries) only; no persisted Network Logger ([diagnostic-log-viewer.md](docs/novels/decisions/diagnostic-log-viewer.md)).
- **Network scope:** Catalog, uncached AI, optional sentence audio, and explicit user-tapped Google lookup need network; local reading and Apple speech do not. ATS allows arbitrary HTTP loads for user-configured endpoints (default `http://localhost:8317`).

---

## `abook` Boundaries

- **Offline EPUB WebView isolation (`abook-epub://`, live):**
  - Loads only local archive entries and bundled fonts with `preferences.allowsContentJavaScript = false`, strict CSP (`default-src 'none'; script-src 'none'`), fail-closed `WKContentRuleList` blocking outbound subresources and child frames, isolated `WKContentWorld` bridge, and single-use app-initiated navigation allowlist.
  - Explicit user-tapped `http`/`https` links open in the system browser.
  - Archive ingestion enforces 100 MB cap, 5,000-entry cap, path-traversal checks, CRC32 verification on all yielded entries, and fail-closed `META-INF/encryption.xml` parsing (font-only OCF obfuscation skipped via 404; DRM rejected). See [epub-reader.md](docs/abook/decisions/epub-reader.md).
- **Local PDF validation (live):** `PDFKit` validates archive openability locally, rejects password-locked PDFs, and enforces a provisional 200 MiB pre-copy import/disk cap (not a PDF memory-safety guarantee). External user files are copied read-only and never modified or deleted.
- **Outbound EPUB read aloud:** The native VieNeu-TTS client accepts `localhost` for local testing and IPv4 literals in `100.64.0.0/10` for remote use. The range check does not authenticate a peer or prove the Tailscale route. Explicit first-use confirmations for the API key and book text are separate. Reject system proxy routes and redirects before sending book text or credentials to an intermediary; no background synthesis or disk audio cache. Signed-device tests of the intended private route are required before release. See [EPUB Read Aloud](docs/abook/product/epub-read-aloud.md).
- **Outbound AI data disclosure:** When the user explicitly sends an AI request, book excerpts returned by tools, selected passages, user questions, and prior session context are transmitted to the user-configured LLM provider or self-hosted endpoint. ABook discloses this outbound transmission per destination before first send (and records consent in `ABOOK_AI_CONSENTED_DESTINATIONS_V2`). Offline reading, search, and viewing past transcripts never transmit data.
- **Embedded `pi-mobile` WebView isolation (`abook-pi://`):**
  - Runs only the static build-time `dist/engine.js`, `dist/index.html`, and pinned `dist/quickjs.wasm` assets shipped inside `ABook.app`.
  - **Sandboxed model scripts only (no dynamic extension downloads):** Static bundled `@earendil-works/pi-codemode/portable` (`InlineCodemodeSandbox` + `quickjs.wasm`, requiring `'wasm-unsafe-eval'` in engine CSP only, never `'unsafe-eval'`) may execute model-written JavaScript snippets solely against ABook's Swift-enforced read-only book tools (`models: false`, no `ExecutionEnv`, bounded memory/poll/wall-clock/nested-call caps). MUST NOT include `esbuild-wasm`, remote JS extension downloading, shell (`a-Shell`/`dash`), or CPython runtimes. User-customizable prompt presets are plain text stored in `UserDefaults`; Spoiler Guard and tool rules remain enforced outside editable prompt text and outside the QuickJS sandbox.
  - **Scoped native tools:** `BookToolService` exposes only the active book's read-only outline, bounded text, and offline search (enforcing Spoiler Guard in Swift across outline, read, search, and passage selection). `SQLiteService` enforces one fixed database path (`Application Support/abook/sessions/pi_sessions.sqlite`) with no caller-selected paths. `pi-mobile` has no arbitrary filesystem access, and EPUB content never has access to the engine bridge.
  - **Networking, ATS & LAN policy (separate from `novels`):** Outbound LLM calls flow through Swift streaming `NetProxy` (`URLSession`), scoped strictly to the active configured provider endpoint/host (including redirects — never a general-purpose HTTP proxy). ABook opts into app-wide HTTP with `NSAllowsArbitraryLoads` on iOS, iPadOS, and macOS. AI connection probes and streaming require HTTPS except for `localhost`, loopback literals, or RFC 1918 IPv4 literals. HTTP does not encrypt credentials or content. The ATS exception does not replace app-level destination restrictions, WebView isolation, or standard HTTPS certificate validation. iOS/iPadOS still require Local Network permission for applicable endpoints (`NSLocalNetworkUsageDescription`).
  - **Credentials:** Provider API keys live in Apple Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, scoped to `com.tungxuan.abook`); non-secret provider metadata lives in `UserDefaults`. Prefer injecting credentials at the native `NetProxy` transport boundary where pinned `pi-ai` adapters support it; if real keys must cross into trusted `engine.js` RAM for an upstream adapter, treat `engine.js` RAM as inside the credential boundary and verify by test that keys never enter persisted config, SQLite transcripts, or logs.
