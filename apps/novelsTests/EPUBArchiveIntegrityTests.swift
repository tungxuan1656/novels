// swiftlint:disable trailing_comma
import Foundation
@testable import novels
import XCTest

@MainActor
final class EPUBArchiveIntegrityTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("epub-zip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testZIP64ValidAndOverflowOrOutOfBoundsOffsetsFailWithoutCrashing() throws {
        let entries: [EPUBTestZIPBuilder.EntrySpec] = [
            .init(name: "OEBPS/ch1.xhtml", data: Data("<p>ZIP64</p>".utf8)),
        ]

        // Valid ZIP64 archive opens and validates cleanly
        let validURL = tempDir.appendingPathComponent("valid-zip64.epub")
        try EPUBTestZIPBuilder.writeZIP64(entries: entries, to: validURL)
        let validArchive = try EPUBArchive(url: validURL)
        try validArchive.validateAllEntries()
        XCTAssertEqual(validArchive.orderedPaths, ["OEBPS/ch1.xhtml"])

        // Overflowing UInt64.max - 10 offset must throw `.invalidArchive` (never trap)
        let overflowURL = tempDir.appendingPathComponent("overflow-zip64.epub")
        try EPUBTestZIPBuilder.writeZIP64(entries: entries, overrideZIP64Offset: UInt64.max - 10, to: overflowURL)
        XCTAssertThrowsError(try EPUBArchive(url: overflowURL)) { error in
            XCTAssertEqual(error as? EPUBError, .invalidArchive)
        }

        // Out-of-bounds offset past locator must throw `.invalidArchive`
        let oobURL = tempDir.appendingPathComponent("oob-zip64.epub")
        try EPUBTestZIPBuilder.writeZIP64(entries: entries, overrideZIP64Offset: 999_999, to: oobURL)
        XCTAssertThrowsError(try EPUBArchive(url: oobURL)) { error in
            XCTAssertEqual(error as? EPUBError, .invalidArchive)
        }
    }

    func testConflictingEOCDSignatureInCommentIsRejected() throws {
        let url = tempDir.appendingPathComponent("dual-eocd.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: url)
        try EPUBTestZIPBuilder.appendConflictingEOCDComment(to: url)

        XCTAssertThrowsError(try EPUBArchive(url: url)) { error in
            XCTAssertEqual(error as? EPUBError, .invalidArchive)
        }
    }

    func testSpoofedDeflateHeaderSizeStillTripsStreamingUncompressedCap() throws {
        let url = tempDir.appendingPathComponent("spoofed-deflate.epub")
        let actualPayload = Data(repeating: 0x42, count: 20000)
        try EPUBTestZIPBuilder.writeDeflatedZIP(entries: [
            (name: "OEBPS/ch1.xhtml", data: actualPayload),
        ], to: url)
        // Spoof header uncompressedSize to 100 bytes (< 5000 cap) so declared-size preflight passes
        // and the streaming inflate byte counter must catch the oversize payload as `.archiveTooLarge`.
        try EPUBTestZIPBuilder.patchSingleEntryDeclaredUncompressedSize(in: url, to: 100)

        let archive = try EPUBArchive(
            url: url,
            maxSingleEntryBytes: 5000,
            maxTotalUncompressedBytes: 5000
        )
        XCTAssertThrowsError(try archive.validateAllEntries()) { error in
            XCTAssertEqual(error as? EPUBError, .archiveTooLarge)
        }
    }
}

// swiftlint:enable trailing_comma
