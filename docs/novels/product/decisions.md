# Business Decisions — Novels

> **Append-only.** Add new entry at bottom. Do not rewrite history. Label reconstructed rationale. Tech ADRs → [../decisions/index.md](../decisions/index.md); topology → [ARCHITECTURE.md](../../../ARCHITECTURE.md). Business decisions are canonical here.

## How to use

- One entry per decision. Business-focused and linked.
- Required: **Date**, **Context**, **Decision**, **Consequence**.
- If not in commit/spec, label `Reconstructed`.
- Links: [domain-model.md](./domain-model.md) · [integrations.md](./integrations.md) · [business-rules.md](./business-rules.md) · [flows.md](./flows.md)

---

### D1 — Offline-First Local Book Repository

- **Date:** 2025-11-15 — *Reconstructed from file layout and BR-01*
- **Status:** Accepted
- **Context:** Primary reader downloads once and reads offline many times. Catalog and AI need network, but open, navigate, and restore offset must work offline.
- **Decision:** On-device file storage is the single source for books. Each book lives in its own folder with `book.json` and `chapters/chapter-N.html` (1-based). No sync, no multi-user. See [domain-model.md](./domain-model.md) §3 and [business-rules.md](./business-rules.md) BR-01/02.
- **Consequence:** Reading is offline after import; Library shows only local books; delete removes folder and entry; ZIP is removed only on success; startup needs no network.

### D2 — Remote Book Catalog via ZIP Package

- **Date:** 2025-11-21 — *Reconstructed from import flow*
- **Status:** Accepted
- **Context:** App must offer discoverable books without bundling them. Users need name, author, size, synopsis and one-step import.
- **Decision:** Remote catalog returns exported entries with a download link to a ZIP package. Import is fixed: ensure folders → download ZIP to temp → extract to local repository → delete ZIP → refresh library. Valid ZIP has `book.json` and `chapters/chapter-N.html`. See [integrations.md](./integrations.md) §1.
- **Consequence:** Listing is read-only and safe to retry; re-import overwrites same folder; errors show message and create no entry; catalog address is configurable.

### D3 — Processed Chapter Cache as Only AI Cache — Superseded by D6 — Legacy, do not copy

- **Date:** 2025-12-10 — *Reconstructed from BR-07 and Flow 5*
- **Status:** Superseded by D6 — Legacy, do not copy
- **Context:** AI is costly and repeated across sessions and prefetch. Cache must be simple and not duplicated.
- **Decision:** One persistent processed chapter cache keyed by `bookId + chapterNumber + mode` is the only AI cache. Check before calling AI; on miss read raw text, call service per chunk, join, clean, and save as text. Mode `none` bypasses. See [business-rules.md](./business-rules.md) BR-07 and [flows.md](./flows.md) Flow 5.
- **Consequence:** Repeat reads in same mode are instant; duplicate requests de-duplicate; no second cache; deleted books' entries become unreachable; clear lives in Settings.

### D4 — N=3 Prefetch, Sequential and Cancellable

- **Date:** 2026-02-18 — *Reconstructed from BR-08 and Flow 6*
- **Status:** Accepted
- **Context:** Readers go forward chapter by chapter. Parallel AI wastes quota and can be stale if user changes chapter or mode.
- **Decision:** When chapter is ready and mode != `none`, prefetch next N (default 3, allowed 0..1000, invalid → 3). Batch-check cache, skip cached, process missing one by one in order. Cancel if chapter or mode changes. See [business-rules.md](./business-rules.md) BR-08.
- **Consequence:** Next chapters are often ready; sequential work avoids stale writes; status is runtime-only; per-chapter errors are logged and do not stop batch.

### D5 — AI Rewrite Preserves Honorifics and Content via Single Prompt

- **Date:** 2026-05-10 — *Reconstructed from BR-03–06*
- **Status:** Accepted
- **Context:** Vietnamese readers expect honorifics and names unchanged and faithful content preservation. Earlier prompts mapped honorifics and lost dialogue.
- **Decision:** `rewrite` uses the single configurable `AI_PROMPT` as system prompt. The default prompt keeps all honorifics unchanged (ta, ngươi, huynh, đệ...), replaces Sino-Vietnamese syntax with natural Vietnamese, and preserves 100% meaning, names, and author style. No hallucination or omission unless the prompt explicitly instructs it. See [business-rules.md](./business-rules.md) BR-03–04.
- **Consequence:** Output is predictable and reviewable; the prompt is configurable via `AI_PROMPT` in settings, so edits need no release. Mode `none` bypasses AI and `rewrite` checks cache first.

### D6 — Supersedes D3 Rendering Detail

- **Date:** 2026-08-25
- **Status:** Accepted
- **Context:** D3 described join/convert to HTML/save; app renders with SwiftUI.Text from text spans per local-persistence.md.
- **Decision:** Supersedes D3 rendering detail: join/clean/save as text → render SwiftUI.Text (no HTML). Cache content is text spans, not HTML.
- **Consequence:** Reader parses HTML source to text spans and renders with SwiftUI.Text; processed cache stores text.
- **Note (2026-09-07):** Superseded by feat-028: title + single body string, no spans/emphasis.

### D7 — Independent Bilingual Reading and Sentence Learning

- **Date:** 2026-10-12
- **Status:** Accepted by user before implementation
- **Context:** Plain interleaved model output can omit, repeat or reorder translations; English should not disrupt Vietnamese-only reading.
- **Decision:** Keep Bản gốc / Dịch / Song ngữ independent. Bilingual uses app-assigned IDs, validated VI/EN JSON pairs and a mode-specific prompt in the existing cache. English appearance derives from Vietnamese settings. A paragraph opens on-demand sentence speech and explicit Google lookup in a system browser sheet. See [bilingual-learning](functional-specs/bilingual-learning.md).
- **Consequence:** No old rewrite-cache deletion or borrowed translations; manual reprocess is the recovery path. Shape checks cannot guarantee semantic fidelity. Installed speech stays local; Google receives the chosen sentence only after a user action and requires network. No per-word dictionary, language-detection migration, separate English styling group or API MP3 pipeline.

### D8 — Optional Configurable Sentence Audio

- **Date:** 2026-10-13
- **Status:** Accepted by user before implementation
- **Context:** Readers can prefer provider speech quality while keeping Apple speech as the offline default.
- **Decision:** Extend D7 with exactly three independent audio settings: Apple/API source, a separate API key, and model. API audio sends only the selected sentence after an explicit tap to the supplied fixed HTTPS endpoint. See [audio service](../contracts/audio-service.md).
- **Consequence:** API speech needs network and may incur charges. Stop cancels pending loading as well as playback. No automatic retries, persisted audio cache, whole-chapter synthesis or implicit Apple fallback on API errors.

### D9 — Native Mac and Reading Progress Only

- **Date:** 2026-11-27
- **Status:** Accepted by user before implementation
- **Context:** Readers want to continue the same book on Mac or iPhone without a separate app codebase.
- **Decision:** Build both platforms from the shared SwiftUI target. Sync only per-book reading progress through private iCloud. This amends D1 for progress, not book storage or user accounts.
- **Consequence:** Install the same book independently on both devices. Resume a compatible paragraph on open; mismatched renditions resume at the saved chapter. Reading still works offline. See [reading progress sync](../decisions/reading-progress-sync.md).
