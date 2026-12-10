import Foundation
@testable import novels
import XCTest

private final class ToggleableEPUBRepository: EPUBBookRepository, @unchecked Sendable {
    var shouldFail = true
    private let backing: FileEPUBRepository

    init(root: URL) {
        backing = FileEPUBRepository(root: root)
    }

    func listBooks() throws -> [EPUBBook] {
        if shouldFail {
            throw EPUBError.invalidArchive
        }
        return try backing.listBooks()
    }

    func book(slug: String) throws -> EPUBBook? {
        try backing.book(slug: slug)
    }

    func archiveURL(slug: String) throws -> URL {
        try backing.archiveURL(slug: slug)
    }

    func coverURL(for book: EPUBBook) -> URL? {
        backing.coverURL(for: book)
    }

    func stageImport(from sourceURL: URL) throws -> StagedEPUBImport {
        try backing.stageImport(from: sourceURL)
    }

    func commitImport(_ staged: StagedEPUBImport) throws {
        try backing.commitImport(staged)
    }

    func discardImport(_ staged: StagedEPUBImport) {
        backing.discardImport(staged)
    }

    func deleteBook(slug: String) throws {
        try backing.deleteBook(slug: slug)
    }
}

private struct EmptyCatalogStub: CatalogFetching {
    func fetchCatalog() async throws -> [ExportedBook] {
        []
    }
}

private actor SuspendedDownloaderStub: Downloader {
    private var continuation: CheckedContinuation<URL, Error>?
    private var startedWaiter: CheckedContinuation<Void, Never>?
    private var hasStarted = false

    func download(from url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            continuation = cont
            hasStarted = true
            startedWaiter?.resume()
            startedWaiter = nil
        }
    }

    func waitUntilStarted() async {
        if hasStarted {
            return
        }
        await withCheckedContinuation { cont in
            startedWaiter = cont
        }
    }

    func finishWithFailure() {
        continuation?.resume(throwing: URLError(.cancelled))
        continuation = nil
    }
}

