# Novels & ABook Monorepo

![iOS 26.0+](https://img.shields.io/badge/iOS-26.0%2B-blue)
![macOS 26.0+](https://img.shields.io/badge/macOS-26.0%2B-blue)
![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-lightgrey)
![SwiftLint](https://img.shields.io/badge/SwiftLint-required-green)
![SwiftFormat](https://img.shields.io/badge/SwiftFormat-required-green)
![License MIT](https://img.shields.io/badge/license-MIT-green)

Two independent offline-first Apple reading apps in one repository (no shared Swift package):

1. **`novels`** (`apps/novels`) — iPhone & Mac (`iOS/macOS 26.0+`, Vietnamese UI): offline ZIP novel reader with AI chapter rewrite, bilingual VI/EN learning, sentence audio, prefetch, whole-book search, and private iCloud reading-progress sync.
2. **`abook`** (`apps/abook` + `engines/pi-mobile`, `"ABook"`, *target architecture*) — iPhone, iPad & Mac (`iOS/iPadOS/macOS 26.0+`, Vietnamese UI via `Localizable.xcstrings`): local EPUB & PDF study reader with an embedded static `pi-mobile` AI agent for Q&A, chapter analysis, interactive quizzes, and durable study sessions.

## Start here

| Need | Route |
|---|---|
| Monorepo topology & boundaries | [ARCHITECTURE.md](ARCHITECTURE.md) |
| Agent workflow & verification | [AGENTS.md](AGENTS.md), `init.sh` |
| Security boundaries | [SECURITY.md](SECURITY.md) |
| **Novels** product, design, contracts, decisions | [docs/novels/product/overview.md](docs/novels/product/overview.md) · [contracts](docs/novels/contracts/index.md) · [decisions](docs/novels/decisions/index.md) |
| **ABook** product, design, contracts, decisions | [docs/abook/product/overview.md](docs/abook/product/overview.md) · [pi-mobile contract](docs/abook/contracts/pi-mobile-engine.md) · [decisions](docs/abook/decisions/index.md) |
| Roadmap & task records | [tasks/index.md](tasks/index.md) |

## Getting started

Prerequisites: Xcode 26+, Homebrew (`swiftlint`, `swiftformat`), iPhone 17 Pro simulator (`iOS 26.5`). Node 22+ is needed only when building `engines/pi-mobile` (Phase 3).

1. Run `bash scripts/setup.sh` to install SwiftLint, SwiftFormat, and the pre-commit hook.
2. Open `apps/novels.xcodeproj` (and `apps/abook.xcodeproj` once created in Phase 1).
3. Run `./init.sh --quick` during iteration and full `./init.sh` before commit/push.

## License

MIT — see [LICENSE](LICENSE). Copyright 2026 Tung Doan.
