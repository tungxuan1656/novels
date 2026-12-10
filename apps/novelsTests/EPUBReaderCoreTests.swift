// swiftlint:disable trailing_comma
import Foundation
@testable import novels
import WebKit
import XCTest

private final class FakeSchemeTask: NSObject, WKURLSchemeTask {
    let request: URLRequest
    var receivedResponse: URLResponse?
    var receivedData = Data()
    var didFinishCalled = false
    var failedError: Error?
    var callbackCount = 0
    var onComplete: (() -> Void)?

    init(url: URL) {
        request = URLRequest(url: url)
    }

    func didReceive(_ response: URLResponse) {
        callbackCount += 1
        receivedResponse = response
    }

    func didReceive(_ data: Data) {
        callbackCount += 1
        receivedData.append(data)
    }

    func didFinish() {
        callbackCount += 1
        didFinishCalled = true
        onComplete?()
    }

    func didFailWithError(_ error: any Error) {
        callbackCount += 1
        failedError = error
        onComplete?()
    }
}

@MainActor
final class EPUBReaderCoreTests: XCTestCase {
    private var tempDir: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("epub-reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuiteName = "epub-reader-core-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: defaultsSuiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testCSPForbidsScriptsAndRemoteNetwork() {
        let csp = EPUBThemeCSS.contentSecurityPolicy
        XCTAssertTrue(csp.contains("default-src 'none'"))
        XCTAssertTrue(csp.contains("script-src 'none'"))
        XCTAssertTrue(csp.contains("style-src novels-epub: 'unsafe-inline'"))
        XCTAssertTrue(csp.contains("connect-src 'none'"))
        XCTAssertFalse(csp.contains("http:"))
        XCTAssertFalse(csp.contains("https:"))
    }

    func testOfflineContentRuleListCompilesInWebKit() async throws {
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let compiled = try await store.compileContentRuleList(
            forIdentifier: "test.novels.epubOfflineBlock.\(UUID().uuidString)",
            encodedContentRuleList: EPUBOfflineContentRules.rulesJSON
        )
        XCTAssertNotNil(compiled)
    }

    func testHTMLPreparerNormalizesSelfClosingTagsStripsMetaRefreshAndBaseTag() throws {
        let raw = """
        <html><head>
          <base href="./" title="A > B" />
          <meta title="x > y" http-equiv="refresh" content="0;url=ch2.xhtml">
          <link rel="stylesheet" href="../Styles/local.css">
        </head>
        <body><a id="n1"/><b>Đậm</b> <i>Nghiêng</i><div/><table><tr><td>Ô</td></tr></table></body></html>
        """
        let css = EPUBThemeCSS.build(theme: .dem, typography: .default, isMac: false)
        let prepared = try XCTUnwrap(String(
            data: EPUBHTMLPreparer.prepareChapterHTML(Data(raw.utf8), css: css),
            encoding: .utf8
        ))
        XCTAssertTrue(prepared.contains("<a id=\"n1\"></a>"))
        XCTAssertTrue(prepared.contains("<div></div>"))
        XCTAssertTrue(prepared.contains("<b>Đậm</b>"))
        XCTAssertTrue(prepared.contains("<table><tr><td>Ô</td></tr></table>"))
        XCTAssertTrue(prepared.contains("../Styles/local.css"))
        XCTAssertFalse(prepared.lowercased().contains("http-equiv=\"refresh\""))
        XCTAssertFalse(prepared.contains("B\" />"))
        XCTAssertFalse(prepared.lowercased().contains("<base"))
        XCTAssertFalse(prepared.lowercased().contains("<script"))
    }

    func testThemeCSSCoversAllFiveThemes() {
        for theme in ReadingTheme.allCases {
            let macCSS = EPUBThemeCSS.build(theme: theme, typography: .default, isMac: true)
            let iosCSS = EPUBThemeCSS.build(theme: theme, typography: .default, isMac: false)
            let palette = EPUBThemeCSS.palette(for: theme)
            XCTAssertTrue(macCSS.contains(palette.background))
            XCTAssertTrue(macCSS.contains(palette.textPrimary))
            XCTAssertTrue(macCSS.contains("scroll-padding-top: 72px !important;"))
            XCTAssertTrue(macCSS
                .contains("font, b, strong, i, em, u, s, small, big, sup, sub, caption, label, pre, code"))
            XCTAssertTrue(macCSS.contains("table, tbody, thead, tfoot, caption, tr, td, font, h1, h2, h3, h4, h5, h6"))
            XCTAssertTrue(macCSS.contains("h5 { font-size: 1.02em !important; }"))
            XCTAssertTrue(macCSS.contains("table:not([border=\"0\"]) {\n  min-width: 100%;"))
            XCTAssertTrue(macCSS.contains("table:not([border=\"0\"]) > tr > :is(th, td)"))
            XCTAssertTrue(macCSS.contains("table:not([border=\"0\"]) > :is(thead, tbody, tfoot) > tr > :is(th, td)"))
            XCTAssertTrue(macCSS.contains(".novels-table-wrap"))
            XCTAssertTrue(macCSS.contains("max-width: 800px; margin: 0 auto !important;"))
            XCTAssertTrue(iosCSS.contains("padding: 64px 16px 120px 16px !important;\n  margin: 0 !important;"))
            XCTAssertFalse(iosCSS.contains("max-width: 800px"))
        }
    }

    func testSchemeHandlerRespectsObfuscatedFontsCaseInsensitivelyLiteralPercentAndStop() throws {
        let fontObfXML = """
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                    xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
            <enc:CipherData><enc:CipherReference URI="OEBPS/Fonts/Book.ttf"/></enc:CipherData>
          </enc:EncryptedData>
        </encryption>
        """
        let epubURL = tempDir.appendingPathComponent("scheme.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, extraEntries: [
            .init(name: "META-INF/encryption.xml", data: Data(fontObfXML.utf8)),
            .init(name: "OEBPS/Fonts/Book.ttf", data: Data([1, 2, 3, 4])),
            .init(name: "OEBPS/Text/50%_off.xhtml", data: Data("<p>Half</p>".utf8)),
            .init(name: "OEBPS/Text/a%20b.xhtml", data: Data("<p>Literal20</p>".utf8)),
        ])
        let archive = try EPUBArchive(url: epubURL)
        let book = try EPUBParser.parse(archive: archive, fallbackTitle: "Scheme")
        let css = EPUBThemeCSS.build(theme: .sach, typography: .default, isMac: false)
        let handler = EPUBSchemeHandler(book: book, archive: archive, initialCSS: css)
        let webView = WKWebView()

        // 1. Obfuscated font requested with different casing -> must still return 404/error
        let obfExp = expectation(description: "obfuscated font rejected")
        let obfTask = try FakeSchemeTask(url: XCTUnwrap(URL(string: "novels-epub://book/OEBPS/FONTS/BOOK.TTF")))
        obfTask.onComplete = { obfExp.fulfill() }
        handler.webView(webView, start: obfTask)
        wait(for: [obfExp], timeout: 2)
        XCTAssertNotNil(obfTask.failedError)
        XCTAssertFalse(obfTask.didFinishCalled)

        // 2. Literal `%` and literal `%20` round-trip cleanly via percentEncodedPath
        for (canonical, marker) in [
            ("OEBPS/Text/50%_off.xhtml", "Half"),
            ("OEBPS/Text/a%20b.xhtml", "Literal20"),
        ] {
            let encoded = EPUBPathResolver.encodeArchivePathForScheme(canonical)
            let exp = expectation(description: "serve \(canonical)")
            let task = try FakeSchemeTask(url: XCTUnwrap(URL(string: "novels-epub://book/\(encoded)")))
            task.onComplete = { exp.fulfill() }
            handler.webView(webView, start: task)
            wait(for: [exp], timeout: 2)
            XCTAssertTrue(task.didFinishCalled)
            let html = String(data: task.receivedData, encoding: .utf8) ?? ""
            XCTAssertTrue(html.contains(marker))
            let http = task.receivedResponse as? HTTPURLResponse
            XCTAssertEqual(
                http?.value(forHTTPHeaderField: "Content-Security-Policy"),
                EPUBThemeCSS.contentSecurityPolicy
            )
        }

        // 3. Stopping task immediately guarantees zero callbacks
        let stoppedTask = try FakeSchemeTask(url: XCTUnwrap(URL(string: "novels-epub://book/OEBPS/Text/ch1.xhtml")))
        handler.webView(webView, start: stoppedTask)
        handler.webView(webView, stop: stoppedTask)
        let settleExp = expectation(description: "io queue drains")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { settleExp.fulfill() }
        wait(for: [settleExp], timeout: 2)
        XCTAssertEqual(stoppedTask.callbackCount, 0)
    }

