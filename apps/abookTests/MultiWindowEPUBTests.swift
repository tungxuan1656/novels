@testable import abook
import Foundation
import XCTest

@MainActor
final class MultiWindowEPUBTests: XCTestCase {
    private var tempDir: URL!
    private var epubsRoot: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mw-epub-\(UUID().uuidString)")
        epubsRoot = tempDir.appendingPathComponent("epubs", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuiteName = "mw-epub-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: defaultsSuiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testTwoWindowsExitingOrExternalOpenDoesNotClearOtherWindowResumeSession() throws {
        let epubA = tempDir.appendingPathComponent("win-a.epub")
        let epubB = tempDir.appendingPathComponent("win-b.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubA, title: "Sách A")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubB, title: "Sách B")
        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let stagedA = try epubRepo.stageImport(from: epubA)
        let stagedB = try epubRepo.stageImport(from: epubB)
        try epubRepo.commitImport(stagedA)
        try epubRepo.commitImport(stagedB)

        let sharedProgress = EPUBProgressStore(defaults: defaults, repository: epubRepo)
        let routerA = Router(epubRepository: epubRepo, epubProgressStore: sharedProgress)
        let routerB = Router(epubRepository: epubRepo, epubProgressStore: sharedProgress)

        routerA.push(.epubReading(bookId: stagedA.book.id))
        routerB.push(.epubReading(bookId: stagedB.book.id))
        XCTAssertEqual(sharedProgress.activeSession()?.bookId, stagedB.book.id)
        XCTAssertEqual(sharedProgress.activeSession()?.onScreen, true)

        // Exiting A must NOT clear B's resumable session
        routerA.popEPUBReading(bookId: stagedA.book.id)
        XCTAssertEqual(sharedProgress.activeSession()?.bookId, stagedB.book.id)
        XCTAssertEqual(sharedProgress.activeSession()?.onScreen, true)

        // External open in Window A (which no longer owns the active reader) must NOT clear B
        XCTAssertTrue(routerA.handleExternalEPUBOpen(isLibraryBusy: false, busyMessage: ""))
        XCTAssertEqual(sharedProgress.activeSession()?.bookId, stagedB.book.id)
        XCTAssertEqual(sharedProgress.activeSession()?.onScreen, true)

        // Same book in two windows: exiting B must NOT clear A's ownership; exiting A clears it
        routerA.push(.epubReading(bookId: stagedB.book.id))
        routerB.popEPUBReading(bookId: stagedB.book.id)
        XCTAssertEqual(sharedProgress.activeSession()?.onScreen, true)
        routerA.popEPUBReading(bookId: stagedB.book.id)
        XCTAssertEqual(sharedProgress.activeSession()?.onScreen, false)
    }

    func testNewWindowRestoreDoesNotStealLiveSessionWhileColdRelaunchRestores() throws {
        let epubURL = tempDir.appendingPathComponent("live-restore.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "Sách Khôi Phục")
        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let staged = try epubRepo.stageImport(from: epubURL)
        try epubRepo.commitImport(staged)

        let liveStore = EPUBProgressStore(defaults: defaults, repository: epubRepo)
        let routerA = Router(epubRepository: epubRepo, epubProgressStore: liveStore)
        routerA.push(.epubReading(bookId: staged.book.id))

        // Creating Window B in the same process must NOT auto-restore or steal Window A's ownership
        let routerB = Router(epubRepository: epubRepo, epubProgressStore: liveStore)
        routerB.restoreInitialRoute()
        XCTAssertTrue(routerB.path.isEmpty)
        XCTAssertEqual(liveStore.activeSession()?.ownerId, routerA.sceneOwnerId)
        XCTAssertEqual(liveStore.activeSession()?.onScreen, true)

        // True process relaunch (fresh store sharing the same defaults) restores Window A's session
        let relaunchedStore = EPUBProgressStore(defaults: defaults, repository: epubRepo)
        let relaunchedRouter = Router(epubRepository: epubRepo, epubProgressStore: relaunchedStore)
        relaunchedRouter.restoreInitialRoute()
        XCTAssertEqual(relaunchedRouter.path, [.epubReading(bookId: staged.book.id)])
    }

    func testDuplicateTOCPushPreservesExistingRevisionPinAcrossOverwrite() async throws {
        let v1URL = tempDir.appendingPathComponent("dup-v1.epub")
        let v2URL = tempDir.appendingPathComponent("dup-v2.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: v1URL, title: "Sách Trùng TOC", author: "V1")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: v2URL, title: "Sách Trùng TOC", author: "V2")
        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let progressStore = EPUBProgressStore(defaults: defaults, repository: epubRepo)
        let stagedV1 = try epubRepo.stageImport(from: v1URL)
        try epubRepo.commitImport(stagedV1)

        let router = Router(epubRepository: epubRepo, epubProgressStore: progressStore)
        router.push(.epubReading(bookId: stagedV1.book.id))
        try await Task.sleep(for: .milliseconds(150))

        // First push succeeds; immediate duplicate push is rejected by throttle
        XCTAssertTrue(router.pushEPUBContents(book: stagedV1.book, currentSpineIndex: 0))
        XCTAssertFalse(router.pushEPUBContents(book: stagedV1.book, currentSpineIndex: 0))

        // Sibling overwrites on disk -> original TOC pin must remain intact for V1
        let stagedV2 = try epubRepo.stageImport(from: v2URL)
        try epubRepo.commitImport(stagedV2)
        let pinned = try XCTUnwrap(router.pinnedEPUBBook(importId: stagedV1.book.importId))
        XCTAssertEqual(pinned.author, "V1")
        XCTAssertEqual(pinned.importId, stagedV1.book.importId)
    }

    func testPinnedSearchAndTOCDoNotMixRevisionsAfterOverwrite() async throws {
        let v1URL = tempDir.appendingPathComponent("rev1.epub")
        let v2URL = tempDir.appendingPathComponent("rev2.epub")
        let v1Ch1 = EPUBTestZIPBuilder.ChapterSpec(
            fileName: "ch1.xhtml",
            title: "Chương Một V1",
            body: "<p>Từ khóa cũ AlphaOnly ở chương một.</p>"
        )
        let v1Ch2 = EPUBTestZIPBuilder.ChapterSpec(
            fileName: "ch2.xhtml",
            title: "Chương Hai V1",
            body: "<p>Nội dung phụ bản một.</p>"
        )
        let v2Ch1 = EPUBTestZIPBuilder.ChapterSpec(
            fileName: "ch2-new.xhtml",
            title: "Chương Mới Nhất V2",
            body: "<p>Từ khóa mới BetaOnly ở đầu.</p>"
        )
        let v2Ch2 = EPUBTestZIPBuilder.ChapterSpec(
            fileName: "ch1-new.xhtml",
            title: "Chương Sau V2",
            body: "<p>Nội dung bản hai.</p>"
        )
        try EPUBTestZIPBuilder.writeCustomEPUB3(to: v1URL, title: "Sách Đổi Chương", chapters: [v1Ch1, v1Ch2])
        try EPUBTestZIPBuilder.writeCustomEPUB3(to: v2URL, title: "Sách Đổi Chương", chapters: [v2Ch1, v2Ch2])
        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let progressStore = EPUBProgressStore(defaults: defaults, repository: epubRepo)
        let stagedV1 = try epubRepo.stageImport(from: v1URL)
        try epubRepo.commitImport(stagedV1)

        // Window A opens V1 reader and pins V1 archive + V1 TOC route
        let readerA = EPUBReaderViewModel(
            bookId: stagedV1.book.id,
            repository: epubRepo,
            progressStore: progressStore
        )
        readerA.loadBookIfNeeded()
        let pinnedBookV1 = try XCTUnwrap(readerA.book)
        let pinnedArchiveV1 = try XCTUnwrap(readerA.archive)
        let routerA = Router(epubRepository: epubRepo, epubProgressStore: progressStore)
        routerA.push(.epubReading(bookId: pinnedBookV1.id))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(routerA.pushEPUBContents(book: pinnedBookV1, currentSpineIndex: 0))

        // Window B overwrites on disk with V2 (different spine filenames & text)
        let stagedV2 = try epubRepo.stageImport(from: v2URL)
        try epubRepo.commitImport(stagedV2)

        // Window A's pinned TOC still resolves V1 metadata, never V2
        let tocBook = try XCTUnwrap(routerA.pinnedEPUBBook(importId: pinnedBookV1.importId))
        XCTAssertEqual(tocBook.importId, pinnedBookV1.importId)
        XCTAssertEqual(tocBook.spine.map(\.href), pinnedBookV1.spine.map(\.href))

        // Window A's pinned search scans V1 text and never mixes V2 text
        let v1Matches = await collectMatches(
            source: .epub(book: pinnedBookV1, archiveURL: pinnedArchiveV1.url, archive: pinnedArchiveV1),
            query: "AlphaOnly"
        )
        XCTAssertEqual(v1Matches.count, 1)

        let leakedV2Matches = await collectMatches(
            source: .epub(book: pinnedBookV1, archiveURL: pinnedArchiveV1.url, archive: pinnedArchiveV1),
            query: "BetaOnly"
        )
        XCTAssertTrue(leakedV2Matches.isEmpty)
    }

    func testSiblingLibraryRefreshesAfterImportAndDeinitCleansPendingStage() async throws {
        let epub1 = tempDir.appendingPathComponent("sync1.epub")
        let epub2 = tempDir.appendingPathComponent("sync2.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epub1, title: "Sách Đồng Bộ", author: "V1")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epub2, title: "Sách Đồng Bộ", author: "V2")

        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let progressStore = EPUBProgressStore(defaults: defaults, repository: epubRepo)
        let center = NotificationCenter()

        let windowA = LibraryViewModel(
            epubRepository: epubRepo,
            epubProgressStore: progressStore,
            notificationCenter: center
        )
        await windowA.load()
        XCTAssertTrue(windowA.epubBooks.isEmpty)

        let windowB = LibraryViewModel(
            epubRepository: epubRepo,
            epubProgressStore: progressStore,
            notificationCenter: center
        )
        await windowB.importEPUB(from: epub1)
        for _ in 0 ..< 20 where windowA.epubBooks.isEmpty {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(windowA.epubBooks.count, 1)

        var stagedPath: URL?
        do {
            let transientScene = LibraryViewModel(
                epubRepository: epubRepo,
                epubProgressStore: progressStore,
                notificationCenter: center
            )
            await transientScene.importEPUB(from: epub2)
            stagedPath = transientScene.pendingOverwrite?.stagingDirectory
            XCTAssertNotNil(stagedPath)
            XCTAssertTrue(try FileManager.default.fileExists(atPath: XCTUnwrap(stagedPath).path))
        }
        XCTAssertFalse(try FileManager.default.fileExists(atPath: XCTUnwrap(stagedPath).path))

        let orphanDir = epubsRoot.appendingPathComponent(".staging-orphan", isDirectory: true)
        try FileManager.default.createDirectory(at: orphanDir, withIntermediateDirectories: true)
        let liveStaged = try epubRepo.stageImport(from: epub2)
        epubRepo.cleanupAbandonedStagingDirectories()
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: liveStaged.stagingDirectory.path))
        epubRepo.discardImport(liveStaged)
    }

    private func collectMatches(source: BookSearchSource, query: String) async -> [BookSearchMatch] {
        var matches: [BookSearchMatch] = []
        let stream = BookSearchService.search(source: source, query: query, ignoreDiacritics: false)
        for await event in stream {
            if case let .batch(_, _, batch) = event {
                matches.append(contentsOf: batch)
            }
        }
        return matches
    }
}
