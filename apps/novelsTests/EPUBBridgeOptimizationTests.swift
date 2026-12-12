// swiftlint:disable trailing_comma
import Foundation
@testable import novels
#if os(iOS)
import UIKit
#endif
import WebKit
import XCTest

@MainActor
final class EPUBBridgeOptimizationTests: XCTestCase {
    private var tempDir: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("epub-opt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuiteName = "epub-opt-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: defaultsSuiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testLazyProseMarkingSkipsOriginalMarksOnLiveToggleAndSkipsUnchangedCSS() async throws {
        let harness = makeBridgeHarness()
        let originalCSS = EPUBThemeCSS.build(theme: .sach, typography: .default, isMac: false, textAlignment: .original)
        let justifiedCSS = EPUBThemeCSS.build(
            theme: .sach, typography: .default, isMac: false, textAlignment: .justified
        )
        try await loadPreparedHTML(Self.alignmentHTML, css: originalCSS, harness: harness)
        _ = try await evalJS("window.__novelsBridge.init(1, 0, null); true;", in: harness)

        let markedInitially = try await evalBool(
            "document.documentElement.hasAttribute('data-novels-prose-marked')", in: harness
        )
        XCTAssertFalse(markedInitially)

        // EPUBHTMLPreparer wraps CSS with newlines (preStyleText != originalCSS); no-op applyStyle must preserve it.
        let preStyleText = try await evalString("document.getElementById('novels-epub-theme').textContent", in: harness)
        XCTAssertNotEqual(preStyleText, originalCSS)

        try await applyStyle(originalCSS, in: harness)
        let postStyleText = try await evalString(
            "document.getElementById('novels-epub-theme').textContent", in: harness
        )
        XCTAssertEqual(postStyleText, preStyleText)
        let markedAfterNoOp = try await evalBool(
            "document.documentElement.hasAttribute('data-novels-prose-marked')", in: harness
        )
        XCTAssertFalse(markedAfterNoOp)

        // Live alignment switch marks prose once while preserving centered/right-aligned blocks.
        try await applyStyle(justifiedCSS, in: harness)
        let aligns = try await evalJS(
            """
            ({
              marked: document.documentElement.getAttribute('data-novels-prose-marked') || '',
              plainP: window.getComputedStyle(document.getElementById('plainP')).textAlign,
              poemP: window.getComputedStyle(document.getElementById('poemP')).textAlign,
              rightP: window.getComputedStyle(document.getElementById('rightP')).textAlign
            })
            """,
            in: harness
        ) as? [String: String]
        XCTAssertEqual(aligns?["marked"], "1")
        XCTAssertEqual(aligns?["plainP"], "justify")
        XCTAssertEqual(aligns?["poemP"], "center")
        XCTAssertEqual(aligns?["rightP"], "right")

        try await applyStyle(originalCSS, in: harness)
        let restoredPlain = try await evalString(
            "window.getComputedStyle(document.getElementById('plainP')).textAlign", in: harness
        )
        XCTAssertNotEqual(restoredPlain, "justify")
    }

    func testBridgeThrottlesScrollWithTrailingTimerAndDedupsSettledEvents() async throws {
        let harness = makeBridgeHarness()
        let cleanup = hostInWindow(harness.webView)
        defer { cleanup() }
        let css = EPUBThemeCSS.build(theme: .sach, typography: .default, isMac: false)
        try await loadPreparedHTML(Self.tallScrollHTML, css: css, harness: harness)
        try await initAndWaitReady(generation: 1, harness: harness)

        // Redundant scroll/touchend/scrollend at boundary 0 must not emit duplicate scroll messages.
        let boundaryScript = "window.dispatchEvent(new Event('scroll'));"
            + "window.dispatchEvent(new Event('touchend'));"
            + "window.dispatchEvent(new Event('scrollend')); true;"
        _ = try await evalJS(boundaryScript, in: harness)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(harness.spy.messages(ofType: "scroll").count, 0)

        // Suppress trusted scroll/scrollend (hooked at documentStart before bridge) so only synthetic
        // scroll events + the 120ms trailing timer drive the throttle assertions.
        let prepLeading = "window.__suppressTrustedScroll = true;"
            + "window.scrollTo({ top: 120, behavior: 'instant' }); true;"
        _ = try await evalJS(prepLeading, in: harness)
        try await waitForScrollY(atLeast: 100, in: harness)
        let leadingExpected = try await currentExpectedProgress(in: harness)
        XCTAssertEqual(harness.spy.messages(ofType: "scroll").count, 0)

        // Dispatch leading + rapid burst in one synchronous JS turn so no XPC delay can split the 120ms window.
        let twoScrolls = expectScrollMessages(count: 2, named: "leading and trailing scroll", harness: harness)
        let singleTurnBurst = "window.dispatchEvent(new Event('scroll'));"
            + "for (const y of [240, 360, 480, 600]) {"
            + " window.scrollTo({ top: y, behavior: 'instant' });"
            + " window.dispatchEvent(new Event('scroll')); } true;"
        _ = try await evalJS(singleTurnBurst, in: harness)
        await fulfillment(of: [twoScrolls], timeout: 2)
        harness.spy.onMessage = nil
        try await Task.sleep(for: .milliseconds(50))

        let scrollMsgs = harness.spy.messages(ofType: "scroll")
        XCTAssertEqual(scrollMsgs.count, 2)
        let trailingExpected = try await currentExpectedProgress(in: harness)
        let firstProgress = try XCTUnwrap(scrollMsgs.first?["progress"] as? Double)
        let lastProgress = try XCTUnwrap(scrollMsgs.last?["progress"] as? Double)
        XCTAssertEqual(firstProgress, leadingExpected, accuracy: 0.01)
        XCTAssertEqual(lastProgress, trailingExpected, accuracy: 0.01)
        XCTAssertLessThan(firstProgress, lastProgress)

        // Re-enable listeners and verify duplicate scrollend/touchend at settled offset emits nothing extra.
        let settledScript = "window.__suppressTrustedScroll = false;"
            + "window.dispatchEvent(new Event('scrollend'));"
            + "window.dispatchEvent(new Event('touchend')); true;"
        _ = try await evalJS(settledScript, in: harness)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(harness.spy.messages(ofType: "scroll").count, 2)
    }

    func testBridgeDedupsSwipeBlockAndResetsBlockedStateOnNewGeneration() async throws {
        let harness = makeBridgeHarness()
        let cleanup = hostInWindow(harness.webView)
        defer { cleanup() }
        let css = EPUBThemeCSS.build(theme: .sach, typography: .default, isMac: false)
        try await loadPreparedHTML(Self.tallScrollHTML, css: css, harness: harness)
        try await initAndWaitReady(generation: 1, harness: harness)

        // Leave lastSwipeBlocked == true before re-initializing generation 2 to prove init resets it.
        _ = try await evalJS(
            """
            function fireTouch(id) {
              document.getElementById(id).dispatchEvent(new Event('touchstart', { bubbles: true }));
            }
            fireTouch('prose');
            fireTouch('wideCell');
            fireTouch('wideCell');
            fireTouch('prose');
            fireTouch('wideCell');
            true;
            """,
            in: harness
        )
        try await Task.sleep(for: .milliseconds(50))
        let touchStates = harness.spy.messages(ofType: "touch").compactMap { $0["blockSwipe"] as? Bool }
        XCTAssertEqual(touchStates, [true, false, true])

        try await initAndWaitReady(generation: 2, harness: harness)
        _ = try await evalJS(
            "document.getElementById('wideCell').dispatchEvent(new Event('touchstart', { bubbles: true })); true;",
            in: harness
        )
        try await Task.sleep(for: .milliseconds(50))
        let gen2Touch = harness.spy.messages(ofType: "touch").filter { ($0["generation"] as? Int) == 2 }
        XCTAssertEqual(gen2Touch.count, 1)
        XCTAssertEqual(gen2Touch.first?["blockSwipe"] as? Bool, true)
    }

    func testProgressStoreAndViewModelSkipRedundantWritesAndCancelScrollBackDebounce() async throws {
        let epubURL = tempDir.appendingPathComponent("dedup.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL)
        let repo = FileEPUBRepository(root: tempDir.appendingPathComponent("epubs-dedup", isDirectory: true))
        let staged = try repo.stageImport(from: epubURL)
        try repo.commitImport(staged)

        let store = EPUBProgressStore(defaults: defaults)
        let viewModel = EPUBReaderViewModel(bookId: staged.book.id, repository: repo, progressStore: store)
        viewModel.loadBookIfNeeded()
        let gen1 = viewModel.loadGeneration

        viewModel.handleBridgeReady(generation: gen1, progress: 0)
        let afterReadyData = try XCTUnwrap(defaults.data(forKey: DefaultsKeys.epubPositions))
        let afterReadyTime = try XCTUnwrap(store.position(for: staged.book)?.updatedAt)

        // Immediate flush and identical savePosition must not overwrite persisted bytes/timestamp.
        try await Task.sleep(for: .milliseconds(1100))
        viewModel.flushProgress()
        store.savePosition(book: staged.book, spineIndex: 0, scrollProgress: 0)
        XCTAssertEqual(defaults.data(forKey: DefaultsKeys.epubPositions), afterReadyData)
        XCTAssertEqual(store.position(for: staged.book)?.updatedAt, afterReadyTime)

        // New progress flushes once; repeated flushProgress is a no-op.
        viewModel.handleBridgeScroll(generation: gen1, progress: 0.42)
        viewModel.flushProgress()
        let afterFlushData = try XCTUnwrap(defaults.data(forKey: DefaultsKeys.epubPositions))
        XCTAssertEqual(store.position(for: staged.book)?.scrollProgress ?? -1, 0.42, accuracy: 0.001)

        try await Task.sleep(for: .milliseconds(1100))
        viewModel.flushProgress()
        XCTAssertEqual(defaults.data(forKey: DefaultsKeys.epubPositions), afterFlushData)

        // Scrolling away then immediately back to lastSavedProgress cancels pending debounce without rewriting.
        viewModel.handleBridgeScroll(generation: gen1, progress: 0.7)
        viewModel.handleBridgeScroll(generation: gen1, progress: 0.42)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(defaults.data(forKey: DefaultsKeys.epubPositions), afterFlushData)
        XCTAssertEqual(store.position(for: staged.book)?.scrollProgress ?? -1, 0.42, accuracy: 0.001)
    }

    func testCoordinatorPreservesPreparedStyleAndKeepsFallbackWhenHeadCommentTrapsInjection() async throws {
        let epubURL = try writeCoordinatorFixtureEPUB()
        let archive = try EPUBArchive(url: epubURL)
        let book = try EPUBParser.parse(archive: archive, fallbackTitle: "Coord")
        let css = EPUBThemeCSS.build(theme: .dem, typography: .default, isMac: false)
        let ch1URL = try XCTUnwrap(URL(string: "\(EPUBSchemeHandler.scheme)://book/\(book.spine[0].href)"))
        let ch2URL = try XCTUnwrap(URL(string: "\(EPUBSchemeHandler.scheme)://book/\(book.spine[1].href)"))

        let gate = CoordinatorReadyGate()
        let callbacks = EPUBWebCallbacks(
            onReady: { _, _ in gate.signal() },
            onScroll: { _, _ in }, onSwipeBlockedChange: { _, _ in }, onNavigateInternal: { _, _ in },
            onLoadFailed: { _, message in XCTFail("Unexpected load failure: \(message)") }
        )
        let coordinator = EPUBWebViewCoordinator(book: book, archive: archive, initialCSS: css, callbacks: callbacks)
        let webView = coordinator.makeWebView()
        let cleanup = hostInWindow(webView)
        defer { cleanup(); coordinator.dismantle(webView: webView) }

        // Normal chapter keeps EPUBHTMLPreparer's exact wrapped <style> textContent (applyStyle no-op).
        let gen1Ready = gate.arm(expectation(description: "gen 1 ready"))
        coordinator.update(webView: webView, state: makeRenderState(url: ch1URL, spine: 0, gen: 1, css: css))
        await fulfillment(of: [gen1Ready], timeout: 5)
        let ch1StyleText = try await evalString(
            "document.getElementById('novels-epub-theme').textContent", in: webView, world: epubBridgeWorld
        )
        XCTAssertEqual(ch1StyleText, "\n\(css)\n")

        // Comment-trapped </head> chapter still receives the theme via didFinish applyStyle fallback.
        let gen2Ready = gate.arm(expectation(description: "gen 2 ready"))
        coordinator.update(webView: webView, state: makeRenderState(url: ch2URL, spine: 1, gen: 2, css: css))
        await fulfillment(of: [gen2Ready], timeout: 5)
        let ch2StyleText = try await evalString(
            "document.getElementById('novels-epub-theme')?.textContent ?? ''", in: webView, world: epubBridgeWorld
        )
        XCTAssertEqual(ch2StyleText, css)
    }
}

private extension EPUBBridgeOptimizationTests {
    static let alignmentHTML = """
    <html><head><style>.poem { text-align: center; }</style></head><body>
      <p id="plainP">Đoạn văn mặc định</p>
      <div class="poem"><p id="poemP">Dòng thơ căn giữa</p></div>
      <p id="rightP" style="text-align: right">— Tác giả</p>
    </body></html>
    """

    static let tallScrollHTML = """
    <html><head></head><body>
      <p id="prose">Đoạn mở đầu</p>
      <table><tr><td id="wideCell" style="min-width: 700px">Bảng rộng</td><td>Cột 2</td></tr></table>
      <div style="height: 2400px">Nội dung dài</div>
    </body></html>
    """

    func loadPreparedHTML(_ rawHTML: String, css: String, harness: BridgeTestHarness) async throws {
        let html = try XCTUnwrap(String(
            data: EPUBHTMLPreparer.prepareChapterHTML(Data(rawHTML.utf8), css: css),
            encoding: .utf8
        ))
        try await harness.waiter.load(html: html, in: harness.webView)
    }

    func writeCoordinatorFixtureEPUB() throws -> URL {
        let commentHeadHTML = "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head>"
            + "<!-- literal </head> inside comment traps EPUBHTMLPreparer injection -->"
            + "<title>Comment Head</title></head><body><p>Body</p></body></html>"
        let opf = """
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Coord</dc:title></metadata>
          <manifest><item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch2" href="Text/ch2.xhtml" media-type="application/xhtml+xml"/></manifest>
          <spine><itemref idref="ch1"/><itemref idref="ch2"/></spine>
        </package>
        """
        let epubURL = tempDir.appendingPathComponent("coord.epub")
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "OEBPS/content.opf", data: Data(opf.utf8)),
            .init(name: "OEBPS/Text/ch1.xhtml", data: Data("<html><head></head><body><p>Ch1</p></body></html>".utf8)),
            .init(name: "OEBPS/Text/ch2.xhtml", data: Data(commentHeadHTML.utf8)),
        ], to: epubURL)
        return epubURL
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

