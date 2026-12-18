# Task: ABook Phase 5 — Offline Highlights & Notes

- **Status:** active
- **Owner:** agent (lean design reviewed with `pi` at `--effort medium` via `ctx_e9540ddc51f0`)
- **Depends on:** Phase 4b (`PR #69`)
- **Canonical docs:** [library-and-reading.md](../docs/abook/product/library-and-reading.md), [domain-model.md](../docs/abook/product/domain-model.md), [local-data.md](../docs/abook/contracts/local-data.md), [navigation-and-screens.md](../docs/abook/design/navigation-and-screens.md), [task-abook-post-v1-roadmap.md](task-abook-post-v1-roadmap.md)

## Scope (Lean, Swift-Only — Zero `engines/pi-mobile` Changes)

1. **Per-revision `annotations.json` sidecar & root-locked `AnnotationStore`:**
   - Single-color highlight + optional plain note (`BookAnnotation`: `id`, `unitIndex`, `utf16Start`, `utf16Length`, `witness`, `quote`, `note?`, `createdAt`, `updatedAt`) stored inside the book folder (`Application Support/abook/<epubs|pdfs>/<slug>/annotations.json`) with `{ version: 1, importId, items }`.
   - Share the repository root lock (`PDFRootLockTable` for PDF, matching `EPUBRootLockTable` for EPUB) across `commitImport`, `deleteBook`, and `AnnotationStore` read-modify-write so revision check + reload + mutation-by-ID + atomic write execute as one serialized transaction.
   - Never recreate a missing book directory; only a missing sidecar means empty. Refuse destructive writes on unreadable, corrupt, unsupported-version, or mismatched-`importId` files, and keep editor text/selection on save failure.
   - Update Library delete/overwrite confirmation dialogs to warn that saved highlights and notes are permanently deleted.
2. **EPUB selection, DOM highlight painting & tap-to-edit:**
   - Project the ordered DOM `Range` in `EPUBBridgeScript.swift` using the existing `EPUBTextProjection` / `epubSearchBridgeScript` walker (`SEARCH_SKIP_TAGS`, `SEARCH_BLOCK_TAGS`, `isProjectionWhitespace`) to compute exact `(utf16Start, utf16Length, witness)` and `quote`.
   - Paint saved highlights via `applyHighlights` by wrapping text-node slices only in `<mark class="abook-hl" data-hl-id="...">` (single warm highlight tint per theme in `EPUBThemeCSS.swift`); unwrap only app-created marks without touching ancestor HTML; skip repaints on note-only edits or during active text selection.
   - Exact duplicate opens the existing item; partial overlap is rejected cleanly at save with a toast. Tapping `<mark class="abook-hl">` posts `{ type: 'highlightTap', generation, id }` gated to the ready document generation.
3. **PDF single-page range extraction & in-memory `PDFAnnotation` highlights:**
   - Validate single-page selection ranges via `selection.numberOfTextRanges(on: page)` / `range(at:on:)` — combine only contiguous ranges that round-trip via `page.selection(for:)`; reject multi-page or gapped selections with a clear non-blocking cue (`"Chỉ hỗ trợ đánh dấu trong cùng 1 trang"`).
   - Render saved highlights in-memory on the open `PDFDocument` using per-line `PDFAnnotation(bounds: line.bounds(for: page), forType: .highlight)` (works natively across 0/90/180/270° rotation and cropBox), tracked by coordinator against the exact `PDFDocument` identity and removed on update/dismantle. Never mutate `book.pdf` on disk.
   - Edit/delete PDF highlights from `AnnotationsSheet` (no brittle PDF tap hit-testing).
4. **Reader UI, Peek Jump, Markdown Export & Spoiler-Safe Ask AI:**
   - Upgrade `AskAIPassagePill` to `SelectionActionBar` (`[Đánh dấu] [Ghi chú] [Hỏi AI] [✕]`).
   - Add a `note.text` button to EPUB and PDF reader headers opening `AnnotationsSheet` (sorted by `unitIndex`, `utf16Start`), supporting peek jump (reusing `jumpToSearchMatch` so jumping never advances committed progress or Spoiler Guard), plain-note edit/delete, Markdown export (`ShareLink` + copy to clipboard), and `"Hỏi AI"`.
   - Carry optional `noteText: String?` inside `PassageSelection` (NOT pre-filled into `draftText`) so `AIStudyViewModel` includes the note in the outbound prompt ONLY after the passage passes final Spoiler Guard & revision validation.

## Acceptance Criteria

- [ ] `AnnotationStore` serializes revision checks and read-modify-write under the repository root lock, rejects stale/missing revisions without creating folders, preserves corrupt/unreadable sidecars, and exports clean Markdown.
- [ ] EPUB selection projects exact UTF-16 locators across inline elements/collapsed whitespace, paints/unwraps `<mark class="abook-hl">` cleanly, and supports tap-to-edit + exact-duplicate/overlap handling.
- [ ] PDF validates single-page contiguous ranges with round-trip verification, shows a clear cue on cross-page selection, and renders/cleans up in-memory multiline `PDFAnnotation` highlights without mutating `book.pdf`.
- [ ] Jumping from `AnnotationsSheet` uses the non-committing peek path, and `"Hỏi AI"` on a saved future-unit highlight+note neither advances Spoiler Guard nor leaks quote/note into `draftText` or outbound requests while blocked.
- [ ] Full `./init.sh` passes with lean focused tests and independent `pi` (`--effort medium`) review approves before merge.

## Non-Goals

- Multi-color highlight palettes, rich-text/Markdown note editing, cloud sync, `engines/pi-mobile` notes tools (`study_notes_*`), SwiftData/Core Data, or writing annotations into `.pdf`/`.epub` files.

## Evidence

*(To be filled upon verification and independent `pi` review.)*
