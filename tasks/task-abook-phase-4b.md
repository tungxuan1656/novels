# Task: ABook Phase 4b — Multi-Book Conversations (Cap 5), Scoped Tools, Cross-Book `codemode` & `Drew on` Source Jumps

- **Status:** done
- **Owner:** agent (design reviewed with `pi` at `--effort medium` via `ctx_2ad5b9a3702e`; implementation approved by independent `pi` re-review via `ctx_c2f66cf13196`)
- **Depends on:** Phase 4a (`PR #66`, `PR #68`), Step 0 (`PR #65`)
- **Canonical docs:** [ai-study-agent.md](../docs/abook/product/ai-study-agent.md), [pi-mobile-engine.md](../docs/abook/contracts/pi-mobile-engine.md), [navigation-and-screens.md](../docs/abook/design/navigation-and-screens.md), [task-abook-post-v1-roadmap.md](task-abook-post-v1-roadmap.md)

## Scope

1. **Multi-book attachments (cap = 5 per conversation):**
   - Evolve `session.updateAttachment` into a single `session.updateAttachments` API (`attach`, `detach`, `upgradeRevision`, `setSpoilerGuard`) fenced by `(expectedAliases, expectedNextAliasIndex)`. Enforce cap = 5, reject duplicate `bookKey`, allocate never-reused aliases (`b1`, `b2`, ...), and disclose non-redaction of prior history on detach/upgrade.
   - Require all attached books to be `.live` to send; surface per-book status, Spoiler Guard toggle, `"Gỡ"`, and `"Cập nhật bản mới"` inline.
2. **Scoped multi-book tools + cross-book `codemode`:**
   - Pin all 1–5 attached revisions simultaneously in `BookToolService.arm(capability:contexts:)` keyed by alias; fence multi-book `activeTurnBookKeys` in `PiEngineCoordinator` and `PiEngine` so mutating any attached book cancels/disarms the active turn without affecting unrelated books.
   - `book_outline`, `book_read`, `book_search` resolve `bookId` in Swift (optional default only when omitted and `books.count == 1`; explicit unknown ID always errors; required when `books.count > 1`). Enforce shared per-turn call/evidence caps across direct and nested `codemode` calls, plus parent `codemode` output cap.
   - Skip small-model `contextWindow` Settings UI and keep upstream `pi-durable` compaction defaults untouched (owner confirmed models are >= 128K up to 1M; retain `backgroundTokens: 0` as a pre-existing transport/lifecycle safeguard).
3. **Native `"Đã dựa trên"` (`Drew on`) chips & non-persisting source peeks:**
   - Persist trusted `abookSources` strictly from verified non-empty `book_read`/`book_search` tool results (`details.abookSources`, collected across nested `codemode` calls via `wrapTool` without replacing upstream `calls`) and vetted user passages (`entry: { kind: "abook.user", data: { abookSources } }`), projected in shared `transcriptOf` for both read-only and writable transcript pages.
   - Render `"Đã dựa trên"` chips next to their originating user/tool rows; disable stale/missing chips without substituting newer revisions; keep detached-but-still-live exact revisions jumpable.
   - All `"Đã dựa trên"` source chips open a unified transient `AppRoot`-owned preview sheet (`StudySourcePreviewSheet`, `isPreviewOnly: true`) backed by exact `(bookKey, importId, unitIndex)` that never writes `activeSession` or `ReadingPositionStore` (avoiding in-reader peek state machines).

## Acceptance Criteria

- [x] Multi-book CAS mutations enforce cap = 5, reject duplicate `bookKey`, preserve never-reused aliases, reject stale membership/guard CAS, and clear `interruptedTurn` on membership/revision edits.
- [x] `BookToolService` pins 1–5 revisions atomically, enforces per-book Spoiler Guard and `bookId` resolution (defaulting only when omitted with 1 book), and `PiEngineCoordinator`/`PiEngine` fence all attached book keys on mutation/invalidation.
- [x] Direct `book_read`/`book_search`, nested `codemode` calls, and vetted `"Hỏi AI"` passages persist verified `abookSources` in SQLite entries and survive read-only/writable reload & pagination without fabricating chips from prose or script JSON.
- [x] Tapping a live `"Đã dựa trên"` chip opens the unified exact-revision `StudySourcePreviewSheet` without modifying committed reading progress or `activeSession`; stale/missing chips are disabled.
- [x] Full `./init.sh` passes and independent `pi` (`--effort medium`) review approves before merge.

## Non-Goals

- Small-model `contextWindow` Settings UI or custom compaction scaling (dropped per owner decision).
- Highlights/notes (Phase 5), `LearnHarness` guided loop (Phase 6), TTS/translation/OCR/vision (Phase 7).

## Evidence

- `cd engines/pi-mobile && npm run typecheck && npm run build && npm test`: PASS (10/10 Node tests, including multi-book CAS cap/duplicates/monotonic aliases/per-book guard, multi-book `codemode` `bookId` scoping, failed-codemode 32k text cap, and read-only/writable `abookSources` parity).
- Full `./init.sh` (both `novels` and `abook`: SwiftFormat, strict SwiftLint 0 violations, `pi-mobile` bundle & tests, iPhone 26.5 / iPad 26.2 / unsigned macOS builds, and `novelsTests` + `abookTests`): PASS.
- Independent read-only `pi` review (`--effort medium`): approved at `b001fe2` (`ctx_c2f66cf13196`) after fixing EPUB source-peek TOC/Return fencing, failed `codemode` output cap, and exact-empty/whitespace `bookId` resolution.
- Coverage limits: iOS 26.5 / iPadOS 26.2 simulator checks and unsigned macOS builds do not prove minimum-OS (26.0) runtime behavior, signed Finder/"Open With" sandboxing, live-network EPUB isolation, signed macOS Data Protection Keychain, or live cloud/LAN Ollama-vLLM end-to-end smoke checks.
