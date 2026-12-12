// swiftlint:disable trailing_comma
import Foundation
@testable import novels
#if os(iOS)
import UIKit
#endif
import WebKit
import XCTest

@MainActor
final class EPUBExitProgressFlushTests: XCTestCase {
    private var tempDir: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("epub-exit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuiteName = "epub-exit-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: defaultsSuiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testExitDuringPendingScrollThrottleSamplesAndPersistsLatestOffset() async throws {
        let harness = try await makeLoadedExitHarness()
        var dismantled = false
        defer {
            harness.cleanup()
            if !dismantled {
                harness.coordinator.dismantle(webView: harness.webView)
            }
        }

        // Scroll to y=120 with trusted scroll/scrollend suppressed, then hold trailing timers and in one
        // JS turn emit leading scroll at y=120 + jump to y=600 so the trailing timer stays deterministically pending.
        _ = try await evalJS("window.scrollTo({ top: 120, behavior: 'instant' }); true;", in: harness.webView)
        try await waitForScrollY(atLeast: 100, in: harness.webView)

        let leadingExp = expectation(description: "leading scroll")
        harness.spy.onFirstScroll = { leadingExp.fulfill() }
        let triggerPending = "window.__holdTimers = true;"
            + "window.dispatchEvent(new Event('scroll'));"
            + "window.scrollTo({ top: 600, behavior: 'instant' });"
            + "window.dispatchEvent(new Event('scroll')); true;"
        _ = try await evalJS(triggerPending, in: harness.webView)
        await fulfillment(of: [leadingExp], timeout: 2)
        try await waitForScrollY(atLeast: 580, in: harness.webView)
        let leadingProgress = try XCTUnwrap(harness.spy.scrolls.first)
        let expectedFinal = try await currentExpectedProgress(in: harness.webView)
        let rawHeld = try await evalJS("window.__heldTimers.filter(Boolean).length", in: harness.webView)
        let heldCount = try XCTUnwrap(rawHeld as? Int)
        XCTAssertGreaterThan(expectedFinal, leadingProgress + 0.1)
        XCTAssertEqual(heldCount, 1)
        XCTAssertEqual(harness.spy.scrolls.count, 1)

        await harness.viewModel.flushLiveProgress()
        harness.coordinator.dismantle(webView: harness.webView)
        dismantled = true

        let saved = try XCTUnwrap(harness.store.position(for: harness.book))
        XCTAssertEqual(saved.scrollProgress, expectedFinal, accuracy: 0.01)
    }

    func testReadOnlySampleDoesNotCancelPendingTrailingScrollUpdate() async throws {
        let harness = try await makeLoadedExitHarness()
        defer {
            harness.cleanup()
            harness.coordinator.dismantle(webView: harness.webView)
        }

        _ = try await evalJS("window.scrollTo({ top: 120, behavior: 'instant' }); true;", in: harness.webView)
        try await waitForScrollY(atLeast: 100, in: harness.webView)

        let leadingExp = expectation(description: "leading scroll")
        harness.spy.onFirstScroll = { leadingExp.fulfill() }
        let triggerPending = "window.__holdTimers = true;"
            + "window.dispatchEvent(new Event('scroll'));"
            + "window.scrollTo({ top: 600, behavior: 'instant' });"
            + "window.dispatchEvent(new Event('scroll')); true;"
        _ = try await evalJS(triggerPending, in: harness.webView)
        await fulfillment(of: [leadingExp], timeout: 2)
        try await waitForScrollY(atLeast: 580, in: harness.webView)
        let expectedFinal = try await currentExpectedProgress(in: harness.webView)

        // Simulate a timed-out live sample where Swift discarded the result and WebView stays alive.
        let sampled = await harness.coordinator.sampleCurrentProgress()
        XCTAssertEqual(sampled?.progress ?? -1, expectedFinal, accuracy: 0.01)

        // The pending trailing timer must still be intact and still deliver the latest offset to Swift.
        let trailingExp = expectation(description: "trailing scroll after read-only sample")
        harness.spy.onNextScroll = { trailingExp.fulfill() }
        _ = try await evalJS(
            "const cb = window.__heldTimers.find(Boolean); if (cb) { cb(); } true;",
            in: harness.webView
        )
        await fulfillment(of: [trailingExp], timeout: 2)
        XCTAssertEqual(harness.spy.scrolls.count, 2)
        XCTAssertEqual(harness.spy.scrolls.last ?? -1, expectedFinal, accuracy: 0.01)
    }

    func testReturningToLastReportedOffsetAfterSampleStillUpdatesSavedProgress() async throws {
        let harness = try await makeLoadedExitHarness()
        defer {
            harness.cleanup()
            harness.coordinator.dismantle(webView: harness.webView)
        }

        _ = try await evalJS("window.scrollTo({ top: 120, behavior: 'instant' }); true;", in: harness.webView)
        try await waitForScrollY(atLeast: 100, in: harness.webView)

        let leadingExp = expectation(description: "leading scroll at A")
        harness.spy.onFirstScroll = { leadingExp.fulfill() }
        let triggerPending = "window.__holdTimers = true;"
            + "window.dispatchEvent(new Event('scroll'));"
            + "window.scrollTo({ top: 600, behavior: 'instant' });"
            + "window.dispatchEvent(new Event('scroll')); true;"
        _ = try await evalJS(triggerPending, in: harness.webView)
        await fulfillment(of: [leadingExp], timeout: 2)
        try await waitForScrollY(atLeast: 580, in: harness.webView)
        let offsetA = try XCTUnwrap(harness.spy.scrolls.first)
        let offsetB = try await currentExpectedProgress(in: harness.webView)

        // Live flush saves sampled offset B while bridge's lastReported is still A.
        await harness.viewModel.flushLiveProgress()
        XCTAssertEqual(harness.store.position(for: harness.book)?.scrollProgress ?? -1, offsetB, accuracy: 0.01)

        // Scroll back to A before the held trailing timer runs; next report must bypass dedup and restore A.
        _ = try await evalJS("window.scrollTo({ top: 120, behavior: 'instant' }); true;", in: harness.webView)
        try await waitForScrollY(atMost: 140, in: harness.webView)
        let returnExp = expectation(description: "scroll report returning to A")
        harness.spy.onNextScroll = { returnExp.fulfill() }
        _ = try await evalJS(
            "const cb = window.__heldTimers.find(Boolean); if (cb) { cb(); } true;",
            in: harness.webView
        )
        await fulfillment(of: [returnExp], timeout: 2)
        harness.viewModel.flushProgress()
        XCTAssertEqual(harness.spy.scrolls.count, 2)
        XCTAssertEqual(harness.store.position(for: harness.book)?.scrollProgress ?? -1, offsetA, accuracy: 0.01)

        // Subsequent duplicate scrollend at A is deduplicated again.
        _ = try await evalJS("window.dispatchEvent(new Event('scrollend')); true;", in: harness.webView)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(harness.spy.scrolls.count, 2)
    }

    func testFlushLiveProgressFallsBackToLastBridgeSampleWhenSamplerTimesOut() async throws {
        let epubURL = tempDir.appendingPathComponent("timeout.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL)
        let repo = FileEPUBRepository(root: tempDir.appendingPathComponent("epubs-timeout", isDirectory: true))
        let staged = try repo.stageImport(from: epubURL)
        try repo.commitImport(staged)

        let store = EPUBProgressStore(defaults: defaults)
        let viewModel = EPUBReaderViewModel(bookId: staged.book.id, repository: repo, progressStore: store)
        viewModel.loadBookIfNeeded()
        let gen1 = viewModel.loadGeneration
        viewModel.handleBridgeReady(generation: gen1, progress: 0)
        viewModel.handleBridgeScroll(generation: gen1, progress: 0.55)
        viewModel.liveProgressSampler = {
            try? await Task.sleep(for: .seconds(5))
            return (gen1, 0.99)
        }

        let start = Date()
        await viewModel.flushLiveProgress(timeoutMilliseconds: 40)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
        XCTAssertEqual(store.position(for: staged.book)?.scrollProgress ?? -1, 0.55, accuracy: 0.001)
    }
}

private extension EPUBExitProgressFlushTests {
    static let testGuardsScript = """
    const guardTrusted = function(e) { if (e.isTrusted) { e.stopImmediatePropagation(); } };
    window.addEventListener('scroll', guardTrusted, true);
    window.addEventListener('scrollend', guardTrusted, true);
    const origSetTimeout = window.setTimeout.bind(window);
    const origClearTimeout = window.clearTimeout.bind(window);
    window.__heldTimers = [];
    window.setTimeout = function(fn, delay) {
      if (window.__holdTimers) { return window.__heldTimers.push(fn); }
      return origSetTimeout(fn, delay);
    };
    window.clearTimeout = function(id) {
      if (window.__holdTimers && id >= 1 && id <= window.__heldTimers.length) {
        window.__heldTimers[id - 1] = null;
        return;
      }
      origClearTimeout(id);
    };
    """

    func makeLoadedExitHarness() async throws -> ExitFlushHarness {
        let epubURL = try writeTallChapterEPUB()
        let repo = FileEPUBRepository(root: tempDir.appendingPathComponent("epubs-exit", isDirectory: true))
        let staged = try repo.stageImport(from: epubURL)
        try repo.commitImport(staged)

        let store = EPUBProgressStore(defaults: defaults)
        let viewModel = EPUBReaderViewModel(bookId: staged.book.id, repository: repo, progressStore: store)
        viewModel.loadBookIfNeeded()
        let book = try XCTUnwrap(viewModel.book)
        let archive = try XCTUnwrap(viewModel.archive)
        let chapterURL = try XCTUnwrap(viewModel.currentChapterURL)
        let css = viewModel.currentCSS
        let gen1 = viewModel.loadGeneration

        let readyExp = expectation(description: "ready")
        let spy = ScrollEventSpy()
        let coordinator = EPUBWebViewCoordinator(
            book: book,
            archive: archive,
            initialCSS: css,
            callbacks: EPUBWebCallbacks(
                onReady: { gen, progress in
                    viewModel.handleBridgeReady(generation: gen, progress: progress)
                    readyExp.fulfill()
                },
                onScroll: { gen, progress in
                    spy.record(progress)
                    viewModel.handleBridgeScroll(generation: gen, progress: progress)
                },
                onSwipeBlockedChange: { _, _ in },
                onNavigateInternal: { _, _ in },
                onLoadFailed: { _, message in XCTFail("Unexpected load failure: \(message)") },
                onSamplerChange: { sampler in viewModel.liveProgressSampler = sampler }
            )
        )
        let webView = coordinator.makeWebView()
        webView.configuration.userContentController.addUserScript(WKUserScript(
            source: Self.testGuardsScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: epubBridgeWorld
        ))
        let cleanup = hostInWindow(webView)
        coordinator.update(
            webView: webView,
            state: EPUBWebRenderState(
                chapterURL: chapterURL, spineIndex: 0, generation: gen1, css: css,
                restoreProgress: 0, restoreFragment: nil, scrollToBottomTrigger: 0, fragmentRequest: nil
            )
        )
        await fulfillment(of: [readyExp], timeout: 5)
        return ExitFlushHarness(
            viewModel: viewModel, store: store, book: book,
            coordinator: coordinator, webView: webView, spy: spy, cleanup: cleanup
        )
    }

    func writeTallChapterEPUB() throws -> URL {
        let tallHTML = """
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Tall</title></head>
        <body><div style="height: 2400px">Nội dung dài để kiểm tra cuộn</div></body></html>
        """
        let opf = """
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>ExitFlush</dc:title></metadata>
          <manifest><item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
          <spine><itemref idref="ch1"/></spine>
        </package>
        """
        let url = tempDir.appendingPathComponent("exit-flush.epub")
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "OEBPS/content.opf", data: Data(opf.utf8)),
            .init(name: "OEBPS/Text/ch1.xhtml", data: Data(tallHTML.utf8)),
        ], to: url)
        return url
    }

    func hostInWindow(_ webView: WKWebView) -> () -> Void {
        #if os(iOS)
        webView.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            return {}
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let hostVC = UIViewController()
        hostVC.view.addSubview(webView)
        window.rootViewController = hostVC
        window.makeKeyAndVisible()
        webView.layoutIfNeeded()
        return {
            webView.removeFromSuperview()
            window.isHidden = true
            window.rootViewController = nil
        }
        #else
        return {}
        #endif
    }

    func waitForScrollY(atLeast targetY: Double, in webView: WKWebView) async throws {
        for _ in 0 ..< 50 {
            if let currentY = try await evalJS("window.scrollY", in: webView) as? Double, currentY >= targetY {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Expected window.scrollY to reach at least \(targetY)")
    }

    func waitForScrollY(atMost targetY: Double, in webView: WKWebView) async throws {
        for _ in 0 ..< 50 {
            if let currentY = try await evalJS("window.scrollY", in: webView) as? Double, currentY <= targetY {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Expected window.scrollY to return to at most \(targetY)")
    }

    func currentExpectedProgress(in webView: WKWebView) async throws -> Double {
        let raw = try await evalJS(
            "window.scrollY / Math.max(1, document.documentElement.scrollHeight - window.innerHeight)",
            in: webView
        )
        return try XCTUnwrap(raw as? Double)
    }

    func evalJS(_ script: String, in webView: WKWebView) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script, in: nil, in: epubBridgeWorld) { result in
                continuation.resume(with: result.map { Optional($0) })
            }
        }
    }
}

@MainActor
private struct ExitFlushHarness {
    let viewModel: EPUBReaderViewModel
    let store: EPUBProgressStore
    let book: EPUBBook
    let coordinator: EPUBWebViewCoordinator
    let webView: WKWebView
    let spy: ScrollEventSpy
    let cleanup: () -> Void
}

@MainActor
private final class ScrollEventSpy {
    private(set) var scrolls: [Double] = []
    var onFirstScroll: (() -> Void)?
    var onNextScroll: (() -> Void)?

    func record(_ progress: Double) {
        scrolls.append(progress)
        if scrolls.count == 1 {
            onFirstScroll?()
            onFirstScroll = nil
        }
        onNextScroll?()
        onNextScroll = nil
    }
}

// swiftlint:enable trailing_comma
