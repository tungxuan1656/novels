# Technical Decisions — Novels

> ADR index for technical scope. Business decisions stay canonical in `../product/decisions.md`. Topology in `../../../ARCHITECTURE.md`. Contracts in `../contracts/`.

## Active

| ADR | Title | Status | Links |
|---|---|---|---|
| [background-ai-processing.md](./background-ai-processing.md) | iOS background assertions and user-started continued AI prefetch | Proposed, pending device QA | `../product/functional-specs/chapter-prefetch.md`, `../../../ARCHITECTURE.md` |
| [ios-scope.md](./ios-scope.md) | Native iPhone and Mac, iOS/macOS 26.0+, Vietnamese UI | Accepted | `../../../ARCHITECTURE.md` §1, `../product/overview.md`, `../design/navigation.md`, `../design/screens.md`, `../design/design-system.md` |
| [network-logger-removed.md](./network-logger-removed.md) | Remove Network Logger from product/design scope | Accepted | `../design/navigation.md`, `../design/screens.md`, `../../../SECURITY.md` |
| [book-package-shape.md](./book-package-shape.md) | ZIP producer shape at archive root; sample ZIP non-canonical | Accepted | `../contracts/book-package.md`, `../contracts/local-data.md` |
| [local-persistence.md](./local-persistence.md) | Native Swift persistence (FileManager+Codable, SQLite cache, UserDefaults@Observable, unzipItem, SwiftUI.Text pipeline, URLSession, localhost ATS) | Accepted | `../../../ARCHITECTURE.md`, `../contracts/local-data.md`, `../contracts/settings-schema.md`, `../contracts/book-package.md`, `../contracts/ai-service.md`, `../../../SECURITY.md` |
| [book-identity.md](./book-identity.md) | Resolved local slug identity (`Book.id`) vs remote numeric catalog ids | Accepted | `../contracts/catalog-api.md`, `../contracts/book-package.md`, `../contracts/local-data.md` |
| [diagnostic-log-viewer.md](./diagnostic-log-viewer.md) | In-session diagnostic log viewer (ring 500, redaction, 180s timeout) | Accepted | `../../../ARCHITECTURE.md` §3, `../design/navigation.md`, `../design/screens.md`, `../../../SECURITY.md`, `../contracts/ai-service.md` |
| [reading-progress-sync.md](./reading-progress-sync.md) | Local-first chapter and paragraph sync in private CloudKit | Accepted; signed device verification pending | `../product/functional-specs/book-reader.md` |
| [verification.md](./verification.md) | Required format/lint, focused unit tests only, no UI tests | Accepted | `../../../init.sh`, `../../../AGENTS.md`, `../../../ARCHITECTURE.md` |

## Superseded

| ADR | Title | Status | Links |
|---|---|---|---|
| [ai-service-defaults.md](./ai-service-defaults.md) | Single OpenAI-compatible endpoint and settings defaults | Superseded by `../contracts/settings-schema.md` | `../contracts/ai-service.md`, `../contracts/settings-schema.md`, `../contracts/catalog-api.md` |
| [epub-reader.md](../../abook/decisions/epub-reader.md) | Local EPUB reader (`ZIPFoundation`, `SwiftSoup`, offline `WKWebView`) | Relocated to `abook` per [monorepo-app-split.md](../../abook/decisions/monorepo-app-split.md) | `../../abook/decisions/epub-reader.md`, `../../../ARCHITECTURE.md` |

## Open

- Operational detail: file backup exclusion for Application Support (only if not covered by system defaults). Do not invent a value until needed.

Add new ADRs append-only; do not edit history. Technical ADRs live here; business domain ADRs live in `../product/decisions.md`.
