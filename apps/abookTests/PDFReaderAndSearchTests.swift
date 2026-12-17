@testable import abook
import Foundation
import PDFKit
import XCTest

@MainActor
final class PDFReaderAndSearchTests: XCTestCase {
    private var tempDir: URL!
    private var epubsRoot: URL!
    private var pdfsRoot: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-reader-\(UUID().uuidString)")
        epubsRoot = tempDir.appendingPathComponent("epubs", isDirectory: true)
        pdfsRoot = tempDir.appendingPathComponent("pdfs", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuiteName = "pdf-reader-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: defaultsSuiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testPageAnchorMathRoundTripsAcrossAllRotationsAndCroppedOrigins() {
        let cropBox = CGRect(x: 36, y: 48, width: 540, height: 700)
        for rotation in [0, 90, 180, 270] {
            for targetFraction in [0.0, 0.25, 0.5, 0.82, 1.0] {
                let point = PDFPageAnchorMath.destinationPoint(
                    in: cropBox,
                    rotation: rotation,
                    verticalFraction: targetFraction
                )
                let roundTrip = PDFPageAnchorMath.verticalFraction(
                    for: point,
                    in: cropBox,
                    rotation: rotation
                )
                XCTAssertEqual(roundTrip, targetFraction, accuracy: 0.0001, "rotation=\(rotation)")
                // Verify visual left edge is selected (not right edge when zoomed on rotated pages)
                if rotation == 90 {
                    XCTAssertEqual(point.y, cropBox.minY, accuracy: 0.001)
                } else if rotation == 270 {
                    XCTAssertEqual(point.y, cropBox.maxY, accuracy: 0.001)
                } else if rotation == 0 {
                    XCTAssertEqual(point.x, cropBox.minX, accuracy: 0.001)
                } else if rotation == 180 {
                    XCTAssertEqual(point.x, cropBox.maxX, accuracy: 0.001)
                }
            }
        }
    }

    func testPDFViewResizePreservesPreResizePageSpaceAnchor() throws {
        let pdfURL = tempDir.appendingPathComponent("resize.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Resize Test", pages: ["Trang 1", "Trang 2", "Trang 3"])
        let document = try XCTUnwrap(PDFDocument(url: pdfURL))

        let pdfView = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.autoScales = true
        pdfView.document = document

        var emittedDuringResize: [(Int, Double)] = []
        let coordinator = PDFKitViewCoordinator(
            onRestoreCompleted: {},
            onViewportChanged: { page, offset in emittedDuringResize.append((page, offset)) }
        )
        coordinator.pendingRestoreAnchor = (1, 0.45)
        coordinator.attach(to: pdfView)
        coordinator.applyInitialRestoreIfReady()
        XCTAssertTrue(coordinator.didPerformInitialRestore)

        // Resize frame width 400 -> 700: coordinator must preserve pre-resize anchor without clobbering
        emittedDuringResize.removeAll()
        pdfView.frame = CGRect(x: 0, y: 0, width: 700, height: 600)
        coordinator.handleViewSizeChangeIfNeeded()

        let sampled = try XCTUnwrap(coordinator.sampleCurrentAnchor())
        XCTAssertEqual(sampled.pageIndex, 1)
        XCTAssertEqual(sampled.verticalOffset, 0.45, accuracy: 0.01)
        XCTAssertTrue(emittedDuringResize.isEmpty)
    }

