@testable import abook
import Foundation
import PDFKit
import XCTest

@MainActor
final class PDFRepositoryTests: XCTestCase {
    private var tempDir: URL!
    private var epubsRoot: URL!
    private var pdfsRoot: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-repo-\(UUID().uuidString)")
        epubsRoot = tempDir.appendingPathComponent("epubs", isDirectory: true)
        pdfsRoot = tempDir.appendingPathComponent("pdfs", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuiteName = "pdf-progress-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: defaultsSuiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testStageCommitOutlineCoverAndDeleteLifecycle() throws {
        let sourceURL = tempDir.appendingPathComponent("guide.pdf")
        try PDFTestBuilder.writePDF(
            to: sourceURL,
            title: "Hướng Dẫn Swift",
            author: "Tác Giả A",
            pages: ["Trang mở đầu giới thiệu.", "Trang hai nội dung chính."],
            outlineTitles: [("Giới thiệu", 0), ("Nội dung chính", 1)],
            includeExternalOutlineLink: true
        )
        let repo = FilePDFRepository(root: pdfsRoot)

        let staged = try repo.stageImport(from: sourceURL)
        XCTAssertEqual(staged.existingDestination, .none)
        XCTAssertEqual(staged.book.pageCount, 2)
        XCTAssertEqual(staged.book.author, "Tác Giả A")
        // External URL outline items are ignored; only local page destinations survive
        XCTAssertEqual(staged.book.outline.map(\.title), ["Giới thiệu", "Nội dung chính"])
        XCTAssertEqual(staged.book.outline.compactMap(\.pageIndex), [0, 1])
        XCTAssertTrue(try repo.listBooks().isEmpty)

        try repo.commitImport(staged)
        let books = try repo.listBooks()
        XCTAssertEqual(books.count, 1)
        XCTAssertEqual(books[0].bookKey, "pdf:\(books[0].id)")
        let coverURL = try XCTUnwrap(repo.coverURL(for: books[0]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: coverURL.path))

        try repo.deleteBook(slug: books[0].id, expectedImportId: books[0].importId)
        XCTAssertTrue(try repo.listBooks().isEmpty)
        XCTAssertNil(try repo.book(slug: books[0].id))
    }

    func testRejectsOversizedCorruptAndPasswordLockedPDFs() throws {
        let repo = FilePDFRepository(root: pdfsRoot, maxSourceBytes: 1024)

        let oversizedURL = tempDir.appendingPathComponent("big.pdf")
        try Data(repeating: 0x25, count: 2048).write(to: oversizedURL)
        XCTAssertThrowsError(try repo.stageImport(from: oversizedURL)) {
            XCTAssertEqual($0 as? PDFError, .fileTooLarge)
        }

        let corruptURL = tempDir.appendingPathComponent("broken.pdf")
        try Data("not a valid pdf".utf8).write(to: corruptURL)
        let normalRepo = FilePDFRepository(root: pdfsRoot)
        XCTAssertThrowsError(try normalRepo.stageImport(from: corruptURL)) {
            XCTAssertEqual($0 as? PDFError, .invalidPDF)
        }

        let lockedURL = tempDir.appendingPathComponent("locked.pdf")
        try PDFTestBuilder.writePDF(to: lockedURL, title: "Locked", pages: ["Secret"], password: "secret")
        XCTAssertThrowsError(try normalRepo.stageImport(from: lockedURL)) {
            XCTAssertEqual($0 as? PDFError, .passwordProtected)
        }
    }

    func testSameSlugEPUBAndPDFCoexistInUnifiedPositionStoreAndDecodeLegacyEPUB() throws {
        let epubURL = tempDir.appendingPathComponent("shared.epub")
        let pdfURL = tempDir.appendingPathComponent("shared.pdf")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "Sách Chung Tên")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Sách Chung Tên", pages: ["Trang 1", "Trang 2"])

        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let stagedEPUB = try epubRepo.stageImport(from: epubURL)
        let stagedPDF = try pdfRepo.stageImport(from: pdfURL)
        try epubRepo.commitImport(stagedEPUB)
        try pdfRepo.commitImport(stagedPDF)
        XCTAssertEqual(stagedEPUB.book.id, stagedPDF.book.id)

        // Seed legacy EPUB position payload (using `spineIndex`, no `format` field)
        let legacyEncoder = JSONEncoder()
        legacyEncoder.dateEncodingStrategy = .iso8601
        let legacyPosition = EPUBReadingPosition(
            bookId: stagedEPUB.book.id,
            importId: stagedEPUB.book.importId,
            spineIndex: 1,
            scrollProgress: 0.42,
            updatedAt: Date()
        )
        let legacyData = try legacyEncoder.encode(["epub:\(stagedEPUB.book.id)": legacyPosition])
        defaults.set(legacyData, forKey: DefaultsKeys.epubPositions)

