import CoreGraphics
import Foundation
@testable import novels
import SwiftUI
#if os(iOS)
import UIKit
#endif
import WebKit
import XCTest

@MainActor
final class VerticalChapterPagerTests: XCTestCase {
    private var tempDir: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("vpager-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuiteName = "vpager-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: defaultsSuiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testBoundaryDetectionHandlesTopMiddleBottomAndShortContent() {
        let atTop = VerticalScrollBoundary.from(offsetY: -54, minY: -54, maxY: 1200, isIdle: true)
        XCTAssertTrue(atTop.isAtTop)
        XCTAssertFalse(atTop.isAtBottom)

        let middle = VerticalScrollBoundary.from(offsetY: 400, minY: -54, maxY: 1200, isIdle: true)
        XCTAssertFalse(middle.isAtTop)
        XCTAssertFalse(middle.isAtBottom)

        let atBottom = VerticalScrollBoundary.from(offsetY: 1199, minY: -54, maxY: 1200, isIdle: true)
        XCTAssertFalse(atBottom.isAtTop)
        XCTAssertTrue(atBottom.isAtBottom)

        let short = VerticalScrollBoundary.from(offsetY: -54, minY: -54, maxY: -300, isIdle: true)
        XCTAssertTrue(short.isAtTop)
        XCTAssertTrue(short.isAtBottom)
    }

    func testBeginDirectionAtTopBottomAndShortChapterBoundaries() {
        let bottom = VerticalScrollBoundary(isAtTop: false, isAtBottom: true, isIdle: true, isZoomed: false)
        let top = VerticalScrollBoundary(isAtTop: true, isAtBottom: false, isIdle: true, isZoomed: false)
        let short = VerticalScrollBoundary(isAtTop: true, isAtBottom: true, isIdle: true, isZoomed: false)

        XCTAssertEqual(begin(vy: -300, boundary: bottom), .next)
        XCTAssertNil(begin(vy: 300, boundary: bottom))
        XCTAssertNil(begin(vy: -300, boundary: bottom, canGoNext: false))

        XCTAssertEqual(begin(vy: 300, boundary: top), .prev)
        XCTAssertNil(begin(vy: -300, boundary: top))
        XCTAssertNil(begin(vy: 300, boundary: top, canGoPrev: false))

        XCTAssertEqual(begin(ty: -20, boundary: short), .next)
        XCTAssertEqual(begin(ty: 20, boundary: short), .prev)
    }

    func testBeginDirectionRejectsHorizontalMiddleDeceleratingAndZoomed() {
        let bottom = VerticalScrollBoundary(isAtTop: false, isAtBottom: true, isIdle: true, isZoomed: false)
        let decelerating = VerticalScrollBoundary(isAtTop: false, isAtBottom: true, isIdle: false, isZoomed: false)
        let zoomed = VerticalScrollBoundary(isAtTop: false, isAtBottom: true, isIdle: true, isZoomed: true)

        XCTAssertNil(begin(vx: -500, vy: -120, boundary: bottom))
        XCTAssertNil(begin(vy: -400, boundary: .middle))
        XCTAssertNil(begin(vy: -400, boundary: decelerating))
        XCTAssertNil(begin(vy: -400, boundary: zoomed))
    }

    func testCommitLogicSupportsVelocityFlickDistanceThresholdAndReverseCancel() {
        let height: CGFloat = 800
        XCTAssertTrue(commit(-40, vy: -650, .next, height))
        XCTAssertFalse(commit(-10, vy: -800, .next, height))
        XCTAssertTrue(commit(-200, vy: 0, .next, height))
        XCTAssertFalse(commit(-110, vy: 0, .next, height))
        XCTAssertFalse(commit(-220, vy: 350, .next, height))
        // Fast flick commits using total finger travel even if post-began visual offset is small
        XCTAssertTrue(
            VerticalChapterPagerDecision.shouldCommit(
                offset: -8,
                totalTranslationY: -28,
                velocityY: -750,
                direction: .next,
                containerHeight: height
            )
        )
        XCTAssertTrue(commit(45, vy: 600, .prev, height))
        XCTAssertFalse(commit(220, vy: -350, .prev, height))
    }

    func testClampingAndSnapDurationBounds() {
        XCTAssertEqual(
            VerticalChapterPagerDecision.clampedOffset(translationY: 40, direction: .next, containerHeight: 800),
            0
        )
        XCTAssertEqual(
            VerticalChapterPagerDecision.clampedOffset(translationY: -900, direction: .next, containerHeight: 800),
            -800
        )
        XCTAssertEqual(
            VerticalChapterPagerDecision.clampedOffset(translationY: -40, direction: .prev, containerHeight: 800),
            0
        )
        XCTAssertEqual(
            VerticalChapterPagerDecision.clampedOffset(translationY: 900, direction: .prev, containerHeight: 800),
            800
        )
        XCTAssertGreaterThanOrEqual(
            VerticalChapterPagerDecision.snapDuration(remainingDistance: 50, directedVelocity: 2000),
            0.18
        )
        XCTAssertLessThanOrEqual(
            VerticalChapterPagerDecision.snapDuration(remainingDistance: 800, directedVelocity: 0),
            0.28
        )
    }

    func testAdjacentPageInfoForZIPAndEPUBViewModels() throws {
        let epubURL = tempDir.appendingPathComponent("pager.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, includeNonLinearNotes: true)
        let repo = FileEPUBRepository(root: tempDir.appendingPathComponent("epubs", isDirectory: true))
        let staged = try repo.stageImport(from: epubURL)
        try repo.commitImport(staged)

        let epubVM = EPUBReaderViewModel(
            bookId: staged.book.id,
            repository: repo,
            progressStore: EPUBProgressStore(defaults: defaults)
        )
        epubVM.loadBookIfNeeded()
        XCTAssertNil(epubVM.prevPageInfo)
        XCTAssertEqual(epubVM.nextPageInfo?.label, "Chương tiếp theo")
        XCTAssertEqual(epubVM.nextPageInfo?.counter, "【2/2】")

        epubVM.goNext()
        XCTAssertEqual(epubVM.prevPageInfo?.label, "Chương trước")
        XCTAssertEqual(epubVM.prevPageInfo?.counter, "【1/2】")
        XCTAssertNil(epubVM.nextPageInfo)

        let book = Book(id: "sample", name: "Truyện mẫu", author: nil, count: 2, references: ["Khởi đầu", "Kết thúc"])
        let zipVM = try ReaderViewModel(
            bookId: book.id,
            repository: StubBookRepository(book: book),
            settingsStore: SettingsStore(userDefaults: defaults),
            cache: SQLiteProcessedChapterCache.inMemory()
        )
        zipVM.book = book
        zipVM.chapterNumber = 1
        XCTAssertNil(zipVM.prevPageInfo)
        XCTAssertEqual(
            zipVM.nextPageInfo,
            ChapterTransitionPageInfo(label: "Chương tiếp theo", counter: "Chương 2 / 2", title: "Kết thúc")
        )

        zipVM.chapterNumber = 2
        XCTAssertEqual(
            zipVM.prevPageInfo,
            ChapterTransitionPageInfo(label: "Chương trước", counter: "Chương 1 / 2", title: "Khởi đầu")
        )
        XCTAssertNil(zipVM.nextPageInfo)
    }

    #if os(iOS)
    func testScrollAnchorAttachesToRealSwiftUIScrollViewAndTracksBoundaries() async {
        let driver = VerticalPagerGestureDriver()
        let root = ScrollView {
            VStack(spacing: 0) {
                Color.clear.frame(height: 1600)
            }
            .background(VerticalPagerScrollAnchor(driver: driver))
        }
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(driver.isAttached)
        guard let scrollView = driver.attachedScrollView else {
            return XCTFail("Expected VerticalPagerScrollAnchor to attach to SwiftUI ScrollView")
        }
        XCTAssertTrue(driver.currentBoundary().isAtTop)
        XCTAssertFalse(driver.currentBoundary().isAtBottom)

        let maxY = scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
        scrollView.contentOffset.y = maxY
        XCTAssertFalse(driver.currentBoundary().isAtTop)
        XCTAssertTrue(driver.currentBoundary().isAtBottom)

        // Detaching an old scroll view must not detach a newly attached scroll view
        let replacement = UIScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        driver.attach(to: replacement)
        driver.detach(from: scrollView)
        XCTAssertTrue(driver.attachedScrollView === replacement)
        driver.detach()
        window.isHidden = true
    }

    func testDriverAttachesToRealWKWebViewScrollView() {
        let driver = VerticalPagerGestureDriver()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        driver.attach(to: webView.scrollView)
        XCTAssertTrue(driver.isAttached)
        XCTAssertTrue(driver.attachedScrollView === webView.scrollView)
        XCTAssertTrue(driver.currentBoundary().isAtTop)
        driver.detach(from: webView.scrollView)
        XCTAssertFalse(driver.isAttached)
    }

    func testDriverSuppressesHorizontalSwipeDuringAndBrieflyAfterVerticalPan() {
        let driver = VerticalPagerGestureDriver()
        let t0 = Date(timeIntervalSince1970: 1000)
        XCTAssertFalse(driver.shouldSuppressHorizontalSwipe(now: t0))

        driver.recordPanLifecycle(active: true, now: t0)
        XCTAssertTrue(driver.shouldSuppressHorizontalSwipe(now: t0))

        let endTime = t0.addingTimeInterval(0.1)
        driver.recordPanLifecycle(active: false, now: endTime)
        XCTAssertTrue(driver.shouldSuppressHorizontalSwipe(now: endTime.addingTimeInterval(0.05)))
        XCTAssertTrue(driver.shouldSuppressHorizontalSwipe(now: endTime.addingTimeInterval(0.30)))
        XCTAssertFalse(driver.shouldSuppressHorizontalSwipe(now: endTime.addingTimeInterval(0.40)))
    }
    #endif

    private func begin(
        vx: CGFloat = 0,
        vy: CGFloat = 0,
        tx: CGFloat = 0,
        ty: CGFloat = 0,
        boundary: VerticalScrollBoundary,
        canGoPrev: Bool = true,
        canGoNext: Bool = true
    ) -> VerticalPagerDirection? {
        VerticalChapterPagerDecision.beginDirection(
            velocity: CGPoint(x: vx, y: vy),
            translation: CGPoint(x: tx, y: ty),
            boundary: boundary,
            canGoPrev: canGoPrev,
            canGoNext: canGoNext
        )
    }

    private func commit(
        _ offset: CGFloat,
        vy: CGFloat,
        _ direction: VerticalPagerDirection,
        _ height: CGFloat
    ) -> Bool {
        VerticalChapterPagerDecision.shouldCommit(
            offset: offset,
            velocityY: vy,
            direction: direction,
            containerHeight: height
        )
    }
}

private struct StubBookRepository: BookRepository {
    let book: Book

    func listBooks() throws -> [Book] {
        [book]
    }

    func book(slug: String) throws -> Book? {
        slug == book.id ? book : nil
    }

    func chapterHTML(slug: String, number: Int) throws -> String {
        ""
    }

    func save(validatedRoot: URL, slug: String) throws {}

    func deleteBook(slug: String) throws {}
}
