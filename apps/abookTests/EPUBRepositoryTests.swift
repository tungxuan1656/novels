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

    func testDetectsCorruptExistingFolderInsteadOfSilentOverwrite() throws {
        let slug = "sach-loi"
        let corruptFolder = repoRoot.appendingPathComponent(slug, isDirectory: true)
        try FileManager.default.createDirectory(at: corruptFolder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: corruptFolder.appendingPathComponent("metadata.json"))

        let epubURL = tempDir.appendingPathComponent("clean.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "Sách Lỗi")
        let repo = FileEPUBRepository(root: repoRoot)

        // Corrupt folder is skipped in listBooks
        XCTAssertTrue(try repo.listBooks().isEmpty)

        // Staging detects existing corrupt folder so UI prompts before overwrite
        let staged = try repo.stageImport(from: epubURL)
        XCTAssertEqual(staged.existingDestination, .corrupt(slug: slug))
        repo.discardImport(staged)
    }

    func testCommitRejectsStaleAbsentDestinationWhenAnotherImportCommitsFirst() throws {
        let firstURL = tempDir.appendingPathComponent("window1.epub")
        let secondURL = tempDir.appendingPathComponent("window2.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: firstURL, title: "Sách Đua", author: "Cửa Sổ 1")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: secondURL, title: "Sách Đua", author: "Cửa Sổ 2")
        let repo = FileEPUBRepository(root: repoRoot)

        // Both windows stage the same absent slug before either commits
        let stagedFirst = try repo.stageImport(from: firstURL)
        let stagedSecond = try repo.stageImport(from: secondURL)
        XCTAssertEqual(stagedFirst.existingDestination, .none)
        XCTAssertEqual(stagedSecond.existingDestination, .none)

        try repo.commitImport(stagedFirst)

        // Second commit must reject stale absent destination instead of silently replacing window 1's book
        XCTAssertThrowsError(try repo.commitImport(stagedSecond)) { error in
            XCTAssertEqual(error as? EPUBError, .destinationChanged)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedSecond.stagingDirectory.path))
        let preserved = try XCTUnwrap(try repo.book(slug: stagedFirst.book.id))
        XCTAssertEqual(preserved.author, "Cửa Sổ 1")
        XCTAssertEqual(preserved.importId, stagedFirst.book.importId)
    }

    func testCommitRejectsStaleOverwriteWhenDestinationImportIdChanged() throws {
        let v1URL = tempDir.appendingPathComponent("v1.epub")
        let v2URL = tempDir.appendingPathComponent("v2.epub")
        let v3URL = tempDir.appendingPathComponent("v3.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: v1URL, title: "Sách Tranh Chấp", author: "Bản 1")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: v2URL, title: "Sách Tranh Chấp", author: "Bản 2")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: v3URL, title: "Sách Tranh Chấp", author: "Bản 3")
        let repo = FileEPUBRepository(root: repoRoot)

        let stagedV1 = try repo.stageImport(from: v1URL)
        try repo.commitImport(stagedV1)

        // Both windows stage against v1
        let stagedV2 = try repo.stageImport(from: v2URL)
        let stagedV3 = try repo.stageImport(from: v3URL)
        try repo.commitImport(stagedV2)

        // Second window's overwrite confirmation was for v1, not v2 -> must reject
        XCTAssertThrowsError(try repo.commitImport(stagedV3)) { error in
            XCTAssertEqual(error as? EPUBError, .destinationChanged)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedV3.stagingDirectory.path))
        let preserved = try XCTUnwrap(try repo.book(slug: stagedV1.book.id))
        XCTAssertEqual(preserved.author, "Bản 2")
        XCTAssertEqual(preserved.importId, stagedV2.book.importId)
    }

    func testRejectsOversizedSourceBeforeStagingCopy() throws {
        let sourceURL = tempDir.appendingPathComponent("large.epub")
        try Data(repeating: 0, count: 2048).write(to: sourceURL)
        let repo = FileEPUBRepository(root: repoRoot, maxSourceBytes: 1024)

        XCTAssertThrowsError(try repo.stageImport(from: sourceURL)) { error in
            XCTAssertEqual(error as? EPUBError, .archiveTooLarge)
        }
    }

    func testProgressStoreBindsPositionToImportId() throws {
        let store = EPUBProgressStore(defaults: defaults)
        let firstURL = tempDir.appendingPathComponent("p1.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: firstURL, title: "Tiến Độ")
        let repo = FileEPUBRepository(root: repoRoot)
        let staged1 = try repo.stageImport(from: firstURL)
        try repo.commitImport(staged1)

        store.savePosition(book: staged1.book, spineIndex: 1, scrollProgress: 0.65)
        let restored = try XCTUnwrap(store.position(for: staged1.book))
        XCTAssertEqual(restored.spineIndex, 1)
        XCTAssertEqual(restored.scrollProgress, 0.65, accuracy: 0.001)

        // Persisted dictionary uses format-qualified key ("epub:<slug>") per storage contract
        let rawData = try XCTUnwrap(defaults.data(forKey: DefaultsKeys.epubPositions))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let storedMap = try decoder.decode([String: EPUBReadingPosition].self, from: rawData)
        XCTAssertNotNil(storedMap["epub:\(staged1.book.id)"])
        XCTAssertNil(storedMap[staged1.book.id])

        // New import gets a different importId -> old saved position is never restored
        let staged2 = try repo.stageImport(from: firstURL)
        XCTAssertNotEqual(staged2.book.importId, staged1.book.importId)
        XCTAssertNil(store.position(for: staged2.book))
    }

    func testDeleteRejectsStaleImportIdAndPreservesNewerRevision() throws {
        let v1URL = tempDir.appendingPathComponent("del-v1.epub")
        let v2URL = tempDir.appendingPathComponent("del-v2.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: v1URL, title: "Sách Xóa", author: "Bản 1")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: v2URL, title: "Sách Xóa", author: "Bản 2")
        let repo = FileEPUBRepository(root: repoRoot)

        let stagedV1 = try repo.stageImport(from: v1URL)
        try repo.commitImport(stagedV1)
        let stagedV2 = try repo.stageImport(from: v2URL)
        try repo.commitImport(stagedV2)

        XCTAssertThrowsError(try repo.deleteBook(slug: stagedV1.book.id, expectedImportId: stagedV1.book.importId)) {
            XCTAssertEqual($0 as? EPUBError, .destinationChanged)
        }
        let preserved = try XCTUnwrap(try repo.book(slug: stagedV1.book.id))
        XCTAssertEqual(preserved.importId, stagedV2.book.importId)
        XCTAssertEqual(preserved.author, "Bản 2")
    }

    func testProgressStoreRejectsStaleRevisionWritesAndRemovals() throws {
        let v1URL = tempDir.appendingPathComponent("prog-v1.epub")
        let v2URL = tempDir.appendingPathComponent("prog-v2.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: v1URL, title: "Sách Đọc", author: "Bản 1")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: v2URL, title: "Sách Đọc", author: "Bản 2")
        let repo = FileEPUBRepository(root: repoRoot)

        let stagedV1 = try repo.stageImport(from: v1URL)
        try repo.commitImport(stagedV1)
        let stagedV2 = try repo.stageImport(from: v2URL)
        try repo.commitImport(stagedV2)

        // Repository-backed store rejects stale writes even before v2 saves anything
        let repoStore = EPUBProgressStore(defaults: defaults, repository: repo)
        repoStore.savePosition(book: stagedV1.book, spineIndex: 1, scrollProgress: 0.9)
        XCTAssertNil(repoStore.position(for: stagedV1.book))

        // Once v2 saves progress, neither repo-backed nor standalone store allows stale v1 overwrite or removal
        repoStore.savePosition(book: stagedV2.book, spineIndex: 1, scrollProgress: 0.45)
        repoStore.savePosition(book: stagedV1.book, spineIndex: 0, scrollProgress: 0.8)
        repoStore.removePosition(bookId: stagedV1.book.id, expectedImportId: stagedV1.book.importId)

        let standaloneStore = EPUBProgressStore(defaults: defaults)
        standaloneStore.savePosition(book: stagedV1.book, spineIndex: 0, scrollProgress: 0.7)

        let preserved = try XCTUnwrap(standaloneStore.position(for: stagedV2.book))
        XCTAssertEqual(preserved.importId, stagedV2.book.importId)
        XCTAssertEqual(preserved.spineIndex, 1)
        XCTAssertEqual(preserved.scrollProgress, 0.45, accuracy: 0.001)
    }
}
