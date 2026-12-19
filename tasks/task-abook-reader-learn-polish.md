# ABook Reader, Chat, and Learn polish

- Status: `done`
- Owner: Pi
- Acceptance: Reader pills stay compact without shrinking iOS hit targets. Reader Learn resumes the best exact-revision attached lesson or creates one on a successful miss; explicit scoped learning still starts a separate lesson and saved offline practice stays accessible. Chat focus follows the latest message and tapping the transcript dismisses the keyboard. Chat and Learn use a compact header, with attachment management behind Sources and Thinking in Settings. The Learn question is visually distinct and hides after submission without enabling duplicate sends.
- Dependencies: Existing LearnHarness sessions and book revision identities. No persistence migration or cleanup of old sessions.

## Plan

1. Update Reader routing and pill layout; cover exact-revision selection and concurrent opens with tests.
2. Compact conversation controls, fix keyboard and transcript scrolling, and gate question visibility on the loaded learning state; test stale submission recovery.
3. Run `./init.sh` and exercise Reader, Chat, and Learn on the iPhone simulator.

## Handoff

- Evidence: `./init.sh` passed format, strict lint, both apps' simulator and unsigned macOS builds and iPhone tests, and 13 engine tests. Four Reader routing cases and the Learn answer regression are covered by `abookTests`.
- iPhone (iOS 26.2): EPUB Reader opened the existing lesson; the Learn list still contained only sessions 133 and 107. The question options and expandable notes kept Submit visible. Chat moved the latest reply above the keyboard, dismissed on a transcript tap, and opened the Sources sheet and attachment picker. Reader buttons remained 44 × 44 pt.
- Limits: No live answer was sent to the learner's saved session. PDF routing is covered by unit tests; no manual PDF or signed-device run.
- Handoff: Committed on local `main` in this worktree.
