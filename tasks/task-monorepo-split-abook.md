# Monorepo Split: ZIP-Only Novels & EPUB-Only ABook (PR 1)

- Status: done
- Owner: Coding agent (co-reviewed with `pi` at `effort: high`)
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

- [x] `apps/novels` builds (iPhone + Mac) and passes `novelsTests` with zero EPUB code, zero EPUB `Info.plist` registrations, zero SwiftPM deps, and intact ZIP restore/CloudKit sync.
- [x] `apps/abook` builds (iPhone + iPad + Mac) and passes migrated EPUB/search/pager tests in `abookTests` with isolated `abook-epub://` WebView, sandbox file access, and `Localizable.xcstrings`.
- [x] `./init.sh` (`--app novels`, `--app abook`, and default both) passes format, strict lint, builds, and unit tests.
- [x] Active docs contain zero Phase 1 migration/split noise and zero broken links.

## Sources

- [AGENTS.md](../AGENTS.md) · [ARCHITECTURE.md](../ARCHITECTURE.md) · [SECURITY.md](../SECURITY.md)
- [ABook overview](../docs/abook/product/overview.md) · [Monorepo split ADR](../docs/abook/decisions/monorepo-app-split.md) · [EPUB ADR](../docs/abook/decisions/epub-reader.md)

## Verification and Handoff

- **Commit 1 baseline (2026-12-17, Novels-only pre-split baseline — NOT ABook or Phase 1 verification):** `./init.sh` passed (SwiftFormat 0, SwiftLint 0 across 150 files, iOS 26.5 build, unsigned macOS build, `novelsTests` pass); markdown link check passed (105 files, 0 broken).
- **PR 1 final verification (2026-12-17, branch `feat/monorepo-split-abook`, independently reviewed read-only by a fresh `pi` reviewer at `effort: high`):**
  - Per-app quick checks PASSED with isolated SwiftLint scoping: `./init.sh --app novels --quick` (119 files, 0 violations), `./init.sh --app abook --quick` (62 files, 0 violations), `./init.sh --quick` (181 files, 0 violations).
  - Full `./init.sh` PASSED (exit 0, 1m46s): SwiftFormat 0 changes, SwiftLint `--strict` 0 violations across 181 Swift files, `novels` iPhone 17 Pro (`iOS 26.5`) + unsigned macOS builds PASS + `novelsTests` PASS, `abook` iPhone 17 Pro (`iOS 26.5`) + iPad (`iOS 26.2`) + unsigned macOS builds PASS (0 warnings) + `abookTests` PASS (including `MultiWindowEPUBTests` covering pinned revision search/TOC, owner-scoped resume session across windows, cross-window library sync, and abandoned/teardown `.staging-*` cleanup).
  - Markdown link & drift check PASSED: 103 markdown files, 869 relative links, 0 broken; zero stale Phase 1 migration wording in active docs.
  - Cross-app isolation grep PASSED: zero EPUB/WebKit/SwiftPM references in `apps/novels` (aside from `TestHostTests.testHostBundleDoesNotRegisterEPUBDocumentType`), zero leftover `novels` bridge/storage/scheme identifiers in `apps/abook` (aside from `TestHostTests` isolation assertion).
- **Coverage limits (manual signed-device release gates):** Simulator (`iOS 26.5` / `iPadOS 26.2`) and unsigned macOS checks do not prove iOS/macOS 26.0 minimum-OS runtime, signed iCloud sync (`novels`), signed sandboxed Finder/"Open With" handoff (`abook`), live-network Wi-Fi ON EPUB isolation (`abook`), or real-device scroll-to-background position delta (checklist preserved in [docs/abook/decisions/epub-reader.md](../docs/abook/decisions/epub-reader.md)).
- **Next action:** Push / open PR 1 for user review when requested, then start PR 2 (native `PDFKit` reader + unified EPUB/PDF search) on a follow-up branch.