        let store = EPUBProgressStore(defaults: defaults, repository: epubRepo, pdfRepository: pdfRepo)
        let decodedLegacy = try XCTUnwrap(store.position(for: stagedEPUB.book))
        XCTAssertEqual(decodedLegacy.spineIndex, 1)
        XCTAssertEqual(decodedLegacy.scrollProgress, 0.42, accuracy: 0.001)

        // Saving PDF position must NOT clobber EPUB position in ABOOK_POSITIONS_V1
        store.savePDFPosition(book: stagedPDF.book, pageIndex: 1, verticalOffset: 0.75)
        let epubAfter = try XCTUnwrap(store.position(for: stagedEPUB.book))
        let pdfAfter = try XCTUnwrap(store.pdfPosition(for: stagedPDF.book))
        XCTAssertEqual(epubAfter.spineIndex, 1)
        XCTAssertEqual(pdfAfter.pageIndex, 1)
        XCTAssertEqual(pdfAfter.verticalOffset, 0.75, accuracy: 0.001)
    }

    func testPDFRevisionGuardsRejectStaleOverwriteAndStaleDelete() throws {
        let v1URL = tempDir.appendingPathComponent("r1.pdf")
        let v2URL = tempDir.appendingPathComponent("r2.pdf")
        try PDFTestBuilder.writePDF(to: v1URL, title: "Sách Đua PDF", author: "V1", pages: ["Bản 1"])
        try PDFTestBuilder.writePDF(to: v2URL, title: "Sách Đua PDF", author: "V2", pages: ["Bản 2"])
        let repo = FilePDFRepository(root: pdfsRoot)

        // Two absent stages race -> second must fail with .destinationChanged
        let stageA = try repo.stageImport(from: v1URL)
        let stageB = try repo.stageImport(from: v2URL)
        try repo.commitImport(stageA)
        XCTAssertThrowsError(try repo.commitImport(stageB)) {
            XCTAssertEqual($0 as? PDFError, .destinationChanged)
        }
        XCTAssertEqual(try repo.book(slug: stageA.book.id)?.author, "V1")

        // Overwrite V1 -> V2, then stale delete of V1 must fail without deleting V2
        let stageOverwrite = try repo.stageImport(from: v2URL)
        try repo.commitImport(stageOverwrite)
        XCTAssertThrowsError(try repo.deleteBook(slug: stageA.book.id, expectedImportId: stageA.book.importId)) {
            XCTAssertEqual($0 as? PDFError, .destinationChanged)
        }
        XCTAssertEqual(try repo.book(slug: stageA.book.id)?.author, "V2")
    }

    func testCleanupPreservesActivePinWhileRemovingOrphanPin() throws {
        let pdfURL = tempDir.appendingPathComponent("pin-race.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Sách Ghim", pages: ["Trang 1"])
        let repo = FilePDFRepository(root: pdfsRoot)
        let staged = try repo.stageImport(from: pdfURL)
        try repo.commitImport(staged)

        let pinsDir = pdfsRoot.appendingPathComponent(".pins", isDirectory: true)
        try FileManager.default.createDirectory(at: pinsDir, withIntermediateDirectories: true)
        let orphanPin = pinsDir.appendingPathComponent("orphan.pdf")
        try Data("orphan".utf8).write(to: orphanPin)

        let activeHandle = try repo.openPinnedHandle(slug: staged.book.id)
        repo.cleanupAbandonedTemporaryFiles()

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanPin.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeHandle.pinnedURL.path))
    }

    func testDeletingLastPDFResetsFilterToShowRemainingEPUBs() async throws {
        let epubURL = tempDir.appendingPathComponent("keep.epub")
        let pdfURL = tempDir.appendingPathComponent("remove.pdf")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "EPUB Còn Lại")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "PDF Xóa", pages: ["Trang 1"])

        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        try epubRepo.commitImport(epubRepo.stageImport(from: epubURL))
        let stagedPDF = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(stagedPDF)

        let store = EPUBProgressStore(defaults: defaults, repository: epubRepo, pdfRepository: pdfRepo)
        let vm = LibraryViewModel(epubRepository: epubRepo, pdfRepository: pdfRepo, epubProgressStore: store)
        await vm.load(force: true)
        XCTAssertTrue(vm.showFormatFilter)

        vm.filter = .pdfs
        XCTAssertEqual(vm.filteredItems.count, 1)

        vm.confirmDeletePDF(stagedPDF.book)
        await vm.deletePDFConfirmed()
        await vm.load(force: true)

        XCTAssertFalse(vm.showFormatFilter)
        XCTAssertEqual(vm.filter, .all)
        XCTAssertEqual(vm.filteredItems.count, 1)
    }
}
