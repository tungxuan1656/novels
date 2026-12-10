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
final class EPUBSchemeHandlerTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("epub-scheme-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testSchemeHandlerRejectsObfuscatedFontsAndUnlistedBundleAssets() throws {
        let fontObfXML = """
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                    xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
            <enc:CipherData><enc:CipherReference URI="OEBPS/Fonts/Book.ttf"/></enc:CipherData>
          </enc:EncryptedData>
        </encryption>
        """
        let epubURL = tempDir.appendingPathComponent("scheme-sec.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, extraEntries: [
            .init(name: "META-INF/encryption.xml", data: Data(fontObfXML.utf8)),
            .init(name: "OEBPS/Fonts/Book.ttf", data: Data([1, 2, 3, 4])),
        ])
        let archive = try EPUBArchive(url: epubURL)
        let book = try EPUBParser.parse(archive: archive, fallbackTitle: "Scheme")
        let css = EPUBThemeCSS.build(theme: .sach, typography: .default, isMac: false)
        let handler = EPUBSchemeHandler(book: book, archive: archive, initialCSS: css)
        let webView = WKWebView()

        // Obfuscated font requested with different casing -> rejected
        let obfExp = expectation(description: "obfuscated font rejected")
        let obfTask = try FakeSchemeTask(url: XCTUnwrap(URL(string: "novels-epub://book/OEBPS/FONTS/BOOK.TTF")))
        obfTask.onComplete = { obfExp.fulfill() }
        handler.webView(webView, start: obfTask)
        wait(for: [obfExp], timeout: 2)
        XCTAssertNotNil(obfTask.failedError)
        XCTAssertFalse(obfTask.didFinishCalled)

        // Non-whitelisted bundle file (e.g. Info.plist) requested via novels-epub://fonts/ -> rejected
        let plistExp = expectation(description: "non-whitelisted bundle asset rejected")
        let plistTask = try FakeSchemeTask(url: XCTUnwrap(URL(string: "novels-epub://fonts/Info.plist")))
        plistTask.onComplete = { plistExp.fulfill() }
        handler.webView(webView, start: plistTask)
        wait(for: [plistExp], timeout: 2)
        XCTAssertNotNil(plistTask.failedError)
        XCTAssertFalse(plistTask.didFinishCalled)
    }

    func testSchemeHandlerPreservesLiteralPercentAndStopsSafely() throws {
        let epubURL = tempDir.appendingPathComponent("scheme-pct.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, extraEntries: [
            .init(name: "OEBPS/Text/50%_off.xhtml", data: Data("<p>Half</p>".utf8)),
            .init(name: "OEBPS/Text/a%20b.xhtml", data: Data("<p>Literal20</p>".utf8)),
        ])
        let archive = try EPUBArchive(url: epubURL)
        let book = try EPUBParser.parse(archive: archive, fallbackTitle: "Percent")
        let css = EPUBThemeCSS.build(theme: .sach, typography: .default, isMac: false)
        let handler = EPUBSchemeHandler(book: book, archive: archive, initialCSS: css)
        let webView = WKWebView()

        for (canonical, marker) in [
            ("OEBPS/Text/50%_off.xhtml", "Half"),
            ("OEBPS/Text/a%20b.xhtml", "Literal20"),
        ] {
            let encoded = EPUBPathResolver.encodeArchivePathForScheme(canonical)
            _ = try runHTMLSchemeRequest(handler: handler, webView: webView, path: encoded, expectedText: marker)
        }

        let stoppedTask = try FakeSchemeTask(url: XCTUnwrap(URL(string: "novels-epub://book/OEBPS/Text/ch1.xhtml")))
        handler.webView(webView, start: stoppedTask)
        handler.webView(webView, stop: stoppedTask)
        let settleExp = expectation(description: "io queue drains")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { settleExp.fulfill() }
        wait(for: [settleExp], timeout: 2)
        XCTAssertEqual(stoppedTask.callbackCount, 0)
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
