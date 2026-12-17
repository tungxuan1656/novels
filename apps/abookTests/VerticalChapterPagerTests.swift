@testable import abook
import CoreGraphics
import Foundation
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
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("abook-vpager-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuiteName = "abook-vpager-\(UUID().uuidString)"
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

    func testAdjacentPageInfoForEPUBViewModel() throws {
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
        XCTAssertEqual(epubVM.nextPageInfo?.counter, "【2/2】")

        epubVM.goNext()
        XCTAssertEqual(epubVM.prevPageInfo?.counter, "【1/2】")
        XCTAssertNil(epubVM.nextPageInfo)
    }

    #if os(iOS)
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
}
