# AI Study Agent — ABook (`abook`)

> User-facing behavior for the embedded `pi-mobile` study assistant. Technical bridge & tools → [pi-mobile-engine.md](../contracts/pi-mobile-engine.md). Architecture decision → [pi-mobile-engine ADR](../decisions/pi-mobile-engine.md).

## 1. Core Flows

### Ask & Analyze (Chapter, Selection, or Whole Book)

1. User opens the AI panel alongside the reader (shared split inspector on regular iPad/Mac; sheet on narrow iPad/iPhone) or selects a passage and taps `"Hỏi AI"`.
2. Before the first outbound request, ABook clearly discloses that book excerpts, questions, and session context will be sent to the user's chosen provider (see [SECURITY.md](../../../SECURITY.md)).
3. User sends a question or picks one of the 3 study prompt presets.
4. `pi-mobile` streams the response in real time, calling native read-only book tools (`book_outline`, `book_read`, `book_search`) and sandboxed `codemode` across 1–5 attached books on demand instead of pasting whole books into context.
5. Verified tool outputs (`book_read`, `book_search`, including nested `codemode` calls) and vetted `"Hỏi AI"` user passages persist trusted `abookSources` metadata, rendered natively as `"Đã dựa trên"` chips next to their originating rows. Tapping a live exact-revision chip peeks that chapter/page without changing committed reading progress or `activeSession`; stale or deleted revisions render disabled.

### Guided Study Loop (`Measure → Plan → Teach → Practice`)

1. User chooses the **`Học chủ động` (`guided_study`)** preset in a book-attached conversation to study a concept or chapter deeply.
2. **Measure (prompt-guided):** The tutor asks for a prediction and `"Vì sao bạn nghĩ vậy?"` before giving away the explanation (accepting `"Chưa chắc"` as valid).
3. **Plan (`study_propose_lesson`):** Once the learner responds, the agent proposes a single-book 2–4 step outline and 1 varied transfer practice prompt (phrased without giving away the target concept). The proposal renders inline under its committed tool result row with an explicit **`"Lưu lộ trình học"`** button; native user action saves it atomically to the book's per-revision `study_loop.json` (independent of chat SQLite).
4. **Teach & Practice (100% offline in `StudyLoopSheet`):** Opened from the reader's `graduationcap` button (`Lộ trình` | `Ôn luyện`). Each step and transfer card keeps explanations and source peeks hidden until the learner submits trimmed reasoning (`revealedBeforeAttempt = false`) or taps explicit `"Chưa chắc / Xem giải thích"` (`revealedBeforeAttempt = true`). Marking `"Cần ôn lại"` offers an immediate **"Thử giải thích lại"** repair pass; `"Đã nắm"` enables explicit step advancement and points to the transfer card; `"Bỏ qua"` records `.skipped` without equating it to mastery. Post-reveal source peeks use revision-verified `StudySourcePreviewSheet` without advancing committed progress.

### Active Recall & Quiz Practice

1. User triggers the Quiz preset or asks for practice questions over the current chapter/page or book (within the Spoiler Guard bound).
2. For structured practice, the agent calls `study_present_quiz` to emit **1–5 interactive MCQ cards** (replay-idempotent).
   - User taps an option → immediate feedback showing correctness, explanation, and plain chapter/page reference.
3. For open-ended recall or Socratic follow-ups, the agent asks and evaluates answers in normal chat turns or proposes a guided lesson via `study_propose_lesson`.

### Session Management (Independent Conversations)

