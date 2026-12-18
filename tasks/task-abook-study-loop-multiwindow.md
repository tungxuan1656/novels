# ABook Study Loop: stale answers across windows

- Status: todo
- Owner: unassigned
- Required to start: confirm follow-up scope
- Required to integrate/release: none

## Scope

Open the same book and lesson in two Mac or iPad windows. Open the answer editor in window A, then advance the lesson in window B. Window A can still submit an answer for the previous step and record an outcome against it.

`advanceToStep` in [BookStudyLoopModel.swift](../apps/abook/Features/StudyLoop/BookStudyLoopModel.swift) updates the sidecar without posting `abookStudyLoopDidChange`. `submitStepReasoning` checks only the model's snapshot. `recordStepAttempt` in [StudyLoopStore.swift](../apps/abook/Persistence/StudyLoopStore.swift) checks the step ID, but not whether it is still the current step.

## Acceptance

- [ ] Other open windows refresh the lesson when the current step changes.
- [ ] A stale answer stays in the editor with an explanation. No answer is revealed or attempt recorded for the stale step.
- [ ] A two-model regression test covers advancing in one window while the other has an open answer.

## Verification and handoff

- Evidence: source review in [PR #73](https://github.com/tungxuan1656/novels/pull/73); not reproduced manually in two windows.
- Blockers: none.
- Next: when approved, reproduce with two models sharing one sidecar and check both submission and attempt recording.
