import Foundation
import Observation
import OSLog

extension Notification.Name {
    static let abookLibraryDidChange = Notification.Name("com.tungxuan.abook.libraryDidChange")
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all
    case epubs
    case pdfs

    var id: String {
        rawValue
    }

    var title: String {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .all:
                return String(localized: "library.filter.all", defaultValue: "Tất cả")
            case .epubs:
                return "EPUB"
            case .pdfs:
                return "PDF"
        }
        // swiftlint:enable switch_case_alignment
    }
}

enum LibraryItem: Identifiable, Equatable {
    case epub(EPUBBook)
    case pdf(PDFBook)

    var id: String {
        // swiftlint:disable switch_case_alignment
        switch self {
            case let .epub(book): return BookFormat.epub.bookKey(slug: book.id)
            case let .pdf(book): return BookFormat.pdf.bookKey(slug: book.id)
        }
        // swiftlint:enable switch_case_alignment
    }

    var sortTitle: String {
        // swiftlint:disable switch_case_alignment
        switch self {
            case let .epub(book): return book.title
            case let .pdf(book): return book.title
        }
        // swiftlint:enable switch_case_alignment
    }
}

enum PendingOverwriteImport: Equatable {
    case epub(StagedEPUBImport)
    case pdf(StagedPDFImport)

    var stagingDirectory: URL {
        // swiftlint:disable switch_case_alignment
        switch self {
            case let .epub(staged): return staged.stagingDirectory
            case let .pdf(staged): return staged.stagingDirectory
        }
        // swiftlint:enable switch_case_alignment
    }

    var format: BookFormat {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .epub: return .epub
            case .pdf: return .pdf
        }
        // swiftlint:enable switch_case_alignment
    }
}

enum EPUBImportPhase: Equatable {
    case idle
    case staging
    case awaitingOverwrite(StagedEPUBImport)
    case awaitingPDFOverwrite(StagedPDFImport)
    case committing
}

@MainActor
@Observable
final class LibraryViewModel {
    var epubBooks: [EPUBBook] = []
    var pdfBooks: [PDFBook] = []
    var filter: LibraryFilter = .all
    var isLoading = false
    var selectedEPUB: EPUBBook?
    var showEPUBInfo = false
    var showDeleteEPUBConfirm: EPUBBook?
    var selectedPDF: PDFBook?
    var showPDFInfo = false
    var showDeletePDFConfirm: PDFBook?
    var isFileImporterPresented = false
    var isOverwriteAlertPresented = false
    var epubImportPhase: EPUBImportPhase = .idle
    var epubLoadFailed = false
    var pdfLoadFailed = false

