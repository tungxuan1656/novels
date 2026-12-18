// swiftlint:disable trailing_comma
@testable import abook
import Foundation
import XCTest

@MainActor
private final class MockStudySessionCleanup: StudySessionCleanup {
    var reservedKeys: Set<String> = []
    var invalidatedBookKeys: [String] = []

    func reserveBookMutation(bookKey: String) -> Bool {
        reservedKeys.insert(bookKey).inserted
    }

    func releaseBookMutation(bookKey: String) {
        reservedKeys.remove(bookKey)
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

    func testBookDeleteInvalidatesActiveTurnForBookAndDeletesBookWithoutPurgingConversations() async throws {
        let pdfURL = tempDir.appendingPathComponent("cleanup.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Sách Xóa", pages: ["Trang 1"])
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let staged = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(staged)

        let progressStore = EPUBProgressStore(defaults: defaults, pdfRepository: pdfRepo)
        let cleanup = MockStudySessionCleanup()
        let toast = ToastCenter()

        let vm = LibraryViewModel(
            epubRepository: FileEPUBRepository(root: epubsRoot),
            pdfRepository: pdfRepo,
            epubProgressStore: progressStore,
            toastCenter: toast,
            sessionCleanup: cleanup
        )
        await vm.load(force: true)

        vm.confirmDeletePDF(staged.book)
        await vm.deletePDFConfirmed()
        XCTAssertNil(try pdfRepo.book(slug: staged.book.id))
        XCTAssertEqual(cleanup.invalidatedBookKeys, [BookFormat.pdf.bookKey(slug: staged.book.id)])
        XCTAssertTrue(cleanup.reservedKeys.isEmpty)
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
        XCTAssertTrue(
            cleanup.invalidatedBookKeys.isEmpty,
            "Stale delete MUST NOT invalidate newer revision's active turn"
        )
        XCTAssertEqual(try epubRepo.book(slug: stagedV1.book.id)?.importId, stagedV2.book.importId)
    }

    func testCorruptQuizFileThrowsExplicitErrorDuringDeletionAndRefusesOverwriteOnPresent() throws {
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        let quizzesURL = sessionsDir.appendingPathComponent("presented_quizzes.json")
        let corruptPayload = Data("{not-valid-json".utf8)
        try corruptPayload.write(to: quizzesURL)

        let service = StudyToolService(sessionsDirectory: sessionsDir)
        XCTAssertThrowsError(try service.deleteQuizzes(forSessionIds: [1]))

        let cap = TurnCapability(generation: 1, turnId: "t-corrupt", providerId: "openai", capabilityToken: "tok")
        service.arm(capability: cap, sessionId: 1, bookKey: "")
        let res = try service.handle(method: "study_present_quiz", params: [
            "capability": [
                "generation": 1,
                "turnId": "t-corrupt",
                "providerId": "openai",
                "capabilityToken": "tok",
            ],
            "sessionId": 1,
            "quizId": "q-new",
            "questions": [
                [
                    "id": "1",
                    "question": "1+1?",
                    "options": ["1", "2"],
                    "correctIndex": 1,
                    "explanation": "2",
                ],
            ],
        ])
        XCTAssertEqual(res["presented"] as? Bool, false)
        XCTAssertEqual(res["error"] as? String, "store_unreadable")
        XCTAssertEqual(try Data(contentsOf: quizzesURL), corruptPayload, "Corrupt quiz store must NEVER be overwritten")
    }

    func testConfirmedDeleteStillRunsWhenAlertBindingClearsBeforeAsyncTaskExecutes() async throws {
        let epubURL = tempDir.appendingPathComponent("alert-dismiss.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "Sách Alert", author: "Tác giả")
        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let staged = try epubRepo.stageImport(from: epubURL)
        try epubRepo.commitImport(staged)

        let cleanup = MockStudySessionCleanup()
        let vm = LibraryViewModel(
            epubRepository: epubRepo,
            pdfRepository: FilePDFRepository(root: pdfsRoot),
            epubProgressStore: EPUBProgressStore(defaults: defaults, repository: epubRepo),
            sessionCleanup: cleanup
        )
        await vm.load(force: true)

        vm.confirmDeleteEPUB(staged.book)
        let captured = try XCTUnwrap(vm.showDeleteEPUBConfirm)
        // Simulate SwiftUI alert dismissal clearing binding BEFORE enqueued Task executes
        vm.showDeleteEPUBConfirm = nil

        await vm.deleteEPUBConfirmed(captured)
        XCTAssertNil(try epubRepo.book(slug: staged.book.id))
        XCTAssertEqual(cleanup.invalidatedBookKeys, [BookFormat.epub.bookKey(slug: staged.book.id)])
    }

    func testCorruptQuizFileAbortsSessionDeleteBeforeWipingSQLiteHistory() async throws {
        let bundleDir = try XCTUnwrap(PiEngine.defaultBundleDirectory())
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let pdfURL = tempDir.appendingPathComponent("corrupt-preflight.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Sách Quiz Hỏng", pages: ["Trang 1"])
        let staged = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(staged)
        let bookKey = BookFormat.pdf.bookKey(slug: staged.book.id)

        let engine = PiEngine(
            bundleDirectory: bundleDir,
            sessionsDirectory: sessionsDir,
            epubRepository: FileEPUBRepository(root: epubsRoot),
            pdfRepository: pdfRepo,
            keyStore: InMemoryAPIKeyStore()
        )
        do {
            var seeded = AIProviderConfig.builtInProviders
            if !seeded.isEmpty {
                seeded[0].models = [AIModelConfig(id: "gpt-4.1-mini", name: "GPT-4.1 mini")]
            }
            _ = try await engine.startIfNeeded(providers: seeded)
            let context = TurnBookContext(
                format: .pdf,
                slug: staged.book.id,
                importId: staged.book.importId.uuidString,
                spoilerGuardEnabled: true,
                maxAllowedUnit: 0
            )
            let created = try await engine.createSession(
                context: context,
                bookTitle: staged.book.title,
                title: "Phiên cần giữ nguyên",
                presetId: .qaTutor,
                model: ActiveModelSelection(providerId: "openai", modelId: "gpt-4.1-mini")
            )

            // Corrupt presented_quizzes.json on disk BEFORE explicit conversation deletion
            let quizzesURL = sessionsDir.appendingPathComponent("presented_quizzes.json")
            try Data("{corrupt-json".utf8).write(to: quizzesURL)

            do {
                try await engine.deleteSession(sessionId: created.id)
                XCTFail("Expected corrupt quiz store preflight error")
            } catch {
                // Expected failure
            }

            // Critical invariant: SQLite session MUST still exist because preflight failed before destructive purge
            let remaining = try await engine.listSessions(bookKey: bookKey)
            XCTAssertEqual(remaining.map(\.id), [created.id])

            // Repair quiz file -> explicit delete succeeds cleanly
            try Data("{}".utf8).write(to: quizzesURL)
            try await engine.deleteSession(sessionId: created.id)
            let afterRetry = try await engine.listSessions(bookKey: bookKey)
            XCTAssertTrue(afterRetry.isEmpty)
        } catch {
            await engine.shutdown()
            throw error
        }
        await engine.shutdown()
    }

    func testCoordinatorCreateSessionRejectsStaleRevisionAgainstLiveRepository() async throws {
        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let epubURL = tempDir.appendingPathComponent("rev-check.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "Sách Revision", author: "Tác giả")
        let staged = try epubRepo.stageImport(from: epubURL)
        try epubRepo.commitImport(staged)

        let bundleDir = PiEngine.defaultBundleDirectory()
        let coordinator = PiEngineCoordinator(
            bundleDirectoryProvider: { bundleDir },
            sessionsDirectory: sessionsDir,
            epubRepository: epubRepo,
            pdfRepository: FilePDFRepository(root: pdfsRoot),
            keyStore: InMemoryAPIKeyStore()
        )
        let staleContext = TurnBookContext(
            format: .epub,
            slug: staged.book.id,
            importId: UUID().uuidString,
            spoilerGuardEnabled: true,
            maxAllowedUnit: 0
        )

        do {
            _ = try await coordinator.createSession(
                context: staleContext,
                title: "Phiên cũ",
                presetId: .qaTutor,
                model: ActiveModelSelection(providerId: "openai", modelId: "gpt-4.1-mini")
            )
            XCTFail("Expected stale revision mismatch")
        } catch let error as BookToolError {
            XCTAssertEqual(error, .revisionMismatch)
        }
    }

    func testEPUBCommittedSpoilerUnitDoesNotInheritUncommittedChapterDuringSearchPeek() async throws {
        let epubURL = tempDir.appendingPathComponent("spoiler-peek.epub")
        try EPUBTestZIPBuilder.writeCustomEPUB3(
            to: epubURL,
            title: "Sách 3 Chương",
            chapters: [
                .init(fileName: "ch1.xhtml", title: "Chương 1", body: "<p>Nội dung chương một.</p>"),
                .init(fileName: "ch2.xhtml", title: "Chương 2", body: "<p>Nội dung chương hai.</p>"),
                .init(fileName: "ch3.xhtml", title: "Chương 3",
                      body: "<p>Nội dung chương ba.</p>"),
            ]
        )
        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let staged = try epubRepo.stageImport(from: epubURL)
        try epubRepo.commitImport(staged)

        let progressStore = EPUBProgressStore(defaults: defaults, repository: epubRepo)
        let readerVM = EPUBReaderViewModel(
            bookId: staged.book.id,
            repository: epubRepo,
            progressStore: progressStore,
            settingsStore: SettingsStore(userDefaults: defaults)
        )
        readerVM.loadBookIfNeeded()
        readerVM.handleBridgeReady(generation: readerVM.loadGeneration, progress: 0.2)
        XCTAssertEqual(readerVM.committedSpoilerUnit, 0)

        // Start loading chapter 1 (index 1), hold handleBridgeReady so it never commits
        readerVM.navigateTo(spineIndex: 1, fragment: nil)
        XCTAssertTrue(readerVM.isRestoring)
        XCTAssertEqual(readerVM.committedSpoilerUnit, 0)

        // Search-jump to chapter 2 (index 2) while chapter 1 was still uncommitted
        let match = BookSearchMatch(
            id: "m-2",
            sectionTitle: "Chương 3",
            snippet: "Nội dung chương ba.",
            matchUTF16Location: 0,
            matchUTF16Length: 8,
            target: .epub(spineIndex: 2, utf16Start: 0, utf16Length: 8, witness: "Nội dung")
        )
        await readerVM.jumpToSearchMatch(match)
        XCTAssertTrue(readerVM.isSearchPeeking)
        XCTAssertEqual(
            readerVM.committedSpoilerUnit,
            0,
            "Committed Spoiler Guard bound MUST stay at saved chapter 0, not uncommitted chapter 1 or peeked chapter 2"
        )
    }
}

// swiftlint:enable trailing_comma
