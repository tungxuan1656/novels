# ABook Native PDF Reader & Unified Offline Search (PR 2)

- Status: active
- Owner: Coding agent (designed with partner `pi`, impartial review by separate `pi` at `effort: high`)
- Required to start: PR 1 (#54) merged to `main`
- Required to integrate/release: full `./init.sh` passing both `novels` and `abook` (iPhone, iPad, unsigned macOS, unit tests); signed-device smoke checks for Files/Finder `.pdf` "Open With" and rotated/cropped/resized PDF scroll restore

## Scope

PR 2 delivers Phase 2 of ABook on branch `feat/abook-pdf-reader`:
- Native `PDFKit` import (`FilePDFRepository`, 200 MiB provisional cap, password-locked & empty PDF rejection, local-only bounded outline extraction, bounded 360px `cover.png` thumbnail, `importId` revision safety, same-volume hard-linked `PinnedPDFHandle` + abandoned `.staging-*`/`.pins` cleanup).
- Unified `@MainActor` `ReadingPositionStore` (`ABOOK_POSITIONS_V1` keyed by `epub:<slug>` & `pdf:<slug>`, backwards-compatible legacy EPUB decoding, format-qualified `ABOOK_ACTIVE_SESSION` with multiwindow `ownerId`).
- Cross-platform `PDFReaderView` / `PDFKitView` / `PDFOutlineView` (original page rendering, theme chrome only, rotated/cropped page-space anchor restore via `PDFPageAnchorMath`, peek save suppression).
- Unified offline whole-book search (`BookSearchService` worker-local `PDFDocument` over `PinnedPDFHandle`, diacritic-insensitive matching, `PDFSelection` landing, Kindle `SearchReturnBar`, scanned image-only PDF distinction).
- `com.adobe.pdf` registration in `Info.plist` & `Info-macOS.plist`, parallel independent EPUB/PDF library loading with quick format filter (`Tất cả` / `EPUB` / `PDF`), `PDFInfoSheet`, and semantic `Localizable.xcstrings` keys.

## Acceptance

- [x] `.pdf` import, overwrite confirmation, delete with `expectedImportId`, and coexistence with same-slug `.epub` work offline with zero data loss.
- [x] Native `PDFKit` reader renders original pages, restores page-space viewport anchors across rotations/crops, navigates outline/pages, and suppresses saves while search-peeking until Stay commits.
- [x] Unified whole-book search finds matches in PDFs (including diacritic-insensitive search and scanned-PDF no-text distinction) and survives sibling overwrite/delete via `PinnedPDFHandle`.
- [ ] Full `./init.sh` passes across `novels` and `abook` (iPhone, iPad, macOS, unit tests), and an impartial `pi` reviewer signs off before merge.

## Sources

- [ABook overview](../docs/abook/product/overview.md) · [Library & reading](../docs/abook/product/library-and-reading.md) · [PDF & platform ADR](../docs/abook/decisions/pdf-and-platform.md) · [Local data contract](../docs/abook/contracts/local-data.md)

## Verification and Handoff

- **Pre-review verification (2026-12-17):** Full `./init.sh` PASSED (exit 0, 1m50s): SwiftFormat 0, SwiftLint `--strict` 0 across 195 Swift files (`novels` 119 / `abook` 76), all 5 platform builds PASS (0 warnings in `abook`/`abookTests`), `novelsTests` PASS, `abookTests` PASS (including `PDFRepositoryTests`, `PDFReaderAndSearchTests`, `MultiWindowEPUBTests`, `TestHostTests`).
- **Next action:** Impartial read-only review by a fresh `pi` (`effort: high`), fix any findings, re-verify `./init.sh`, and merge PR 2 into `main`.
