import Foundation
import Observation
import OSLog

extension Notification.Name {
    static let abookLibraryDidChange = Notification.Name("com.tungxuan.abook.libraryDidChange")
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
    var epubBooks: [EPUBBook] = []
    var isLoading = false
    var selectedEPUB: EPUBBook?
    var showEPUBInfo = false
    var showDeleteEPUBConfirm: EPUBBook?
    var isFileImporterPresented = false
    var isOverwriteAlertPresented = false
    var epubImportPhase: EPUBImportPhase = .idle
    var epubLoadFailed = false

    private var hasLoaded = false
    private var loadGeneration = 0
    private let epubRepository: any EPUBBookRepository
    private let epubProgressStore: EPUBProgressStore
    private let notificationCenter: NotificationCenter
    @ObservationIgnored private var libraryChangeObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var pendingStagingDirectory: URL?
    let toast: ToastCenter
    private let logger = Logger(
        subsystem: "com.tungxuan.abook.library",
        category: "library"
    )

    init(
        epubRepository: (any EPUBBookRepository)? = nil,
        epubProgressStore: EPUBProgressStore? = nil,
        toastCenter: ToastCenter? = nil,
        notificationCenter: NotificationCenter = .default
    ) {
        self.epubRepository = epubRepository ?? FileEPUBRepository()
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
        if let dir = pendingStagingDirectory {
            if FileManager.default.fileExists(atPath: dir.path) {
                try? FileManager.default.removeItem(at: dir)
            }
            EPUBStagingRegistry.unregister(dir)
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

    var hasActiveModal: Bool {
        showEPUBInfo
            || showDeleteEPUBConfirm != nil
            || isFileImporterPresented
    }

    var externalOpenBusyMessage: String {
        if isImportBusy {
            return String(
                localized: "library.import.busy",
                defaultValue: "Đang xử lý nhập sách EPUB, vui lòng hoàn tất trước"
            )
        }
        return String(
            localized: "library.import.closeModalFirst",
            defaultValue: "Vui lòng đóng hộp thoại hiện tại rồi thử mở lại tệp EPUB"
        )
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
        let repo = epubRepository
        let outcome: Result<[EPUBBook], Error> = await {
            do { return try await .success(repo.listBooksInBackground()) } catch { return .failure(error) }
        }()
        guard !Task.isCancelled, generation == loadGeneration else { return }

        // swiftlint:disable switch_case_alignment
        switch outcome {
            case let .success(loaded):
                epubBooks = loaded
                hasLoaded = true
                epubLoadFailed = false
            case .failure:
                epubBooks = []
                hasLoaded = false
                epubLoadFailed = true
                toast.show(
                    String(localized: "library.loadError.epub", defaultValue: "Không thể tải sách EPUB"),
                    type: .error
                )
        }
        // swiftlint:enable switch_case_alignment
    }

    func presentEPUBImporter() {
        guard !isImportBusy else { return }
        isFileImporterPresented = true
    }

    func openEPUBInfo(_ epub: EPUBBook) {
        guard !isImportBusy else { return }
        selectedEPUB = epub
        showEPUBInfo = true
    }

    func confirmDeleteEPUB(_ epub: EPUBBook) {
        guard !isImportBusy else { return }
        showDeleteEPUBConfirm = epub
    }

    func deleteEPUBConfirmed() {
        guard let epub = showDeleteEPUBConfirm else { return }
        do {
            try epubRepository.deleteBook(slug: epub.id, expectedImportId: epub.importId)
            epubProgressStore.removePosition(bookId: epub.id, expectedImportId: epub.importId)
            if epubProgressStore.activeSession()?.bookId == epub.id {
                epubProgressStore.setActiveSession(nil)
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
            notifyLibraryChanged()
            Task { await load() }
            toast.show(error.userMessage, type: .error)
        } catch {
            logger.error(
                "Failed to delete EPUB \(epub.id, privacy: .private): \(Self.safeErrorCode(error), privacy: .public)"
            )
            showDeleteEPUBConfirm = nil
            invalidate()
            notifyLibraryChanged()
            Task { await load() }
            toast.show(
                String(localized: "library.delete.failed", defaultValue: "Không thể xóa sách"),
                type: .error
            )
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
            toast.show(externalOpenBusyMessage, type: .info)
            return
        }
        guard !hasActiveModal else {
            toast.show(externalOpenBusyMessage, type: .info)
            return
        }
        epubImportPhase = .staging

        let repo = epubRepository
        let stageTask = Task.detached(priority: .userInitiated) {
            try repo.stageImport(from: sourceURL)
        }
        do {
            let staged = try await withTaskCancellationHandler {
                try await stageTask.value
            } onCancel: {
                stageTask.cancel()
            }
            if staged.existingDestination != .none {
                pendingStagingDirectory = staged.stagingDirectory
                epubImportPhase = .awaitingOverwrite(staged)
                isOverwriteAlertPresented = true
                return
            }
            epubImportPhase = .committing
            try epubRepository.commitImport(staged)
            epubImportPhase = .idle
            toast.show(
                String(localized: "library.import.success", defaultValue: "Đã nhập sách EPUB"),
                type: .success
            )
            invalidate()
            notifyLibraryChanged()
            await load()
        } catch is CancellationError {
            epubImportPhase = .idle
        } catch let error as EPUBError {
            epubImportPhase = .idle
            toast.show(error.userMessage, type: .error)
            if error == .destinationChanged {
                invalidate()
                await load()
            }
        } catch {
            epubImportPhase = .idle
            toast.show(EPUBError.invalidArchive.userMessage, type: .error)
        }
    }

    func confirmOverwriteEPUB() {
        isOverwriteAlertPresented = false
        guard case let .awaitingOverwrite(staged) = epubImportPhase else { return }
        pendingStagingDirectory = nil
        epubImportPhase = .committing
        do {
            try epubRepository.commitImport(staged)
            if case let .valid(existing) = staged.existingDestination {
                epubProgressStore.removePosition(bookId: staged.book.id, expectedImportId: existing.importId)
            } else {
                epubProgressStore.removePosition(bookId: staged.book.id)
            }
            epubImportPhase = .idle
            toast.show(
                String(localized: "library.import.updated", defaultValue: "Đã cập nhật sách EPUB"),
                type: .success
            )
            invalidate()
            notifyLibraryChanged()
            Task { await load() }
        } catch let error as EPUBError {
            epubImportPhase = .idle
            toast.show(error.userMessage, type: .error)
            if error == .destinationChanged {
                invalidate()
                Task { await load() }
            }
        } catch {
            epubImportPhase = .idle
            toast.show(EPUBError.saveFailed.userMessage, type: .error)
        }
    }

    func cancelOverwriteEPUB() {
        isOverwriteAlertPresented = false
        guard case let .awaitingOverwrite(staged) = epubImportPhase else { return }
        pendingStagingDirectory = nil
        epubImportPhase = .idle
        epubRepository.discardImport(staged)
    }

    private func notifyLibraryChanged() {
        notificationCenter.post(name: .abookLibraryDidChange, object: self)
    }
}
