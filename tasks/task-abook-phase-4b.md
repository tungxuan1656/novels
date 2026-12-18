# Task: ABook Phase 4b — Multi-Book Conversations (Cap 5), Scoped Tools, Cross-Book `codemode` & `Drew on` Source Jumps

- **Status:** active
- **Owner:** agent (design reviewed with `pi` at `--effort medium` via `ctx_2ad5b9a3702e`)
- **Depends on:** Phase 4a (`PR #66`, `PR #68`), Step 0 (`PR #65`)
- **Canonical docs:** [ai-study-agent.md](../docs/abook/product/ai-study-agent.md), [pi-mobile-engine.md](../docs/abook/contracts/pi-mobile-engine.md), [navigation-and-screens.md](../docs/abook/design/navigation-and-screens.md), [task-abook-post-v1-roadmap.md](task-abook-post-v1-roadmap.md)

## Scope

1. **Multi-book attachments (cap = 5 per conversation):**
   - Evolve `session.updateAttachment` into CAS action-based attachment management (`attach`, `detach`, `upgradeRevision`, `setSpoilerGuard`) fenced by `(expectedAliases, expectedNextAliasIndex)` (plus `expectedSpoilerGuard` for guard toggles). Enforce cap = 5, reject duplicate `bookKey`, allocate never-reused aliases (`b1`, `b2`, ...), and disclose non-redaction of prior history on detach/upgrade.
   - Require all attached books to be `.live` to send; surface per-book status, Spoiler Guard toggle, `"Gỡ"`, and `"Cập nhật bản mới"` inline.
2. **Scoped multi-book tools + cross-book `codemode`:**
   - Pin all 1–5 attached revisions simultaneously in `BookToolService.arm(capability:contexts:)` keyed by alias; fence multi-book `activeTurnBookKeys` in `PiEngineCoordinator` and `PiEngine` so mutating any attached book cancels/disarms the active turn without affecting unrelated books.
   - `book_outline`, `book_read`, `book_search` resolve `bookId` in Swift (optional default only when omitted and `books.count == 1`; explicit unknown ID always errors; required when `books.count > 1`). Enforce shared per-turn call/evidence caps across direct and nested `codemode` calls, plus parent `codemode` output cap.
   - Skip small-model `contextWindow` Settings UI and keep upstream `pi-durable` compaction defaults untouched (owner confirmed models are >= 128K up to 1M; retain `backgroundTokens: 0` as a pre-existing transport/lifecycle safeguard).
3. **Native `"Đã dựa trên"` (`Drew on`) chips & non-persisting source peeks:**
   - Persist trusted `abookSources` strictly from verified non-empty `book_read`/`book_search` tool results (`details.abookSources`, collected across nested `codemode` calls via `wrapTool` without replacing upstream `calls`) and vetted user passages (`entry: { kind: "abook.user", data: { abookSources } }`), projected in shared `transcriptOf` for both read-only and writable transcript pages.
   - Render `"Đã dựa trên"` chips next to their originating user/tool rows; disable stale/missing chips without substituting newer revisions; keep detached-but-still-live exact revisions jumpable.
   - Same open reader: unit-anchor peek using `searchOrigin` + `SearchReturnBar` (Return/Close only; zero progress writes). Cross-book or from `Hội thoại`: transient `AppRoot`-owned preview destination backed by exact `(bookKey, importId, unitIndex)` that never writes `activeSession` or `ReadingPositionStore`.

## Acceptance Criteria

- [ ] Multi-book CAS mutations enforce cap = 5, reject duplicate `bookKey`, preserve never-reused aliases, reject stale membership/guard CAS, and clear `interruptedTurn` on membership/revision edits.
- [ ] `BookToolService` pins 1–5 revisions atomically, enforces per-book Spoiler Guard and `bookId` resolution (defaulting only when omitted with 1 book), and `PiEngineCoordinator`/`PiEngine` fence all attached book keys on mutation/invalidation.
- [ ] Direct `book_read`/`book_search`, nested `codemode` calls, and vetted `"Hỏi AI"` passages persist verified `abookSources` in SQLite entries and survive read-only/writable reload & pagination without fabricating chips from prose or script JSON.
- [ ] Tapping a live `"Đã dựa trên"` chip peeks the exact revision & unit (in-reader or transient `AppRoot` preview) without modifying committed reading progress or `activeSession`; stale/missing chips are disabled.
- [ ] Full `./init.sh` passes and independent `pi` (`--effort medium`) review approves before merge.

## Non-Goals

- Small-model `contextWindow` Settings UI or custom compaction scaling (dropped per owner decision).
- Highlights/notes (Phase 5), `LearnHarness` guided loop (Phase 6), TTS/translation/OCR/vision (Phase 7).

## Evidence

*(To be filled upon full verification and `pi` review.)*
