import Foundation
import Observation
import OSLog

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all
    case novels
    case epubs

    var id: String {
        rawValue
    }

    var title: String {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .all: return "Tất cả"
            case .novels: return "Truyện"
            case .epubs: return "Sách EPUB"
        }
        // swiftlint:enable switch_case_alignment
    }
}

enum LibraryItem: Identifiable, Equatable {
    case novel(Book)
    case epub(EPUBBook)

    var id: String {
        // swiftlint:disable switch_case_alignment
        switch self {
            case let .novel(book): return "novel:\(book.id)"
            case let .epub(epub): return "epub:\(epub.id)"
        }
        // swiftlint:enable switch_case_alignment
    }

    var sortTitle: String {
        // swiftlint:disable switch_case_alignment
        switch self {
            case let .novel(book): return book.name
            case let .epub(epub): return epub.title
        }
        // swiftlint:enable switch_case_alignment
    }
}

enum EPUBImportPhase: Equatable {
    case idle
    case staging
    case awaitingOverwrite(StagedEPUBImport)
    case committing
}

@MainActor
@Observable
final class LibraryViewModel {
    var books: [Book] = []
    var epubBooks: [EPUBBook] = []
    var filter: LibraryFilter = .all
    var isLoading = false
    var selected: Book?
    var showInfo = false
    var showDeleteConfirm: Book?
    var selectedEPUB: EPUBBook?
    var showEPUBInfo = false
    var showDeleteEPUBConfirm: EPUBBook?
    var isFileImporterPresented = false
    var isOverwriteAlertPresented = false
    var epubImportPhase: EPUBImportPhase = .idle
    var zipLoadFailed = false
    var epubLoadFailed = false

    private var hasLoaded = false
    private var loadGeneration = 0
    private var pendingImportRequestId: UUID?
    private let repository: BookRepository
    private let epubRepository: any EPUBBookRepository
    private let epubProgressStore: EPUBProgressStore
    private let settingsStore: SettingsStore
    private let chapterCache: ProcessedChapterCaching?
    let toast: ToastCenter
    private let logger = Logger(
        subsystem: "com.tungxuan.novels.library",
        category: "library"
    )

