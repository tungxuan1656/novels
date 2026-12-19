# ABook: Separate Chat Agent and LearnHarness

- Status: done
- Owner: current implementation agent
- Scope: ABook and `engines/pi-mobile`; no Novels changes.
- Product and UX: [LearnHarness and Chat Agent](../docs/abook/product/learnharness.md).
- Execution: [implementation plan](../docs/plans/task-abook-learnharness.md).

## Acceptance

- Separate Chat and Learn entry points, lists, and saved conversations. Both can attach multiple books. Chat does not show study presets or drive learning state.
- A Learn session starts from a book, chapter/page, selection, or topic, optionally using other books. The tutor probes, proposes a visible plan, teaches, checks and offers transfer practice.
- One open MCQ at a time. An explicit submission records a selected option or "I don't know", optional reasoning, and confidence. A wrong answer yields targeted repair and another check; a solid answer can advance. Do not pre-generate the question sequence.
- Reopening preserves the plan, pending question, submitted answers, and feedback. Interruption does not replay paid requests, lose submitted answers, or accept a duplicate submission.
- Inline contextual follow-up opens a separate saved exchange without submitting the pending question or advancing study. Use a sheet in compact layouts and a companion pane with room.
- Preserve old chat transcripts and existing saved per-book study material. Preserve revision checks, Spoiler Guard and outbound consent in both features.

## Evidence and next action

- Reference: operated the existing Dao De Jing lesson and separately verified wrong-answer repair, a new check, then planning after a correct answer in a scratch LearnHarness conversation.
- Antigravity design (`ctx_bed1d119caf7`) and implementation review (`ctx_4af573eaa769`) informed atomic admission, recovery refresh, companion isolation, cascading deletion, responsive layout and navigation fixes.
- Full `./init.sh` passed after review fixes: format, strict lint, 13 pi-mobile tests and bundle verification, both apps' iPhone simulator tests/builds, ABook iPad simulator build, and both unsigned Mac builds. The learning regression covers persistence, rejected duplicate answers, mixed tool order, explicit recovery, attachment projection and companion purge.
- Published [PR #75](https://github.com/tungxuan1656/novels/pull/75). Independent review and Antigravity re-review (`ctx_caa075f7dbfa`) found recovery, request identity, draft retention, Spoiler Guard and companion controls issues; the follow-up diff addresses them and adds regression checks.
- After `5f3cb09`, two reviewer tabs checked draft admission, transcript recovery, truncated replies, and first-lesson errors. Both found no blockers after re-review. Full `./init.sh` passed again, including the four `LearnReaderDraftTests` cases and explicit retry after truncation in the engine test.
- Remaining release checks: live cloud/LAN providers, minimum-OS runtime, and signed-device behavior. Multiwindow recovery is covered by simulated overlap, not a manual UI run.
