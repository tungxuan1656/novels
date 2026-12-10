# Book Import

> Discovers ZIP novels from the remote book catalog and imports local `.epub` books from Files/Finder or system "Open With" into separate local repositories for offline reading.

## Local EPUB Import Flow

1. Actor opens the Library `+` menu → `"Nhập tệp EPUB..."` (`.fileImporter`) or opens a `.epub` file via system "Open With" (`.onOpenURL`).
2. System blocks concurrent imports/modals (and refuses to interrupt an active Catalog ZIP import), copies the source `.epub` read-only into same-volume staging (enforcing 100 MB, 5,000-entry, CRC, path-traversal, and fail-closed DRM checks), and parses OPF/spine/TOC metadata.
3. If no EPUB with the same slug exists, system commits immediately, refreshes Library, and shows `"Đã nhập sách EPUB"`.
4. If an EPUB folder with the same slug already exists (valid or corrupt), system prompts `"Ghi đè sách?"` (`"Ghi đè"` / `"Hủy"`). Confirming replaces the folder via same-volume `replaceItem` and invalidates stale reading position; cancelling discards staging and keeps the existing book intact. The external source `.epub` file is never modified or deleted. See [EPUB ADR](../../decisions/epub-reader.md).

## Catalog ZIP Flow (ordered steps actor / system)

1. Actor opens Add Book. System reads catalog address from persistent settings store and requests the exported list from the remote book catalog.
2. System shows the catalog state. If items exist, show list with name, author, size, and synopsis. If empty, show "No books available". If failure, show "Cannot load catalog, try again" and allow pull to retry.
3. Actor selects a book. System ensures repository and temp folders exist in file storage, downloads ZIP to temp, extracts to local book repository, deletes ZIP, refreshes library.
4. Valid package has `book.json` at root and `chapters/chapter-N.html` for N = 1..count.
5. Any failure → show error, no partial entry, allow retry.

## Rules (business rules, link to business-rules.md)

- No authentication for listing or download ([business-rules.md](../business-rules.md) BR-01, [integrations.md](../integrations.md) §1).
- ZIP is deleted only after full success. Failed imports never create a valid book ([business-rules.md](../business-rules.md) BR-02).
- Package structure and 1-based indexing are fixed ([domain-model.md](../domain-model.md) Invariants).
- Listing is safe to retry. Re-import replaces the same slug folder with the incoming package, without confirmation. The [storage recovery limits](../../contracts/local-data.md#1-local-book-repository) apply; copy fallback is not crash-atomic.
- Sort locally: default name A→Z; "Mới nhất" sorts descending by `book.lastUpdated`, falling back to `ExportedBook.updatedAt`.
- During download and extraction, block interaction with a simple spinner, not percentage progress. See [screen patterns](../../design/screens.md).
- Invalid packages show "Gói sách không hợp lệ, không thể nhập". Success shows "Đã nhập sách", then follows [navigation rules](../../design/navigation.md) to pop and refresh Library.

## States

- **Catalog fetch:** idle → loading → loaded | empty | error
- **Import:** idle → downloading → extracting → done | failed
- ZIP exists only while downloading or extracting.

## Cases

| Case | Result |
|------|--------|
| No network on catalog fetch | Show error, library unchanged |
| Catalog returns failure flag | Show its message or generic failure |
| ZIP missing `book.json` or chapters | Fail import, no entry added |
| Network lost during download | Fail import, no partial book |
| Same slug imported again, including updated content | Replace the folder without confirmation or a duplicate entry; storage recovery limits apply |
| ZIP delete fails after success | Book remains listed |

## Acceptance

- [ ] Opening Add Book shows loading then list, empty, or error with retry.
- [ ] Selecting a book downloads, extracts to the local book repository, deletes the ZIP, and the book appears in the library.
- [ ] Invalid package or network failure shows error and creates no entry.
- [ ] Re-import replaces content without duplication.

## Links

- Domain: [domain-model.md](../domain-model.md) (Book, ExportedBook, BookMeta)
- Flows: [flows.md](../flows.md) §2 Discover and Import
- Integrations: [integrations.md](../integrations.md) §1 Remote Book Catalog
- Rules: [business-rules.md](../business-rules.md) BR-01, BR-02
- Contracts: [catalog-api](../../contracts/catalog-api.md), [book-package](../../contracts/book-package.md), [local-data](../../contracts/local-data.md); Decisions: [book-identity](../../decisions/book-identity.md), [local-persistence](../../decisions/local-persistence.md)