- Conversations are first-class entities persisted in `pi-durable` SQLite (`pi_sessions.sqlite`) with additive book attachments (`0–5` books per conversation; never-reused aliases `b1`, `b2`, ...).
- Users can create standalone 0-book conversations or book-attached conversations from the **`Hội thoại`** tab, open conversations attached to the current book inside the Reader AI inspector, and add/remove up to 5 books per conversation (`"Thêm sách"` / `"Đính kèm thêm sách..."`).
- Deleting a book preserves all conversations intact with a `"Sách không còn trên máy"` badge; the user can detach the missing book (`"Gỡ đính kèm"`) to continue chatting or explicitly delete the conversation.
- Overwriting a book (`importId` changed) marks any conversation with a stale attachment read-only (`"Phiên bản cũ"`) until the user upgrades that attachment (`"Cập nhật bản mới"` with a fresh never-reused alias), detaches it, or starts a `"Phiên mới"`. Detaching or updating clearly discloses that prior excerpts/answers already in history remain in conversation context.
- Quizzes are owned strictly by `sessionId` and render inline under their presenting `study_present_quiz` tool entry. Long conversations paginate committed history (`"Tải tin nhắn cũ hơn"`) and rely on upstream `pi-durable` auto-compaction.

## 2. Spoiler Guard (Strict Native Enforcement)

- **Default: ON** for every new session.
- **Bound definition:** `maxAllowedUnit` equals the book's **committed** `ReadingPosition.unitIndex`. Un-committed peek jumps from Book Search MUST NOT increase `maxAllowedUnit`.
- **Covered inputs (enforced in Swift, never by prompt alone):**
  - `book_outline`: omits outline items whose `unitIndex > maxAllowedUnit`.
  - `book_read`: rejects `unitIndex > maxAllowedUnit` with a structured `spoiler_blocked` error naming `maxAllowedUnit`.
  - `book_search`: filters out matches with `unitIndex > maxAllowedUnit`.
  - Passage selection (`"Hỏi AI"`): blocked or prompts to unlock Spoiler Guard if the selected passage comes from a peeked unit past `maxAllowedUnit`.
- **Turn binding & per-book guard:** Each attached book carries its own `spoilerGuardEnabled` setting (persisted via CAS `setSpoilerGuard`) and committed `maxAllowedUnit`, bound together at send time as `(alias, bookKey, importId, maxAllowedUnit, spoilerGuardEnabled)`. Turning Spoiler Guard back ON prevents future tool access past `maxAllowedUnit` for that book but cannot retract answers or context already sent in earlier turns.

## 3. Fixed Editable Prompt Presets

Instead of a filesystem Markdown skill loader, ABook provides **4 fixed editable prompt presets** stored in `UserDefaults` (`SettingsStore`):

| Preset | Default Purpose |
|---|---|
| `qa_tutor` (default) | Grounded Q&A and concept explanation citing chapters/pages; invites active recall when useful |
| `chapter_analysis` | Structured breakdown of main arguments, key terms, and core takeaways for the current chapter/section |
| `mcq_quiz` | Generates 3–5 targeted MCQ cards via `study_present_quiz` to test comprehension |
| `guided_study` | `LearnHarness` guided study (`Measure → Plan → Teach → Practice`): composed from 4 customizable phase prompts (`≤ 600` chars/phase, blank falls back to safe default), probing prediction + reasoning first and proposing a 2–4 step outline and transfer practice card via `study_propose_lesson` |

