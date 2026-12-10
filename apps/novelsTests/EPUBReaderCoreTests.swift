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
        }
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
