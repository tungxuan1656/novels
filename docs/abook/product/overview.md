# Product Overview — ABook (`abook`)

> Vision, scope, and platform boundaries for `abook` (display name `"ABook"`, bundle ID `com.tungxuan.abook`). Domain → [domain-model.md](./domain-model.md), reading → [library-and-reading.md](./library-and-reading.md), AI study agent → [ai-study-agent.md](./ai-study-agent.md), UI → [navigation-and-screens.md](../design/navigation-and-screens.md). Topology → [ARCHITECTURE.md](../../../ARCHITECTURE.md).

> **Implementation status:** Target architecture approved; code migration and build start after documentation review.

## Purpose

ABook is a local-first Apple study reader for EPUB and PDF books with an embedded `pi-mobile` AI agent. One reader imports local books once per device, reads offline across iPhone, iPad, and Mac, and uses BYOK or self-hosted models to ask questions, analyze chapters, and practice recall through interactive MCQ quizzes and conversational Q&A.

## Persona

- **Active Reader / Self-Learner:** Reads technical books, non-fiction, papers, or dense literature in `.epub` and `.pdf` on iPhone, iPad, and Mac. Wants fast offline reading, spoiler-safe AI Q&A, simple active-recall exercises, and full control over API keys, self-hosted endpoints, and study prompts.

## Scope

**In (v1):**
- Platforms: iPhone, iPad (`TARGETED_DEVICE_FAMILY = "1,2"`), and native Mac (`iOS/iPadOS 26.0+`, `macOS 26.0+`). Regular-width iPad and Mac share one split layout; narrow iPad windows and iPhone use compact sheets.
- UI language: Vietnamese primary, with all user-facing strings separated into a String Catalog (`Localizable.xcstrings`) for future localization.
- Formats: local `.epub` and `.pdf` import per device via Files/Finder or system "Open With".
- Reading: offline EPUB rendering (migrated script-disabled `WKWebView`), native PDF reading (`PDFKit`, original page rendering), TOC/outline, whole-book offline search with return bar, 5 reading themes and typography.
- AI study agent: embedded static `pi-mobile` (`@earendil-works/pi-ai` + `@earendil-works/pi-durable`), durable multi-turn sessions per book, Spoiler-Guarded book tools (`book_outline`, `book_read`, `book_search`), interactive MCQ quiz cards (`study_present_quiz`), 3 fixed editable prompt presets (`UserDefaults`, with per-preset reset), and BYOK / self-hosted OpenAI-compatible providers.

**Out (deferred or excluded):**
- No remote book catalog or ZIP novel format (owned by `novels` — see [Novels overview](../../novels/product/overview.md)).
- No chapter rewrite/bilingual prefetch pipeline or sentence TTS.
- No multi-user accounts, hosted backend, or cloud sync of books, sessions, or API keys in v1.
- Deferred beyond v1: session fork UI, structured model-graded short-answer cards (plain chat covers open-ended recall), automatic study memory / notes tools, filesystem Markdown skill loader, one-tap citation jumps, PDF page color inversion, and scanned-PDF OCR.
- Permanently excluded: dynamic JS extension downloading, `esbuild-wasm`, and `Vendor/` shell/Python/local-LLM binaries.
- No shared Swift code package with `novels`.

## Delivery Phases

1. **Phase 1 — Monorepo Split & EPUB Foundation:** Create `apps/abook` (`abook.xcodeproj`, `abookTests`), move the hardened EPUB reader and EPUB-specific tests from `apps/novels`, split mixed ZIP/EPUB search tests cleanly, remove EPUB `UTType` registrations and EPUB code/SwiftPM deps from `novels`, verify ZIP restore/sync regressions, and extend `init.sh` with `--app novels|abook`.
2. **Phase 2 — Native PDF Reader:** Add `.pdf` import, `PDFKit` reader, outline/TOC, reading position persistence, and unified EPUB+PDF offline search.
3. **Phase 3 — Embedded `pi-mobile` Spike & Study UI:** Start with a small bridge spike proving `engines/pi-mobile` on iPhone + Mac (one cloud provider + one keyless local OpenAI-compatible endpoint, streaming, Stop, kill/reopen without silent paid retry), then ship Book tools, MCQ quiz cards, editable prompt presets, and adaptive Chat UI.

## Links

- Domain: [domain-model.md](./domain-model.md)
- Reading spec: [library-and-reading.md](./library-and-reading.md)
- Agent spec: [ai-study-agent.md](./ai-study-agent.md)
- UI & Layout: [navigation-and-screens.md](../design/navigation-and-screens.md)
- Contracts: [local-data.md](../contracts/local-data.md) · [pi-mobile-engine.md](../contracts/pi-mobile-engine.md)
- Decisions: [decisions/index.md](../decisions/index.md)
