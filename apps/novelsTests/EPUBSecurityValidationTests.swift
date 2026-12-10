// swiftlint:disable trailing_comma
import Foundation
@testable import novels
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

    func testArchiveRejectsCorruptTailEntryEncryptedFlagHygieneTraversalAndDeflateOversize() throws {
        // Corrupt tail local header after valid EPUB prefix must be rejected (ZIPFoundation iterator stops early)
        let corruptTailURL = tempDir.appendingPathComponent("corrupt-tail.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: corruptTailURL, extraEntries: [
            .init(name: "OEBPS/tail.txt", data: Data("tail".utf8), corruptLocalHeader: true),
        ])
        XCTAssertThrowsError(try EPUBArchive(url: corruptTailURL)) { error in
            XCTAssertEqual(error as? EPUBError, .invalidArchive)
        }

        // ZIP-level encrypted entry flag (bit 0) must be rejected as DRM
        let encryptedEntryURL = tempDir.appendingPathComponent("zip-enc.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: encryptedEntryURL, extraEntries: [
            .init(name: "OEBPS/secret.txt", data: Data("secret".utf8), overrideFlags: 0x0801),
        ])
        XCTAssertThrowsError(try EPUBArchive(url: encryptedEntryURL)) { error in
            XCTAssertEqual(error as? EPUBError, .drmProtected)
        }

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
        let compressible = Data(repeating: 0x41, count: 50000)
        try EPUBTestZIPBuilder.writeDeflatedZIP(entries: [
            (name: "OEBPS/huge.xhtml", data: compressible),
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
    }

    func testStrictEncryptionXMLFailClosedOnMalformedAndUnexpectedStructures() throws {
        let malformedPayloads: [(String, Data)] = [
            ("empty", Data()),
            ("empty-root", Data("<encryption xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"/>".utf8)),
            ("bare-doctype", Data("""
            <!DOCTYPE encryption>
            <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                        xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
              <enc:EncryptedData>
                <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
                <enc:CipherData><enc:CipherReference URI="OEBPS/Fonts/Book.ttf"/></enc:CipherData>
              </enc:EncryptedData>
            </encryption>
            """.utf8)),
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
            let url = tempDir.appendingPathComponent("enc-\(label).epub")
            try EPUBTestZIPBuilder.writeSimpleEPUB3(to: url, extraEntries: [
                .init(name: "META-INF/encryption.xml", data: payload),
                .init(name: "OEBPS/Fonts/Book.ttf", data: Data([0, 1, 2, 3])),
            ])
            let archive = try EPUBArchive(url: url)
            XCTAssertThrowsError(try EPUBParser.parse(archive: archive, fallbackTitle: label), label) { error in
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

        // EPUB 3 deep nav.xhtml (40 nested <ol><li> levels) also falls back cleanly without crashing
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

        let utf16LE = Data([0xFF, 0xFE]) + Data("Hello".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        XCTAssertEqual(EPUBParser.decodeText(utf16LE), "Hello")

        let utf16BE = Data([0xFE, 0xFF]) + Data("Hello".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
        XCTAssertEqual(EPUBParser.decodeText(utf16BE), "Hello")
    }

    func testEncryptionXMLAcceptsStrictUTF8AndUTF16AndRejectsUTF32OrMismatchedEncoding() throws {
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
        let validCases: [(String, Data)] = [
            ("utf8", Data(validXML.utf8)),
            ("utf16le", encodeUTF16(utf16Body, bigEndian: false)),
            ("utf16be", encodeUTF16(utf16Body, bigEndian: true)),
        ]
        for (label, payload) in validCases {
            let book = try parseBookWithEncryption(label: "ok-\(label)", payload: payload)
            XCTAssertEqual(book.obfuscatedFontPaths, ["OEBPS/Fonts/Book.ttf"], label)
        }

        // UTF-32BE without BOM + bare DOCTYPE, UTF-16LE + bare DOCTYPE, and ISO-8859-1 prolog must all fail closed
        let doctypeXML = "<!DOCTYPE encryption>" + validXML.replacingOccurrences(
            of: "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n",
            with: ""
        )
        let utf32BE = Data(doctypeXML.unicodeScalars.flatMap { scalar -> [UInt8] in
            let code = scalar.value
            return [
                UInt8((code >> 24) & 0xFF),
                UInt8((code >> 16) & 0xFF),
                UInt8((code >> 8) & 0xFF),
                UInt8(code & 0xFF),
            ]
        })
        let badCases: [(String, Data)] = [
            ("utf32be-doctype", utf32BE),
            ("utf16le-doctype", encodeUTF16(doctypeXML, bigEndian: false)),
            ("iso-8859-1-decl", Data(validXML.replacingOccurrences(of: "UTF-8", with: "ISO-8859-1").utf8)),
        ]
        for (label, payload) in badCases {
            XCTAssertThrowsError(try parseBookWithEncryption(label: "bad-\(label)", payload: payload), label) { error in
                XCTAssertEqual(error as? EPUBError, .drmProtected, label)
            }
        }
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

// swiftlint:enable trailing_comma