    init(
        repository: BookRepository? = nil,
        epubRepository: (any EPUBBookRepository)? = nil,
        epubProgressStore: EPUBProgressStore? = nil,
        toastCenter: ToastCenter? = nil,
        settingsStore: SettingsStore? = nil,
        chapterCache: ProcessedChapterCaching? = nil
    ) {
        self.repository = repository ?? FileBookRepository(root: AppPaths.booksRoot(), fileManager: .default)
        self.epubRepository = epubRepository ?? FileEPUBRepository()
        self.epubProgressStore = epubProgressStore ?? .shared
        toast = toastCenter ?? ToastCenter()
        self.settingsStore = settingsStore ?? SettingsStore.shared
        self.chapterCache = chapterCache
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

    var hasActiveModal: Bool {
        showInfo
            || showEPUBInfo
            || showDeleteConfirm != nil
            || showDeleteEPUBConfirm != nil
            || isFileImporterPresented
    }

    var externalOpenBusyMessage: String {
        if isImportBusy {
            return "Đang xử lý nhập sách EPUB, vui lòng hoàn tất trước"
        }
        return "Vui lòng đóng hộp thoại hiện tại rồi thử mở lại tệp EPUB"
    }

    var hasAnyBook: Bool {
        !books.isEmpty || !epubBooks.isEmpty
    }

    var isCurrentFilterLoadFailed: Bool {
        // swiftlint:disable switch_case_alignment
        switch filter {
            case .all:
                return zipLoadFailed && epubLoadFailed
            case .novels:
                return zipLoadFailed
            case .epubs:
                return epubLoadFailed
        }
        // swiftlint:enable switch_case_alignment
    }

    var filteredItems: [LibraryItem] {
        // swiftlint:disable switch_case_alignment
        switch filter {
            case .all:
                let merged = books.map(LibraryItem.novel) + epubBooks.map(LibraryItem.epub)
                return merged.sorted {
                    $0.sortTitle.localizedCaseInsensitiveCompare($1.sortTitle) == .orderedAscending
                }
            case .novels:
                return books.map(LibraryItem.novel)
            case .epubs:
                return epubBooks.map(LibraryItem.epub)
        }
        // swiftlint:enable switch_case_alignment
    }

    func coverURL(for epub: EPUBBook) -> URL? {
        epubRepository.coverURL(for: epub)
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
        let zipRepo = repository
        let epubRepo = epubRepository
        async let zipResult: Result<[Book], Error> = {
            do { return try await .success(zipRepo.listBooksInBackground()) } catch { return .failure(error) }
        }()
        async let epubResult: Result<[EPUBBook], Error> = {
            do { return try await .success(epubRepo.listBooksInBackground()) } catch { return .failure(error) }
        }()
        let (zipOutcome, epubOutcome) = await(zipResult, epubResult)
        guard !Task.isCancelled, generation == loadGeneration else { return }

        var zipSucceeded = false
        var epubSucceeded = false
        // swiftlint:disable switch_case_alignment
        switch zipOutcome {
            case let .success(loaded):
                books = loaded
                zipSucceeded = true
                zipLoadFailed = false
            case .failure:
                books = []
                zipLoadFailed = true
                toast.show("Không thể tải thư viện", type: .error)
        }
        switch epubOutcome {
            case let .success(loaded):
                epubBooks = loaded
                epubSucceeded = true
                epubLoadFailed = false
            case .failure:
                epubBooks = []
                epubLoadFailed = true
                toast.show("Không thể tải sách EPUB", type: .error)
        }
        // swiftlint:enable switch_case_alignment
        hasLoaded = zipSucceeded && epubSucceeded
    }

    func presentEPUBImporter() {
        guard !isImportBusy else { return }
        isFileImporterPresented = true
    }

    func openInfo(_ book: Book) {
        guard !isImportBusy else { return }
        selected = book
        showInfo = true
    }

    func openEPUBInfo(_ epub: EPUBBook) {
        guard !isImportBusy else { return }
        selectedEPUB = epub
        showEPUBInfo = true
    }

    func confirmDelete(_ book: Book) {
        guard !isImportBusy else { return }
        showDeleteConfirm = book
    }

    func confirmDeleteEPUB(_ epub: EPUBBook) {
        guard !isImportBusy else { return }
        showDeleteEPUBConfirm = epub
    }

    func deleteConfirmed() {
        guard let book = showDeleteConfirm else { return }
        do {
            try repository.deleteBook(slug: book.id)
            if settingsStore.session?.bookId == book.id {
                settingsStore.session = nil
                settingsStore.save()
            }
            logDelete(bookId: book.id, result: "success")
            toast.show("Đã xóa “\(book.name)”", type: .success)
            showDeleteConfirm = nil
            clearProcessedCache(bookId: book.id)
            invalidate()
            Task { await load() }
        } catch {
            logger.error(
                "Không thể xóa sách \(book.id, privacy: .private): \(String(describing: error), privacy: .private)"
            )
            logDelete(bookId: book.id, result: "error: \(String(describing: error))")
            showDeleteConfirm = nil
            invalidate()
            Task { await load() }
            toast.show("Không thể xóa sách", type: .error)
        }
    }

    func deleteEPUBConfirmed() {
        guard let epub = showDeleteEPUBConfirm else { return }
        do {
            try epubRepository.deleteBook(slug: epub.id)
            epubProgressStore.removePosition(bookId: epub.id)
            if epubProgressStore.activeSession()?.bookId == epub.id {
                epubProgressStore.setActiveSession(nil)
            }
            logDelete(bookId: "epub:\(epub.id)", result: "success")
            toast.show("Đã xóa “\(epub.title)”", type: .success)
            showDeleteEPUBConfirm = nil
            invalidate()
            Task { await load() }
        } catch {
            logger.error(
                "Không thể xóa EPUB \(epub.id, privacy: .private): \(Self.safeErrorCode(error), privacy: .public)"
            )
            logDelete(bookId: "epub:\(epub.id)", result: "error: \(Self.safeErrorCode(error))")
            showDeleteEPUBConfirm = nil
            invalidate()
            Task { await load() }
            toast.show("Không thể xóa sách", type: .error)
        }
    }

    static func safeErrorCode(_ error: Error) -> String {
        if let epubError = error as? EPUBError {
            return epubError.diagnosticCode
        }
        let nsError = error as NSError
        return "\(nsError.domain):\(nsError.code)"
    }
}

// MARK: - EPUB Import Transaction

extension LibraryViewModel {
    func importEPUB(from sourceURL: URL) async {
        guard !isImportBusy else {
            toast.show("Đang xử lý nhập sách EPUB, vui lòng hoàn tất trước", type: .info)
            return
        }
        guard !hasActiveModal else {
            toast.show("Vui lòng đóng hộp thoại hiện tại rồi thử mở lại tệp EPUB", type: .info)
            return
        }
        epubImportPhase = .staging
        let requestId = UUID()
        await logEPUBEvent(requestId: requestId, bookId: nil, event: "epub.import.start", detail: "local")

        let epubRepo = epubRepository
        let stageTask = Task.detached(priority: .userInitiated) {
            try epubRepo.stageImport(from: sourceURL)
        }
        do {
            let staged = try await withTaskCancellationHandler {
                try await stageTask.value
            } onCancel: {
                stageTask.cancel()
            }
            if staged.existingDestination != .none {
                pendingImportRequestId = requestId
                epubImportPhase = .awaitingOverwrite(staged)
                isOverwriteAlertPresented = true
                return
            }
            epubImportPhase = .committing
            try epubRepository.commitImport(staged)
            epubImportPhase = .idle
            await logEPUBEvent(
                requestId: requestId,
                bookId: staged.book.id,
                event: "epub.import.success",
                detail: "chapters=\(staged.book.chapterCount)"
            )
            toast.show("Đã nhập sách EPUB", type: .success)
            invalidate()
            await load()
        } catch is CancellationError {
            epubImportPhase = .idle
        } catch let error as EPUBError {
            epubImportPhase = .idle
            await logEPUBEvent(
                requestId: requestId,
                bookId: nil,
                event: "epub.import.fail",
                detail: "code=\(error.diagnosticCode)"
            )
            toast.show(error.userMessage, type: .error)
        } catch {
            epubImportPhase = .idle
            await logEPUBEvent(
                requestId: requestId,
                bookId: nil,
                event: "epub.import.fail",
                detail: "code=unexpected"
            )
            toast.show(EPUBError.invalidArchive.userMessage, type: .error)
        }
    }

