# Monorepo Split: ZIP-Only Novels & EPUB-Only ABook (PR 1)

- Status: active
- Owner: Coding agent (co-reviewed with `pi`)
- Required to start: user approval of two-app monorepo docs, PR 1–4 split, single-owner clean EPUB removal in `novels`, and post-PR-1 active-doc scrubbing (approved 2026-12-17)
- Required to integrate/release: full `./init.sh` passing both `novels` and `abook` (including iPad simulator for `abook`); signed-device smoke checks for iCloud sync (`novels`) and Finder/"Open With" + live-network EPUB isolation (`abook`)

## Scope and Non-Goals

PR 1 delivers a shippable ZIP-only `novels` app, a working EPUB-only `abook` app (`com.tungxuan.abook`, `"ABook"`, iPhone + iPad `1,2` + Mac, `Localizable.xcstrings`), per-app `init.sh`, and scrubbed active docs.

- **In scope (PR 1):**
  - Remove EPUB code, Library EPUB filter/import UI, EPUB `UTType` entries in both `Info.plist` files, `ZIPFoundation`, and `SwiftSoup` from `apps/novels`. Split mixed search/pager tests cleanly; preserve ZIP restore and CloudKit sync.
  - Create independent `apps/abook/` + `apps/abook.xcodeproj` (shared scheme `abook`, `ZIPFoundation` + `SwiftSoup`, sandbox read-only file access, EPUB `UTType` on iOS/macOS, `Localizable.xcstrings`) + `apps/abookTests/` (hosted test guard + migrated EPUB/search/pager tests).
  - Move `.gitignore` `Package.resolved` un-ignore rule from `novels` to `abook`; keep shared `.swiftformat`/`.swiftlint.yml`; extend `init.sh` with `--app novels|abook` (default both, verifying `abook` on iPhone, iPad, and Mac).
  - **End-of-PR-1 doc cleanup:** scrub all migration/split transition notes from active docs; retire `tasks/task-epub-reader.md` and `docs/novels/plans/task-epub-reader.md` after verifying live EPUB security/smoke items live in `docs/abook/` and fixing backlinks.
- **Non-goals (separate follow-up PRs):**
  - PR 2: Native `PDFKit` reader + unified EPUB/PDF search (layout limited to PDF/EPUB navigation needs).
  - PR 3: Tested `engines/pi-mobile` bridge proof (no production debug UI; explicit non-replay proof for interrupted paid requests).
  - PR 4: AI Study UI, 4 tools with Spoiler Guard, MCQ cards, and 3 editable `UserDefaults` prompt presets.

## Acceptance

- [ ] `apps/novels` builds (iPhone + Mac) and passes `novelsTests` with zero EPUB code, zero EPUB `Info.plist` registrations, zero SwiftPM deps, and intact ZIP restore/CloudKit sync.
- [ ] `apps/abook` builds (iPhone + iPad + Mac) and passes migrated EPUB/search/pager tests in `abookTests` with isolated `abook-epub://` WebView, sandbox file access, and `Localizable.xcstrings`.
- [ ] `./init.sh` (`--app novels`, `--app abook`, and default both) passes format, strict lint, builds, and unit tests.
- [ ] Active docs contain zero Phase 1 migration/split noise and zero broken links.

## Sources

- [AGENTS.md](../AGENTS.md) · [ARCHITECTURE.md](../ARCHITECTURE.md) · [SECURITY.md](../SECURITY.md)
- [ABook overview](../docs/abook/product/overview.md) · [Monorepo split ADR](../docs/abook/decisions/monorepo-app-split.md) · [EPUB ADR](../docs/abook/decisions/epub-reader.md)

## Verification and Handoff

- **Commit 1 baseline (2026-12-17, Novels-only pre-split baseline — NOT ABook or Phase 1 verification):** `./init.sh` passed (SwiftFormat 0, SwiftLint 0 across 150 files, iOS 26.5 build, unsigned macOS build, `novelsTests` pass); markdown link check passed (105 files, 0 broken).
- **Coverage limits:** Simulator and unsigned macOS checks do not verify signed iCloud sync (`novels`), signed Finder/"Open With" sandboxing (`abook`), live-network EPUB isolation, or iOS/macOS 26.0 minimum-OS runtime.
- **Next action:** Begin PR 1 code migration on `feat/monorepo-split-abook` with `pi`.
