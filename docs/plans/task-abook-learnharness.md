# Implement ABook LearnHarness

- [Product specification](../abook/product/learnharness.md)
- [Task and verification evidence](../../tasks/task-abook-learnharness.md)

## 1. Isolate session kinds

- Add immutable `kind` (`chat` or `learn`) to the `StudySessionsDoc` metadata in `engines/pi-mobile/src/sessions.ts`. Missing kind reads as `chat`, including old guided-preset sessions. Do not derive it from `presetId`, which can change on send. Propagate through `main.ts`, the Swift engine/coordinator and `StudySessionSummary`. Preserve kind on attachment edits, fork-free reload, turn updates and recovery.
- Split the Swift session list and destinations by kind using shared attachment components. All existing Chat and reader entry points create or list Chat sessions unless the entry point explicitly opens Learn. Remove preset selection from normal Chat, leaving legacy transcript rendering intact. Learn phase prompts are internal to Learn, not choices in Chat.
- Add engine and Swift contract coverage for legacy metadata, list/book filters, saved attachments and rejecting a turn of the wrong kind.

## 2. Close the question-answer loop

- Extend the static `pi-mobile` tool/turn contract with Learn-only plan and ask-question payloads. An accepted question records stable option IDs and deterministic display order, plus private grading metadata. At most one pending question per session. End the turn after presenting it, rather than allowing an agent to precompute a second question or stream the answer.
- Store the authoritative pending question and answer in the same durable session as the learning transcript. Use the question occurrence and an idempotent submission identity, not text matching, for validation/reconciliation. Keep provider-answer context free of unsent drafts and retain the current question's key from the learner-facing payload before submission.
- Save the selected option or unknown, optional reasoning and confidence before starting continuation. Send those values to the tutor for targeted repair or advancement. Bind attempts to the current occurrence; double taps, stale windows, failed network calls and relaunch must not consume a second answer. Reuse existing provider consent, attachment revalidation, Stop and explicit Retry admission paths.
- Test invalid, stale and duplicate submissions; wrong/correct/unknown flows; wrong creates a different follow-up after repair; relaunch before and after answer admission; interrupted continuation; unread book and stale revision.

## 3. Build the native learner flow

- Add a standalone Learn list and native workspace. Reuse the book picker, source chips and reader selection validation without reusing the Chat composer layout for quiz interactions. Provide New and reader-scoped creation with a visible goal and source scope.
- Place Plan in the session header, teaching and settled questions in the timeline, and the pending question dock at the bottom. Render explicit submit, unknown, optional rationale, confidence and post-submit explanation. Make the dock scrollable on compact screens with VoiceOver labels and Dynamic Type.
- Save a companion conversation per teaching step under its parent lesson. Present as a compact sheet or a regular-size companion pane. Use the visible learning context, neither blocked by a pending question nor able to resolve one; keep pending grading metadata out of its context.
- Update the ABook design navigation and engine/local-data contracts as the implementation lands. Review the flow against the local reference lesson on compact and regular layouts.

## 4. Integration and release gates

- Run the `pi-mobile` tests and `./init.sh --app abook` during integration, then `./init.sh` before committing/pushing. Verify no unexpected worktree changes and record exact results in the task.
- Ask Antigravity for implementation review, then open the PR and request an independent review of the published diff, including retry, answer leakage, transcript compatibility and accessibility. Fix all confirmed in-scope findings, repeat relevant checks and full verification, and re-review changed areas before marking done.
- If signed device/provider checks cannot be run, state those limits separately; do not claim they passed.
