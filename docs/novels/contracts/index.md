# Contracts — Novels

> Technical wire and storage contracts. Business meaning stays in `../product/integrations.md` and `../product/domain-model.md`; behavior in `../product/functional-specs/*` and `../product/flows.md`.

## Index

| Contract | Owns | Links |
|---|---|---|
| [catalog-api.md](./catalog-api.md) | Remote Book Catalog POST wire format and failure mapping | `../product/integrations.md` §1, `../product/functional-specs/book-import.md` |
| [ai-service.md](./ai-service.md) | Single OpenAI-compatible endpoint, chunk/retry/cache behavior | `../product/integrations.md` §2, `../product/functional-specs/ai-reading.md`, `../product/functional-specs/chapter-prefetch.md` |
| [audio-service.md](./audio-service.md) | Selected-sentence TTS request, raw audio response, playback/cancellation boundaries | `../product/functional-specs/bilingual-learning.md`, `../../../SECURITY.md` |
| [book-package.md](./book-package.md) | ZIP producer shape (`book.json` + `chapters/chapter-N.html` at root) + sample ZIP note | `../product/domain-model.md` Invariants, `../product/functional-specs/book-import.md`, `../product/functional-specs/book-library.md` |
| [settings-schema.md](./settings-schema.md) | Persistent keys, defaults, validation, JSON-header/body handling | `../product/functional-specs/settings-management.md`, `../../../SECURITY.md` |
| [local-data.md](./local-data.md) | Local boundaries (repository, ProcessedChapter cache, settings/session/typography) with native stores | `../product/domain-model.md`, `../product/functional-specs/book-library.md`, `../product/functional-specs/book-reader.md` |

Each file is the canonical source for its wire/storage shape. Do not duplicate payload examples elsewhere — link here.

## Rules

- Link to canonical contract; do not copy payload shapes.
- Keep wire and storage facts in contracts; keep business meaning in product docs.

## Avoid

- Do not duplicate defaults or DDL outside the canonical file.
- Do not use `../contracts/` from `docs/`; use relative `./` or `../`.

## Examples

- Canonical: `local-data.md` owns `Application Support/novels/books/<slug>/` and `processed_chapters.sqlite` DDL.

## Verification

- Run `../../../init.sh` (format → lint → build → focused unit tests). Test scope: [verification decision](../decisions/verification.md); no UI tests.