    func makeRenderState(url: URL, spine: Int, gen: Int, css: String) -> EPUBWebRenderState {
        EPUBWebRenderState(
            chapterURL: url, spineIndex: spine, generation: gen, css: css,
            restoreProgress: 0, restoreFragment: nil, scrollToBottomTrigger: 0, fragmentRequest: nil
        )
    }

    func makeBridgeHarness() -> BridgeTestHarness {
        let world = WKContentWorld.world(name: "test.novels.epubOpt.\(UUID().uuidString)")
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let trustedScrollGuard = """
        const guardTrusted = function(e) {
          if (window.__suppressTrustedScroll && e.isTrusted) { e.stopImmediatePropagation(); }
        };
        window.addEventListener('scroll', guardTrusted, true);
        window.addEventListener('scrollend', guardTrusted, true);
        """
        config.userContentController.addUserScript(WKUserScript(
            source: trustedScrollGuard, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world
        ))
        config.userContentController.addUserScript(WKUserScript(
            source: epubBridgeUserScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world
        ))
        let spy = BridgeMessageSpy()
        config.userContentController.add(spy, contentWorld: world, name: "novelsBridge")
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        let waiter = BridgeLoadWaiter()
        webView.navigationDelegate = waiter
        return BridgeTestHarness(webView: webView, world: world, waiter: waiter, spy: spy)
    }

