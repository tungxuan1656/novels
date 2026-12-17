import Foundation

/// Typed facade over `ReadingPositionStore` preserving the EPUB progress API while sharing
/// the single `@MainActor` writer for `ABOOK_POSITIONS_V1` and `ABOOK_ACTIVE_SESSION`.
@MainActor
final class EPUBProgressStore {
    static let shared = EPUBProgressStore(store: .shared)

    let store: ReadingPositionStore

    var hasLiveInProcessOwner: Bool {
        store.hasLiveInProcessOwner
    }

    init(store: ReadingPositionStore) {
        self.store = store
    }

    init(
        defaults: UserDefaults = .standard,
        repository: (any EPUBBookRepository)? = nil,
        pdfRepository: (any PDFBookRepository)? = nil
    ) {
        store = ReadingPositionStore(
            defaults: defaults,
            epubRepository: repository,
            pdfRepository: pdfRepository
        )
    }

    static func storageKey(for slug: String) -> String {
        ReadingPositionStore.storageKey(format: .epub, slug: slug)
    }

    func position(for book: EPUBBook) -> EPUBReadingPosition? {
        store.epubPosition(for: book)
    }

    func savePosition(
        book: EPUBBook,
        spineIndex: Int,
        scrollProgress: Double,
        verifiedCurrentRevision: Bool = false
    ) {
        store.saveEPUBPosition(
            book: book,
            spineIndex: spineIndex,
            scrollProgress: scrollProgress,
            verifiedCurrentRevision: verifiedCurrentRevision
        )
    }

    func removePosition(bookId: String, expectedImportId: UUID? = nil) {
        store.removePosition(format: .epub, bookId: bookId, expectedImportId: expectedImportId)
    }

    func pdfPosition(for book: PDFBook) -> PDFReadingPosition? {
        store.pdfPosition(for: book)
    }

    func savePDFPosition(
        book: PDFBook,
        pageIndex: Int,
        verticalOffset: Double,
        verifiedCurrentRevision: Bool = false
    ) {
        store.savePDFPosition(
            book: book,
            pageIndex: pageIndex,
            verticalOffset: verticalOffset,
            verifiedCurrentRevision: verifiedCurrentRevision
        )
    }

    func removePDFPosition(bookId: String, expectedImportId: UUID? = nil) {
        store.removePosition(format: .pdf, bookId: bookId, expectedImportId: expectedImportId)
    }

    func activeSession() -> EPUBReadingSession? {
        store.activeSession()
    }

    func setActiveSession(_ session: EPUBReadingSession?) {
        store.setActiveSession(session)
    }

    func clearActiveSessionIfMatching(format: BookFormat, bookId: String) {
        store.clearActiveSessionIfMatching(format: format, bookId: bookId)
    }

    func clearOnScreen(ownerId: UUID? = nil, allowColdTakeover: Bool = false) {
        store.clearOnScreen(ownerId: ownerId, allowColdTakeover: allowColdTakeover)
    }
}