    func testNavigationPolicyBlocksUninitiatedInternalRefreshAndStaleDidFinish() throws {
        let epubURL = tempDir.appendingPathComponent("nav.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, includeNonLinearNotes: true)
        let archive = try EPUBArchive(url: epubURL)
        let book = try EPUBParser.parse(archive: archive, fallbackTitle: "Nav")

        var policy = EPUBNavigationPolicy()
        let ch1URL = try XCTUnwrap(URL(string: "novels-epub://book/OEBPS/Text/ch1.xhtml"))
        let ch2URL = try XCTUnwrap(URL(string: "novels-epub://book/OEBPS/Text/ch2.xhtml"))
        let notesURL = try XCTUnwrap(URL(string: "novels-epub://book/OEBPS/Text/notes.xhtml#n1"))

        // Uninitiated internal navigation (e.g. meta refresh) is cancelled
        XCTAssertEqual(
            policy.decide(url: ch2URL, isMainFrame: true, isLinkActivated: false, currentSpineIndex: 0, book: book),
            .cancel
        )

        // Single-use app-initiated load allowed once, then consumed
        policy.prepareAppLoad(url: ch1URL)
        XCTAssertEqual(
            policy.decide(url: ch1URL, isMainFrame: true, isLinkActivated: false, currentSpineIndex: 0, book: book),
            .allowAppLoad
        )
        XCTAssertEqual(
            policy.decide(url: ch1URL, isMainFrame: true, isLinkActivated: false, currentSpineIndex: 0, book: book),
            .cancel
        )

        // Link to linear="no" footnote spine item navigates cleanly
        XCTAssertEqual(
            policy.decide(url: notesURL, isMainFrame: true, isLinkActivated: true, currentSpineIndex: 0, book: book),
            .navigateInternal(spineIndex: 2, fragment: "n1")
        )

        // External https link opens externally
        let extURL = try XCTUnwrap(URL(string: "https://example.com"))
        XCTAssertEqual(
            policy.decide(url: extURL, isMainFrame: true, isLinkActivated: true, currentSpineIndex: 0, book: book),
            .openExternal(extURL)
        )

        // Stale navigation ID in didFinish is ignored
        let navA = NSObject()
        let navB = NSObject()
        policy.bindNavigation(ObjectIdentifier(navA), generation: 1)
        policy.bindNavigation(ObjectIdentifier(navB), generation: 2)
        XCTAssertFalse(policy.shouldInitializeBridge(for: ObjectIdentifier(navA), currentGeneration: 2))
        XCTAssertTrue(policy.shouldInitializeBridge(for: ObjectIdentifier(navB), currentGeneration: 2))
    }

    func testReaderViewModelGenerationGatingNoReloadReturnAndSyncFlush() throws {
        let epubURL = tempDir.appendingPathComponent("vm.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, includeNonLinearNotes: true)
        let repoRoot = tempDir.appendingPathComponent("epubs", isDirectory: true)
        let repo = FileEPUBRepository(root: repoRoot)
        let staged = try repo.stageImport(from: epubURL)
        try repo.commitImport(staged)

        let progressStore = EPUBProgressStore(defaults: defaults)
        let viewModel = EPUBReaderViewModel(
            bookId: staged.book.id,
            repository: repo,
            progressStore: progressStore
        )
        viewModel.loadBookIfNeeded()
        XCTAssertEqual(viewModel.spineIndex, 0)
        let gen1 = viewModel.loadGeneration

        // Scroll before ready is ignored
        viewModel.handleBridgeScroll(generation: gen1, progress: 0.4)
        viewModel.flushProgress()
        XCTAssertNil(progressStore.position(for: staged.book))

        // Ready + scroll + immediate flush (simulating background right after scroll)
        viewModel.handleBridgeReady(generation: gen1)
        viewModel.handleBridgeScroll(generation: gen1, progress: 0.42)
        viewModel.flushProgress()
        XCTAssertEqual(progressStore.position(for: staged.book)?.scrollProgress ?? -1, 0.42, accuracy: 0.001)

        // Return without reload: generation unchanged, further scroll still saves
        XCTAssertEqual(viewModel.loadGeneration, gen1)
        viewModel.handleBridgeScroll(generation: gen1, progress: 0.75)
        viewModel.flushProgress()
        XCTAssertEqual(progressStore.position(for: staged.book)?.scrollProgress ?? -1, 0.75, accuracy: 0.001)

        // Navigate to next linear chapter -> stale generation callback ignored
        viewModel.goNext()
        XCTAssertEqual(viewModel.spineIndex, 1)
        let gen2 = viewModel.loadGeneration
        XCTAssertNotEqual(gen2, gen1)
        viewModel.handleBridgeReady(generation: gen2)
        viewModel.handleBridgeScroll(generation: gen1, progress: 0.99) // stale from gen1!
        viewModel.flushProgress()
        XCTAssertEqual(progressStore.position(for: staged.book)?.spineIndex, 1)
        XCTAssertEqual(progressStore.position(for: staged.book)?.scrollProgress ?? -1, 0, accuracy: 0.001)

        // Prev/Next skips linear="no" (spineIndex 2), while navigateTo opens it directly
        XCTAssertFalse(viewModel.canGoNext)
        viewModel.navigateTo(spineIndex: 2, fragment: "n1")
        XCTAssertEqual(viewModel.spineIndex, 2)

        // Active-generation load failure sets chapterLoadError; stale generation is ignored; retry clears and
        // increments
        let gen3 = viewModel.loadGeneration
        viewModel.handleChapterLoadFailure(generation: gen1, message: "Stale")
        XCTAssertNil(viewModel.chapterLoadError)
        viewModel.handleChapterLoadFailure(generation: gen3, message: "Không thể hiển thị chương này")
        XCTAssertEqual(viewModel.chapterLoadError, "Không thể hiển thị chương này")
        viewModel.retryCurrentChapter()
        XCTAssertNil(viewModel.chapterLoadError)
        XCTAssertEqual(viewModel.loadGeneration, gen3 + 1)
    }

    func testSchemeHandlerReleasesTasksAfterFinishAndStopAndServesSpineMIMEVariants() throws {
        let opf = """
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>NoExt</dc:title></metadata>
          <manifest>
            <item id="ch1" href="Text/chapter01" media-type="application/xhtml+xml; charset=utf-8"/>
            <item id="ch2" href="Text/mislabeled.xhtml" media-type="text/plain"/>
          </manifest>
          <spine>
            <itemref idref="ch1"/>
            <itemref idref="ch2"/>
          </spine>
        </package>
        """
        let epubURL = tempDir.appendingPathComponent("noext.epub")
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "OEBPS/content.opf", data: Data(opf.utf8)),
            .init(name: "OEBPS/Text/chapter01", data: Data("<html><body><p>Extensionless</p></body></html>".utf8)),
            .init(name: "OEBPS/Text/mislabeled.xhtml", data: Data("<html><body><p>Mislabeled</p></body></html>".utf8)),
        ], to: epubURL)
        let archive = try EPUBArchive(url: epubURL)
        let book = try EPUBParser.parse(archive: archive, fallbackTitle: "NoExt")
        let css = EPUBThemeCSS.build(theme: .sach, typography: .default, isMac: false)
        let handler = EPUBSchemeHandler(book: book, archive: archive, initialCSS: css)
        let webView = WKWebView()