    private var hasLoaded = false
    private var loadGeneration = 0
    let epubRepository: any EPUBBookRepository
    let pdfRepository: any PDFBookRepository
    let epubProgressStore: EPUBProgressStore
    private let notificationCenter: NotificationCenter
    @ObservationIgnored private var libraryChangeObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) var pendingStagingInfo: (url: URL, format: BookFormat)?
    let toast: ToastCenter
    private let logger = Logger(
        subsystem: "com.tungxuan.abook.library",
        category: "library"
    )

    init(
        epubRepository: (any EPUBBookRepository)? = nil,
        pdfRepository: (any PDFBookRepository)? = nil,
        epubProgressStore: EPUBProgressStore? = nil,
        toastCenter: ToastCenter? = nil,
        notificationCenter: NotificationCenter = .default
    ) {
        self.epubRepository = epubRepository ?? FileEPUBRepository()
        self.pdfRepository = pdfRepository ?? FilePDFRepository()
        self.epubProgressStore = epubProgressStore ?? .shared
        toast = toastCenter ?? ToastCenter()
        self.notificationCenter = notificationCenter
        libraryChangeObserver = notificationCenter.addObserver(
            forName: .abookLibraryDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, notification.object as AnyObject? !== self else { return }
                self.invalidate()
                Task { await self.load(force: true) }
            }
        }
    }

    deinit {
        if let observer = libraryChangeObserver {
            notificationCenter.removeObserver(observer)
        }
        if let pending = pendingStagingInfo {
            if FileManager.default.fileExists(atPath: pending.url.path) {
                try? FileManager.default.removeItem(at: pending.url)
            }
            if pending.format == .epub {
                EPUBStagingRegistry.unregister(pending.url)
            } else {
                PDFTempRegistry.unregister(pending.url)
            }
        }
    }

    var isImportBusy: Bool {
        epubImportPhase != .idle
    }

    var isBlockingEPUBOverlay: Bool {
        epubImportPhase == .staging || epubImportPhase == .committing
    }

    var pendingOverwrite: StagedEPUBImport? {
        if case let .awaitingOverwrite(staged) = epubImportPhase {
            return staged
        }
        return nil
    }

    var pendingBookOverwrite: PendingOverwriteImport? {
        // swiftlint:disable switch_case_alignment
        switch epubImportPhase {
            case let .awaitingOverwrite(staged):
                return .epub(staged)
            case let .awaitingPDFOverwrite(staged):
                return .pdf(staged)
            default:
                return nil
        }
        // swiftlint:enable switch_case_alignment
    }

    var hasActiveModal: Bool {
        showEPUBInfo
            || showPDFInfo
            || showDeleteEPUBConfirm != nil
            || showDeletePDFConfirm != nil
            || isFileImporterPresented
    }

    var showFormatFilter: Bool {
        !epubBooks.isEmpty && !pdfBooks.isEmpty
    }

    var hasAnyBook: Bool {
        !epubBooks.isEmpty || !pdfBooks.isEmpty
    }

    var effectiveFilter: LibraryFilter {
        showFormatFilter ? filter : .all
    }

    var isCurrentFilterLoadFailed: Bool {
        // swiftlint:disable switch_case_alignment
        switch effectiveFilter {
            case .all:
                return epubLoadFailed && pdfLoadFailed
            case .epubs:
                return epubLoadFailed
            case .pdfs:
                return pdfLoadFailed
        }
        // swiftlint:enable switch_case_alignment
    }

    var filteredItems: [LibraryItem] {
        // swiftlint:disable switch_case_alignment
        switch effectiveFilter {
            case .all:
                let merged = epubBooks.map(LibraryItem.epub) + pdfBooks.map(LibraryItem.pdf)
                return merged.sorted {
                    $0.sortTitle.localizedCaseInsensitiveCompare($1.sortTitle) == .orderedAscending
                }
            case .epubs:
                return epubBooks.map(LibraryItem.epub)
            case .pdfs:
                return pdfBooks.map(LibraryItem.pdf)
        }
        // swiftlint:enable switch_case_alignment
    }

    var externalOpenBusyMessage: String {
        if isImportBusy {
            return String(
                localized: "library.import.busy",
                defaultValue: "Đang xử lý nhập sách, vui lòng hoàn tất trước"
            )
        }
        return String(
            localized: "library.import.closeModalFirst",
            defaultValue: "Vui lòng đóng hộp thoại hiện tại rồi thử mở lại tệp sách"
        )
    }

    func coverURL(for epub: EPUBBook) -> URL? {
        epubRepository.coverURL(for: epub)
    }

    func coverURL(for pdf: PDFBook) -> URL? {
        pdfRepository.coverURL(for: pdf)
    }

    func invalidate() {
        hasLoaded = false
        loadGeneration += 1
    }

    func load(force: Bool = false) async {
        guard force || !hasLoaded else { return }
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        defer {
            if generation == loadGeneration {
                isLoading = false
            }
        }
        let epubRepo = epubRepository
        let pdfRepo = pdfRepository
        async let epubOutcome: Result<[EPUBBook], Error> = {
            do { return try await .success(epubRepo.listBooksInBackground()) } catch { return .failure(error) }
        }()
        async let pdfOutcome: Result<[PDFBook], Error> = {
            do { return try await .success(pdfRepo.listBooksInBackground()) } catch { return .failure(error) }
        }()
        let (epubResult, pdfResult) = await(epubOutcome, pdfOutcome)
        guard !Task.isCancelled, generation == loadGeneration else { return }

        var epubSucceeded = false
        var pdfSucceeded = false
        // swiftlint:disable switch_case_alignment
        switch epubResult {
            case let .success(loaded):
                epubBooks = loaded
                epubLoadFailed = false
                epubSucceeded = true
            case .failure:
                epubBooks = []
                epubLoadFailed = true
                toast.show(
                    String(localized: "library.loadError.epub", defaultValue: "Không thể tải sách EPUB"),
                    type: .error
                )
        }
        switch pdfResult {
            case let .success(loaded):
                pdfBooks = loaded
                pdfLoadFailed = false
                pdfSucceeded = true
            case .failure:
                pdfBooks = []
                pdfLoadFailed = true
                toast.show(
                    String(localized: "library.loadError.pdf", defaultValue: "Không thể tải sách PDF"),
                    type: .error
                )
        }
        // swiftlint:enable switch_case_alignment
        if !showFormatFilter {
            filter = .all
        }
        hasLoaded = epubSucceeded && pdfSucceeded
    }
}

