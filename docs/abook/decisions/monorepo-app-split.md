# ADR — Monorepo Two-App Split (`novels` and `abook`)

- **Date:** 2026-12-17
- **Status:** Accepted
- **Scope:** Repository topology, app ownership, documentation split, and verification boundaries.

## Context

`novels` started as a focused offline ZIP novel reader with AI chapter rewrite, bilingual learning, TTS, prefetch, and iCloud progress sync, then added local EPUB reading. Expanding into PDF study, multi-turn AI tutoring, interactive quizzes, and an embedded `pi-mobile` engine introduces fundamentally different UX, storage, dependencies, and platform targets (iPad split-view) that conflict with `novels`'s lean single-purpose architecture.

## Decision

Keep one monorepo with two completely independent native Apple apps and two separate documentation clusters:

- **`apps/novels/` + `apps/novels.xcodeproj` + `apps/novelsTests/`:** Pure ZIP novel reader (iPhone + Mac, iOS/macOS 26.0+, Vietnamese UI) with AI rewrite/bilingual/TTS/prefetch and iCloud reading sync. Phase 1 removes EPUB code, EPUB `Info.plist` `UTType` registrations, `ZIPFoundation`, and `SwiftSoup`, splits mixed ZIP/EPUB search tests cleanly, and preserves ZIP restore/sync behavior without silently deleting existing `Application Support/novels/epubs/` archives on user devices.
- **`apps/abook/` + `apps/abook.xcodeproj` + `apps/abookTests/`:** Independent study reader (`com.tungxuan.abook`, display name `"ABook"`, iPhone + iPad + Mac, iOS/iPadOS/macOS 26.0+) owning local EPUB, native PDF (`PDFKit`), and embedded `pi-mobile` study agent. Existing EPUBs are explicitly re-imported into `abook`; `abook` never reads `novels` storage.
- **No shared Swift package:** Small shared concepts (5 reading themes, fonts, basic UI helpers) are copied independently into `abook` so changes in one app never break the other's build, tests, or UI direction.
- **Separate JS engine root:** `engines/pi-mobile/` lives outside `apps/` so `novels` remains 100% Node-free and SwiftLint/SwiftFormat stay fast and clean.
- **Documentation split:** `docs/novels/` and `docs/abook/` own their respective product, design, contract, and decision truth. Root `AGENTS.md`, `ARCHITECTURE.md`, `SECURITY.md`, and `tasks/index.md` route across both apps.
- **Verification (`init.sh`):** Once `apps/abook` exists, `init.sh` will support `--app novels`, `--app abook`, or both (default), keeping `novels` verification independent of Node/npm.

## Alternatives

| Option | Reason not chosen |
|---|---|
| Keep EPUB + PDF + AI Agent inside `novels` | Bloats navigation/settings/persistence and contradicts `novels`'s single-cache, WebKit-free novel design |
| Extract a shared local SwiftPM package (`SharedReaderKit`) | Premature abstraction; the two apps share very little code and diverge in UI, localization, and layout |
| Separate Git repositories immediately | Loses clean `git mv` history for EPUB migration and duplicates Harness/tooling setup while solo-developing |

## Consequences

- `novels` drops back to zero third-party SwiftPM dependencies and zero WebKit usage after Phase 1 migration.
- `abook` starts with a proven, test-covered EPUB engine and cleanly isolated storage (`Application Support/abook/`).
- If one app later needs a different license or visibility (e.g., closed-source App Store vs open-source), its self-contained directory (`apps/abook` + `engines/pi-mobile` + `docs/abook`) can be extracted cleanly with `git filter-repo`.

## Links

- Architecture: [ARCHITECTURE.md](../../../ARCHITECTURE.md)
- Novels overview: [docs/novels/product/overview.md](../../novels/product/overview.md)
- ABook overview: [docs/abook/product/overview.md](../product/overview.md)
