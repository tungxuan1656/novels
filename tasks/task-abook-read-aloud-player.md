# ABook Read Aloud player controls

- Status: `done`
- Owner: Pi
- Acceptance: Center and enlarge the active clip, keep surrounding text smaller, show chapter progress and synthesis status, and offer X, previous/play-pause/stop/next and local speed controls. Combine very short adjacent sentences without crossing text blocks. Continue after natural chapter completion without changing the underlying reader position or weakening consent and cancellation.
- Dependencies: EPUB Read Aloud and its existing VieNeu transport.

## Plan

1. Update the player layout, clip grouping, and native audio rate.
2. Reuse the pinned EPUB source for chapter continuation and cover cancellation and end-of-book in tests.
3. Run ABook verification and check the player in the iPhone simulator.

## Handoff

- `./init.sh --app abook` passed format, lint, engine tests, iPhone and iPad simulator builds, unsigned Mac build, and iPhone tests. New tests cover grouping boundaries, rate changes, moving to the next chapter, end-of-book, and stopping while the next chapter loads.
- iPhone simulator: opened the rounded transcript, moved from `1 / 82` to `2 / 82` with Next, selected `1.5x`, and closed with X to the same Reader chapter. No book text was sent to a live TTS server during this UI check.
- Live playback on a signed device remains unchecked. Changes are uncommitted.
