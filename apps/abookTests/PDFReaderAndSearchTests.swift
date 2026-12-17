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

    func testPDFViewResizePreservesIntraPageScrollAndExplicitNavigation() async throws {
        let pdfURL = tempDir.appendingPathComponent("resize.pdf")
        try PDFTestBuilder.writePDF(
            to: pdfURL,
            title: "Resize Test",
            pages: ["Trang 1", "Trang 2", "Trang 3"],
            pageSize: CGSize(width: 400, height: 1200)
        )
        let document = try XCTUnwrap(PDFDocument(url: pdfURL))
        let pdfView = makeTestPDFView(document: document, size: CGSize(width: 400, height: 600))

        var emitted: [(Int, Double)] = []
        let coordinator = PDFKitViewCoordinator(
            onRestoreCompleted: {},
            onViewportChanged: { page, offset in emitted.append((page, offset)) }
        )
        coordinator.pendingRestoreAnchor = (1, 0.23)
        coordinator.attach(to: pdfView)
        coordinator.applyInitialRestoreIfReady()
        XCTAssertTrue(coordinator.didPerformInitialRestore)

        // Intra-page scroll (30pt) without page change must be preserved across widening resize
        scrollPDFViewBy(pdfView, deltaY: 30)
        let scrolledLive = try XCTUnwrap(coordinator.sampleLiveViewportAnchor())
        XCTAssertEqual(scrolledLive.pageIndex, 1)
        XCTAssertGreaterThan(scrolledLive.verticalOffset, 0.24)

        emitted.removeAll()
        pdfView.frame = CGRect(x: 0, y: 0, width: 700, height: 600)
        coordinator.handleViewSizeChangeIfNeeded()
        await drainMainQueue()

        let settledAfterWiden = try XCTUnwrap(coordinator.sampleLiveViewportAnchor())
        XCTAssertEqual(settledAfterWiden.pageIndex, 1)
        XCTAssertEqual(settledAfterWiden.verticalOffset, scrolledLive.verticalOffset, accuracy: 0.02)
        XCTAssertTrue(emitted.isEmpty)

        // Explicit navigation command arriving during resize must win over queued resize restore
        pdfView.frame = CGRect(x: 0, y: 0, width: 500, height: 600)
        coordinator.handleViewSizeChangeIfNeeded()
        coordinator.applyCommandIfNeeded(
            PDFNavigationCommand(action: .anchor(pageIndex: 0, verticalOffset: 0)),
            in: pdfView
        )
        await drainMainQueue()

        let settledAfterCommand = try XCTUnwrap(coordinator.sampleLiveViewportAnchor())
        XCTAssertEqual(settledAfterCommand.pageIndex, 0)
        XCTAssertEqual(settledAfterCommand.verticalOffset, 0, accuracy: 0.02)
    }

    func testPDFViewResizeClampDoesNotOverwriteSavedProgressOnExit() async throws {
        let pdfURL = tempDir.appendingPathComponent("resize-clamp.pdf")
        try PDFTestBuilder.writePDF(
            to: pdfURL,
            title: "Clamp Test",
            pages: ["Trang 1", "Trang 2", "Trang 3"],
            pageSize: CGSize(width: 400, height: 900)
        )
        let repo = FilePDFRepository(root: pdfsRoot)
        let staged = try repo.stageImport(from: pdfURL)
        try repo.commitImport(staged)

        let progressStore = EPUBProgressStore(defaults: defaults, pdfRepository: repo)
        progressStore.savePDFPosition(book: staged.book, pageIndex: 2, verticalOffset: 0.35)

        let document = try XCTUnwrap(PDFDocument(url: pdfURL))
        let pdfView = makeTestPDFView(document: document, size: CGSize(width: 400, height: 600))
        let vm = PDFReaderViewModel(bookId: staged.book.id, repository: repo, progressStore: progressStore)
        vm.loadBookIfNeeded()

        let coordinator = PDFKitViewCoordinator(
            onRestoreCompleted: { vm.markRestoreCompleted() },
            onViewportChanged: { page, offset in vm.handleViewportChanged(pageIndex: page, verticalOffset: offset) }
        )
        coordinator.pendingRestoreAnchor = (2, 0.35)
        coordinator.attach(to: pdfView)
        vm.liveAnchorSampler = { coordinator.sampleCurrentAnchor() }
        coordinator.applyInitialRestoreIfReady()

        // Narrowing viewport clamps bottom of last page, and horizontal-only layout/scrollbar shifts
        // must not unlock the vertical anchor or overwrite saved progress on exit.
        pdfView.frame = CGRect(x: 0, y: 0, width: 250, height: 600)
        coordinator.handleViewSizeChangeIfNeeded()
        await drainMainQueue()
        scrollPDFViewBy(pdfView, deltaX: 4, deltaY: 0)
        vm.flushProgress()

        let savedAfterNarrowExit = try XCTUnwrap(progressStore.pdfPosition(for: staged.book))
        XCTAssertEqual(savedAfterNarrowExit.pageIndex, 2)
        XCTAssertEqual(savedAfterNarrowExit.verticalOffset, 0.35, accuracy: 0.01)
    }

    private func makeTestPDFView(document: PDFDocument, size: CGSize) -> PDFView {
        let pdfView = PDFView(frame: CGRect(origin: .zero, size: size))
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.autoScales = true
        pdfView.document = document
        return pdfView
    }

    func testSharedMatcherAndPDFSearchPreserveIcelandicEthWhileSupportingVietnameseFallback() {
        // Shared EPUB/general matcher keeps Icelandic Eth (Ð/ð) distinct from D
        XCTAssertEqual(
            BookSearchMatcher.matchRanges(in: "ÞAÐ", query: "það", ignoreDiacritics: true).count,
            1
        )
        XCTAssertTrue(
            BookSearchMatcher.matchRanges(in: "ÐET", query: "DET", ignoreDiacritics: true).isEmpty
        )
        // PDF exact mode preserves native Icelandic Eth matching and never conflates Ð with Đ
        XCTAssertEqual(
            BookSearchService.matchPDFPageRanges(in: "ÞAÐ", query: "það", ignoreDiacritics: false, limit: 10).count,
            1
        )
        XCTAssertTrue(
            BookSearchService.matchPDFPageRanges(in: "ÞAÐ", query: "ÞAĐ", ignoreDiacritics: false, limit: 10).isEmpty
        )
        // PDF diacritic-insensitive fallback finds Vietnamese words where CoreText emitted U+00D0 for Đ
        XCTAssertEqual(
            BookSearchService.matchPDFPageRanges(
                in: "Từ khóa \u{00D0}ộcNhấtV1 và độc lập",
                query: "docnhatv1",
                ignoreDiacritics: true,
                limit: 10
            ).count,
            1
        )
        XCTAssertEqual(
            BookSearchService.matchPDFPageRanges(
                in: "Từ khóa \u{00D0}ộcNhấtV1 và độc lập",
                query: "độc",
                ignoreDiacritics: true,
                limit: 10
            ).count,
            2
        )
        XCTAssertEqual(
            BookSearchService.matchPDFPageRanges(
                in: "\u{00D0}ộcNhấtV1",
                query: "ḋocnhatv1",
                ignoreDiacritics: true,
                limit: 10
            ).count,
            1
        )
    }

    private func drainMainQueue() async {
        for _ in 0 ..< 3 {
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    private func scrollPDFViewBy(_ pdfView: PDFView, deltaX: CGFloat = 0, deltaY: CGFloat) {
        #if os(iOS)
        if let scrollView = findScrollView(in: pdfView) {
            var next = scrollView.contentOffset
            next.x += deltaX
            next.y += deltaY
            scrollView.setContentOffset(next, animated: false)
        }
        #else
        if let scrollView = findScrollView(in: pdfView) {
            var next = scrollView.contentView.bounds.origin
            next.x += deltaX
            next.y += deltaY
            scrollView.contentView.scroll(to: next)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        #endif
    }

    #if os(iOS)
    private func findScrollView(in view: UIView) -> UIScrollView? {
        if let scrollView = view as? UIScrollView {
            return scrollView
        }
        for subview in view.subviews {
            if let found = findScrollView(in: subview) {
                return found
            }
        }
        return nil
    }
    #else
    private func findScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView {
            return scrollView
        }
        for subview in view.subviews {
            if let found = findScrollView(in: subview) {
                return found
            }
        }
        return nil
    }
    #endif
}

extension PDFReaderAndSearchTests {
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
