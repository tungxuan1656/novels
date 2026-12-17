# ADR — Two Independent Apps in One Monorepo (`novels` and `abook`)

- **Date:** 2026-12-17
- **Status:** Accepted
- **Scope:** Repository topology, app ownership, documentation boundaries, and verification isolation.

## Context

This repository hosts two distinct offline-first Apple reading products with different UX, persistence, dependency, and platform constraints:
- `novels`: a lean ZIP novel reader (iPhone + Mac) with AI chapter rewrite/bilingual, sentence TTS, prefetch, and private CloudKit reading-progress sync, using only Apple system frameworks.
- `abook`: a study reader (iPhone + iPad + Mac) for local `.epub` and `.pdf` books with an embedded `pi-mobile` AI study agent, interactive MCQ quizzes, and Keychain-backed BYOK providers.

Combining both products into one target or coupling them through a shared Swift framework would bloat navigation, dependencies, and build verification across unrelated concerns.

## Decision

Host two completely independent native Apple apps in one monorepo with separate documentation clusters:

- **`apps/novels/` + `apps/novels.xcodeproj` + `apps/novelsTests/`:** Pure ZIP novel reader (`com.tungxuan.novels`, iPhone + Mac, iOS/macOS 26.0+, Vietnamese UI) using Apple system frameworks only (zero third-party SwiftPM packages, zero WebKit, zero Keychain).
- **`apps/abook/` + `apps/abook.xcodeproj` + `apps/abookTests/`:** Independent study reader (`com.tungxuan.abook`, display name `"ABook"`, iPhone + iPad + Mac, iOS/iPadOS/macOS 26.0+, Vietnamese base UI via `Localizable.xcstrings`) owning local EPUB (`ZIPFoundation`, `SwiftSoup`, script-disabled `WKWebView`), native PDF (`PDFKit`, *Target*), and embedded `pi-mobile` study agent (*Target*).
- **Zero shared Swift package:** Small common primitives (5 reading themes, bundled fonts, basic UI helpers) live independently in each app so changes in one app never affect the other's build, tests, or UI direction.
- **Isolated storage & defaults:** `Application Support/novels/` and `Application Support/abook/` never overlap, and neither app reads or writes the other's data.
- **Separate JS engine root:** `engines/pi-mobile/` (*Target: Phase 3*) lives outside `apps/` so `novels` remains 100% Node-free and SwiftLint/SwiftFormat stay fast and scoped to `apps/`.
- **Documentation boundaries:** `docs/novels/` and `docs/abook/` own their respective product, design, contract, and decision truth. Root `AGENTS.md`, `ARCHITECTURE.md`, `SECURITY.md`, and `tasks/index.md` route across both apps.
- **Verification (`init.sh`):** `./init.sh` supports `--app novels`, `--app abook`, and `--app all` (default), keeping `novels` verification independent of Node/npm.

## Alternatives

| Option | Reason not chosen |
|---|---|
| Single multi-purpose reading app | Bloats navigation, settings, and persistence; breaks `novels`'s zero-SwiftPM, WebKit-free architecture |
| Shared local SwiftPM package (`SharedReaderKit`) | Premature abstraction; the two apps share minimal code and diverge in UI, localization, and layout |
| Separate Git repositories | Duplicates Harness, lint/format, and verification setup during solo development |

## Consequences

- Each app builds, tests, and ships independently with strict dependency and storage isolation.
- If either app ever needs a separate repository or license, its self-contained directories (`apps/<app>` + `docs/<app>`, plus `engines/pi-mobile` for `abook`) can be extracted cleanly.

## Links

- Architecture: [ARCHITECTURE.md](../../../ARCHITECTURE.md)
- Novels overview: [docs/novels/product/overview.md](../../novels/product/overview.md)
- ABook overview: [docs/abook/product/overview.md](../product/overview.md)
