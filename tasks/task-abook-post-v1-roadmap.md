# Task: ABook Locked Post-v1 Roadmap (Step 0 & Phases 4–7)

- **Status:** active (Step 0 and Phases 4a–6 done; Phase 7 EPUB read aloud in progress)
- **Owner:** agent (architectural sign-off with `pi` via `task_638447c606d6`, `task_ea9409a38d62`, `task_e494f84088cd`)
- **Depends on:** PR #58–#64 (`task-abook-settings-and-display-names.md`)
- **Canonical docs:** [overview.md](../docs/abook/product/overview.md), [ai-study-agent.md](../docs/abook/product/ai-study-agent.md), [navigation-and-screens.md](../docs/abook/design/navigation-and-screens.md), [pi-mobile-engine.md](../docs/abook/contracts/pi-mobile-engine.md), [SECURITY.md](../SECURITY.md)

## Guiding Principles

- Maximize upstream `earendil-works/pi` (`pi-durable`, `pi-ai`, `chord`, portable `pi-codemode`) on exact lockfile pins rather than maintaining a custom agent loop or `pi-ios` fork.
- Personal/sideload-first policy: static bundled `quickjs.wasm` (`InlineCodemodeSandbox`) is approved strictly against Swift-enforced book tools; still no dynamic internet code downloads, `esbuild-wasm`, `Vendor/` shell/Python/llama binaries, SwiftData/Core Data, or cross-app Swift package with `novels`.
- Each phase ships as a clean, independently reviewed PR with focused regression tests and full `./init.sh`.

## Locked Phase Sequence

1. **Step 0 (`done`, PR #65) — Upstream `pi v1.10.0` + Portable `pi-codemode` (`quickjs.wasm`):**
   - Tracked in [task-abook-pi-v1-10-codemode.md](task-abook-pi-v1-10-codemode.md).
2. **Phase 4a (`done`, PR #66) — Independent Conversations (0–1 Book), Two-Tab Root & Core Fixes:**
   - Tracked in [task-abook-phase-4a.md](task-abook-phase-4a.md).
   - Evolve `StudySessionMeta` to first-class independent conversations with additive `attachments: [BookAttachment]` (normalized across both read-only and writable paths); move quiz ownership to `sessionId`.
   - Book deletion keeps conversations intact with `"Sách không còn trên máy"` badge (eliminating book-delete vs chat-purge loss); book overwrite marks attachment `"Phiên bản cũ"` with explicit `"Cập nhật bản mới"` (new never-reused alias).
   - Thin `sessions.ts` (`createConversation(...init...)`, paginated transcript reads); add native 2-tab root (`Thư viện` | `Hội thoại`, `.sidebarAdaptable` on iPad/Mac) while keeping Reader inspector filtered to conversations attached to the open book.
   - Core fixes: refuse destructive writes over unreadable quiz sidecar, guard stale multiwindow Settings overwrites, tighten `Test Connection` (block redirects + validate JSON completion), inline `QuizCardView` anchored by `(sessionId, quizId)` with legacy fallback, settled native block Markdown renderer (headings, lists, code fences), stop forced auto-scroll when user scrolled up, inject revision-pinned committed reading location into prompt, add `.searchable` in Library.
3. **Phase 4b (`done`, PR #69) — Multi-Book Attachments (Cap 5), Scoped Tools + Cross-Book `codemode` & `Drew on` Source Jumps:**
   - Tracked in [task-abook-phase-4b.md](task-abook-phase-4b.md).
   - Attach/detach up to 5 active books per conversation with per-book committed Spoiler Guard & revision pinning; explicitly disclose that detaching stops future tool access without redacting prior history.
   - Scope `book_outline`, `book_read`, `book_search` by explicit `bookId` with practical output caps + shared per-turn evidence cap + cross-book `codemode` queries (keeping upstream `pi-durable` 128K+ model defaults; no small-model `contextWindow` Settings UI per owner decision).
   - Native **"Đã dựa trên" (`Drew on`)** tappable chips derived strictly from verified tool outputs (direct + nested `codemode`) & vetted user passages, jumping via non-persisting peek without moving committed reading progress or `activeSession`.
4. **Phase 5 (`done`, PR #70) — Offline Highlights & Notes:**
   - Tracked in [task-abook-phase-5.md](task-abook-phase-5.md).
   - Single-color highlight + optional plain note per book revision (`annotations.json` under the book folder, serialized under repository root lock with atomic writes, EPUB UTF-16 DOM-verified locator, PDF single-page contiguous range with clear cue for cross-page selection, peek jump, Markdown export, Spoiler-safe Ask AI).
5. **Phase 6 (`done`) — `LearnHarness` Guided Study Loop (`Measure → Plan → Teach → Practice`):**
   - Tracked in [task-abook-phase-6.md](task-abook-phase-6.md).
   - 4th editable preset `guided_study` (`"Học chủ động"`), one model-only static tool `study_propose_lesson` (single-book scope, native Spoiler Guard & unit-range validation, replay-idempotent `presented_lessons.json`), per-book root-locked `study_loop.json` (`StudyLesson`, `StudyPracticeCard`, `StudyAttempt`), and offline `StudyLoopSheet` (`Lộ trình` | `Ôn luyện`) with recall-before-reveal gate, repair retry, and post-reveal revision-verified source peeks.
6. **Phase 7 — Lightweight Reading Aids (Small Independent PRs):**
   - EPUB read aloud via VieNeu-TTS: [feature design](../docs/abook/product/epub-read-aloud.md) and [implementation task](task-abook-epub-read-aloud.md).
   - Inline selection translation (reusing approved provider/consent + revision-keyed cache), opt-in single-page PDF vision snapshot (preview + destination image consent + native PDFKit/CoreGraphics resize, text-only models unaffected) and/or on-device Apple Vision OCR per page, GitHub feedback link.

## Next Action

Follow the EPUB read-aloud task for its review and release gates. Start the other Phase 7 reading aids only when approved.
