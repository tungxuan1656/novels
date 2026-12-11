import Foundation
@testable import novels
import WebKit
import XCTest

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
          <title/>
          <script src="book.js"/>
          <base href="./" title="A > B" />
          <meta title="x > y" http-equiv="refresh" content="0;url=ch2.xhtml">
          <link rel="dns-prefetch" href="//evil.test">
          <link rel="preconnect" href="https://evil.test">
          <link rel="stylesheet" href="../Styles/local.css">
        </head>
        <body><a id="n1"/><b>Đậm</b> <i>Nghiêng</i><div/><table><tr><td>Ô</td></tr></table></body></html>
        """
        let css = EPUBThemeCSS.build(theme: .dem, typography: .default, isMac: false)
        let prepared = try XCTUnwrap(String(
            data: EPUBHTMLPreparer.prepareChapterHTML(Data(raw.utf8), css: css),
            encoding: .utf8
        ))
        XCTAssertTrue(prepared.contains("<title></title>"))
        XCTAssertTrue(prepared.contains("<script src=\"book.js\"></script>"))
        XCTAssertTrue(prepared.contains("<a id=\"n1\"></a>"))
        XCTAssertTrue(prepared.contains("<div></div>"))
        XCTAssertTrue(prepared.contains("<b>Đậm</b>"))
        XCTAssertTrue(prepared.contains("<table><tr><td>Ô</td></tr></table>"))
        XCTAssertTrue(prepared.contains("../Styles/local.css"))
        XCTAssertFalse(prepared.lowercased().contains("http-equiv=\"refresh\""))
        XCTAssertFalse(prepared.lowercased().contains("dns-prefetch"))
        XCTAssertFalse(prepared.lowercased().contains("preconnect"))
        XCTAssertFalse(prepared.contains("B\" />"))
        XCTAssertFalse(prepared.lowercased().contains("<base"))
    }

    func testThemeCSSCoversAllFiveThemes() {
        for theme in ReadingTheme.allCases {
            let macCSS = EPUBThemeCSS.build(theme: theme, typography: .default, isMac: true)
            let iosCSS = EPUBThemeCSS.build(theme: theme, typography: .default, isMac: false)
            let palette = EPUBThemeCSS.palette(for: theme)
            XCTAssertTrue(macCSS.contains(palette.background))
            XCTAssertTrue(macCSS.contains(palette.textPrimary))
            XCTAssertTrue(macCSS.contains("scroll-padding-top: 72px !important;"))
            let expectedFontSize = String(format: "%.1f", TypographySetting.default.fontSize)
            XCTAssertTrue(macCSS
                .contains(
                    "html {\n  background-color: var(--novels-bg) !important;\n  color: var(--novels-fg) !important;\n  font-size: \(expectedFontSize)px !important;"
                ))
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
            XCTAssertFalse(iosCSS.contains("text-align: left !important;"))
            XCTAssertFalse(iosCSS.contains("text-align: justify !important;"))
        }

        let leftCSS = EPUBThemeCSS.build(
            theme: .sach,
            typography: .default,
            isMac: false,
            textAlignment: .left
        )
        XCTAssertTrue(leftCSS.contains(":root [data-novels-prose] {\n  text-align: left !important;"))
        XCTAssertFalse(leftCSS.contains("text-align: justify !important;"))

        let justifiedCSS = EPUBThemeCSS.build(
            theme: .sach,
            typography: .default,
            isMac: false,
            textAlignment: .justified
        )
        XCTAssertTrue(justifiedCSS.contains(":root [data-novels-prose] {\n  text-align: justify !important;"))
        XCTAssertFalse(justifiedCSS.contains("text-align: left !important;"))
    }

    func testWebKitAlignmentPreservesSpecialBlocksAndAlignsDivProse() async throws {
        let world = WKContentWorld.world(name: "test.novels.epubAlignment.\(UUID().uuidString)")
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(WKUserScript(
            source: epubBridgeUserScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: world
        ))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        let waiter = WebViewFinishWaiter()
        webView.navigationDelegate = waiter

        let originalCSS = EPUBThemeCSS.build(theme: .sach, typography: .default, isMac: false, textAlignment: .original)
        let leftCSS = EPUBThemeCSS.build(theme: .sach, typography: .default, isMac: false, textAlignment: .left)
        let justifiedCSS = EPUBThemeCSS.build(
            theme: .sach, typography: .default, isMac: false, textAlignment: .justified
        )
        let html = try XCTUnwrap(String(
            data: EPUBHTMLPreparer.prepareChapterHTML(Data(Self.alignmentFixtureHTML.utf8), css: justifiedCSS),
            encoding: .utf8
        ))
        try await waiter.load(html: html, in: webView)
        _ = try await Self.evalJS("window.__novelsBridge.init(1, 0, null); true;", in: webView, world: world)

        let justified = try await Self.readTextAligns(in: webView, world: world)
        XCTAssertEqual(justified["plainP"], "justify")
        XCTAssertEqual(justified["proseP"], "justify")
        XCTAssertEqual(justified["proseDiv"], "justify")
        XCTAssertEqual(justified["quoteP"], "justify")
        XCTAssertEqual(justified["poemP"], "center")
        XCTAssertEqual(justified["centerP"], "center")
        XCTAssertEqual(justified["inlineRight"], "right")
        XCTAssertEqual(justified["quoteAttr"], "right")
        XCTAssertEqual(justified["cellP"], "center")
        XCTAssertNotEqual(justified["listPre"], "justify")
        XCTAssertNotEqual(justified["ddCaption"], "justify")
        XCTAssertEqual(justified["listLeaf"], "justify")

        try await Self.applyStyle(leftCSS, in: webView, world: world)
        let left = try await Self.readTextAligns(in: webView, world: world)
        XCTAssertEqual(left["plainP"], "left")
        XCTAssertEqual(left["proseP"], "left")
        XCTAssertEqual(left["proseDiv"], "left")
        XCTAssertEqual(left["quoteP"], "left")
        XCTAssertEqual(left["poemP"], "center")
        XCTAssertEqual(left["centerP"], "center")
        XCTAssertEqual(left["inlineRight"], "right")
        XCTAssertEqual(left["quoteAttr"], "right")
        XCTAssertEqual(left["cellP"], "center")
        XCTAssertEqual(left["listLeaf"], "left")

        try await Self.applyStyle(originalCSS, in: webView, world: world)
        let restored = try await Self.readTextAligns(in: webView, world: world)
        XCTAssertNotEqual(restored["plainP"], "justify")
        XCTAssertEqual(restored["proseP"], "justify")
        XCTAssertNotEqual(restored["proseDiv"], "justify")
        XCTAssertEqual(restored["poemP"], "center")
        XCTAssertEqual(restored["quoteAttr"], "right")
        XCTAssertEqual(restored["cellP"], "center")
    }

    func testSettingsStorePersistsAndSanitizesEPUBTextAlignment() {
        let store = SettingsStore(userDefaults: defaults)
        XCTAssertEqual(store.epubTextAlignment, .original)

        store.epubTextAlignment = .justified
        store.save()

        let reloaded = SettingsStore(userDefaults: defaults)
        XCTAssertEqual(reloaded.epubTextAlignment, .justified)

        defaults.set("right", forKey: DefaultsKeys.epubTextAlignment)
        let sanitized = SettingsStore(userDefaults: defaults)
        XCTAssertEqual(sanitized.epubTextAlignment, .original)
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

        // Navigate to next linear chapter -> position stays on previous chapter until ready
        viewModel.goNext()
        XCTAssertEqual(viewModel.spineIndex, 1)
        let gen2 = viewModel.loadGeneration
        XCTAssertNotEqual(gen2, gen1)
        XCTAssertEqual(progressStore.position(for: staged.book)?.spineIndex, 0)
        XCTAssertEqual(progressStore.position(for: staged.book)?.scrollProgress ?? -1, 0.75, accuracy: 0.001)

        // Ready commits destination; stale generation callback ignored
        viewModel.handleBridgeReady(generation: gen2, progress: 0)
        viewModel.handleBridgeScroll(generation: gen1, progress: 0.99) // stale from gen1!
        viewModel.flushProgress()
        XCTAssertEqual(progressStore.position(for: staged.book)?.spineIndex, 1)
        XCTAssertEqual(progressStore.position(for: staged.book)?.scrollProgress ?? -1, 0, accuracy: 0.001)

        // Prev/Next skips linear="no" (spineIndex 2), while navigateTo opens it directly
        XCTAssertFalse(viewModel.canGoNext)
        viewModel.navigateTo(spineIndex: 2, fragment: "n1")
        XCTAssertEqual(viewModel.spineIndex, 2)

        // Active-generation load failure preserves last good position; retry + ready saves anchor offset
        let gen3 = viewModel.loadGeneration
        viewModel.handleChapterLoadFailure(generation: gen1, message: "Stale")
        XCTAssertNil(viewModel.chapterLoadError)
        viewModel.handleChapterLoadFailure(generation: gen3, message: "Không thể hiển thị chương này")
        XCTAssertEqual(viewModel.chapterLoadError, "Không thể hiển thị chương này")
        XCTAssertEqual(progressStore.position(for: staged.book)?.spineIndex, 1)
        viewModel.retryCurrentChapter()
        XCTAssertNil(viewModel.chapterLoadError)
        XCTAssertEqual(viewModel.loadGeneration, gen3 + 1)
        viewModel.handleBridgeReady(generation: gen3 + 1, progress: 0.33)
        XCTAssertEqual(progressStore.position(for: staged.book)?.spineIndex, 2)
        XCTAssertEqual(progressStore.position(for: staged.book)?.scrollProgress ?? -1, 0.33, accuracy: 0.001)
    }
}

extension EPUBReaderCoreTests {
    func testWebKitHorizontalScrollDetectionDistinguishesOverflowingBlocks() async throws {
        let world = WKContentWorld.world(name: "test.novels.epubSwipe.\(UUID().uuidString)")
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(WKUserScript(
            source: epubBridgeUserScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: world
        ))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        let waiter = WebViewFinishWaiter()
        webView.navigationDelegate = waiter

        let css = EPUBThemeCSS.build(theme: .sach, typography: .default, isMac: false)
        let html = try XCTUnwrap(String(
            data: EPUBHTMLPreparer.prepareChapterHTML(Data(Self.horizontalScrollFixtureHTML.utf8), css: css),
            encoding: .utf8
        ))
        try await waiter.load(html: html, in: webView)
        _ = try await Self.evalJS("window.__novelsBridge.init(1, 0, null); true;", in: webView, world: world)

        let results = try await Self.readSwipeBlockStates(in: webView, world: world)
        XCTAssertEqual(results["prose"], false)
        XCTAssertEqual(results["proseText"], false)
        XCTAssertEqual(results["narrowCell"], false)
        XCTAssertEqual(results["wideCell"], true)
        XCTAssertEqual(results["wideCellText"], true)
        XCTAssertEqual(results["shortCode"], false)
        XCTAssertEqual(results["wideCode"], true)
        XCTAssertEqual(results["customWide"], true)
    }

    func testReaderViewModelSwipeBlockIsGenerationGatedAndResetsOnNavigate() throws {
        let epubURL = tempDir.appendingPathComponent("swipe.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL)
        let repo = FileEPUBRepository(root: tempDir.appendingPathComponent("epubs-swipe", isDirectory: true))
        let staged = try repo.stageImport(from: epubURL)
        try repo.commitImport(staged)

        let viewModel = EPUBReaderViewModel(
            bookId: staged.book.id,
            repository: repo,
            progressStore: EPUBProgressStore(defaults: defaults)
        )
        viewModel.loadBookIfNeeded()
        let gen1 = viewModel.loadGeneration
        XCTAssertFalse(viewModel.isHorizontalSwipeBlocked)
        viewModel.handleBridgeSwipeBlocked(generation: gen1, isBlocked: true)
        XCTAssertTrue(viewModel.isHorizontalSwipeBlocked)
        viewModel.handleBridgeSwipeBlocked(generation: gen1 - 1, isBlocked: false)
        XCTAssertTrue(viewModel.isHorizontalSwipeBlocked)
        viewModel.goNext()
        XCTAssertFalse(viewModel.isHorizontalSwipeBlocked)
        viewModel.handleBridgeSwipeBlocked(generation: gen1, isBlocked: true)
        XCTAssertFalse(viewModel.isHorizontalSwipeBlocked)
    }
}

private extension EPUBReaderCoreTests {
    static let alignmentFixtureHTML = """
    <html><head><style>
      p.prose { text-align: justify; }
      .poem { text-align: center; }
      .center { text-align: center; }
      .attr { text-align: right; }
    </style></head><body>
      <p id="plainP">Đoạn văn mặc định</p>
      <p id="proseP" class="prose">Đoạn văn theo class justify</p>
      <div id="proseDiv">Đoạn văn viết bằng div</div>
      <div class="poem"><p id="poemP">Dòng thơ căn giữa</p></div>
      <p id="centerP" class="center">Đoạn căn giữa theo class</p>
      <p id="inlineRight" style="text-align: right">— Tác giả</p>
      <blockquote>
        <p id="quoteP">Lời trích dẫn</p>
        <p id="quoteAttr" class="attr">— Nguồn trích dẫn</p>
      </blockquote>
      <table><tr><td style="text-align: center"><p id="cellP">Ô bảng căn giữa</p></td></tr></table>
      <ul>
        <li id="listLeaf">Mục danh sách đơn</li>
        <li>Mục chứa mã<pre id="listPre">let x = 1</pre></li>
      </ul>
      <dl><dd>Chú giải<figure><figcaption id="ddCaption">Chú thích ảnh</figcaption></figure></dd></dl>
    </body></html>
    """

    static let horizontalScrollFixtureHTML = """
    <html><head></head><body>
      <p id="prose">Đoạn văn bình thường trong chương sách</p>
      <table><tr><td id="narrowCell">Ngắn</td><td>Gọn</td></tr></table>
      <table><tr><td id="wideCell" style="min-width: 700px">Bảng rất rộng vượt khung</td><td>Cột 2</td></tr></table>
      <pre><code id="shortCode">let x = 1</code></pre>
      <pre><code id="wideCode">\(String(repeating: "a", count: 140))</code></pre>
      <div style="overflow-x: auto"><div id="customWide" style="width: 700px">Khối cuộn ngang tùy chỉnh</div></div>
    </body></html>
    """

    static func readSwipeBlockStates(in webView: WKWebView, world: WKContentWorld) async throws -> [String: Bool] {
        let script = """
        (function() {
          const check = window.__novelsBridge.isHorizontallyScrollable;
          return {
            prose: check(document.getElementById('prose')),
            proseText: check(document.getElementById('prose').firstChild),
            narrowCell: check(document.getElementById('narrowCell')),
            wideCell: check(document.getElementById('wideCell')),
            wideCellText: check(document.getElementById('wideCell').firstChild),
            shortCode: check(document.getElementById('shortCode')),
            wideCode: check(document.getElementById('wideCode')),
            customWide: check(document.getElementById('customWide'))
          };
        })()
        """
        let raw = try await evalJS(script, in: webView, world: world)
        return try XCTUnwrap(raw as? [String: Bool])
    }

    static func evalJS(_ script: String, in webView: WKWebView, world: WKContentWorld) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script, in: nil, in: world) { result in
                continuation.resume(with: result.map { Optional($0) })
            }
        }
    }

    static func applyStyle(_ css: String, in webView: WKWebView, world: WKContentWorld) async throws {
        let data = try JSONEncoder().encode(css)
        let literal = try XCTUnwrap(String(data: data, encoding: .utf8))
        _ = try await evalJS("window.__novelsBridge.applyStyle(\(literal)); true;", in: webView, world: world)
    }

    static func readTextAligns(in webView: WKWebView, world: WKContentWorld) async throws -> [String: String] {
        let script = """
        (function() {
          const ids = [
            'plainP','proseP','proseDiv','poemP','centerP',
            'inlineRight','quoteP','quoteAttr','cellP',
            'listLeaf','listPre','ddCaption'
          ];
          const out = {};
          for (const id of ids) {
            out[id] = window.getComputedStyle(document.getElementById(id)).textAlign;
          }
          return out;
        })()
        """
        let raw = try await evalJS(script, in: webView, world: world)
        return try XCTUnwrap(raw as? [String: String])
    }
}

@MainActor
private final class WebViewFinishWaiter: NSObject, WKNavigationDelegate {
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
