# Task: ABook Phase 4a — Independent Conversations (0–1 Book), Two-Tab Root & Core Fixes

- **Status:** done
- **Owner:** agent (design review `ctx_3f40b70ecdde`, independent `pi` reviews `ctx_48cf5a58c8c7` + `ctx_b114c6c58d7b` `--effort high`, final round-3 self-review approved by owner after `pi` 429 quota reset)
- **Branch:** `feat/abook-phase-4a-independent-conversations` (branched off `main` at `2fed579`)
- **Depends on:** Step 0 (`2fed579`, PR #65), locked roadmap ([task-abook-post-v1-roadmap.md](task-abook-post-v1-roadmap.md))
- **Canonical docs:** [local-data.md](../docs/abook/contracts/local-data.md), [library-and-reading.md](../docs/abook/product/library-and-reading.md), [ai-study-agent.md](../docs/abook/product/ai-study-agent.md), [navigation-and-screens.md](../docs/abook/design/navigation-and-screens.md), [pi-mobile-engine.md](../docs/abook/contracts/pi-mobile-engine.md)

## Scope

1. **Additive Independent Conversation Model (0–1 Book) & Engine/Storage Fixes:**
   - Extend `StudySessionMeta` with additive `attachments?: BookAttachment[]` and `nextAttachmentAliasIndex?: number` (`alias`, `bookKey`, `importId`, `title`, `spoilerGuardEnabled`), normalized across BOTH read-only and writable paths without mutating SQLite on read-only open.
   - Add CAS-checked `session.updateAttachment` (checking `expectedAlias` + `expectedNextAliasIndex` in the committing transaction, fencing old & incoming `bookKey`s against library mutations, minting never-reused aliases, clearing stale passages/consent, and requiring fresh Send after attachment edits).
   - Support 0-book turns cleanly: keep native provider transport and session-scoped quiz capability armed while disarming `BookToolService` in Swift and filtering book tools out of both model and `codemode` execution; fix `PiEngine.invalidateActiveTurnForBookChange` so `nil` `activeBookKey` does not match book changes.
   - Inject revision-pinned committed reading location (`format`, `committedUnitIndex`) into the system prompt separately from Spoiler Guard ceiling (never uncommitted peek index; no book-controlled prose titles in system prompt).
   - Decouple book deletion from conversation deletion: deleting a book invalidates any active turn for that book and deletes only the book files & reading position, keeping conversations intact with `"Sách không còn trên máy"` badge + explicit `"Gỡ đính kèm"`. Retain an ID-only retryable pending-purge path for explicit conversation deletes and pre-upgrade tombstones until SQLite + quiz sidecar + read-only snapshots all succeed.
   - Make `StudyToolService` strictly `sessionId`-owned (replay identity by `(sessionId, quizId, questions)`), reload & validate `presented_quizzes.json` before duplicate checks and writes (`ENOENT` = empty; corrupt/unreadable file refuses write and never silently overwrites).
2. **Two-Tab Root (`Thư viện` | `Hội thoại`), Conversations Management & Library Search:**
   - Add `TabView(selection:)` with `.tabViewStyle(.sidebarAdaptable)` in `AppRoot.swift` (`Thư viện` and `Hội thoại` tabs), factoring active-tab awareness into Reader `isActive` and external `.onOpenURL` routing.
   - Add `ConversationsListView` (all 0-book and 1-book conversations, create standalone or book-attached chat, delete, open detail reusing `AIStudyPanelView` with live committed reading progress from `EPUBProgressStore`).
   - Keep Reader's AI inspector/sheet filtered to conversations attached to the open book, with cross-owner session change notifications, `"Phiên bản cũ"` + `"Cập nhật bản mới"` (with non-retraction disclosure), and `"Sách không còn trên máy"` + `"Gỡ đính kèm"`.
   - Add `.searchable` in `LibraryView` matching title and author case/diacritic-insensitively.
3. **Transcript Pagination, Inline Quiz Anchoring, Block Markdown, Smart Scroll, Multiwindow Settings & Strict Probe:**
   - Add newest-first keyset pagination (`beforeEntryId`, `limit`, default 200) to `session.transcript` across both read-only and writable paths returning ascending ID order with `hasMoreOlder` / `oldestEntryId` and `"Tải tin nhắn cũ hơn"`.
   - Anchor `QuizCardView` inline right under its first successful non-duplicate `study_present_quiz` tool entry (resolving legacy IDs across page boundaries; rendering unmatched fallback cards only when `hasMoreOlder == false`; tracking live streaming pending quizzes without duplication).
   - Add settled native block Markdown renderer (headings, bullet/numbered lists, fenced code blocks, blockquotes, paragraphs with inline `AttributedString`) while keeping live streaming inline.
   - Replace unconditional streaming auto-scroll with `onScrollGeometryChange`-driven bottom pinning + floating jump-to-bottom button when scrolled up.
   - Guard multiwindow Settings edits via dirty-field baselines & atomic per-provider patch methods on `SettingsStore` so stale windows cannot clobber concurrent edits, revive deleted providers, or mis-bind keys.
   - Tighten `AIProviderProbeService`: refuse HTTP redirects in shared probe `URLSession` delegate (including `GET /models` and retry) and validate real non-streaming chat-completion choice/message JSON shape.

## Non-Goals

- Multi-book attachments (> 1 book), cross-book tools, and `Drew on` source chips (Phase 4b).
- Offline highlights/notes (Phase 5), `LearnHarness` guided loop (Phase 6), TTS/translation/OCR (Phase 7).
- Changes to `apps/novels/`.

## Acceptance Criteria

- [x] Legacy sessions without `attachments` open read-only with zero DB writes, normalize to `b1` (next `b2`), and never reuse aliases across detach/upgrade.
- [x] Book deletion keeps conversations intact with `"Sách không còn trên máy"` badge; explicit conversation delete retains retryable ID-only purge across SQLite, quiz sidecar, and read-only snapshots; unreadable `presented_quizzes.json` refuses destructive overwrite on both `presentQuiz` and `deleteSession`.
- [x] 0-book turns arm provider + quiz tools while blocking both direct and nested `codemode` book tools; deleting an unrelated book does not abort an active 0-book turn.
- [x] CAS `session.updateAttachment` prevents stale-window clobbering (including empty → attached → empty ABA) and enforces attachment match at Send.
- [x] Two-tab root (`Thư viện` | `Hội thoại`), Reader inspector filtering, committed reading location injection, and Library `.searchable` work across iPhone, iPad, and macOS.
- [x] Transcript pagination returns identical ascending order on read-only & writable paths, anchors inline quizzes cleanly across page boundaries, renders settled block Markdown, and respects user scroll-up while streaming.
- [x] Multiwindow Settings field patches preserve sibling edits/deletes; `AIProviderProbeService` blocks redirects and rejects non-completion 2xx responses.
- [x] Full `./init.sh` (all apps) passes with 0 lint/format violations and review findings resolved (2 independent `pi` `--effort high` rounds + owner-approved final self-review).

## Verification Evidence

- `2026-12-18` (final): `./init.sh` (all apps) passed — SwiftFormat + SwiftLint `--strict` (0 violations across 249 files), `novels` iOS 26.5 + macOS unsigned builds + `novelsTests`, `pi-mobile` typecheck + bundle gate + 22/22 Node tests, `abook` iOS 26.5 + iPadOS 26.2 + macOS unsigned builds + all `abookTests`.
- Independent `pi` review (`--effort high`) rounds 1 & 2 (`ctx_48cf5a58c8c7`, `ctx_b114c6c58d7b`): all 11 findings from round 1 and all 5 follow-up findings from round 2 resolved (including iOS 26.2 `StudyToolService` `nonisolated deinit` fix verified 20/20 on iPadOS 26.2). Round-3 verification completed via self-review per owner instruction after `pi` hit provider 429 quota limit, plus keyless-LAN Keychain skip and idle pending-refresh drain fixes.
- Coverage limits (not exercised by simulator/unsigned checks): minimum-OS (26.0) runtime behavior, signed macOS Data Protection Keychain, signed Finder/Open With sandboxing, live-network EPUB isolation, live cloud/LAN Ollama-vLLM end-to-end smoke checks, and interactive two-window iPad drag/resize checks.

## Next Action

Squash-merge PR #66 into `main`, then proceed to Phase 4b (`tasks/task-abook-post-v1-roadmap.md`).
