@testable import abook
import Foundation
import XCTest

@MainActor
private final class MockStudySessionCleanup: StudySessionCleanup {
    var shouldFailDelete = false
    var reservedKeys: Set<String> = []
    var deletedBookKeys: [String] = []
    var invalidatedBookKeys: [String] = []

    func reserveBookMutation(bookKey: String) -> Bool {
        reservedKeys.insert(bookKey).inserted
    }

    func releaseBookMutation(bookKey: String) {
        reservedKeys.remove(bookKey)
    }

    func deleteAllStudyData(forBookKey bookKey: String) async throws {
        if shouldFailDelete {
            throw NSError(domain: "TestCleanup", code: 500, userInfo: [NSLocalizedDescriptionKey: "Disk busy"])
        }
        deletedBookKeys.append(bookKey)
    }

    func invalidateActiveTurn(forBookKey bookKey: String) async {
        invalidatedBookKeys.append(bookKey)
    }
}

@MainActor
final class BookDeleteSessionCleanupTests: XCTestCase {
    private var tempDir: URL!
    private var epubsRoot: URL!
    private var pdfsRoot: URL!
    private var sessionsDir: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("delete-cleanup-\(UUID().uuidString)")
        epubsRoot = tempDir.appendingPathComponent("epubs", isDirectory: true)
        pdfsRoot = tempDir.appendingPathComponent("pdfs", isDirectory: true)
        sessionsDir = tempDir.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "delete-cleanup-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: suiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testBookDeleteAbortsAndPreservesFilesWhenStudyCleanupFailsThenSucceedsOnRetry() async throws {
        let pdfURL = tempDir.appendingPathComponent("cleanup.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Sách Xóa", pages: ["Trang 1"])
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let staged = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(staged)

        let progressStore = EPUBProgressStore(defaults: defaults, pdfRepository: pdfRepo)
        let cleanup = MockStudySessionCleanup()
        cleanup.shouldFailDelete = true
        let toast = ToastCenter()

        let vm = LibraryViewModel(
            epubRepository: FileEPUBRepository(root: epubsRoot),
            pdfRepository: pdfRepo,
            epubProgressStore: progressStore,
            toastCenter: toast,
            sessionCleanup: cleanup
        )
        await vm.load(force: true)

        // First delete fails during AI cleanup -> book files MUST remain intact and error toast surfaced
        vm.confirmDeletePDF(staged.book)
        await vm.deletePDFConfirmed()
        XCTAssertNotNil(try pdfRepo.book(slug: staged.book.id), "Book must NOT be deleted if study cleanup fails")
        XCTAssertTrue(cleanup.deletedBookKeys.isEmpty)
        XCTAssertTrue(cleanup.reservedKeys.isEmpty)

        // Retry after cleanup recovers -> purges study data AND deletes book cleanly
        cleanup.shouldFailDelete = false
        vm.confirmDeletePDF(staged.book)
        await vm.deletePDFConfirmed()
        XCTAssertNil(try pdfRepo.book(slug: staged.book.id))
        XCTAssertEqual(cleanup.deletedBookKeys, [BookFormat.pdf.bookKey(slug: staged.book.id)])
    }

    func testStaleMultiWindowDeleteDoesNotWipeNewerRevisionStudySessions() async throws {
        let epub1 = tempDir.appendingPathComponent("v1.epub")
        let epub2 = tempDir.appendingPathComponent("v2.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epub1, title: "Sách Trùng", author: "V1")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epub2, title: "Sách Trùng", author: "V2")

        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let stagedV1 = try epubRepo.stageImport(from: epub1)
        try epubRepo.commitImport(stagedV1)

        let cleanup = MockStudySessionCleanup()
        let window1 = LibraryViewModel(
            epubRepository: epubRepo,
            pdfRepository: FilePDFRepository(root: pdfsRoot),
            epubProgressStore: EPUBProgressStore(defaults: defaults, repository: epubRepo),
            sessionCleanup: cleanup
        )
        await window1.load(force: true)
        window1.confirmDeleteEPUB(stagedV1.book)

        // Sibling window overwrites book with v2 before Window 1 confirms delete
        let stagedV2 = try epubRepo.stageImport(from: epub2)
        try epubRepo.commitImport(stagedV2)

        await window1.deleteEPUBConfirmed()
        XCTAssertTrue(cleanup.deletedBookKeys.isEmpty, "Stale delete MUST NOT wipe newer revision's study sessions")
        XCTAssertEqual(try epubRepo.book(slug: stagedV1.book.id)?.importId, stagedV2.book.importId)
    }

    func testCorruptQuizFileThrowsExplicitErrorDuringDeletionInsteadOfSilentSuccess() throws {
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        let quizzesURL = sessionsDir.appendingPathComponent("presented_quizzes.json")
        try Data("{not-valid-json".utf8).write(to: quizzesURL)

        let service = StudyToolService(sessionsDirectory: sessionsDir)
        XCTAssertThrowsError(try service.deleteQuizzes(forBookKey: "pdf:any"))
    }
}
