@testable import abook
import Foundation
import PDFKit
import XCTest

@MainActor
final class PDFReaderAndSearchTests: XCTestCase {
    private var tempDir: URL!
    private var pdfsRoot: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-reader-\(UUID().uuidString)")
        pdfsRoot = tempDir.appendingPathComponent("pdfs", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuiteName = "pdf-reader-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuiteName))
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: defaultsSuiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testPinnedPDFSearchSurvivesOverwriteAndDeleteAndCleansPinOnRelease() async throws {
        let v1URL = tempDir.appendingPathComponent("search-v1.pdf")
        let v2URL = tempDir.appendingPathComponent("search-v2.pdf")
        try PDFTestBuilder.writePDF(
            to: v1URL,
            title: "Tài Liệu Tìm Kiếm",
            pages: ["Trang một chứa từ khóa ĐộcNhấtV1 rõ ràng.", "Trang hai kết thúc."]
        )
        try PDFTestBuilder.writePDF(
            to: v2URL,
            title: "Tài Liệu Tìm Kiếm",
            pages: ["Trang một phiên bản hai BetaOnlyV2."]
        )

        let repo = FilePDFRepository(root: pdfsRoot)
        let stagedV1 = try repo.stageImport(from: v1URL)
        try repo.commitImport(stagedV1)

        var pinnedURLToCheck: URL?
        do {
            let handle = try repo.openPinnedHandle(slug: stagedV1.book.id)
            pinnedURLToCheck = handle.pinnedURL

            let stagedV2 = try repo.stageImport(from: v2URL)
            try repo.commitImport(stagedV2)
            try repo.deleteBook(slug: stagedV2.book.id, expectedImportId: stagedV2.book.importId)

            let matches = await collectPDFMatches(
                source: .pdf(book: handle.book, handle: handle),
                query: "docnhatv1",
                ignoreDiacritics: true
            )
            XCTAssertEqual(matches.count, 1)
            let leakedV2 = await collectPDFMatches(
                source: .pdf(book: handle.book, handle: handle),
                query: "BetaOnlyV2",
                ignoreDiacritics: false
            )
            XCTAssertTrue(leakedV2.isEmpty)
        }
        XCTAssertFalse(try FileManager.default.fileExists(atPath: XCTUnwrap(pinnedURLToCheck).path))
    }

    func testScannedImageOnlyPDFReportsNoExtractableText() async throws {
        let scannedURL = tempDir.appendingPathComponent("scanned.pdf")
        try PDFTestBuilder.writePDF(to: scannedURL, title: "Sách Scan", pages: ["", ""])
        let repo = FilePDFRepository(root: pdfsRoot)
        let staged = try repo.stageImport(from: scannedURL)
        try repo.commitImport(staged)

        let handle = try repo.openPinnedHandle(slug: staged.book.id)
        var extractableFlag = true
        let stream = BookSearchService.search(
            source: .pdf(book: handle.book, handle: handle),
            query: "hello",
            ignoreDiacritics: false
        )
        for await event in stream {
            if case let .completed(_, _, _, hasText) = event {
                extractableFlag = hasText
            }
        }
        XCTAssertFalse(extractableFlag)
    }

    func testPeekSuppressesAllSavesUntilStayCommitsAndReturnRestoresOrigin() throws {
        let pdfURL = tempDir.appendingPathComponent("peek.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Sách Peek", pages: ["Trang 1", "Trang 2", "Trang 3"])
        let repo = FilePDFRepository(root: pdfsRoot)
        let staged = try repo.stageImport(from: pdfURL)
        try repo.commitImport(staged)

        let store = EPUBProgressStore(defaults: defaults, pdfRepository: repo)
        let vm = PDFReaderViewModel(bookId: staged.book.id, repository: repo, progressStore: store)
        vm.loadBookIfNeeded()
        vm.markRestoreCompleted()
        vm.handleViewportChanged(pageIndex: 0, verticalOffset: 0.35)
        vm.flushProgress()
        XCTAssertEqual(store.pdfPosition(for: staged.book)?.pageIndex, 0)

        let match = BookSearchMatch(
            id: "pdf-2-0",
            sectionTitle: "Trang 3",
            snippet: "Trang 3",
            matchUTF16Location: 0,
            matchUTF16Length: 7,
            target: .pdf(pageIndex: 2, utf16Start: 0, utf16Length: 7, witness: "Trang 3")
        )
        vm.jumpToSearchMatch(match)
        XCTAssertTrue(vm.isSearchPeeking)
        vm.handleViewportChanged(pageIndex: 2, verticalOffset: 0.8)
        vm.flushProgress()
        XCTAssertEqual(store.pdfPosition(for: staged.book)?.pageIndex, 0)

        vm.returnToSearchOrigin()
        XCTAssertFalse(vm.isSearchPeeking)
        XCTAssertEqual(vm.currentPageIndex, 0)

        vm.jumpToSearchMatch(match)
        vm.liveAnchorSampler = { (2, 0.6) }
        vm.confirmStayAtCurrentLocation()
        XCTAssertEqual(store.pdfPosition(for: staged.book)?.pageIndex, 2)
    }

    func testSourcePeekAndColdPreviewNeverWriteProgressAndRejectStaleRevision() throws {
        let pdfURL = tempDir.appendingPathComponent("peek.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Peek", pages: ["P1", "P2", "P3"], outlineTitles: [])
        let repo = FilePDFRepository(root: tempDir.appendingPathComponent("pdfs", isDirectory: true))
        let staged = try repo.stageImport(from: pdfURL)
        try repo.commitImport(staged)

        let suiteName = "abook-test-source-peek-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = EPUBProgressStore(defaults: defaults, pdfRepository: repo)

        // 1. In-reader source peek: ZERO writes to progressStore and Stay is refused
        let vm = PDFReaderViewModel(bookId: staged.book.id, repository: repo, progressStore: store)
        vm.loadBookIfNeeded()
        vm.markRestoreCompleted()
        XCTAssertNil(store.pdfPosition(for: staged.book))

        vm.peekSourceUnit(pageIndex: 2, expectedImportId: staged.book.importId)
        XCTAssertTrue(vm.isSourcePeek)
        XCTAssertEqual(vm.currentPageIndex, 2)
        vm.handleViewportChanged(pageIndex: 2, verticalOffset: 0.7)
        vm.confirmStayAtCurrentLocation()
        vm.flushProgress()
        XCTAssertNil(store.pdfPosition(for: staged.book), "Source peek must never persist or promote via Stay")

        vm.returnToSearchOrigin()
        XCTAssertFalse(vm.isSourcePeek)
        XCTAssertEqual(vm.currentPageIndex, 0)
        XCTAssertNil(store.pdfPosition(for: staged.book), "Returning from source peek must not write progress")

        // 2. Cold preview: opens at target page without writing progress, rejects stale importId
        let previewVM = PDFReaderViewModel(
            bookId: staged.book.id,
            repository: repo,
            progressStore: store,
            isPreviewOnly: true,
            previewImportId: staged.book.importId,
            previewPageIndex: 1
        )
        previewVM.loadBookIfNeeded()
        XCTAssertNil(previewVM.errorMessage)
        XCTAssertEqual(previewVM.currentPageIndex, 1)
        previewVM.markRestoreCompleted()
        previewVM.handleViewportChanged(pageIndex: 2, verticalOffset: 0.5)
        previewVM.flushProgress()
        XCTAssertNil(store.pdfPosition(for: staged.book))

        let stalePreview = PDFReaderViewModel(
            bookId: staged.book.id,
            repository: repo,
            progressStore: store,
            isPreviewOnly: true,
            previewImportId: UUID(),
            previewPageIndex: 1
        )
        stalePreview.loadBookIfNeeded()
        XCTAssertNotNil(stalePreview.errorMessage)
        XCTAssertNil(stalePreview.book)
    }

    private func collectPDFMatches(
        source: BookSearchSource,
        query: String,
        ignoreDiacritics: Bool
    ) async -> [BookSearchMatch] {
        var matches: [BookSearchMatch] = []
        for await event in BookSearchService.search(source: source, query: query, ignoreDiacritics: ignoreDiacritics) {
            if case let .batch(_, _, batch) = event {
                matches.append(contentsOf: batch)
            }
        }
        return matches
    }
}
