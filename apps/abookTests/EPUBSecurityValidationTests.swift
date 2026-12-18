@testable import abook

// swiftlint:disable trailing_comma
import Foundation
import WebKit
import XCTest

@MainActor
final class EPUBSecurityValidationTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("epub-sec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testEncodedTraversalRejectedAndOfflineEPUBPolicyCompiles() async throws {
        // Post-decode parent traversal beyond archive root must be rejected
        XCTAssertNil(EPUBPathResolver.resolveReference("%2e%2e/%2e%2e/etc/passwd", relativeToBaseDir: "OEBPS"))
        XCTAssertNil(EPUBPathResolver.resolveReference("%2e%2e/secret.txt", relativeToBaseDir: ""))
        XCTAssertNil(EPUBPathResolver.resolveReference("https://evil.example/a.xhtml", relativeToBaseDir: "OEBPS"))
        XCTAssertEqual(
            EPUBPathResolver.resolveReference("../Styles/main.css#h1", relativeToBaseDir: "OEBPS/Text"),
            ResolvedEPUBReference(path: "OEBPS/Styles/main.css", fragment: "h1")
        )

        // Response-level check: EPUBSchemeHandler serves stripped chapter HTML with offline CSP header
        let (response, responseData) = try loadCSPTestChapterResponse()
        let httpResponse = try XCTUnwrap(response as? HTTPURLResponse)
        let csp = try XCTUnwrap(httpResponse.value(forHTTPHeaderField: "Content-Security-Policy"))
        for directive in [
            "default-src 'none'",
            "script-src 'none'",
            "connect-src 'none'",
            "frame-src 'none'",
            "base-uri 'none'",
        ] {
            XCTAssertTrue(csp.contains(directive), "Missing CSP directive: \(directive)")
        }
        let prepared = try XCTUnwrap(String(bytes: responseData, encoding: .utf8))
        XCTAssertFalse(prepared.contains("<base"))
        XCTAssertFalse(prepared.contains("http-equiv=\"refresh\""))
        XCTAssertFalse(prepared.contains("preconnect"))
        XCTAssertFalse(prepared.contains("<script"))

        let ruleId = "test-\(UUID().uuidString)"
        let ruleList = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: ruleId,
            encodedContentRuleList: EPUBOfflineContentRules.rulesJSON
        )
        XCTAssertNotNil(ruleList)
        try? await WKContentRuleListStore.default().removeContentRuleList(forIdentifier: ruleId)
    }

    private func loadCSPTestChapterResponse() throws -> (URLResponse, Data) {
        let chapterHTML = """
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch1</title>
        <base href="https://evil.example/"/>
        <meta http-equiv="refresh" content="0;url=https://evil.example/"/>
        <link rel="preconnect" href="https://evil.example/"/>
        </head><body><p>Hello</p></body></html>
        """
        let epubURL = tempDir.appendingPathComponent("csp-check.epub")
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "mimetype", data: Data("application/epub+zip".utf8)),
            .init(name: "META-INF/container.xml", data: Data("""
            <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
            <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """.utf8)),
            .init(name: "OEBPS/content.opf", data: Data("""
            <?xml version="1.0"?><package version="3.0" xmlns="http://www.idpf.org/2007/opf">
            <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>CSP</dc:title></metadata>
            <manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
            <spine><itemref idref="c1"/></spine></package>
            """.utf8)),
            .init(name: "OEBPS/ch1.xhtml", data: Data(chapterHTML.utf8)),
        ], to: epubURL)
        let archive = try EPUBArchive(url: epubURL)
        let book = try EPUBParser.parse(archive: archive, fallbackTitle: "CSP")
        let encodedPath = EPUBPathResolver.encodeArchivePathForScheme("OEBPS/ch1.xhtml")
        let chapterURL = try XCTUnwrap(URL(string: "\(EPUBSchemeHandler.scheme)://book/\(encodedPath)"))
        return try EPUBSchemeHandler.loadResource(
            url: chapterURL,
            book: book,
            archive: archive,
            spineMediaTypesByPath: ["OEBPS/ch1.xhtml": "application/xhtml+xml"],
            css: "body { color: #111; }",
            fontBundle: .main
        ).get()
    }

    func testArchiveRejectsHygieneTraversalDeflateOversizeAndSpoofedHeaderSize() throws {
        // Hygiene entry containing path traversal must still be rejected
        let hygieneTravURL = tempDir.appendingPathComponent("hygiene-trav.epub")
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "__MACOSX/../../escape.txt", data: Data("x".utf8)),
        ], to: hygieneTravURL)
        XCTAssertThrowsError(try EPUBArchive(url: hygieneTravURL)) { error in
            XCTAssertEqual(error as? EPUBError, .unsafePath)
        }

        // Real DEFLATE archive whose compressed size is tiny (<1000 bytes) but inflated size exceeds limit
        let deflateURL = tempDir.appendingPathComponent("deflate-big.epub")
        try EPUBTestZIPBuilder.writeDeflatedZIP(entries: [
            (name: "OEBPS/huge.xhtml", data: Data(repeating: 0x41, count: 50000)),
        ], to: deflateURL)
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: deflateURL.path)[.size] as? Int) ?? 0
        XCTAssertLessThan(fileSize, 1000)
        let deflateArchive = try EPUBArchive(
            url: deflateURL,
            maxSingleEntryBytes: 10000,
            maxTotalUncompressedBytes: 10000
        )
        XCTAssertThrowsError(try deflateArchive.validateAllEntries()) { error in
            XCTAssertEqual(error as? EPUBError, .archiveTooLarge)
        }

        // Spoofed header declaring 100 bytes (< 5000 cap) while DEFLATE stream inflates to 20,000 bytes
        let spoofURL = tempDir.appendingPathComponent("spoofed-deflate.epub")
        try EPUBTestZIPBuilder.writeDeflatedZIP(entries: [
            (name: "OEBPS/ch1.xhtml", data: Data(repeating: 0x42, count: 20000)),
        ], to: spoofURL)
        try EPUBTestZIPBuilder.patchSingleEntryDeclaredUncompressedSize(in: spoofURL, to: 100)
        let spoofArchive = try EPUBArchive(
            url: spoofURL,
            maxSingleEntryBytes: 5000,
            maxTotalUncompressedBytes: 5000
        )
        XCTAssertThrowsError(try spoofArchive.validateAllEntries()) { error in
            XCTAssertEqual(error as? EPUBError, .archiveTooLarge)
        }
    }

    func testStrictEncryptionXMLFailClosedOnMalformedEmptyRootAndUnexpectedStructures() throws {
        let malformedPayloads: [(String, Data)] = [
            ("empty", Data()),
            ("empty-root", Data("<encryption xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"/>".utf8)),
            ("plain-text", Data("not xml at all".utf8)),
            ("truncated", Data("<encryption xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><enc".utf8)),
            ("wrong-root", Data("<other xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"/>".utf8)),
            ("duplicate-method", Data("""
            <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                        xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
              <enc:EncryptedData>
                <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
                <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>
                <enc:CipherData><enc:CipherReference URI="OEBPS/Fonts/Book.ttf"/></enc:CipherData>
              </enc:EncryptedData>
            </encryption>
            """.utf8)),
            ("extra-keyinfo", Data("""
            <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                        xmlns:enc="http://www.w3.org/2001/04/xmlenc#"
                        xmlns:ds="http://www.w3.org/2000/09/xmldsig#">
              <enc:EncryptedData>
                <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
                <ds:KeyInfo/>
                <enc:CipherData><enc:CipherReference URI="OEBPS/Fonts/Book.ttf"/></enc:CipherData>
              </enc:EncryptedData>
            </encryption>
            """.utf8)),
        ]

        for (label, payload) in malformedPayloads {
            XCTAssertThrowsError(try parseBookWithEncryption(label: label, payload: payload), label) { error in
                XCTAssertEqual(error as? EPUBError, .drmProtected, label)
            }
        }
    }

    func testEncryptionRejectsSpineChapterSpoofedAsFontMIME() throws {
        let spoofOPF = """
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Spoof</dc:title></metadata>
          <manifest>
            <item id="ch1" href="ch1.ttf" media-type="font/ttf"/>
          </manifest>
          <spine><itemref idref="ch1"/></spine>
        </package>
        """
        let spoofEnc = """
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                    xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
            <enc:CipherData><enc:CipherReference URI="ch1.ttf"/></enc:CipherData>
          </enc:EncryptedData>
        </encryption>
        """
        let spoofURL = tempDir.appendingPathComponent("spoof-spine.epub")
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "content.opf", data: Data(spoofOPF.utf8)),
            .init(name: "ch1.ttf", data: Data("<p>Chapter</p>".utf8)),
            .init(name: "META-INF/encryption.xml", data: Data(spoofEnc.utf8)),
        ], to: spoofURL)
        let spoofArchive = try EPUBArchive(url: spoofURL)
        XCTAssertThrowsError(try EPUBParser.parse(archive: spoofArchive, fallbackTitle: "Spoof")) { error in
            XCTAssertEqual(error as? EPUBError, .drmProtected)
        }
    }

    func testEncryptionXMLAcceptsUTF8AndUTF16FontObfuscation() throws {
        let validXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                    xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
            <enc:CipherData><enc:CipherReference URI="OEBPS/Fonts/Book.ttf"/></enc:CipherData>
          </enc:EncryptedData>
        </encryption>
        """
        let utf16Body = validXML.replacingOccurrences(of: "UTF-8", with: "UTF-16")
        for (label, payload) in [
            ("utf8", Data(validXML.utf8)),
            ("utf16le", encodeUTF16(utf16Body, bigEndian: false)),
            ("utf16be", encodeUTF16(utf16Body, bigEndian: true)),
        ] {
            let book = try parseBookWithEncryption(label: "ok-\(label)", payload: payload)
            XCTAssertEqual(book.obfuscatedFontPaths, ["OEBPS/Fonts/Book.ttf"], label)
        }
    }

    func testDeeplyNestedTOCFallsBackToEmptyWithoutCrashing() throws {
        var openTags = ""
        var closeTags = ""
        for level in 0 ..< 40 {
            openTags += "<navPoint id=\"n\(level)\"><navLabel><text>L\(level)</text></navLabel>"
                + "<content src=\"ch1.xhtml\"/>"
            closeTags += "</navPoint>"
        }
        let ncx = "<ncx xmlns=\"http://www.daisy.org/z3986/2005/ncx/\"><navMap>\(openTags)\(closeTags)</navMap></ncx>"
        let opf = """
        <package version="2.0" xmlns="http://www.idpf.org/2007/opf">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Deep NCX</dc:title></metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine toc="ncx"><itemref idref="ch1"/></spine>
        </package>
        """
        let url = tempDir.appendingPathComponent("deep-ncx.epub")
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "content.opf", data: Data(opf.utf8)),
            .init(name: "toc.ncx", data: Data(ncx.utf8)),
            .init(name: "ch1.xhtml", data: Data("<p>Ok</p>".utf8)),
        ], to: url)
        let archive = try EPUBArchive(url: url)
        let book = try EPUBParser.parse(archive: archive, fallbackTitle: "Deep")
        XCTAssertEqual(book.spine.count, 1)
        XCTAssertTrue(book.toc.isEmpty)

        var navOpen = ""
        var navClose = ""
        for level in 0 ..< 40 {
            navOpen += "<ol><li><a href=\"ch1.xhtml\">L\(level)</a>"
            navClose += "</li></ol>"
        }
        let navDoc = "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">"
            + "<body><nav epub:type=\"toc\">\(navOpen)\(navClose)</nav></body></html>"
        let epub3OPF = """
        <package version="3.0" xmlns="http://www.idpf.org/2007/opf">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Deep Nav</dc:title></metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine><itemref idref="ch1"/></spine>
        </package>
        """
        let navURL = tempDir.appendingPathComponent("deep-nav.epub")
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "content.opf", data: Data(epub3OPF.utf8)),
            .init(name: "nav.xhtml", data: Data(navDoc.utf8)),
            .init(name: "ch1.xhtml", data: Data("<p>Ok</p>".utf8)),
        ], to: navURL)
        let navArchive = try EPUBArchive(url: navURL)
        let navBook = try EPUBParser.parse(archive: navArchive, fallbackTitle: "Deep Nav")
        XCTAssertEqual(navBook.spine.count, 1)
        XCTAssertTrue(navBook.toc.isEmpty)
    }

    func testDecodeTextPreservesCP1252AndSupportsUTF16WithBOM() {
        let cp1252Data = Data([0x63, 0x61, 0x66, 0xE9])
        XCTAssertEqual(EPUBParser.decodeText(cp1252Data), "café")

        let utf16LE = encodeUTF16("Hello", bigEndian: false)
        XCTAssertEqual(EPUBParser.decodeText(utf16LE), "Hello")

        let utf16BE = encodeUTF16("Hello", bigEndian: true)
        XCTAssertEqual(EPUBParser.decodeText(utf16BE), "Hello")
    }

    private func encodeUTF16(_ text: String, bigEndian: Bool) -> Data {
        let bom: [UInt8] = bigEndian ? [0xFE, 0xFF] : [0xFF, 0xFE]
        let body = text.utf16.flatMap { unit -> [UInt8] in
            bigEndian ? [UInt8(unit >> 8), UInt8(unit & 0xFF)] : [UInt8(unit & 0xFF), UInt8(unit >> 8)]
        }
        return Data(bom + body)
    }

    private func parseBookWithEncryption(label: String, payload: Data) throws -> EPUBBook {
        let url = tempDir.appendingPathComponent("enc-\(label).epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: url, extraEntries: [
            .init(name: "META-INF/encryption.xml", data: payload),
            .init(name: "OEBPS/Fonts/Book.ttf", data: Data([0, 1, 2, 3])),
        ])
        let archive = try EPUBArchive(url: url)
        return try EPUBParser.parse(archive: archive, fallbackTitle: label)
    }
}

extension EPUBSecurityValidationTests {
    func testEPUBHighlightBridgeProjectsInlineNodesAndRendersMarks() async throws {
        let prefix63 = String(repeating: "a", count: 63)
        let html = """
        <!doctype html><html><body>\
        <p><em>alpha</em> <strong>beta</strong></p>\
        <p>\(prefix63)😀 tail</p>\
        </body></html>
        """
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let nav = EPUBBridgeNavDelegate()
        webView.navigationDelegate = nav
        try await nav.load(html: html, in: webView)

        let script = """
        (function() {
          \(epubSearchBridgeScript)
          \(epubHighlightBridgeScript)
          var ps = document.querySelectorAll('p');
          var r1 = document.createRange();
          r1.selectNodeContents(ps[0]);
          var p1 = projectSelectionRange(r1);
          var r2 = document.createRange();
          r2.selectNodeContents(ps[1]);
          var p2 = projectSelectionRange(r2);
          var rCross = document.createRange();
          rCross.setStart(ps[0].querySelector('strong').firstChild, 0);
          rCross.setEnd(ps[1].firstChild, 4);
          var pCross = projectSelectionRange(rCross);
          applyHighlightsInternal([
            { id: 'h1', utf16Start: p1.utf16Start, utf16Length: p1.utf16Length, witness: p1.witness },
            { id: 'h2', utf16Start: p2.utf16Start, utf16Length: p2.utf16Length, witness: p2.witness }
          ]);
          function markText(id) {
            var nodes = document.querySelectorAll('mark.abook-hl[data-hl-id="' + id + '"]');
            return Array.prototype.map.call(nodes, function(m) { return m.textContent; }).join('');
          }
          var h1Text = markText('h1');
          var h2Count = document.querySelectorAll('mark.abook-hl[data-hl-id="h2"]').length;
          applyHighlightsInternal([
            { id: 'hc', utf16Start: pCross.utf16Start, utf16Length: pCross.utf16Length, witness: pCross.witness }
          ]);
          var crossMarks = markText('hc');
          var projAfter = buildProjectedMap().fullText;
          unwrapAppHighlights();
          return {
            h1Text: h1Text,
            h2Witness: p2.witness,
            h2Count: h2Count,
            crossMarks: crossMarks,
            projectedText: projAfter,
            marksAfterUnwrap: document.querySelectorAll('mark.abook-hl').length
          };
        })();
        """
        let raw = try await webView.evaluateJavaScript(script)
        let dict = try XCTUnwrap(raw as? [String: Any])
        XCTAssertEqual(dict["projectedText"] as? String, EPUBTextProjection.projectHTMLString(html))
        XCTAssertEqual(dict["h1Text"] as? String, "alpha beta")
        XCTAssertEqual(dict["h2Witness"] as? String, prefix63)
        XCTAssertEqual(dict["h2Count"] as? Int, 1)
        XCTAssertEqual(dict["crossMarks"] as? String, "betaaaaa")
        XCTAssertEqual(dict["marksAfterUnwrap"] as? Int, 0)
    }
}

private final class EPUBBridgeNavDelegate: NSObject, WKNavigationDelegate {
    private var cont: CheckedContinuation<Void, Error>?

    func load(html: String, in webView: WKWebView) async throws {
        try await withCheckedThrowingContinuation { cont in
            self.cont = cont
            webView.loadHTMLString(html, baseURL: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        cont?.resume()
        cont = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        cont?.resume(throwing: error)
        cont = nil
    }
}

// swiftlint:enable trailing_comma
