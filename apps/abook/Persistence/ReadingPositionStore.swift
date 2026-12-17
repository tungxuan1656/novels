import Foundation

/// Unified on-disk reading position record stored under `ABOOK_POSITIONS_V1`
/// keyed by `<format>:<slug>` (`epub:<slug>`, `pdf:<slug>`).
/// Decodes both legacy EPUB records (`spineIndex` / `scrollProgress`) and
/// unified records (`format`, `unitIndex`, `scrollProgress`).
nonisolated struct StoredReadingPosition: Codable, Equatable, Sendable {
    var bookId: String
    var format: BookFormat
    var importId: UUID
    var unitIndex: Int
    var scrollProgress: Double
    var updatedAt: Date
    var bookImportedAt: Double?

    init(
        bookId: String,
        format: BookFormat,
        importId: UUID,
        unitIndex: Int,
        scrollProgress: Double,
        updatedAt: Date,
        bookImportedAt: Double? = nil
    ) {
        self.bookId = bookId
        self.format = format
        self.importId = importId
        self.unitIndex = unitIndex
        self.scrollProgress = scrollProgress
        self.updatedAt = updatedAt
        self.bookImportedAt = bookImportedAt
    }

    private enum CodingKeys: String, CodingKey {
        case bookId
        case format
        case importId
        case unitIndex
        case spineIndex
        case pageIndex
        case scrollProgress
        case verticalOffset
        case updatedAt
        case bookImportedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bookId = try container.decode(String.self, forKey: .bookId)
        importId = try container.decode(UUID.self, forKey: .importId)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        bookImportedAt = try container.decodeIfPresent(Double.self, forKey: .bookImportedAt)

        if let explicitFormat = try container.decodeIfPresent(BookFormat.self, forKey: .format) {
            format = explicitFormat
        } else if container.contains(.pageIndex) {
            format = .pdf
        } else {
            format = .epub
        }

        if let unit = try container.decodeIfPresent(Int.self, forKey: .unitIndex) {
            unitIndex = unit
        } else if let spine = try container.decodeIfPresent(Int.self, forKey: .spineIndex) {
            unitIndex = spine
        } else {
            unitIndex = try container.decode(Int.self, forKey: .pageIndex)
        }

        if let progress = try container.decodeIfPresent(Double.self, forKey: .scrollProgress) {
            scrollProgress = progress
        } else {
            scrollProgress = try container.decodeIfPresent(Double.self, forKey: .verticalOffset) ?? 0
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(bookId, forKey: .bookId)
        try container.encode(format, forKey: .format)
        try container.encode(importId, forKey: .importId)
        try container.encode(unitIndex, forKey: .unitIndex)
        if format == .epub {
            try container.encode(unitIndex, forKey: .spineIndex)
        } else {
            try container.encode(unitIndex, forKey: .pageIndex)
        }
        try container.encode(scrollProgress, forKey: .scrollProgress)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(bookImportedAt, forKey: .bookImportedAt)
    }
}

/// Single `@MainActor` persistence owner for `ABOOK_POSITIONS_V1` and `ABOOK_ACTIVE_SESSION`
/// across both EPUB and PDF formats.
@MainActor
final class ReadingPositionStore {
    static let shared = ReadingPositionStore(
        defaults: .standard,
        epubRepository: FileEPUBRepository(),
        pdfRepository: FilePDFRepository()
    )

    private let defaults: UserDefaults
    private let epubRepository: (any EPUBBookRepository)?
    private let pdfRepository: (any PDFBookRepository)?
    private var inProcessActiveOwnerId: UUID?

    var hasLiveInProcessOwner: Bool {
        inProcessActiveOwnerId != nil
    }

    private let positionsDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private let positionsEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    init(
        defaults: UserDefaults = .standard,
        epubRepository: (any EPUBBookRepository)? = nil,
        pdfRepository: (any PDFBookRepository)? = nil
    ) {
        self.defaults = defaults
        self.epubRepository = epubRepository
        self.pdfRepository = pdfRepository
    }

    static func storageKey(format: BookFormat, slug: String) -> String {
        format.bookKey(slug: slug)
    }

    // MARK: - EPUB

    func epubPosition(for book: EPUBBook) -> EPUBReadingPosition? {
        guard let saved = loadPositions()[Self.storageKey(format: .epub, slug: book.id)],
              saved.format == .epub,
              saved.importId == book.importId,
              book.spine.indices.contains(saved.unitIndex)
        else { return nil }
        return EPUBReadingPosition(
            bookId: saved.bookId,
            importId: saved.importId,
            spineIndex: saved.unitIndex,
            scrollProgress: saved.scrollProgress,
            updatedAt: saved.updatedAt,
            bookImportedAt: saved.bookImportedAt
        )
    }

    func saveEPUBPosition(
        book: EPUBBook,
        spineIndex: Int,
        scrollProgress: Double,
        verifiedCurrentRevision: Bool = false
    ) {
        guard !book.spine.isEmpty else { return }
        let isAuthoritativelyCurrent: Bool
        if let epubRepository {
            guard (try? epubRepository.book(slug: book.id)?.importId) == book.importId else { return }
            isAuthoritativelyCurrent = true
        } else {
            isAuthoritativelyCurrent = verifiedCurrentRevision
        }
        saveRecord(
            bookId: book.id,
            format: .epub,
            importId: book.importId,
            unitIndex: min(max(0, spineIndex), book.spine.count - 1),
            scrollProgress: min(max(0, scrollProgress), 1),
            bookImportedAt: book.importedAt.timeIntervalSinceReferenceDate,
            isAuthoritativelyCurrent: isAuthoritativelyCurrent
        )
    }

    // MARK: - PDF

    func pdfPosition(for book: PDFBook) -> PDFReadingPosition? {
        guard let saved = loadPositions()[Self.storageKey(format: .pdf, slug: book.id)],
              saved.format == .pdf,
              saved.importId == book.importId,
              saved.unitIndex >= 0,
              saved.unitIndex < book.pageCount
        else { return nil }
        return PDFReadingPosition(
            bookId: saved.bookId,
            importId: saved.importId,
            pageIndex: saved.unitIndex,
            verticalOffset: saved.scrollProgress,
            updatedAt: saved.updatedAt,
            bookImportedAt: saved.bookImportedAt
        )
    }

    func savePDFPosition(
        book: PDFBook,
        pageIndex: Int,
        verticalOffset: Double,
        verifiedCurrentRevision: Bool = false
    ) {
        guard book.pageCount > 0 else { return }
        let isAuthoritativelyCurrent: Bool
        if let pdfRepository {
            guard (try? pdfRepository.book(slug: book.id)?.importId) == book.importId else { return }
            isAuthoritativelyCurrent = true
        } else {
            isAuthoritativelyCurrent = verifiedCurrentRevision
        }
        saveRecord(
            bookId: book.id,
            format: .pdf,
            importId: book.importId,
            unitIndex: min(max(0, pageIndex), book.pageCount - 1),
            scrollProgress: min(max(0, verticalOffset), 1),
            bookImportedAt: book.importedAt.timeIntervalSinceReferenceDate,
            isAuthoritativelyCurrent: isAuthoritativelyCurrent
        )
    }

    // MARK: - Shared Removal & Active Session

    func removePosition(format: BookFormat, bookId: String, expectedImportId: UUID? = nil) {
        let key = Self.storageKey(format: format, slug: bookId)
        var all = loadPositions()
        guard let existing = all[key] else { return }
        if let expectedImportId, existing.importId != expectedImportId {
            return
        }
        all.removeValue(forKey: key)
        persistPositions(all)
    }

    func activeSession() -> EPUBReadingSession? {
        guard let data = defaults.data(forKey: DefaultsKeys.epubReadingSession) else { return nil }
        return try? JSONDecoder().decode(EPUBReadingSession.self, from: data)
    }

    func setActiveSession(_ session: EPUBReadingSession?) {
        if let session, let data = try? JSONEncoder().encode(session) {
            defaults.set(data, forKey: DefaultsKeys.epubReadingSession)
            inProcessActiveOwnerId = session.onScreen ? session.ownerId : nil
        } else {
            defaults.removeObject(forKey: DefaultsKeys.epubReadingSession)
            inProcessActiveOwnerId = nil
        }
    }

    func clearActiveSessionIfMatching(format: BookFormat, bookId: String) {
        guard let session = activeSession(),
              session.format == format,
              session.bookId == bookId
        else { return }
        setActiveSession(nil)
    }

    func clearOnScreen(ownerId: UUID? = nil, allowColdTakeover: Bool = false) {
        guard var session = activeSession() else { return }
        if let ownerId {
            let ownedByAnotherLiveScene = inProcessActiveOwnerId != nil && inProcessActiveOwnerId != ownerId
            if ownedByAnotherLiveScene {
                return
            }
            if !allowColdTakeover, let sessionOwner = session.ownerId, sessionOwner != ownerId {
                return
            }
        }
        session.onScreen = false
        setActiveSession(session)
    }

    // MARK: - Private

    // swiftlint:disable:next function_parameter_count
    private func saveRecord(
        bookId: String,
        format: BookFormat,
        importId: UUID,
        unitIndex: Int,
        scrollProgress: Double,
        bookImportedAt: Double,
        isAuthoritativelyCurrent: Bool
    ) {
        let key = Self.storageKey(format: format, slug: bookId)
        var all = loadPositions()
        if let existing = all[key] {
            if existing.importId == importId {
                if existing.unitIndex == unitIndex, existing.scrollProgress == scrollProgress {
                    return
                }
            } else if !isAuthoritativelyCurrent,
                      let existingTimestamp = existing.bookImportedAt,
                      bookImportedAt <= existingTimestamp
            { // swiftlint:disable:this opening_brace
                return
            }
        }
        all[key] = StoredReadingPosition(
            bookId: bookId,
            format: format,
            importId: importId,
            unitIndex: unitIndex,
            scrollProgress: scrollProgress,
            updatedAt: Date(),
            bookImportedAt: bookImportedAt
        )
        persistPositions(all)
    }

    private func loadPositions() -> [String: StoredReadingPosition] {
        guard let data = defaults.data(forKey: DefaultsKeys.epubPositions) else { return [:] }
        return (try? positionsDecoder.decode([String: StoredReadingPosition].self, from: data)) ?? [:]
    }

    private func persistPositions(_ positions: [String: StoredReadingPosition]) {
        if let data = try? positionsEncoder.encode(positions) {
            defaults.set(data, forKey: DefaultsKeys.epubPositions)
        }
    }
}