        // 1. Parameterized extensionless XHTML and mislabeled `.xhtml` (`text/plain`) both render as HTML,
        // and the WKURLSchemeTask deallocates cleanly after finish (no retain cycle).
        weak var weakFinishedTask: FakeSchemeTask?
        for (path, marker) in [
            ("OEBPS/Text/chapter01", "Extensionless"),
            ("OEBPS/Text/mislabeled.xhtml", "Mislabeled"),
        ] {
            let task = try runHTMLSchemeRequest(handler: handler, webView: webView, path: path, expectedText: marker)
            if path == "OEBPS/Text/chapter01" {
                weakFinishedTask = task
            }
        }

        // 2. Stopped task also deallocates cleanly after queue drain
        weak var weakStoppedTask: FakeSchemeTask?
        do {
            let stopped = try FakeSchemeTask(url: XCTUnwrap(URL(string: "novels-epub://book/OEBPS/Text/chapter01")))
            weakStoppedTask = stopped
            handler.webView(webView, start: stopped)
            handler.webView(webView, stop: stopped)
        }

        let drainExp = expectation(description: "drain io and main queues")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { drainExp.fulfill() }
        wait(for: [drainExp], timeout: 2)
        XCTAssertNil(weakFinishedTask, "Finished scheme task leaked via retain cycle")
        XCTAssertNil(weakStoppedTask, "Stopped scheme task leaked via retain cycle")
    }

    private func runHTMLSchemeRequest(
        handler: EPUBSchemeHandler,
        webView: WKWebView,
        path: String,
        expectedText: String
    ) throws -> FakeSchemeTask {
        let exp = expectation(description: "serve \(path)")
        let task = try FakeSchemeTask(url: XCTUnwrap(URL(string: "novels-epub://book/\(path)")))
        task.onComplete = {
            XCTAssertTrue(task.didFinishCalled)
            let http = task.receivedResponse as? HTTPURLResponse
            XCTAssertEqual(http?.value(forHTTPHeaderField: "Content-Type"), "text/html; charset=utf-8")
            XCTAssertEqual(
                http?.value(forHTTPHeaderField: "Content-Security-Policy"),
                EPUBThemeCSS.contentSecurityPolicy
            )
            let body = String(data: task.receivedData, encoding: .utf8) ?? ""
            XCTAssertTrue(body.contains(expectedText))
            XCTAssertTrue(body.contains("novels-epub-theme"))
            exp.fulfill()
        }
        handler.webView(webView, start: task)
        wait(for: [exp], timeout: 2)
        task.onComplete = nil
        return task
    }
}

// swiftlint:enable trailing_comma