@MainActor
final class LibraryEPUBIntegrationTests: XCTestCase {
    private var tempDir: URL!
    private var booksRoot: URL!
    private var epubsRoot: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lib-epub-\(UUID().uuidString)")
        booksRoot = tempDir.appendingPathComponent("books", isDirectory: true)
        epubsRoot = tempDir.appendingPathComponent("epubs", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuiteName = "lib-epub-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: defaultsSuiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testSameSlugCoexistenceQuickFilterAndDeleteIsolation() async throws {
        let slug = "truyen-trung-slug"
        try writeZIPNovel(slug: slug, name: "Truyện Trùng Slug")
        let epubURL = tempDir.appendingPathComponent("same.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "Truyện Trùng Slug")

        let zipRepo = FileBookRepository(root: booksRoot)
        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let staged = try epubRepo.stageImport(from: epubURL)
        try epubRepo.commitImport(staged)

        let cache = try SQLiteProcessedChapterCache.inMemory()
        try cache.upsert(ProcessedChapter(
            bookId: slug,
            chapterNumber: 1,
            mode: .rewrite,
            content: "Bản dịch ZIP",
            contentHash: SHA256.hex("Bản dịch ZIP"),
            createdAt: Date(),
            updatedAt: Date()
        ))

        let settings = SettingsStore(userDefaults: defaults)
        settings.session = ReadingSession(bookId: slug, onScreen: true, offset: 50, chapterNumber: 1)
        settings.save()
        let epubProgress = EPUBProgressStore(defaults: defaults)

        let vm = LibraryViewModel(
            repository: zipRepo,
            epubRepository: epubRepo,
            epubProgressStore: epubProgress,
            settingsStore: settings,
            chapterCache: cache
        )
        await vm.load(force: true)

        XCTAssertEqual(vm.books.count, 1)
        XCTAssertEqual(vm.epubBooks.count, 1)
        XCTAssertEqual(vm.filteredItems.count, 2)
        XCTAssertEqual(Set(vm.filteredItems.map(\.id)), ["novel:\(slug)", "epub:\(slug)"])

        vm.filter = .novels
        XCTAssertEqual(vm.filteredItems.map(\.id), ["novel:\(slug)"])
        vm.filter = .epubs
        XCTAssertEqual(vm.filteredItems.map(\.id), ["epub:\(slug)"])

        // Deleting EPUB leaves ZIP novel, AI cache, and ZIP session intact
        vm.confirmDeleteEPUB(staged.book)
        vm.deleteEPUBConfirmed()
        XCTAssertNotNil(try zipRepo.book(slug: slug))
        XCTAssertEqual(
            try cache.get(bookId: slug, chapterNumber: 1, mode: .rewrite)?.content,
            "Bản dịch ZIP"
        )
        XCTAssertEqual(settings.session?.bookId, slug)
        XCTAssertEqual(settings.session?.onScreen, true)
    }

    func testEPUBLoadFailurePreservesZIPNovelsAndRecoversOnRetry() async throws {
        try writeZIPNovel(slug: "zip-ok", name: "ZIP Ok")
        let epubURL = tempDir.appendingPathComponent("retry.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "EPUB Retry")
        let toggleRepo = ToggleableEPUBRepository(root: epubsRoot)
        let staged = try toggleRepo.stageImport(from: epubURL)
        try toggleRepo.commitImport(staged)

        let vm = LibraryViewModel(
            repository: FileBookRepository(root: booksRoot),
            epubRepository: toggleRepo,
            epubProgressStore: EPUBProgressStore(defaults: defaults),
            settingsStore: SettingsStore(userDefaults: defaults)
        )
        await vm.load(force: true)
        XCTAssertEqual(vm.books.map(\.id), ["zip-ok"])
        XCTAssertTrue(vm.epubBooks.isEmpty)
        XCTAssertTrue(vm.epubLoadFailed)
        XCTAssertFalse(vm.zipLoadFailed)
        vm.filter = .epubs
        XCTAssertTrue(vm.isCurrentFilterLoadFailed)

        // Retry after transient failure clears error flag and loads EPUB
        toggleRepo.shouldFail = false
        await vm.load(force: true)
        XCTAssertFalse(vm.epubLoadFailed)
        XCTAssertFalse(vm.isCurrentFilterLoadFailed)
        XCTAssertEqual(vm.epubBooks.map(\.id), ["epub-retry"])
    }

    func testSafeErrorCodeRedactsFilePaths() {
        let pathError = NSError(
            domain: NSCocoaErrorDomain,
            code: 513,
            userInfo: [NSFilePathErrorKey: "/Users/secret/private/book.epub"]
        )
        let logged = LibraryViewModel.safeErrorCode(pathError)
        XCTAssertEqual(logged, "\(NSCocoaErrorDomain):513")
        XCTAssertFalse(logged.contains("/Users/"))
        XCTAssertEqual(LibraryViewModel.safeErrorCode(EPUBError.drmProtected), "drmProtected")
    }

    func testOverwriteTransactionAndBidirectionalModalLock() async throws {
        let epub1 = tempDir.appendingPathComponent("o1.epub")
        let epub2 = tempDir.appendingPathComponent("o2.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epub1, title: "Sách Ghi Đè", author: "A")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epub2, title: "Sách Ghi Đè", author: "B")

        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let vm = LibraryViewModel(
            repository: FileBookRepository(root: booksRoot),
            epubRepository: epubRepo,
            epubProgressStore: EPUBProgressStore(defaults: defaults),
            settingsStore: SettingsStore(userDefaults: defaults)
        )

        // Modal open rejects import before staging
        vm.showInfo = true
        await vm.importEPUB(from: epub1)
        XCTAssertTrue(try epubRepo.listBooks().isEmpty)
        vm.showInfo = false

        // First import succeeds directly
        await vm.importEPUB(from: epub1)
        XCTAssertEqual(vm.epubBooks.count, 1)
        XCTAssertEqual(vm.epubBooks[0].author, "A")

        // Second import pauses at awaitingOverwrite and blocks Library modals
        await vm.importEPUB(from: epub2)
        guard let pending = vm.pendingOverwrite else {
            return XCTFail("Expected awaitingOverwrite")
        }
        vm.openEPUBInfo(vm.epubBooks[0])
        XCTAssertFalse(vm.showEPUBInfo)

        // Dismiss/cancel cleans staging once and preserves old book
        vm.cancelOverwriteEPUB()
        vm.cancelOverwriteEPUB() // idempotent second call
        XCTAssertEqual(vm.epubImportPhase, .idle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pending.stagingDirectory.path))
        XCTAssertEqual(try epubRepo.book(slug: pending.book.id)?.author, "A")

        // Re-import and simulate SwiftUI setting isOverwriteAlertPresented = false before confirm button runs
        await vm.importEPUB(from: epub2)
        XCTAssertTrue(vm.isOverwriteAlertPresented)
        vm.isOverwriteAlertPresented = false
        vm.confirmOverwriteEPUB()
        XCTAssertEqual(try epubRepo.book(slug: pending.book.id)?.author, "B")
    }

    func testExternalOpenCoordinationColdAndWarmWithLateZIPCallbackGuard() throws {
        try writeZIPNovel(slug: "old-zip", name: "Old ZIP")
        let epubURL = tempDir.appendingPathComponent("new.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "New EPUB")
        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let staged = try epubRepo.stageImport(from: epubURL)
        try epubRepo.commitImport(staged)

        let settings = SettingsStore(userDefaults: defaults)
        settings.session = ReadingSession(bookId: "old-zip", onScreen: true, offset: 20, chapterNumber: 1)
        settings.save()
        let epubProgress = EPUBProgressStore(defaults: defaults)

        // Order A: cold external open arrives BEFORE restoreInitialRoute
        let routerA = makeRouter(settings: settings, epubRepo: epubRepo, epubProgress: epubProgress)
        XCTAssertTrue(routerA.handleExternalEPUBOpen(isLibraryBusy: false, busyMessage: ""))
        routerA.restoreInitialRoute()
        XCTAssertTrue(routerA.path.isEmpty)
        XCTAssertEqual(settings.session?.onScreen, false)

        // Order B: restoreInitialRoute pushed ZIP, then external open arrives + late ReaderViewModel.onAppear fires
        settings.session = ReadingSession(bookId: "old-zip", onScreen: true, offset: 20, chapterNumber: 1)
        settings.save()
        let routerB = makeRouter(settings: settings, epubRepo: epubRepo, epubProgress: epubProgress)
        routerB.restoreInitialRoute()
        XCTAssertEqual(routerB.path, [.reading(bookId: "old-zip")])

        XCTAssertTrue(routerB.handleExternalEPUBOpen(isLibraryBusy: false, busyMessage: ""))
        XCTAssertTrue(routerB.path.isEmpty)
        XCTAssertEqual(settings.session?.onScreen, false)

        let zipVM = ReaderViewModel(
            bookId: "old-zip",
            repository: FileBookRepository(root: booksRoot),
            settingsStore: settings
        )
        zipVM.onAppear(isRouteActive: routerB.path.contains(.reading(bookId: "old-zip")))
        let reloadedSettings = SettingsStore(userDefaults: defaults)
        reloadedSettings.load()
        XCTAssertEqual(reloadedSettings.session?.onScreen, false)

        // Opening EPUB then normal relaunch restores EPUB (never stale ZIP)
        routerB.push(.epubReading(bookId: staged.book.id))
        routerB.push(.epubContents(bookId: staged.book.id, currentSpineIndex: 0))
        XCTAssertEqual(epubProgress.activeSession()?.onScreen, true)

        let relaunchRouter = makeRouter(settings: reloadedSettings, epubRepo: epubRepo, epubProgress: epubProgress)
        relaunchRouter.restoreInitialRoute()
        XCTAssertEqual(relaunchRouter.path, [.epubReading(bookId: staged.book.id)])
    }

    func testExternalOpenRefusesToPopLockedZIPImportDuringRealImport() async {
        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let router = makeRouter(
            settings: SettingsStore(userDefaults: defaults),
            epubRepo: epubRepo,
            epubProgress: EPUBProgressStore(defaults: defaults)
        )
        let addID = UUID()
        router.push(.addBook(addID))

        let downloader = SuspendedDownloaderStub()
        let importVM = ImportViewModel(
            catalogService: EmptyCatalogStub(),
            repository: FileBookRepository(root: booksRoot),
            downloader: downloader
        )
        importVM.onBlockingStateChange = { router.isBlockingZIPImport = $0 }
        let sampleExport = ExportedBook(
            id: 1,
            bookId: 1,
            exportUrl: "https://example.com/book.zip",
            fileSize: 1024,
            exportFormat: "zip",
            exportedAt: "2026-01-01T00:00:00Z",
            updatedAt: "2026-01-01T00:00:00Z",
            book: BookMeta(
                id: 1,
                name: "Test",
                slug: "test",
                author: nil,
                chapterCount: 1,
                status: nil,
                synopsis: nil,
                lastUpdated: nil
            )
        )

        let importTask = Task {
            try? await importVM.importBook(sampleExport)
        }
        await downloader.waitUntilStarted()

        // Lock must already be active without waiting for any SwiftUI onChange render pass
        XCTAssertTrue(router.isBlockingZIPImport)
        XCTAssertFalse(router.handleExternalEPUBOpen(isLibraryBusy: false, busyMessage: ""))
        XCTAssertEqual(router.path, [.addBook(addID)])

        await downloader.finishWithFailure()
        await importTask.value
        XCTAssertFalse(router.isBlockingZIPImport)
    }

    private func makeRouter(
        settings: SettingsStore,
        epubRepo: FileEPUBRepository,
        epubProgress: EPUBProgressStore
    ) -> Router {
        Router(
            settingsStore: settings,
            repository: FileBookRepository(root: booksRoot),
            epubRepository: epubRepo,
            epubProgressStore: epubProgress
        )
    }

    private func writeZIPNovel(slug: String, name: String) throws {
        let folder = booksRoot.appendingPathComponent(slug, isDirectory: true)
        let chapters = folder.appendingPathComponent("chapters", isDirectory: true)
        try FileManager.default.createDirectory(at: chapters, withIntermediateDirectories: true)
        let book = Book(id: slug, name: name, author: "Tác Giả ZIP", count: 1, references: ["Chương 1"])
        try JSONEncoder().encode(book).write(to: folder.appendingPathComponent("book.json"))
        try Data("<p>Nội dung ZIP</p>".utf8).write(to: chapters.appendingPathComponent("chapter-1.html"))
    }
}
