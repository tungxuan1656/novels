# Task: ABook Phase 6 — `LearnHarness` Guided Study Loop (`Measure → Plan → Teach → Practice`)

- **Status:** done
- **Owner:** agent (lean design reviewed with `pi` at `--effort medium` via `ctx_5a06aa4fcfc2`)
- **Depends on:** Phase 5 (`PR #70`)
- **Canonical docs:** [ai-study-agent.md](../docs/abook/product/ai-study-agent.md), [pi-mobile-engine.md](../docs/abook/contracts/pi-mobile-engine.md), [local-data.md](../docs/abook/contracts/local-data.md), [domain-model.md](../docs/abook/product/domain-model.md), [navigation-and-screens.md](../docs/abook/design/navigation-and-screens.md), [task-abook-post-v1-roadmap.md](task-abook-post-v1-roadmap.md)

## Scope (Lean, High-Signal `LearnHarness` Loop)

1. **Guided Study Preset (`guided_study`) & One Static Validated Tool (`study_propose_lesson`):**
   - Add 4th editable prompt preset `StudyPromptPresetID.guidedStudy` (`"guided_study"`, `"Học chủ động"`, short `"Học sâu"`) composed from 4 customizable `GuidedStudyPhase` prompts (`measure`, `plan`, `teach`, `practice`, capped at `600` chars/phase) alongside the 3 standard presets (capped at `1,500` chars each), plus a `Phương pháp Học chủ động` intro & locked-guardrails section in `StudySettingsView` (first-turn Measure is prompt-guided; proposal schema, spoiler ceiling, and offline recall gates are natively enforced).
   - Add one static model-only tool `study_propose_lesson` in `engines/pi-mobile/src/tools.ts` (`callers: ["model"]`, excluded from `codemode`, excluded on 0-book standalone turns; `replay: "safe"`):
     - Scoped to one attached book via `resolveTurnBook` (optional `bookId` iff 1 book attached; required if >1; defensive `no_book_attached` if 0).
     - Parameters: `proposalId`, `bookId?`, `goal` (1–300 chars), `steps` (2–4 ordered steps: `id`, `title`, `checkQuestion`, `rationale`, `unitIndex?`), `practicePrompt` (`id`, `prompt`, `rationale`, `unitIndex?`).
     - Native Swift `StudyToolService` arms all attached book scopes (keyed by alias with `(bookKey, importId, format, totalUnits, maxAllowedUnit, spoilerGuardEnabled)`), validates capability/session/alias/field bounds, checks `0 <= unitIndex < totalUnits` unconditionally (`unit_out_of_range`), then checks `unitIndex <= maxAllowedUnit` when `spoilerGuardEnabled` (`spoiler_blocked`).
     - Replay-idempotent by `(sessionId, proposalId)` comparing normalized payload **and `(bookKey, importId)`** (`conflicting_proposal_id` on mismatch). Persisted in `sessions/presented_lessons.json` (separate from `presented_quizzes.json`; validated before writes; corrupt file fails closed without overwriting bytes and returns `[]` cleanly on read without breaking chat).
     - Does NOT fabricate `"Đã dựa trên"` (`abookSources`) chips from proposed `unitIndex` values.
     - Transcript anchoring: parses committed `study_propose_lesson` tool-result rows on both read-only and writable paths in `engines/pi-mobile/src/sessions.ts` (no legacy argument lookback, no unmatched fallback, no live unanchored card); deduplicates `(sessionId, proposalId)` preferring the original non-duplicate row when both are loaded.
     - Both `presented_quizzes.json` and `presented_lessons.json` are preflighted before destructive SQLite purge, deleted on both explicit `deleteSession` and startup `pendingPurgeIds` flush, and pending purge markers clear only after both sidecars and snapshots succeed.
   - Inline `GuidedLessonProposalCard` in `AIStudyTranscriptViews` renders the goal, 2–4 step titles, and an explicit `"Lưu lộ trình học"` button (native user action saves to `study_loop.json`; disabled/`"Đã lưu"` once saved or when book revision is stale/missing).
2. **Per-Book Revision-Locked Offline Store (`study_loop.json` + `StudyLoopStore`):**
   - Stored at `Application Support/abook/<epubs|pdfs>/<slug>/study_loop.json` (`{ version: 1, importId, lessons, practiceCards, attempts }`), serialized under `EPUBRootLockTable` / `PDFRootLockTable` alongside `AnnotationStore` and `commitImport` / `deleteBook`.
   - Every mutation (`saveProposal`, `recordStepAttempt`, `advanceStep`, `recordPracticeAttempt`, `deleteLesson`) verifies live `metadata.json` (`importId == expectedImportId`), reloads from disk under lock, mutates by native UUID, caps `attempts` to newest `200`, and writes atomically.
   - `saveProposal` writes the `StudyLesson` + its generated `StudyPracticeCard` in one locked transaction, deduplicating by `sourceProposalKey` (`"sessionId::proposalId"`).
   - `deleteLesson` removes the lesson, its generated `StudyPracticeCard`, and dependent `StudyAttempt` rows in one locked transaction.
   - Only `ENOENT` means empty; corrupt/invalid/mismatched/overflow sidecars fail closed (`.corruptSidecar`) without overwriting bytes, and missing book directories are never recreated.
   - Independent of `pi_sessions.sqlite` (deleting a chat session keeps saved lessons, practice cards, and attempts intact). Book delete/overwrite removes the folder cleanly; update Library delete/overwrite confirmation dialogs + `Localizable.xcstrings` to include `"dữ liệu học tập"`.
