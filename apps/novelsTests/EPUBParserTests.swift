// swiftlint:disable trailing_comma
import Foundation
@testable import novels
import XCTest

final class EPUBParserTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("epub-parser-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testParsesEPUB3WithNestedTOCAnchorCoverAndNonLinearNotes() throws {
        let epubURL = tempDir.appendingPathComponent("sample3.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, includeNonLinearNotes: true)

        let archive = try EPUBArchive(url: epubURL)
        try archive.validateAllEntries()
        let book = try EPUBParser.parse(archive: archive, fallbackTitle: "Fallback")

        XCTAssertEqual(book.id, "sach-mau-epub-3")
        XCTAssertEqual(book.title, "Sách Mẫu EPUB 3")
        XCTAssertEqual(book.author, "Nguyễn Văn A")
        XCTAssertEqual(book.language, "vi")
        XCTAssertEqual(book.coverPath, "OEBPS/Images/cover.png")
        XCTAssertEqual(book.spine.count, 3)
        XCTAssertEqual(book.chapterCount, 2) // 2 linear chapters
        XCTAssertEqual(book.spine[2].linear, false)
        XCTAssertEqual(book.toc.count, 3)
        XCTAssertEqual(book.toc[0].children.first?.fragment, "sec-1")
        XCTAssertEqual(book.toc[0].children.first?.spineIndex, 0)
        XCTAssertEqual(book.toc[2].spineIndex, 2)
        XCTAssertEqual(book.toc[2].fragment, "n1")
    }

    func testParsesEPUB2WithNCXAndMetaCover() throws {
        let epubURL = tempDir.appendingPathComponent("sample2.epub")
        let containerXML = """
        <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="book.opf"/></rootfiles>
        </container>
        """
        let opfXML = """
        <package version="2.0" xmlns="http://www.idpf.org/2007/opf">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>EPUB Hai</dc:title>
            <dc:creator opf:role="aut">Tác Giả Hai</dc:creator>
            <meta name="cover" content="cover-img"/>
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="cover-img" href="cover.jpg" media-type="image/jpeg"/>
            <item id="p1" href="ch1.html" media-type="application/xhtml+xml"/>
          </manifest>
          <spine toc="ncx">
            <itemref idref="p1"/>
          </spine>
        </package>
        """
        let ncxXML = """
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/">
          <navMap>
            <navPoint id="np1">
              <navLabel><text>Mở đầu</text></navLabel>
              <content src="ch1.html#start"/>
            </navPoint>
          </navMap>
        </ncx>
        """
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "META-INF/container.xml", data: Data(containerXML.utf8)),
            .init(name: "book.opf", data: Data([0xEF, 0xBB, 0xBF] + Array(opfXML.utf8))),
            .init(name: "toc.ncx", data: Data(ncxXML.utf8)),
            .init(name: "cover.jpg", data: Data([0xFF, 0xD8, 0xFF])),
            .init(name: "ch1.html", data: Data("<html><body><p id=\"start\">Xin chào</p></body></html>".utf8)),
        ], to: epubURL)

        let archive = try EPUBArchive(url: epubURL)
        let book = try EPUBParser.parse(archive: archive, fallbackTitle: "Fallback")
        XCTAssertEqual(book.title, "EPUB Hai")
        XCTAssertEqual(book.author, "Tác Giả Hai")
        XCTAssertEqual(book.coverPath, "cover.jpg")
        XCTAssertEqual(book.toc.count, 1)
        XCTAssertEqual(book.toc[0].title, "Mở đầu")
        XCTAssertEqual(book.toc[0].fragment, "start")
        XCTAssertEqual(book.spine[0].title, "Mở đầu")
    }

    func testToleratesMissingTOCAndMissingTitleUsingFallback() throws {
        let epubURL = tempDir.appendingPathComponent("Ten Sach Du Phong.epub")
        let opfXML = """
        <package version="3.0">
          <metadata></metadata>
          <manifest>
            <item id="c1" href="TEXT/CH1.XHTML" media-type="application/xhtml+xml"/>
          </manifest>
          <spine><itemref idref="c1"/></spine>
        </package>
        """
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "content.opf", data: Data(opfXML.utf8)),
            .init(name: "text/ch1.xhtml", data: Data("<html><body><p>Chào</p></body></html>".utf8)),
        ], to: epubURL)

        let archive = try EPUBArchive(url: epubURL)
        let book = try EPUBParser.parse(archive: archive, fallbackTitle: "Ten Sach Du Phong")
        XCTAssertEqual(book.title, "Ten Sach Du Phong")
        XCTAssertEqual(book.spine.count, 1)
        XCTAssertEqual(book.spine[0].href, "text/ch1.xhtml") // resolved canonical path
        XCTAssertTrue(book.toc.isEmpty)
    }

    func testRejectsAmbiguousCaseCollision() throws {
        let epubURL = tempDir.appendingPathComponent("ambiguous.epub")
        let opfXML = """
        <package version="3.0">
          <metadata><dc:title>Ambiguous</dc:title></metadata>
          <manifest><item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
          <spine><itemref idref="c1"/></spine>
        </package>
        """
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "content.opf", data: Data(opfXML.utf8)),
            .init(name: "Text/Ch1.xhtml", data: Data("<p>A</p>".utf8)),
            .init(name: "TEXT/CH1.XHTML", data: Data("<p>B</p>".utf8)),
        ], to: epubURL)

        let archive = try EPUBArchive(url: epubURL)
        XCTAssertThrowsError(try EPUBParser.parse(archive: archive, fallbackTitle: "Ambiguous")) { error in
            XCTAssertEqual(error as? EPUBError, .unsafePath)
        }
    }

    func testDRMAllowsFontObfuscationOnlyAndRejectsCSSOrContentEncryption() throws {
        let fontObfuscationXML = """
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                    xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
            <enc:CipherData><enc:CipherReference URI="OEBPS/Fonts/Book.ttf"/></enc:CipherData>
          </enc:EncryptedData>
        </encryption>
        """
        let allowedURL = tempDir.appendingPathComponent("font-obf.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: allowedURL, extraEntries: [
            .init(name: "META-INF/encryption.xml", data: Data(fontObfuscationXML.utf8)),
            .init(name: "OEBPS/Fonts/Book.ttf", data: Data([0, 1, 2, 3])),
        ])
        let allowedArchive = try EPUBArchive(url: allowedURL)
        let book = try EPUBParser.parse(archive: allowedArchive, fallbackTitle: "Font")
        XCTAssertEqual(book.obfuscatedFontPaths, ["OEBPS/Fonts/Book.ttf"])

        // CSS obfuscation must be rejected
        let cssObfuscationXML = """
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                    xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
            <enc:CipherData><enc:CipherReference URI="OEBPS/style.css"/></enc:CipherData>
          </enc:EncryptedData>
        </encryption>
        """
        let cssURL = tempDir.appendingPathComponent("css-obf.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: cssURL, extraEntries: [
            .init(name: "META-INF/encryption.xml", data: Data(cssObfuscationXML.utf8)),
            .init(name: "OEBPS/style.css", data: Data("body{}".utf8)),
        ])
        let cssArchive = try EPUBArchive(url: cssURL)
        XCTAssertThrowsError(try EPUBParser.parse(archive: cssArchive, fallbackTitle: "CSS")) { error in
            XCTAssertEqual(error as? EPUBError, .drmProtected)
        }

        // AES encrypted content must be rejected
        let drmXML = """
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                    xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>
            <enc:CipherData><enc:CipherReference URI="OEBPS/Text/ch1.xhtml"/></enc:CipherData>
          </enc:EncryptedData>
        </encryption>
        """
        let drmURL = tempDir.appendingPathComponent("drm.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: drmURL, extraEntries: [
            .init(name: "META-INF/encryption.xml", data: Data(drmXML.utf8)),
        ])
        let drmArchive = try EPUBArchive(url: drmURL)
        XCTAssertThrowsError(try EPUBParser.parse(archive: drmArchive, fallbackTitle: "DRM")) { error in
            XCTAssertEqual(error as? EPUBError, .drmProtected)
        }
    }

    func testArchiveValidationRejectsTraversalBadCRCOversizedAndTooManyEntries() throws {
        // Traversal
        let travURL = tempDir.appendingPathComponent("trav.epub")
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "../evil.xhtml", data: Data("x".utf8)),
        ], to: travURL)
        XCTAssertThrowsError(try EPUBArchive(url: travURL)) { error in
            XCTAssertEqual(error as? EPUBError, .unsafePath)
        }

        // Bad CRC
        let crcURL = tempDir.appendingPathComponent("crc.epub")
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "OEBPS/ch1.xhtml", data: Data("hello".utf8), overrideCRC: 0xDEAD_BEEF),
        ], to: crcURL)
        let crcArchive = try EPUBArchive(url: crcURL)
        XCTAssertThrowsError(try crcArchive.validateAllEntries()) { error in
            XCTAssertEqual(error as? EPUBError, .invalidArchive)
        }

        // Oversized total uncompressed (using small test cap)
        let bigURL = tempDir.appendingPathComponent("big.epub")
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "a.txt", data: Data(repeating: 65, count: 600)),
            .init(name: "b.txt", data: Data(repeating: 66, count: 600)),
        ], to: bigURL)
        let bigArchive = try EPUBArchive(url: bigURL, maxTotalUncompressedBytes: 1000)
        XCTAssertThrowsError(try bigArchive.validateAllEntries()) { error in
            XCTAssertEqual(error as? EPUBError, .archiveTooLarge)
        }

        // Too many entries (using small test cap)
        let manyURL = tempDir.appendingPathComponent("many.epub")
        try EPUBTestZIPBuilder.writeZIP(entries: [
            .init(name: "1.txt", data: Data("1".utf8)),
            .init(name: "2.txt", data: Data("2".utf8)),
            .init(name: "3.txt", data: Data("3".utf8)),
        ], to: manyURL)
        XCTAssertThrowsError(try EPUBArchive(url: manyURL, maxEntryCount: 2)) { error in
            XCTAssertEqual(error as? EPUBError, .archiveTooLarge)
        }
    }
}

// swiftlint:enable trailing_comma