- Customization bounds: each `guided_study` phase prompt is capped at **600 characters**, and each standard preset is capped at **1,500 characters**. Saving a blank or whitespace-only prompt clears its override and restores the default.
- The [prompt editor](../design/navigation-and-screens.md#3-screen-inventory) edits a local draft. Reset replaces only the draft. Save applies it unless the saved prompt has changed since the editor opened; on conflict, the draft stays open. Cancel leaves the active prompt unchanged. The guided section's reset-all action restores all four phases directly.
- System-level Spoiler Guard instructions, native tool schema/bounds, and offline recall-before-reveal gates are enforced by the app **outside** user-editable prompt text so editing any prompt cannot weaken safety boundaries.

## 4. Models & Providers (OpenAI-Compatible BYOK + Self-Hosted)

- Powered by `@earendil-works/pi-ai` (`openai-completions`): supports unified **OpenAI-compatible** providers with two templates (**OpenAI** and **Custom**), user-editable provider names (enabling multiple accounts/keys), Keychain-backed API keys, optional `Use exact request URL` mode, native `Fetch Models` (`GET /models`), native `Test Connection`, manual model entry, and **Thinking / Effort** (`off`, `minimal`, `low`, `medium`, `high`, `xhigh`).
- **No pre-populated default models:** providers start with an empty model list (`models: []`); models are loaded from `GET /models` (or entered manually when using exact request URLs). When no providers are configured, both model and Thinking / Effort pickers are hidden in Settings.
- **Launch bar (Accepted):** Verify at least **one cloud OpenAI-compatible provider** (e.g., OpenAI or OpenRouter) plus **one keyless/custom local OpenAI-compatible server** end-to-end on iPhone and Mac, with replay-idempotent MCQ quiz cards (`study_present_quiz`) and open-ended Q&A in chat.
- Users can switch active provider, active model, and Thinking / Effort level between turns. No network request ever fires automatically without an explicit user Send, Retry, Fetch Models, or Test Connection action.

## 5. Error Handling, Cancellation & Recovery

| Case | Result |
|---|---|
| No API key / endpoint configured | Show inline setup prompt linking to AI Settings; block send |
| Network offline, ATS/LAN denied, or timeout | Surface native error cause from `NetProxy`; keep draft and allow explicit Retry |
| User taps Stop mid-stream | Abort active turn and cancel in-flight `NetProxy` request; ignore any stale events |
| App killed or WebKit content process terminated mid-turn | `PiEngine` recreates hidden WebView, reopens committed transcript from SQLite **read-only**, marks unfinished turn `interrupted`, and requires explicit user Retry (NEVER auto-resume paid requests) |
| Book overwritten (`importId` changed) | Invalidate active turn; keep prior sessions viewable read-only |
| Scanned image-only PDF (no text layer) | Tools return explicit empty-text signal; agent informs user that OCR is unsupported in v1 |

## 6. Acceptance

- [x] First-send disclosure clearly explains that book excerpts, questions, and session context are sent to the configured provider (bound per destination URL in `ABOOK_AI_CONSENTED_DESTINATIONS_V2`, verified in `AIStudyViewModelTests`).
- [ ] Streaming chat works with at least one cloud provider (API key in Keychain) and one custom OpenAI-compatible self-hosted endpoint on signed iPhone and Mac *(automated loopback WebView E2E verified on iOS Simulator; live cloud + LAN Ollama/vLLM real-device smoke check remains a manual release gate)*.
- [x] Agent uses `book_outline`, `book_read`, and `book_search` within the committed Spoiler Guard bound across all book-derived inputs (including outline titles and passage selections, verified in `PiEngineCoreServicesTests` and `AIStudyViewModelTests`).
- [x] Replay-idempotent MCQ quiz cards (`study_present_quiz`) render, accept user selection, and show graded explanations (`PiEngineCoreServicesTests`, `AIStudyViewModelTests`).
- [x] Editing and resetting any of the 3 prompt presets works without weakening native Spoiler Guard or tool boundaries (`AISettingsAndPresetsTests`).
- [x] Killing and relaunching mid-turn preserves committed history, marks the unfinished turn interrupted, and proves a fresh Send or Retry cannot wake the old pending paid request (`engines/pi-mobile/test/` + `PiEngineWebViewE2ETests`; real OS WebContent kill remains a manual signed-device release check).

## Links

- Engine contract: [pi-mobile-engine.md](../contracts/pi-mobile-engine.md)
- Engine ADR: [pi-mobile-engine ADR](../decisions/pi-mobile-engine.md)
- Local data: [local-data.md](../contracts/local-data.md)
- UI layout: [navigation-and-screens.md](../design/navigation-and-screens.md)