3. **Lean Offline Reader UI (`StudyLoopSheet` & `BookStudyLoopModel`):**
   - Single `graduationcap` header button in EPUB and PDF readers opening `StudyLoopSheet` with 2 segments (`Lộ trình` | `Ôn luyện`).
   - **Lộ trình (`Lessons`):** Active step shows neutral title + `checkQuestion` with explanation and source peek **hidden** until the learner submits trimmed reasoning (`revealedBeforeAttempt = false`) or taps explicit `"Chưa chắc / Xem giải thích"` (`revealedBeforeAttempt = true`; text typed after reveal never flips `revealedBeforeAttempt`). After reveal: shows `rationale`, optional revision-verified `"Xem nguồn"` peek (`StudySourcePreviewSheet` via `StudyAttachmentResolver.resolveSourceJump`), and offline outcome buttons:
     - `"Cần ôn lại"` → records `.needsReview` and offers concrete **"Thử giải thích lại"** repair retry.
     - `"Đã nắm"` → records `.understood` and enables explicit `"Bước tiếp theo"` (or points to the lesson's transfer card in `Ôn luyện` after the last step).
     - `"Bỏ qua"` → explicitly records `.skipped` (never equated with `.understood`) and enables explicit `"Bước tiếp theo"`.
   - **Ôn luyện (`Practice`):** Lists saved transfer cards sorted with `.needsReview` and `.due` above `.understood`; same recall-first reveal gate + repair retry + offline `"Ôn lại"` / `"Đã nắm"` recording durable `StudyAttempt` rows with zero network traffic.

## Acceptance Criteria

- [x] `study_propose_lesson` is model-only, excluded from `codemode` and 0-book turns, enforces exact session/capability, alias resolution, `unit_out_of_range` unconditionally, `spoiler_blocked` when Guard ON, payload/revision replay checks, and fail-closed corrupt `presented_lessons.json`.
- [x] Transcript anchoring binds `GuidedLessonProposalCard` strictly to committed `study_propose_lesson` tool-result rows across pagination and read-only/writable paths without live unanchored cards or legacy fallbacks, and crash-recovery replays zero tool/provider calls.
- [x] Session deletion & startup pending-purge flush preflight and purge both `presented_quizzes.json` and `presented_lessons.json` cleanly while leaving per-book `study_loop.json` intact.
- [x] `StudyLoopStore` serializes all mutations under `EPUBRootLockTable` / `PDFRootLockTable`, deduplicates double-save into 1 lesson + 1 transfer card, cascades lesson deletion, caps attempts at 200, fails closed on corrupt sidecars, and never recreates deleted book dirs.
- [x] `StudyLoopSheet` enforces the offline recall/reveal gate (`revealedBeforeAttempt`), repair retry on `.needsReview`, `.skipped != .understood`, explicit step advance, and post-reveal revision-verified source peek with zero network traffic.
- [x] Full `./init.sh` passes with 2 Node + 5 lean Swift focused tests folded into existing files, and independent `pi` (`--effort medium`) review approves before merge.

## Non-Goals (Explicitly Deferred)

- Cross-sheet `"Nhờ AI phản hồi"` staged attachment handoff (learner already has AI Panel beside the reader), manual flashcard deck editor, `QuizCardView` answer persistence, FSRS/notification scheduler, background concept extractors, graph UI, or any changes to `apps/novels`.

## Evidence

- **Independent `pi` design & code reviews (`--effort medium`):**
  - Design review: `ctx_5a06aa4fcfc2` (`/tmp/abook-phase6-design-review.md`).
  - Code review round 1: `ctx_94b42bb0e62c` (`/tmp/abook-phase6-review-report.md` — 1 P1 + 2 P2 + 2 P3 found and fixed in `de94936`: `CFNumberIsFloatType` + `Int(exactly:)` preventing `Double(Int.max)` `2^63` trap/clamp, guided preset preservation on reader CTA open, `deferClearPending` + returned `deletedSessionIds` for `deleteSessionsForBook`, required exact `sessionId` match, and `unit_out_of_range` precedence over `spoiler_blocked`).
  - Re-review round 2: `ctx_8e11dc7bd84f` (`/tmp/abook-phase6-rereview-report.md` — 4/5 resolved; remaining P2 queued boot-refresh drain resetting `.guidedStudy` fixed in `20c37c7` with `testGuidedStudyPresetSurvivesBootAndQueuedRefreshDrain`).
  - Re-review round 3: `ctx_5de4d1f0cd7f` (`/tmp/abook-phase6-rereview2-report.md` — **APPROVE**, 0 remaining blockers).
- **Full verification (`./init.sh` at `20c37c7`):** Passed all checks — SwiftFormat, strict SwiftLint across `apps/` (0 violations in 247 files), `pi-mobile` typecheck + `dist/engine.js` rebuild + 12/12 Node tests, iPhone 17 Pro (`iOS 26.5`) + iPad (`iPadOS 26.2`) + unsigned macOS builds for both `novels` and `abook`, `novelsTests`, and `abookTests` (including all focused Phase 6 tests folded into `EPUBRepositoryTests.swift`, `PDFReaderAndSearchTests.swift`, `PiEngineWebViewE2ETests.swift`, and `AIStudyAndSettingsTests.swift`).
- **Coverage limits:** Simulator and unsigned macOS checks do not prove `iOS/macOS 26.0` minimum-OS runtime, signed Finder/"Open With" sandboxing, live-network EPUB isolation, signed macOS Data Protection Keychain, live cloud/LAN providers, overlapping notifications arriving mid-drain, or manual interactive reader UI verification.
