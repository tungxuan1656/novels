@testable import abook

// swiftlint:disable trailing_comma
import Foundation
#if os(iOS)
import UIKit
#endif
import WebKit
import XCTest

@MainActor
final class BookSearchEPUBBridgeTests: XCTestCase {
    private var tempDir: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("book-search-bridge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuiteName = "book-search-bridge-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: defaultsSuiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testNewerTOCFragmentSupersedesQueuedSearchLocatorBeforeReady() throws {
        let epubURL = tempDir.appendingPathComponent("queue.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL)
        let archive = try EPUBArchive(url: epubURL)
        let book = try EPUBParser.parse(archive: archive, fallbackTitle: "Queue")
        let coord = EPUBWebViewCoordinator(
            book: book,
            archive: archive,
            initialCSS: "",
            callbacks: EPUBWebCallbacks(
                onReady: { _, _ in }, onScroll: { _, _ in }, onSwipeBlockedChange: { _, _ in },
                onNavigateInternal: { _, _ in }, onLoadFailed: { _, _ in }
            )
        )
        let webView = WKWebView(frame: .zero)
        let locator = EPUBSearchLocator(utf16Start: 5, utf16Length: 7, witness: "Kết quả")
        let searchState = EPUBWebRenderState(
            chapterURL: nil, spineIndex: 1, generation: 2, css: "", restoreProgress: 0, restoreFragment: nil,
            scrollToBottomTrigger: 0, fragmentRequest: nil,
            liveLandingRequest: EPUBLandingRequest(id: UUID(), action: .searchLocator(locator))
        )
        coord.syncDeferredRequests(previousSpineIndex: 1, previousGeneration: 2, state: searchState, webView: webView)
        XCTAssertNotNil(coord.pendingLandingRequest)

        let tocState = EPUBWebRenderState(
            chapterURL: nil, spineIndex: 1, generation: 2, css: "", restoreProgress: 0, restoreFragment: nil,
            scrollToBottomTrigger: 0, fragmentRequest: (UUID(), "sec-2"),
            liveLandingRequest: searchState.liveLandingRequest
        )
        coord.syncDeferredRequests(previousSpineIndex: 1, previousGeneration: 2, state: tocState, webView: webView)
        XCTAssertNil(coord.pendingLandingRequest)
        XCTAssertEqual(coord.pendingFragmentRequest?.fragment, "sec-2")

        // A replacement same-spine load generation (e.g. early TOC jump while restoring) must discard
        // any queued search locator or deferred fragment from the superseded generation.
        let requeuedSearch = EPUBWebRenderState(
            chapterURL: nil, spineIndex: 1, generation: 2, css: "", restoreProgress: 0, restoreFragment: nil,
            scrollToBottomTrigger: 0, fragmentRequest: tocState.fragmentRequest,
            liveLandingRequest: EPUBLandingRequest(id: UUID(), action: .searchLocator(locator))
        )
        coord.syncDeferredRequests(
            previousSpineIndex: 1,
            previousGeneration: 2,
            state: requeuedSearch,
            webView: webView
        )
        XCTAssertNotNil(coord.pendingLandingRequest)

        let replacementTOC = EPUBWebRenderState(
            chapterURL: nil, spineIndex: 1, generation: 3, css: "", restoreProgress: 0, restoreFragment: "sec-2",
            scrollToBottomTrigger: 0, fragmentRequest: nil, liveLandingRequest: nil
        )
        coord.syncDeferredRequests(
            previousSpineIndex: 1,
            previousGeneration: 2,
            state: replacementTOC,
            webView: webView
        )
        XCTAssertNil(coord.pendingLandingRequest)
        XCTAssertNil(coord.pendingFragmentRequest)
    }

    #if os(iOS)
    func testEPUBServiceLocatorsLandAccuratelyInWKWebViewAndRejectDriftOrHidden() async throws {
        let epubURL = tempDir.appendingPathComponent("bridge-e2e.epub")
        let filler = String(repeating: "<p style=\"height:260px\">Đoạn đệm dài giữa các vị trí.</p>", count: 6)
        let ch1 = """
        <html><head><title>cat</title></head>
        <body>
          <script>const decoy = "a cat x Straße Đường kiếm";</script>
          <p id="cat0">a cat x</p>
          \(filler)
          <p id="cat1">acatx</p>
          \(filler)
          <p id="strasse">Die Straße führt weit.</p>
          \(filler)
          <p id="viet">Cầm <b>Đường</b>&nbsp;<i>kiếm</i> lên.</p>
          <p style="display:none">bí mật ẩn</p>
          <p style="visibility:hidden">bóng ma tàng hình</p>
          <p><span style="display:none">ẩn đầu</span> hiện đuôi</p>
          \(filler)
        </body></html>
        """
        try writeE2EEPUB(to: epubURL, ch1HTML: ch1)
        let book = try EPUBParser.parse(archive: EPUBArchive(url: epubURL), fallbackTitle: "E2E")
        let source = BookSearchSource.epub(book: book, archiveURL: epubURL)

        let catMatches = await searchMatches(source, "cat")
        let strasseMatches = await searchMatches(source, "STRASSE")
        let vietMatches = await searchMatches(source, "duong kiem", ignoreDiacritics: true)
        let hiddenMatches = await searchMatches(source, "bí mật ẩn")
        let visHiddenMatches = await searchMatches(source, "bóng ma tàng hình")
        let splitHiddenMatches = await searchMatches(source, "ẩn đầu hiện đuôi")
        XCTAssertEqual(catMatches.count, 2)
        XCTAssertEqual(strasseMatches.count, 1)
        XCTAssertEqual(vietMatches.count, 1)
        XCTAssertEqual(hiddenMatches.count, 1)
        XCTAssertEqual(visHiddenMatches.count, 1)
        XCTAssertEqual(splitHiddenMatches.count, 1)

        let preparedHTML = try XCTUnwrap(String(
            data: EPUBHTMLPreparer.prepareChapterHTML(Data(ch1.utf8), css: ""), encoding: .utf8
        ))
        let (webView, cleanup) = try await makeLoadedBridgeWebView(html: preparedHTML)
        defer { cleanup() }
        let beforeCount = try await evalInt("document.querySelectorAll('*').length", in: webView)

        try await assertEPUBMatchLands(catMatches[1], elementID: "cat1", in: webView)
        try await assertEPUBMatchLands(catMatches[0], elementID: "cat0", in: webView)
        try await assertEPUBMatchLands(strasseMatches[0], elementID: "strasse", in: webView)
        try await assertEPUBMatchLands(vietMatches[0], elementID: "viet", in: webView)
        let afterCount = try await evalInt("document.querySelectorAll('*').length", in: webView)
        XCTAssertEqual(afterCount, beforeCount)

        let scrollBeforeFail = try await evalDouble("window.scrollY", in: webView)
        let drifted = EPUBSearchLocator(utf16Start: 2, utf16Length: 3, witness: "WRONG")
        let driftPayload = try XCTUnwrap(String(data: JSONEncoder().encode(drifted), encoding: .utf8))
        let driftMapped = try await evalBool("window.__abookBridge.scrollToLocator(\(driftPayload))", in: webView)
        let hiddenMapped = try await scrollToEPUBMatch(hiddenMatches[0], in: webView)
        let visHiddenMapped = try await scrollToEPUBMatch(visHiddenMatches[0], in: webView)
        let splitHiddenMapped = try await scrollToEPUBMatch(splitHiddenMatches[0], in: webView)
        XCTAssertFalse(driftMapped)
        XCTAssertFalse(hiddenMapped)
        XCTAssertFalse(visHiddenMapped)
        XCTAssertFalse(splitHiddenMapped)
        let scrollAfterFail = try await evalDouble("window.scrollY", in: webView)
        XCTAssertEqual(scrollAfterFail, scrollBeforeFail, accuracy: 2)
    }
    #endif
}

private extension BookSearchEPUBBridgeTests {
    func searchMatches(
        _ source: BookSearchSource,
        _ query: String,
        ignoreDiacritics: Bool = false
    ) async -> [BookSearchMatch] {
        var output: [BookSearchMatch] = []
        for await event in BookSearchService.search(source: source, query: query, ignoreDiacritics: ignoreDiacritics) {
            if case let .batch(_, _, batch) = event {
                output.append(contentsOf: batch)
            }
        }
        return output
    }

    func writeE2EEPUB(to url: URL, ch1HTML: String) throws {
        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        let opfXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>E2E</dc:title></metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine><itemref idref="ch1"/></spine>
        </package>
        """
        let navHTML = """
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <body><nav epub:type="toc"><ol><li><a href="Text/ch1.xhtml">Ch 1</a></li></ol></nav></body></html>
        """
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "mimetype", data: Data("application/epub+zip".utf8)),
            .init(name: "META-INF/container.xml", data: Data(containerXML.utf8)),
            .init(name: "OEBPS/content.opf", data: Data(opfXML.utf8)),
            .init(name: "OEBPS/nav.xhtml", data: Data(navHTML.utf8)),
            .init(name: "OEBPS/Text/ch1.xhtml", data: Data(ch1HTML.utf8)),
        ], to: url)
    }

    #if os(iOS)
    func makeLoadedBridgeWebView(html: String) async throws -> (WKWebView, @MainActor () -> Void) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(WKUserScript(
            source: epubBridgeUserScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: epubBridgeWorld
        ))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600), configuration: config)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var ownedWindow: UIWindow?
        if let existingWindow = scene.windows.first {
            existingWindow.addSubview(webView)
        } else {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
            window.rootViewController = UIViewController()
            window.makeKeyAndVisible()
            window.addSubview(webView)
            ownedWindow = window
        }
        let navDelegate = BridgeNavWaiter()
        webView.navigationDelegate = navDelegate
        webView.loadHTMLString(html, baseURL: nil)
        try await navDelegate.waitForFinish()
        _ = try await evalAny("window.__abookBridge.init(1, 0, null, null); true;", in: webView)
        return (webView, {
            webView.removeFromSuperview()
            ownedWindow?.isHidden = true
        })
    }

    func assertEPUBMatchLands(_ match: BookSearchMatch, elementID: String, in webView: WKWebView) async throws {
        let mapped = try await scrollToEPUBMatch(match, in: webView)
        XCTAssertTrue(mapped)
        let top = try await evalDouble(
            "document.getElementById('\(elementID)').getBoundingClientRect().top",
            in: webView
        )
        XCTAssertGreaterThanOrEqual(top, 0)
        XCTAssertLessThan(top, 450)
    }

    func scrollToEPUBMatch(_ match: BookSearchMatch, in webView: WKWebView) async throws -> Bool {
        guard case let .epub(_, start, length, witness) = match.target else { return false }
        let locator = EPUBSearchLocator(utf16Start: start, utf16Length: length, witness: witness)
        let payload = try XCTUnwrap(String(data: JSONEncoder().encode(locator), encoding: .utf8))
        let mapped = try await evalBool("window.__abookBridge.scrollToLocator(\(payload))", in: webView)
        if mapped {
            try await waitForScrollToSettle(in: webView)
        }
        return mapped
    }

    func waitForScrollToSettle(in webView: WKWebView) async throws {
        var previous = try await evalDouble("window.scrollY", in: webView)
        var stableTicks = 0
        for _ in 0 ..< 40 {
            try await Task.sleep(for: .milliseconds(50))
            let current = try await evalDouble("window.scrollY", in: webView)
            if abs(current - previous) < 0.5 {
                stableTicks += 1
                if stableTicks >= 2 {
                    return
                }
            } else {
                stableTicks = 0
            }
            previous = current
        }
    }

    func evalAny(_ script: String, in webView: WKWebView) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script, in: nil, in: epubBridgeWorld) { continuation.resume(with: $0) }
        }
    }

    func evalBool(_ script: String, in webView: WKWebView) async throws -> Bool {
        let raw = try await evalAny(script, in: webView)
        return try XCTUnwrap(raw as? Bool)
    }

    func evalDouble(_ script: String, in webView: WKWebView) async throws -> Double {
        let raw = try await evalAny(script, in: webView)
        return try XCTUnwrap((raw as? NSNumber)?.doubleValue)
    }

    func evalInt(_ script: String, in webView: WKWebView) async throws -> Int {
        let raw = try await evalAny(script, in: webView)
        return try XCTUnwrap((raw as? NSNumber)?.intValue)
    }
    #endif
}

#if os(iOS)
@MainActor
private final class BridgeNavWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?
    private var finished = false

    func waitForFinish() async throws {
        if finished {
            return
        }
        try await withCheckedThrowingContinuation { self.continuation = $0 }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished = true
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
#endif
// swiftlint:enable trailing_comma
