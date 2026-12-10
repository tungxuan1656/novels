import Foundation
@testable import novels
import XCTest

final class EPUBPathResolverTests: XCTestCase {
    func testLayerAValidatesRawZIPPathsWithoutPercentDecoding() {
        XCTAssertEqual(EPUBPathResolver.validateArchiveEntryPath("OEBPS/Text/ch1.xhtml"), "OEBPS/Text/ch1.xhtml")
        XCTAssertEqual(EPUBPathResolver.validateArchiveEntryPath("./OEBPS\\50%_off.xhtml"), "OEBPS/50%_off.xhtml")
        XCTAssertEqual(EPUBPathResolver.validateArchiveEntryPath("OEBPS/a%20b.xhtml"), "OEBPS/a%20b.xhtml")

        XCTAssertNil(EPUBPathResolver.validateArchiveEntryPath("/abs/path.xhtml"))
        XCTAssertNil(EPUBPathResolver.validateArchiveEntryPath("\\abs\\path.xhtml"))
        XCTAssertNil(EPUBPathResolver.validateArchiveEntryPath("../escape.xhtml"))
        XCTAssertNil(EPUBPathResolver.validateArchiveEntryPath("OEBPS/../../escape.xhtml"))
        XCTAssertNil(EPUBPathResolver.validateArchiveEntryPath("C:/Windows/win.ini"))
        XCTAssertNil(EPUBPathResolver.validateArchiveEntryPath("OEBPS/bad\0name.xhtml"))
    }

    func testLayerBResolvesRelativeReferencesAndSingleDecodes() {
        let resolved = EPUBPathResolver.resolveReference("../Images/fig%201.png#top", relativeToBaseDir: "OEBPS/Text")
        XCTAssertEqual(resolved, ResolvedEPUBReference(path: "OEBPS/Images/fig 1.png", fragment: "top"))

        // Literal `%` encoded once as `%25` decodes once to `%`
        let literalPercent = EPUBPathResolver.resolveReference("50%25_off.xhtml", relativeToBaseDir: "OEBPS")
        XCTAssertEqual(literalPercent, ResolvedEPUBReference(path: "OEBPS/50%_off.xhtml", fragment: nil))

        // Double-encoded `%2520` decodes only once to literal `%20`
        let doubleEncoded = EPUBPathResolver.resolveReference("a%2520b.xhtml", relativeToBaseDir: "OEBPS")
        XCTAssertEqual(doubleEncoded, ResolvedEPUBReference(path: "OEBPS/a%20b.xhtml", fragment: nil))

        // Same-document anchor
        let anchorOnly = EPUBPathResolver.resolveReference("#note-1", relativeToBaseDir: "OEBPS/Text")
        XCTAssertEqual(anchorOnly, ResolvedEPUBReference(path: "", fragment: "note-1"))
    }

    func testLayerBRejectsRawAndPostDecodeEscapes() {
        XCTAssertNil(EPUBPathResolver.resolveReference("/abs/path.xhtml", relativeToBaseDir: "OEBPS"))
        XCTAssertNil(EPUBPathResolver.resolveReference("%2Fabs/path.xhtml", relativeToBaseDir: "OEBPS"))
        XCTAssertNil(EPUBPathResolver.resolveReference("%5Cabs%5Cpath.xhtml", relativeToBaseDir: "OEBPS"))
        XCTAssertNil(EPUBPathResolver.resolveReference("%2E%2E/%2E%2E/escape.xhtml", relativeToBaseDir: "OEBPS"))
        XCTAssertNil(EPUBPathResolver.resolveReference("C%3A/secret.txt", relativeToBaseDir: ""))
        XCTAssertNil(EPUBPathResolver.resolveReference("bad%00file.xhtml", relativeToBaseDir: "OEBPS"))
        XCTAssertNil(EPUBPathResolver.resolveReference("https://example.com/x.html", relativeToBaseDir: "OEBPS"))
        XCTAssertNil(EPUBPathResolver.resolveReference("javascript:alert(1)", relativeToBaseDir: "OEBPS"))
    }

    func testSchemeURLRoundTripPreservesLiteralPercentAndPercent20() throws {
        for canonical in ["OEBPS/50%_off.xhtml", "OEBPS/a%20b.xhtml", "OEBPS/Chương 1.xhtml"] {
            let encoded = EPUBPathResolver.encodeArchivePathForScheme(canonical)
            let url = try XCTUnwrap(URL(string: "novels-epub://book/\(encoded)"))
            let rawRef = try XCTUnwrap(EPUBPathResolver.referencePath(fromSchemeURL: url))
            let resolved = try XCTUnwrap(EPUBPathResolver.resolveReference(rawRef, relativeToBaseDir: ""))
            XCTAssertEqual(resolved.path, canonical)
        }
    }
}
