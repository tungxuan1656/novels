@testable import abook
import Foundation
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

    func deleteBook(slug: String, expectedImportId: UUID? = nil) throws {
        try backing.deleteBook(slug: slug, expectedImportId: expectedImportId)
    }
}

@MainActor
final class LibraryEPUBIntegrationTests: XCTestCase {
    private var tempDir: URL!
    private var epubsRoot: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("lib-epub-\(UUID().uuidString)")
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

    func testEPUBLoadDeleteAndProgressCleanup() async throws {
        let epubURL = tempDir.appendingPathComponent("book.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "Sách Mẫu")

        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let staged = try epubRepo.stageImport(from: epubURL)
        try epubRepo.commitImport(staged)
        let book = staged.book

        let epubProgress = EPUBProgressStore(defaults: defaults)
        epubProgress.savePosition(book: book, spineIndex: 1, scrollProgress: 0.4)
        epubProgress.setActiveSession(EPUBReadingSession(bookId: book.id, onScreen: true))

        let vm = LibraryViewModel(
            epubRepository: epubRepo,
            epubProgressStore: epubProgress
        )
        await vm.load(force: true)
        XCTAssertEqual(vm.epubBooks.map(\.id), [book.id])

        vm.confirmDeleteEPUB(book)
        await vm.deleteEPUBConfirmed()
        XCTAssertNil(try epubRepo.book(slug: book.id))
        XCTAssertNil(epubProgress.position(for: book))
        XCTAssertNil(epubProgress.activeSession())
    }

    func testEPUBLoadFailureRecoversOnRetry() async throws {
        let epubURL = tempDir.appendingPathComponent("retry.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "EPUB Retry")
        let toggleRepo = ToggleableEPUBRepository(root: epubsRoot)
        let staged = try toggleRepo.stageImport(from: epubURL)
        try toggleRepo.commitImport(staged)

        let vm = LibraryViewModel(
            epubRepository: toggleRepo,
            epubProgressStore: EPUBProgressStore(defaults: defaults)
        )
        await vm.load(force: true)
        XCTAssertTrue(vm.epubBooks.isEmpty)
        XCTAssertTrue(vm.epubLoadFailed)

        toggleRepo.shouldFail = false
        await vm.load(force: true)
        XCTAssertFalse(vm.epubLoadFailed)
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
            epubRepository: epubRepo,
            epubProgressStore: EPUBProgressStore(defaults: defaults)
        )

        // Modal open rejects import before staging
        vm.showEPUBInfo = true
        await vm.importEPUB(from: epub1)
        XCTAssertTrue(try epubRepo.listBooks().isEmpty)
        vm.showEPUBInfo = false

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
        vm.cancelOverwriteEPUB()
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

    func testExternalOpenCoordinationColdWarmAndSessionRestore() throws {
        let epubURL = tempDir.appendingPathComponent("new.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "New EPUB")
        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let staged = try epubRepo.stageImport(from: epubURL)
        try epubRepo.commitImport(staged)
        let epubProgress = EPUBProgressStore(defaults: defaults)

        // Cold external open arrives BEFORE restoreInitialRoute
        epubProgress.setActiveSession(EPUBReadingSession(bookId: staged.book.id, onScreen: true))
        let routerA = Router(epubRepository: epubRepo, epubProgressStore: epubProgress)
        XCTAssertTrue(routerA.handleExternalEPUBOpen(isLibraryBusy: false, busyMessage: ""))
        routerA.restoreInitialRoute()
        XCTAssertTrue(routerA.path.isEmpty)
        XCTAssertEqual(epubProgress.activeSession()?.onScreen, false)

        // Busy library rejects external open without popping active routes
        let routerB = Router(epubRepository: epubRepo, epubProgressStore: epubProgress)
        routerB.push(.epubReading(bookId: staged.book.id))
        XCTAssertFalse(routerB.handleExternalEPUBOpen(isLibraryBusy: true, busyMessage: "Busy"))
        XCTAssertEqual(routerB.path, [.epubReading(bookId: staged.book.id)])

        // Warm external open pops reader and clears onScreen
        XCTAssertTrue(routerB.handleExternalEPUBOpen(isLibraryBusy: false, busyMessage: ""))
        XCTAssertTrue(routerB.path.isEmpty)
        XCTAssertEqual(epubProgress.activeSession()?.onScreen, false)

        // Normal relaunch restores active EPUB reading session
        routerB.push(.epubReading(bookId: staged.book.id))
        routerB.pushEPUBContents(book: staged.book, currentSpineIndex: 0)
        XCTAssertEqual(epubProgress.activeSession()?.onScreen, true)

        let relaunchProgress = EPUBProgressStore(defaults: defaults)
        let relaunchRouter = Router(epubRepository: epubRepo, epubProgressStore: relaunchProgress)
        relaunchRouter.restoreInitialRoute()
        XCTAssertEqual(relaunchRouter.path, [.epubReading(bookId: staged.book.id)])
    }

    func testStaleDeleteDoesNotRemoveNewerRevisionOrItsProgress() async throws {
        let epub1 = tempDir.appendingPathComponent("del1.epub")
        let epub2 = tempDir.appendingPathComponent("del2.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epub1, title: "Sách Hai Cửa Sổ", author: "V1")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epub2, title: "Sách Hai Cửa Sổ", author: "V2")

        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let progressStore = EPUBProgressStore(defaults: defaults, repository: epubRepo)
        let stagedV1 = try epubRepo.stageImport(from: epub1)
        try epubRepo.commitImport(stagedV1)

        // Window 1 loads v1 and opens delete confirmation
        let window1 = LibraryViewModel(epubRepository: epubRepo, epubProgressStore: progressStore)
        await window1.load(force: true)
        window1.confirmDeleteEPUB(stagedV1.book)

        // Window 2 overwrites with v2 and saves progress for v2
        let stagedV2 = try epubRepo.stageImport(from: epub2)
        try epubRepo.commitImport(stagedV2)
        progressStore.savePosition(book: stagedV2.book, spineIndex: 1, scrollProgress: 0.55)

        // Stale delete in Window 1 must reject without deleting v2 or its reading position
        await window1.deleteEPUBConfirmed()
        let preservedBook = try XCTUnwrap(try epubRepo.book(slug: stagedV1.book.id))
        XCTAssertEqual(preservedBook.importId, stagedV2.book.importId)
        let preservedProgress = try XCTUnwrap(progressStore.position(for: stagedV2.book))
        XCTAssertEqual(preservedProgress.spineIndex, 1)
        XCTAssertEqual(preservedProgress.scrollProgress, 0.55, accuracy: 0.001)
    }

    func testStaleReaderFlushDoesNotOverwriteNewerRevisionProgress() throws {
        let epub1 = tempDir.appendingPathComponent("read1.epub")
        let epub2 = tempDir.appendingPathComponent("read2.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epub1, title: "Sách Trình Đọc", author: "V1")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epub2, title: "Sách Trình Đọc", author: "V2")

        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let progressStore = EPUBProgressStore(defaults: defaults)
        let stagedV1 = try epubRepo.stageImport(from: epub1)
        try epubRepo.commitImport(stagedV1)

        // Window 1 opens v1 and records an unsaved scroll
        let staleReader = EPUBReaderViewModel(
            bookId: stagedV1.book.id,
            repository: epubRepo,
            progressStore: progressStore
        )
        staleReader.loadBookIfNeeded()
        staleReader.handleBridgeReady(generation: staleReader.loadGeneration, progress: 0.1)
        staleReader.handleBridgeScroll(generation: staleReader.loadGeneration, progress: 0.85)

        // Window 2 overwrites with v2, opens v2, and saves v2's progress
        let stagedV2 = try epubRepo.stageImport(from: epub2)
        try epubRepo.commitImport(stagedV2)
        let currentReader = EPUBReaderViewModel(
            bookId: stagedV2.book.id,
            repository: epubRepo,
            progressStore: progressStore
        )
        currentReader.loadBookIfNeeded()
        currentReader.handleBridgeReady(generation: currentReader.loadGeneration, progress: 0.0)
        currentReader.navigateTo(spineIndex: 1, fragment: nil)
        currentReader.handleBridgeReady(generation: currentReader.loadGeneration, progress: 0.42)

        // Window 1 flushes stale v1 progress on exit -> must NOT overwrite v2's progress
        staleReader.flushProgress()

        let restored = try XCTUnwrap(progressStore.position(for: stagedV2.book))
        XCTAssertEqual(restored.importId, stagedV2.book.importId)
        XCTAssertEqual(restored.spineIndex, 1)
        XCTAssertEqual(restored.scrollProgress, 0.42, accuracy: 0.001)
    }
}
