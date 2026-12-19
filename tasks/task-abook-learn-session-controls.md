# ABook Learn answer controls and session management

- Status: `done`
- Owner: Pi
- Acceptance: Confidence stays fixed above Submit with optional reasoning separate, and expanded questions keep choices scrollable. Reader floating controls grow by two points. Preview chrome remains legible across reading themes; book attachments can be selected by tapping the row. Chat and Learn can be renamed persistently. Swiping to Delete first confirms, and confirming removes only the intended session and its own dependent follow-ups.
- Dependencies: Existing Learn state, revision-pinned previews, and durable session store. No data migration.

## Plan

1. Adjust the Learn layout, Reader controls, source preview and attachment row.
2. Add a metadata-only rename and separate confirmation from destructive deletion.
3. Verify on the iPhone simulator and run `./init.sh`.

## Handoff

- `./init.sh` passed for both apps, including 13 engine tests and the Swift WebView rename check. The engine verifies Chat and Learn titles after reopening and deletion of a Learn session with its follow-up.
- iPhone iOS 26.2: changed confidence, opened optional reasoning, opened EPUB source with a legible title and native X, selected a book from the middle of the attachment row, and renamed a temporary Chat. Canceled swipe deletion for Chat and Learn, then confirmed deletion on temporary sessions; confirmed Learn deletion from detail also returned to the list without a crash. No saved user session was deleted or answered.
- The original device crash was not reproduced; signed-device behavior and manual PDF preview remain unchecked. Saved legacy titles are left intact and can be renamed.
- Changes remain uncommitted in this worktree.