extension LibraryViewModel {
    func presentEPUBImporter() {
        guard !isImportBusy else { return }
        isFileImporterPresented = true
    }

    func openEPUBInfo(_ epub: EPUBBook) {
        guard !isImportBusy else { return }
        selectedEPUB = epub
        showEPUBInfo = true
    }

    func openPDFInfo(_ pdf: PDFBook) {
        guard !isImportBusy else { return }
        selectedPDF = pdf
        showPDFInfo = true
    }

    func confirmDeleteEPUB(_ epub: EPUBBook) {
        guard !isImportBusy else { return }
        showDeleteEPUBConfirm = epub
    }

    func confirmDeletePDF(_ pdf: PDFBook) {
        guard !isImportBusy else { return }
        showDeletePDFConfirm = pdf
    }

    func deleteEPUBConfirmed() {
        guard let epub = showDeleteEPUBConfirm else { return }
        do {
            try epubRepository.deleteBook(slug: epub.id, expectedImportId: epub.importId)
            epubProgressStore.removePosition(bookId: epub.id, expectedImportId: epub.importId)
            epubProgressStore.clearActiveSessionIfMatching(format: .epub, bookId: epub.id)
            epubBooks.removeAll { $0.id == epub.id }
            if !showFormatFilter {
                filter = .all
            }
            toast.show(
                String(localized: "library.delete.success", defaultValue: "Đã xóa “\(epub.title)”"),
                type: .success
            )
            showDeleteEPUBConfirm = nil
            invalidate()
            notifyLibraryChanged()
            Task { await load() }
        } catch let error as EPUBError {
            logger.error(
                "Failed to delete EPUB \(epub.id, privacy: .private): \(error.diagnosticCode, privacy: .public)"
            )
            showDeleteEPUBConfirm = nil
            invalidate()
            Task { await load() }
            toast.show(error.userMessage, type: .error)
        } catch {
            logger.error(
                "Failed to delete EPUB \(epub.id, privacy: .private): \(Self.safeErrorCode(error), privacy: .public)"
            )
            showDeleteEPUBConfirm = nil
            invalidate()
            Task { await load() }
            toast.show(
                String(localized: "library.delete.failed", defaultValue: "Không thể xóa sách"),
                type: .error
            )
        }
    }

    func deletePDFConfirmed() {
        guard let pdf = showDeletePDFConfirm else { return }
        do {
            try pdfRepository.deleteBook(slug: pdf.id, expectedImportId: pdf.importId)
            epubProgressStore.removePDFPosition(bookId: pdf.id, expectedImportId: pdf.importId)
            epubProgressStore.clearActiveSessionIfMatching(format: .pdf, bookId: pdf.id)
            pdfBooks.removeAll { $0.id == pdf.id }
            if !showFormatFilter {
                filter = .all
            }
            toast.show(
                String(localized: "library.delete.success", defaultValue: "Đã xóa “\(pdf.title)”"),
                type: .success
            )
            showDeletePDFConfirm = nil
            invalidate()
            notifyLibraryChanged()
            Task { await load() }
        } catch let error as PDFError {
            logger.error(
                "Failed to delete PDF \(pdf.id, privacy: .private): \(error.diagnosticCode, privacy: .public)"
            )
            showDeletePDFConfirm = nil
            invalidate()
            Task { await load() }
            toast.show(error.userMessage, type: .error)
        } catch {
            logger.error(
                "Failed to delete PDF \(pdf.id, privacy: .private): \(Self.safeErrorCode(error), privacy: .public)"
            )
            showDeletePDFConfirm = nil
            invalidate()
            Task { await load() }
            toast.show(
                String(localized: "library.delete.failed", defaultValue: "Không thể xóa sách"),
                type: .error
            )
        }
    }

    func notifyLibraryChanged() {
        notificationCenter.post(name: .abookLibraryDidChange, object: self)
    }
}

extension LibraryViewModel {
    static func safeErrorCode(_ error: Error) -> String {
        if let epubError = error as? EPUBError {
            return epubError.diagnosticCode
        }
        if let pdfError = error as? PDFError {
            return pdfError.diagnosticCode
        }
        let nsError = error as NSError
        return "\(nsError.domain):\(nsError.code)"
    }
}