    func confirmOverwriteEPUB() {
        isOverwriteAlertPresented = false
        guard case let .awaitingOverwrite(staged) = epubImportPhase else { return }
        let requestId = pendingImportRequestId ?? UUID()
        pendingImportRequestId = nil
        epubImportPhase = .committing
        do {
            try epubRepository.commitImport(staged)
            epubProgressStore.removePosition(bookId: staged.book.id)
            epubImportPhase = .idle
            Task {
                await logEPUBEvent(
                    requestId: requestId,
                    bookId: staged.book.id,
                    event: "epub.import.success",
                    detail: "overwrite chapters=\(staged.book.chapterCount)"
                )
            }
            toast.show("Đã cập nhật sách EPUB", type: .success)
            invalidate()
            Task { await load() }
        } catch let error as EPUBError {
            epubImportPhase = .idle
            Task {
                await logEPUBEvent(
                    requestId: requestId,
                    bookId: staged.book.id,
                    event: "epub.import.fail",
                    detail: "overwrite code=\(error.diagnosticCode)"
                )
            }
            toast.show(error.userMessage, type: .error)
        } catch {
            epubImportPhase = .idle
            Task {
                await logEPUBEvent(
                    requestId: requestId,
                    bookId: staged.book.id,
                    event: "epub.import.fail",
                    detail: "overwrite code=\(Self.safeErrorCode(error))"
                )
            }
            toast.show(EPUBError.saveFailed.userMessage, type: .error)
        }
    }

    func cancelOverwriteEPUB() {
        isOverwriteAlertPresented = false
        guard case let .awaitingOverwrite(staged) = epubImportPhase else { return }
        let requestId = pendingImportRequestId ?? UUID()
        pendingImportRequestId = nil
        epubImportPhase = .idle
        epubRepository.discardImport(staged)
        Task {
            await logEPUBEvent(
                requestId: requestId,
                bookId: staged.book.id,
                event: "epub.import.cancel",
                detail: "overwrite"
            )
        }
    }

    private func clearProcessedCache(bookId: String) {
        let cache = chapterCache ?? (try? SQLiteProcessedChapterCache())
        guard let cache else { return }
        do {
            try cache.clear(bookId: bookId)
        } catch {
            logger.error(
                "Không thể xóa cache \(bookId, privacy: .private): \(String(describing: error), privacy: .private)"
            )
        }
    }

    private func logDelete(bookId: String, result: String) {
        Task { [bookId, result] in
            await DiagnosticsLog.shared.append(LogEntry(
                sessionId: DiagnosticsLog.sessionId,
                kind: .event,
                bookId: bookId,
                event: "library.delete",
                detail: result
            ))
        }
    }

    private func logEPUBEvent(requestId: UUID, bookId: String?, event: String, detail: String) async {
        await DiagnosticsLog.shared.append(LogEntry(
            requestId: requestId,
            sessionId: DiagnosticsLog.sessionId,
            kind: .event,
            bookId: bookId ?? "epub",
            mode: "epub",
            event: event,
            detail: detail
        ))
    }
}
