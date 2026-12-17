import Foundation

nonisolated struct EPUBBook: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let importId: UUID
    let title: String
    let author: String?
    let language: String?
    let coverPath: String?
    let coverFileName: String?
    let opfBasePath: String
    let spine: [EPUBSpineItem]
    let toc: [EPUBTOCItem]
    let obfuscatedFontPaths: Set<String>
    let importedAt: Date

    var linearSpineIndices: [Int] {
        let linear = spine.indices.filter { spine[$0].linear }
        return linear.isEmpty ? Array(spine.indices) : linear
    }

    var chapterCount: Int {
        linearSpineIndices.count
    }

    func spineIndex(forCanonicalPath path: String) -> Int? {
        if let exact = spine.firstIndex(where: { $0.href == path }) {
            return exact
        }
        let lower = path.lowercased()
        let matches = spine.indices.filter { spine[$0].href.lowercased() == lower }
        return matches.count == 1 ? matches[0] : nil
    }
}

nonisolated struct EPUBSpineItem: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let href: String
    let mediaType: String
    let title: String?
    let linear: Bool
}

nonisolated struct EPUBTOCItem: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let title: String
    let href: String?
    let fragment: String?
    let spineIndex: Int?
    let children: [EPUBTOCItem]
}

nonisolated struct EPUBReadingPosition: Codable, Equatable, Sendable {
    var bookId: String
    var importId: UUID
    var spineIndex: Int
    var scrollProgress: Double
    var updatedAt: Date
    var bookImportedAt: Double?
}

nonisolated struct EPUBReadingSession: Codable, Equatable, Sendable {
    var bookId: String
    var format: BookFormat
    var onScreen: Bool
    var ownerId: UUID?

    init(bookId: String, format: BookFormat = .epub, onScreen: Bool, ownerId: UUID? = nil) {
        self.bookId = bookId
        self.format = format
        self.onScreen = onScreen
        self.ownerId = ownerId
    }

    private enum CodingKeys: String, CodingKey {
        case bookId
        case format
        case onScreen
        case ownerId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bookId = try container.decode(String.self, forKey: .bookId)
        format = try container.decodeIfPresent(BookFormat.self, forKey: .format) ?? .epub
        onScreen = try container.decode(Bool.self, forKey: .onScreen)
        ownerId = try container.decodeIfPresent(UUID.self, forKey: .ownerId)
    }
}

nonisolated enum EPUBTextAlignment: String, Codable, CaseIterable, Identifiable, Sendable {
    case original
    case left
    case justified

    var id: String {
        rawValue
    }

    var title: String {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .original:
                String(localized: "reader.alignment.original", defaultValue: "Mặc định")
            case .left:
                String(localized: "reader.alignment.left", defaultValue: "Trái")
            case .justified:
                String(localized: "reader.alignment.justified", defaultValue: "Đều 2 bên")
        }
        // swiftlint:enable switch_case_alignment
    }

    var cssValue: String? {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .original: nil
            case .left: "left"
            case .justified: "justify"
        }
        // swiftlint:enable switch_case_alignment
    }
}
