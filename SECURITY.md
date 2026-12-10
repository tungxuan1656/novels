# SECURITY.md — Novels

> No invented credential store, encryption, or log-retention mechanism here.

## Confirmed Boundaries

- **Single user.** No app account, multi-user features, or server-side session. Private iCloud shares only reading checkpoints between the user’s Apple devices; it never receives book files, chapter text, settings, caches, or credentials. Library and Reader work offline after import (BR-01). See [reading progress sync](docs/decisions/reading-progress-sync.md).
- **Catalog auth:** none. Listing is read-only; download link is public `exportUrl`. See `docs/contracts/catalog-api.md`.
- **AI auth:** the masked `AI_API_KEY` setting generates `Authorization: Bearer ...`. Custom `AI_CUSTOM_HEADERS` authentication wins case-insensitively. Native Anthropic authentication still uses custom `x-api-key`; the app does not convert Bearer. No secret is hard-coded in docs or business rules. See `docs/contracts/ai-service.md` and `docs/contracts/settings-schema.md`.
- **Storage for `AI_API_KEY`, `AUDIO_API_KEY` and `AI_CUSTOM_HEADERS`:** `UserDefaults` via `@Observable`. No `Keychain`. See `docs/contracts/local-data.md` and `docs/contracts/settings-schema.md`.
- **No persisted Network Logger:** removed from product and design (see `docs/decisions/network-logger-removed.md`). In-session diagnostic timeline only, with redaction per `docs/decisions/diagnostic-log-viewer.md`. No credential at-rest, no retention.
- **Network scope:** catalog (`BOOKS_API_URL`), AI (`OPENAI_API_URL`), optional sentence audio (`docs/contracts/audio-service.md`), and explicit Google sentence lookup need network. Google lookup opens the system browser (an in-app sheet on iPhone) and sends only the selected sentence in a search query, never a chapter automatically. No scraping or Google account/API integration. Apple speech uses the system synthesizer; voices may need an initial system download. API speech sends only the selected sentence and model on an explicit tap, using a separate Bearer key over fixed HTTPS. No API sentence, credential or response-body logging; no persisted audio or automatic retries. Session audio and its sentence/model/credential cache keys stay in RAM and are not serialized. Reading, local EPUB import/reading, library, settings sanitize, offset, and typography restore need no network. ATS permits HTTP for all domains via `NSAllowsArbitraryLoads`. HTTP sends content and credentials without transport encryption; prefer HTTPS. Port `8317` belongs to the default endpoint.
- **Offline EPUB WebView isolation:** `EPUBReaderView` loads only local archive entries and whitelisted bundled fonts over `novels-epub://` with `preferences.allowsContentJavaScript = false`, strict CSP (`default-src 'none'; script-src 'none'`), a fail-closed `WKContentRuleList` blocking outbound subresources and child frames, an isolated `WKContentWorld` bridge, and a single-use app-initiated navigation allowlist. Explicit user-tapped `http`/`https` links inside an EPUB open in the system browser instead of navigating the reader WebView. Archive ingestion enforces a 100 MB source/uncompressed cap, 5,000-entry cap, path-traversal checks, CRC32 verification on all entries yielded by `ZIPFoundation`, and fail-closed `META-INF/encryption.xml` parsing (`shouldResolveExternalEntities = false`, allowing font-only OCF obfuscation skipped via 404 fallback in v1). See `docs/decisions/epub-reader.md`.
- **No secrets in repo:** docs and examples contain no real API keys, tokens, or credentials. Use redacted placeholders (`Bearer ...`). Do not add them.

## Sensitive Inputs

- `AI_API_KEY`, `AUDIO_API_KEY` and custom JSON settings can contain credentials. Mask the key in Settings and redact authentication headers in diagnostics. Treat their values as sensitive and keep them out of docs and examples. The app ignores invalid JSON (see `docs/contracts/settings-schema.md`).

## Guidance for Contributors

- Use redacted placeholders in docs (for example `{"Authorization":"Bearer ..."}`).
- Link settings handling to `docs/contracts/settings-schema.md` and local boundaries to `docs/contracts/local-data.md` rather than duplicating.
- Do not add `Keychain` or persisted log-retention/network-logging mechanisms. In-session diagnostics only per `docs/decisions/diagnostic-log-viewer.md`. See `docs/decisions/local-persistence.md`.
