import Foundation

nonisolated enum BookFormat: String, Codable, Hashable, Sendable {
    case epub
    case pdf

    func bookKey(slug: String) -> String {
        "\(rawValue):\(slug)"
    }
}

nonisolated struct PDFBook: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let importId: UUID
    let title: String
    let author: String?
    let pageCount: Int
    let coverFileName: String?
    let outline: [PDFOutlineItem]
    let importedAt: Date

    var bookKey: String {
        BookFormat.pdf.bookKey(slug: id)
    }
}

nonisolated struct PDFOutlineItem: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let title: String
    let pageIndex: Int?
    let children: [PDFOutlineItem]
}

nonisolated struct PDFReadingPosition: Codable, Equatable, Sendable {
    var bookId: String
    var importId: UUID
    var pageIndex: Int
    var verticalOffset: Double
    var updatedAt: Date
    var bookImportedAt: Double?
}
