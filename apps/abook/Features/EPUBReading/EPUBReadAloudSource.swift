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
}