    func testSharedMatcherPreservesIcelandicEthWhilePDFSearchNormalizesToUnicodeEth() {
        // Shared EPUB/general matcher must keep Icelandic Eth (Ð/ð) distinct from D
        XCTAssertEqual(
            BookSearchMatcher.matchRanges(in: "ÞAÐ", query: "það", ignoreDiacritics: true).count,
            1
        )
        XCTAssertTrue(
            BookSearchMatcher.matchRanges(in: "ÐET", query: "DET", ignoreDiacritics: true).isEmpty
        )
        // PDF-specific normalization converts PDF ToUnicode Eth U+00D0 to Vietnamese Đ U+0110
        let pdfNormalized = BookSearchService.normalizePDFToUnicodeEth("Từ khóa \u{00D0}ộcNhấtV1")
        XCTAssertEqual(
            BookSearchMatcher.matchRanges(in: pdfNormalized, query: "ĐộcNhấtV1", ignoreDiacritics: false).count,
            1
        )
        XCTAssertEqual(
            BookSearchMatcher.matchRanges(in: pdfNormalized, query: "docnhatv1", ignoreDiacritics: true).count,
            1
        )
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
            XCTAssertTrue(FileManager.default.fileExists(atPath: handle.pinnedURL.path))

            // Overwrite V1 with V2 AND delete on disk while Window A holds the pinned handle
            let stagedV2 = try repo.stageImport(from: v2URL)
            try repo.commitImport(stagedV2)
            try repo.deleteBook(slug: stagedV2.book.id, expectedImportId: stagedV2.book.importId)

            // Diacritic-insensitive search on pinned handle still matches V1 and maps to raw PDFSelection
            let matches = await collectPDFMatches(
                source: .pdf(book: handle.book, handle: handle),
                query: "docnhatv1",
                ignoreDiacritics: true
            )
            XCTAssertEqual(matches.count, 1)
            guard let firstMatch = matches.first,
                  case let .pdf(pageIndex, utf16Start, utf16Length, _) = firstMatch.target
            else {
                return XCTFail("Expected PDF search target")
            }
            XCTAssertEqual(pageIndex, 0)
            let doc = try XCTUnwrap(PDFDocument(url: handle.pinnedURL))
            let page = try XCTUnwrap(doc.page(at: pageIndex))
            let selection = try XCTUnwrap(page.selection(for: NSRange(location: utf16Start, length: utf16Length)))
            let normalizedSelection = BookSearchMatcher.replaceVietnameseD(
                BookSearchService.normalizePDFToUnicodeEth(selection.string ?? "")
            ).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            XCTAssertEqual(normalizedSelection, "docnhatv1")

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

        // Commit page 0 offset 0.35
        vm.handleViewportChanged(pageIndex: 0, verticalOffset: 0.35)
        vm.flushProgress()
        XCTAssertEqual(store.pdfPosition(for: staged.book)?.pageIndex, 0)
        XCTAssertEqual(store.pdfPosition(for: staged.book)?.verticalOffset ?? -1, 0.35, accuracy: 0.001)

        // Jump to search match on page 2 -> peeking must suppress saves even on viewport change & flush
        let match = BookSearchMatch(
            id: "pdf-2-0",
            sectionTitle: "【3/3】 Trang 3",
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

        // Prev/Next and Outline navigation during peek must stay in peek and NOT commit
        vm.goPrevPage()
        XCTAssertTrue(vm.isSearchPeeking)
        XCTAssertEqual(vm.currentPageIndex, 1)
        vm.goNextPage()
        XCTAssertTrue(vm.isSearchPeeking)
        XCTAssertEqual(vm.currentPageIndex, 2)
        vm.navigateFromOutline(pageIndex: 1)
        XCTAssertTrue(vm.isSearchPeeking)
        XCTAssertEqual(vm.currentPageIndex, 1)
        XCTAssertEqual(store.pdfPosition(for: staged.book)?.pageIndex, 0)

        // Return restores origin (page 0, 0.35)
        vm.returnToSearchOrigin()
        XCTAssertFalse(vm.isSearchPeeking)
        XCTAssertEqual(vm.currentPageIndex, 0)
        XCTAssertEqual(vm.currentVerticalOffset, 0.35, accuracy: 0.001)

        // Peek again and tap Stay -> commits page 2
        vm.jumpToSearchMatch(match)
        vm.liveAnchorSampler = { (2, 0.6) }
        vm.confirmStayAtCurrentLocation()
        XCTAssertFalse(vm.isSearchPeeking)
        XCTAssertEqual(store.pdfPosition(for: staged.book)?.pageIndex, 2)
        XCTAssertEqual(store.pdfPosition(for: staged.book)?.verticalOffset ?? -1, 0.6, accuracy: 0.001)
    }

    func testRouterRestoresPDFSessionAndPreservesOutlinePinOnDuplicatePush() async throws {
        let pdfURL = tempDir.appendingPathComponent("route.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Sách Route PDF", pages: ["Trang 1", "Trang 2"])
        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let staged = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(staged)

        let liveStore = EPUBProgressStore(defaults: defaults, repository: epubRepo, pdfRepository: pdfRepo)
        let router = Router(epubRepository: epubRepo, pdfRepository: pdfRepo, epubProgressStore: liveStore)
        router.push(.pdfReading(bookId: staged.book.id))
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertTrue(router.pushPDFOutline(book: staged.book, currentPageIndex: 0))
        XCTAssertFalse(router.pushPDFOutline(book: staged.book, currentPageIndex: 0))
        XCTAssertEqual(router.pinnedPDFBook(importId: staged.book.importId)?.importId, staged.book.importId)

        // Cold relaunch restores .pdfReading
        let relaunchStore = EPUBProgressStore(defaults: defaults, repository: epubRepo, pdfRepository: pdfRepo)
        let relaunchRouter = Router(epubRepository: epubRepo, pdfRepository: pdfRepo, epubProgressStore: relaunchStore)
        relaunchRouter.restoreInitialRoute()
        XCTAssertEqual(relaunchRouter.path, [.pdfReading(bookId: staged.book.id)])
    }

    private func collectPDFMatches(
        source: BookSearchSource,
        query: String,
        ignoreDiacritics: Bool
    ) async -> [BookSearchMatch] {
        var matches: [BookSearchMatch] = []
        let stream = BookSearchService.search(
            source: source,
            query: query,
            ignoreDiacritics: ignoreDiacritics
        )
        for await event in stream {
            if case let .batch(_, _, batch) = event {
                matches.append(contentsOf: batch)
            }
        }
        return matches
    }
}