    func expectScrollMessages(count: Int, named name: String, harness: BridgeTestHarness) -> XCTestExpectation {
        let exp = expectation(description: name)
        exp.expectedFulfillmentCount = count
        harness.spy.onMessage = { msg in
            if (msg["type"] as? String) == "scroll" {
                exp.fulfill()
            }
        }
        return exp
    }

    func waitForScrollY(atLeast targetY: Double, in harness: BridgeTestHarness) async throws {
        for _ in 0 ..< 50 {
            if let currentY = try await evalJS("window.scrollY", in: harness) as? Double, currentY >= targetY {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Expected window.scrollY to reach at least \(targetY)")
    }

    func currentExpectedProgress(in harness: BridgeTestHarness) async throws -> Double {
        let raw = try await evalJS(
            "window.scrollY / Math.max(1, document.documentElement.scrollHeight - window.innerHeight)", in: harness
        )
        return try XCTUnwrap(raw as? Double)
    }

    func initAndWaitReady(generation: Int, harness: BridgeTestHarness) async throws {
        let exp = expectation(description: "ready gen \(generation)")
        harness.spy.onMessage = { msg in
            if (msg["type"] as? String) == "ready", (msg["generation"] as? Int) == generation {
                exp.fulfill()
            }
        }
        _ = try await evalJS("window.__novelsBridge.init(\(generation), 0, null); true;", in: harness)
        await fulfillment(of: [exp], timeout: 2)
        harness.spy.onMessage = nil
    }

    func evalBool(_ script: String, in harness: BridgeTestHarness) async throws -> Bool {
        let raw = try await evalJS(script, in: harness)
        return try XCTUnwrap(raw as? Bool)
    }

    func evalString(_ script: String, in harness: BridgeTestHarness) async throws -> String {
        try await evalString(script, in: harness.webView, world: harness.world)
    }

    func evalString(_ script: String, in webView: WKWebView, world: WKContentWorld) async throws -> String {
        let raw = try await evalJS(script, in: webView, world: world)
        return try XCTUnwrap(raw as? String)
    }

    func evalJS(_ script: String, in harness: BridgeTestHarness) async throws -> Any? {
        try await evalJS(script, in: harness.webView, world: harness.world)
    }

    func evalJS(_ script: String, in webView: WKWebView, world: WKContentWorld) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script, in: nil, in: world) { result in
                continuation.resume(with: result.map { Optional($0) })
            }
        }
    }

    func applyStyle(_ css: String, in harness: BridgeTestHarness) async throws {
        let data = try JSONEncoder().encode(css)
        let literal = try XCTUnwrap(String(data: data, encoding: .utf8))
        _ = try await evalJS("window.__novelsBridge.applyStyle(\(literal)); true;", in: harness)
    }
}

@MainActor
private struct BridgeTestHarness {
    let webView: WKWebView
    let world: WKContentWorld
    let waiter: BridgeLoadWaiter
    let spy: BridgeMessageSpy
}

@MainActor
private final class CoordinatorReadyGate {
    private var pending: XCTestExpectation?

    func arm(_ expectation: XCTestExpectation) -> XCTestExpectation {
        pending = expectation
        return expectation
    }

    func signal() {
        pending?.fulfill()
        pending = nil
    }
}

@MainActor
private final class BridgeMessageSpy: NSObject, WKScriptMessageHandler {
    private(set) var received: [[String: Any]] = []
    var onMessage: (([String: Any]) -> Void)?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        received.append(body)
        onMessage?(body)
    }

    func messages(ofType type: String) -> [[String: Any]] {
        received.filter { ($0["type"] as? String) == type }
    }
}

@MainActor
private final class BridgeLoadWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?

    func load(html: String, in webView: WKWebView) async throws {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            webView.loadHTMLString(html, baseURL: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

// swiftlint:enable trailing_comma
