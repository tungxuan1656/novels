import Foundation

struct EPUBReadAloudSource: Identifiable {
    let id = UUID()
    let book: EPUBBook
    let archive: EPUBArchive
    let spineIndex: Int
    let generation: Int
    let sectionTitle: String

    func load() async throws -> ReadAloudInput {
        try await ReadAloudText.prepareEPUB(
            archive: archive,
            href: book.spine[spineIndex].href,
            bookTitle: book.title,
            sectionTitle: sectionTitle
        )
    }

    func nextChapter(after index: Int) async throws -> ReadAloudPlayback.Chapter? {
        for offset in book.linearSpineIndices where offset > index {
            try Task.checkCancellation()
            let item = book.spine[offset]
            guard EPUBSchemeHandler.isHTMLResource(path: item.href, mediaType: item.mediaType) else { continue }
            let title = item.title.flatMap { $0.isEmpty ? nil : $0 } ?? book.title
            let input = try await ReadAloudText.prepareEPUB(
                archive: archive, href: item.href, bookTitle: book.title, sectionTitle: title
            )
            let rows = try await ReadAloudText.prepareRows(from: input)
            if !rows.isEmpty {
                return ReadAloudPlayback.Chapter(index: offset, title: title, rows: rows)
            }
        }
        return nil
    }
}
