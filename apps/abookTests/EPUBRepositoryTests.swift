@testable import abook
import Foundation
import XCTest

@MainActor
final class EPUBRepositoryTests: XCTestCase {
    private var tempDir: URL!
    private var repoRoot: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("epub-repo-\(UUID().uuidString)")
        repoRoot = tempDir.appendingPathComponent("epubs", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuiteName = "epub-progress-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: defaultsSuiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testStageCommitListAndDeleteLifecycle() throws {
        let sourceURL = tempDir.appendingPathComponent("book.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: sourceURL)
        let repo = FileEPUBRepository(root: repoRoot)

        let staged = try repo.stageImport(from: sourceURL)
        XCTAssertEqual(staged.existingDestination, .none)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceURL.path)) // source untouched
        XCTAssertTrue(try repo.listBooks().isEmpty) // hidden .staging-* ignored

        try repo.commitImport(staged)
        let books = try repo.listBooks()
        XCTAssertEqual(books.count, 1)
        XCTAssertEqual(books[0].id, "sach-mau-epub-3")
        XCTAssertNotNil(repo.coverURL(for: books[0]))

        try repo.deleteBook(slug: books[0].id)
        XCTAssertTrue(try repo.listBooks().isEmpty)
        XCTAssertNil(try repo.book(slug: books[0].id))
    }

    func testOverwriteDetectionCancelPreservesOldAndCommitReplaces() throws {
        let firstURL = tempDir.appendingPathComponent("v1.epub")
        let secondURL = tempDir.appendingPathComponent("v2.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: firstURL, title: "Sách Trùng", author: "Tác Giả 1")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: secondURL, title: "Sách Trùng", author: "Tác Giả 2")

        let repo = FileEPUBRepository(root: repoRoot)
        let stagedV1 = try repo.stageImport(from: firstURL)
        try repo.commitImport(stagedV1)

        // Cancel overwrite preserves v1 and removes staging
        let stagedCancel = try repo.stageImport(from: secondURL)
        guard case let .valid(existing) = stagedCancel.existingDestination else {
            return XCTFail("Expected valid existing book")
        }
        XCTAssertEqual(existing.author, "Tác Giả 1")
        repo.discardImport(stagedCancel)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedCancel.stagingDirectory.path))
        XCTAssertEqual(try repo.book(slug: existing.id)?.author, "Tác Giả 1")

        // Confirm overwrite replaces with v2
        let stagedV2 = try repo.stageImport(from: secondURL)
        try repo.commitImport(stagedV2)
        let replaced = try XCTUnwrap(try repo.book(slug: existing.id))
        XCTAssertEqual(replaced.author, "Tác Giả 2")
        XCTAssertNotEqual(replaced.importId, stagedV1.book.importId)

        // Failed commit (missing staging dir) preserves existing v2 intact
        let stagedBroken = try repo.stageImport(from: firstURL)
        try FileManager.default.removeItem(at: stagedBroken.stagingDirectory)
        XCTAssertThrowsError(try repo.commitImport(stagedBroken)) { error in
            XCTAssertEqual(error as? EPUBError, .saveFailed)
        }
        XCTAssertEqual(try repo.book(slug: existing.id)?.author, "Tác Giả 2")
    }

    func testCommitAndDeleteRejectStaleRevisions() throws {
        let v1URL = tempDir.appendingPathComponent("v1.epub")
        let v2URL = tempDir.appendingPathComponent("v2.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: v1URL, title: "Sách Đua", author: "Bản 1")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: v2URL, title: "Sách Đua", author: "Bản 2")
        let repo = FileEPUBRepository(root: repoRoot)

        let staged1 = try repo.stageImport(from: v1URL)
        let staged2 = try repo.stageImport(from: v2URL)
        try repo.commitImport(staged1)
        XCTAssertThrowsError(try repo.commitImport(staged2)) { XCTAssertEqual($0 as? EPUBError, .destinationChanged) }

        let stagedV2 = try repo.stageImport(from: v2URL)
        try repo.commitImport(stagedV2)
        XCTAssertThrowsError(try repo.deleteBook(slug: staged1.book.id, expectedImportId: staged1.book.importId)) {
            XCTAssertEqual($0 as? EPUBError, .destinationChanged)
        }
        XCTAssertEqual(try repo.book(slug: staged1.book.id)?.importId, stagedV2.book.importId)
    }

    func testProgressStoreBindsPositionToImportId() throws {
        let store = EPUBProgressStore(defaults: defaults)
        let firstURL = tempDir.appendingPathComponent("p1.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: firstURL, title: "Tiến Độ")
        let repo = FileEPUBRepository(root: repoRoot)
        let staged1 = try repo.stageImport(from: firstURL)
        try repo.commitImport(staged1)

        store.savePosition(book: staged1.book, spineIndex: 1, scrollProgress: 0.65)
        XCTAssertEqual(store.position(for: staged1.book)?.spineIndex, 1)

        let staged2 = try repo.stageImport(from: firstURL)
        XCTAssertNil(store.position(for: staged2.book))
    }
}
