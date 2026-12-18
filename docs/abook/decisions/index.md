# Technical Decisions — ABook (`abook`)

> ADR index for `abook`. Monorepo topology → [ARCHITECTURE.md](../../../ARCHITECTURE.md). Contracts → [local-data.md](../contracts/local-data.md), [pi-mobile-engine.md](../contracts/pi-mobile-engine.md).

## Active

| ADR | Title | Status | Links |
|---|---|---|---|
| [monorepo-app-split.md](./monorepo-app-split.md) | Two independent apps (`novels` + `abook`) in one monorepo; zero shared Swift package | Accepted | `../../../ARCHITECTURE.md`, `../../novels/decisions/index.md` |
| [epub-reader.md](./epub-reader.md) | Offline local EPUB reader (`ZIPFoundation`, `SwiftSoup`, script-disabled `WKWebView`) | Accepted | `../product/library-and-reading.md`, `../contracts/local-data.md`, `../../../SECURITY.md` |
| [pdf-and-platform.md](./pdf-and-platform.md) | Native `PDFKit` reader, iPhone/iPad/Mac layout, bundle ID `com.tungxuan.abook`, localization-ready Vietnamese UI | Accepted | `../product/overview.md`, `../design/navigation-and-screens.md` |
| [pi-mobile-engine.md](./pi-mobile-engine.md) | Embedded static `pi-mobile` (`pi-ai` + `pi-durable`) in hidden `WKWebView`, Keychain keys, explicit build, no dynamic code or `Vendor/` binaries | Accepted (automated bridge & UI verified; signed live-device smoke gate pending) | `../product/ai-study-agent.md`, `../contracts/pi-mobile-engine.md`, `../../../SECURITY.md` |

Add new ADRs append-only; do not rewrite historical decisions.
