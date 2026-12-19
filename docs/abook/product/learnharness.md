# Chat Agent and LearnHarness

This specification describes the two conversation modes. See [AI study agent](ai-study-agent.md) for existing provider, citation, and book access rules.

## Two entry points

| | Chat Agent | Learn (`Hoc cung sach`) |
|---|---|---|
| Purpose | Explain, compare, and discuss freely | Learn a specific subject through adaptive teaching |
| Entry | Chat list or Ask AI from the reader | Learn list, Learn from the reader, or guided Learn for a specific unit |
| Input | A message, optionally with selected text | A goal scoped to a book, chapter/page, excerpt, or topic |
| History | Chat conversations | Learn sessions and study state |

Both can attach multiple library books. Attachments, history, drafts and progress belong to the individual conversation. The features share provider configuration and book access, not conversation context. Chat does not require a book, show study presets, or automatically start a lesson. Existing conversations remain readable in Chat; previously saved offline lessons are not deleted.

The reader's Learn button resumes a session attached to the exact book revision. Prefer a session attached only to that book, then the most recently active matching session; create an attached session only after a successful lookup finds none. Resuming does not add a goal or change Spoiler Guard. Guided Learn from saved practice starts a separate lesson for the current unit. Saved offline practice remains separately accessible for books that have it.

## Learning flow

1. **Probe:** Ask about prior knowledge, then use the answers to identify gaps. Give a concrete question before revealing its answer.
2. **Plan:** Make the plan visible in the session header after probing. Show the current position alongside completed and upcoming topics. Short goals need only a short plan.
3. **Teach and check:** Explain in small steps with source references where applicable. Alternate prediction, explanation and checking. A check can stay collapsed until the learner is ready. Never pose the next question before the current one is submitted.
4. **Repair or advance:** Use the actual submitted option, and any reasoning and confidence, to decide what comes next. Explain a misconception and test it again with a different example. Give another probe when the evidence is weak; move on when it is sufficient.
5. **Transfer:** Ask the learner to apply the idea in a different context. Conclude with what was covered and what still needs work.

## Interaction and recovery

- Keep past learning steps, questions, answers and feedback in the timeline. A single pending question occupies the bottom interaction area, with accessible choices, an explicit "I don't know" action, a visible confidence slider and a separate editor for optional reasoning. Reveal correctness only after submission; keep the explanation available from the answered card. Do not show raw provider reasoning in Learn.
- Persist the question, option order, and accepted answer with the session. On reopening, restore the plan and exact open question. Hide the question while its answer is submitted; show it again with the unsent choice and notes only when the send aborted before admission or a fresh snapshot still shows that question open. If state cannot be confirmed, reload before accepting another answer. Offer explicit Retry if a goal or answer was saved but the AI reply did not finish. Do not restore an admitted goal as a fresh draft, duplicate an answer, or retry automatically.
- Put contextual Ask a follow-up actions on teaching steps. A saved companion exchange opens in a sheet on compact screens and beside the lesson when space permits. It uses only the quoted teaching step and its own messages, with no direct book tools. It must not answer a pending question, reveal its answer key, move the plan, or appear in Chat Agent history.
- Keep Spoiler Guard per book, including when a learning goal names unread material. Explain access limits and offer the existing explicit unlock, never silently broaden access. Source previews do not move reading progress.

## Reference

[LearnHarness teaching prompt](https://github.com/amosblomqvist/learnharness/blob/89760d747a8d43fcd2d6948aca0604af8545b27a/src/agent/prompts/teacher/20-teaching.md). Match the interaction and teaching loop using native controls; do not port plugins, knowledge graphs or the web shell.
