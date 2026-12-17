import Foundation
import Observation
import OSLog

@MainActor
@Observable
final class LibraryViewModel {
    var books: [Book] = []
    var isLoading = false
    var selected: Book?
    var showInfo = false
    var showDeleteConfirm: Book?
    var loadFailed = false

    private var hasLoaded = false
    private var loadGeneration = 0
    private let repository: BookRepository
    private let settingsStore: SettingsStore
    private let chapterCache: ProcessedChapterCaching?
    let toast: ToastCenter
    private let logger = Logger(
        subsystem: "com.tungxuan.novels.library",
        category: "library"
    )

    init(
        repository: BookRepository? = nil,
        toastCenter: ToastCenter? = nil,
        settingsStore: SettingsStore? = nil,
        chapterCache: ProcessedChapterCaching? = nil
    ) {
        self.repository = repository ?? FileBookRepository(root: AppPaths.booksRoot(), fileManager: .default)
        toast = toastCenter ?? ToastCenter()
        self.settingsStore = settingsStore ?? SettingsStore.shared
        self.chapterCache = chapterCache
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
        let repo = repository
        let outcome: Result<[Book], Error> = await {
            do { return try await .success(repo.listBooksInBackground()) } catch { return .failure(error) }
        }()
        guard !Task.isCancelled, generation == loadGeneration else { return }

        // swiftlint:disable switch_case_alignment
        switch outcome {
            case let .success(loaded):
                books = loaded.sorted {
                    $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                hasLoaded = true
                loadFailed = false
            case .failure:
                books = []
                hasLoaded = false
                loadFailed = true
                toast.show("Không thể tải thư viện", type: .error)
        }
        // swiftlint:enable switch_case_alignment
    }

    func openInfo(_ book: Book) {
        selected = book
        showInfo = true
    }

    func confirmDelete(_ book: Book) {
        showDeleteConfirm = book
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
}
