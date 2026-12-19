# Product Overview — ABook (`abook`)

> Vision, scope, and platform boundaries for `abook` (display name `"Sách"`, bundle ID `com.tungxuan.abook`). Domain → [domain-model.md](./domain-model.md), reading → [library-and-reading.md](./library-and-reading.md), AI study agent → [ai-study-agent.md](./ai-study-agent.md), UI → [navigation-and-screens.md](../design/navigation-and-screens.md). Topology → [ARCHITECTURE.md](../../../ARCHITECTURE.md).

> **Implementation status:** All v1 phases (offline EPUB reader, native `PDFKit` reader + unified offline search, embedded static `pi-mobile` engine, and adaptive AI Study UI / Settings / `"Hỏi AI"` / MCQ quizzes) are live in `apps/abook/` + `engines/pi-mobile/`. Real-device signed smoke gates (live cloud + LAN Ollama/vLLM, signed Finder/"Open With", Wi-Fi ON EPUB isolation, two-window iPad, real OS kill, signed macOS Data Protection Keychain) remain manual release checks.

## Purpose

ABook is a local-first Apple study reader for EPUB and PDF books with an embedded `pi-mobile` AI agent. One reader imports local books once per device, reads offline across iPhone, iPad, and Mac, and uses BYOK or self-hosted models to ask questions, analyze chapters, and practice recall through interactive MCQ quizzes and conversational Q&A.

## Persona

- **Active Reader / Self-Learner:** Reads technical books, non-fiction, papers, or dense literature in `.epub` and `.pdf` on iPhone, iPad, and Mac. Wants fast offline reading, spoiler-safe AI Q&A, simple active-recall exercises, and full control over API keys, self-hosted endpoints, and study prompts.

## Scope

**In (v1):**
- Platforms: iPhone, iPad (`TARGETED_DEVICE_FAMILY = "1,2"`), and native Mac (`iOS/iPadOS 26.0+`, `macOS 26.0+`). Regular-width iPad and Mac share one split layout; narrow iPad windows and iPhone use compact sheets.
- UI language: Vietnamese primary, with all user-facing strings separated into a String Catalog (`Localizable.xcstrings`) for future localization.
- Formats: local `.epub` and `.pdf` import per device via Files/Finder or system "Open With".
- Reading: offline EPUB rendering (script-disabled `WKWebView`), native PDF reading (`PDFKit`, original page rendering), TOC/outline, unified whole-book offline search with return bar, 5 reading themes and typography.
- AI study agent: embedded static `pi-mobile` (`@earendil-works/pi-ai` + `@earendil-works/pi-durable`), durable multi-turn sessions per book, Spoiler-Guarded book tools (`book_outline`, `book_read`, `book_search`), interactive MCQ quiz cards (`study_present_quiz`), 3 fixed editable prompt presets (`UserDefaults`, with per-preset reset), and BYOK / self-hosted OpenAI-compatible providers.

**Out (deferred or excluded):**
- No remote book catalog or ZIP novel format.
- No multi-user accounts, hosted backend, or cloud sync of books, sessions, or API keys in v1.
- Planned post-v1 roadmap (locked in [task-abook-post-v1-roadmap.md](../../../tasks/task-abook-post-v1-roadmap.md)): Step 0 upstream `pi v1.10.0` + static `pi-codemode` (`quickjs.wasm`), Phase 4a/4b independent multi-book conversations + `Drew on` source jumps, Phase 5 offline highlights/notes, Phase 6 `LearnHarness` guided study loop, Phase 7 lightweight reading aids (TTS, selection translation, opt-in PDF vision/OCR, GitHub feedback).
- Deferred beyond current roadmap: session fork UI, automatic background memory extractors, full knowledge-graph rendering, vector/embedding RAG, WebDAV/cloud sync, and PDF page color inversion.
- Permanently excluded: dynamic internet JS extension downloading, `esbuild-wasm`, and `Vendor/` shell/Python/local-LLM binaries. *(Static bundled `pi-codemode` / `quickjs.wasm` is approved for personal/sideload-first use strictly against Swift-enforced book tools.)*
- No shared Swift code package across monorepo apps.

## Delivery Phases

1. **Phase 1 — EPUB Foundation *(Live)*:** Standalone `apps/abook` (`abook.xcodeproj`, `abookTests`), offline EPUB reader (`abook-epub://`), whole-book offline search with return bar, 5 reading themes, `Localizable.xcstrings`, iPhone/iPad/Mac build, and `./init.sh --app abook`.
2. **Phase 2 — Native PDF Reader *(Live)*:** `.pdf` import, `PDFKit` reader, outline/TOC, unified reading position persistence, and unified EPUB+PDF offline search.
3. **Phase 3 — Embedded `pi-mobile` Bridge & Study UI *(Live)*:** Embedded static `engines/pi-mobile` bridge (`SQLiteService`, `NetProxy`, `BookToolService`, `StudyToolService`, non-replay recovery barrier), adaptive `.inspector` AI Study panel, MCQ quiz cards, `"Hỏi AI"` from saved annotations, cleanup-first book deletion, and AI provider/preset Settings.

## Links

- Domain: [domain-model.md](./domain-model.md)
- Reading spec: [library-and-reading.md](./library-and-reading.md)
- Agent spec: [ai-study-agent.md](./ai-study-agent.md)
- UI & Layout: [navigation-and-screens.md](../design/navigation-and-screens.md)
- Contracts: [local-data.md](../contracts/local-data.md) · [pi-mobile-engine.md](../contracts/pi-mobile-engine.md)
- Decisions: [decisions/index.md](../decisions/index.md)
