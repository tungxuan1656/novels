// swiftlint:disable trailing_comma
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

    func testSelectionBlocksChapterPagingBeforeTheLocatorArrivesAndThroughRelease() {
        let reader = EPUBReaderViewModel(bookId: "selection-test")
        let generation = reader.loadGeneration
        let now = ContinuousClock.now

        XCTAssertFalse(reader.isSelectionPagingBlocked(now: now))
        reader.handleSelectionActivity(generation: generation, hasSelection: true, now: now)
        reader.handleSelectionActivity(generation: generation - 1, hasSelection: false, now: now)
        XCTAssertTrue(reader.isSelectionPagingBlocked(now: now + .seconds(1)))

        let release = now + .seconds(1)
        reader.handleSelectionActivity(generation: generation, hasSelection: false, now: release)
        XCTAssertTrue(reader.isSelectionPagingBlocked(now: release + .milliseconds(100)))
        XCTAssertFalse(reader.isSelectionPagingBlocked(now: release + .milliseconds(400)))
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

    func testReadAloudUsesPinnedChapterWithoutSavingProgressAndRejectsReplacement() async throws {
        let sourceURL = tempDir.appendingPathComponent("book.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: sourceURL)
        let repo = FileEPUBRepository(root: repoRoot)
        let original = try repo.stageImport(from: sourceURL)
        try repo.commitImport(original)
        let book = original.book
        let progressStore = EPUBProgressStore(defaults: defaults, repository: repo)
        let reader = EPUBReaderViewModel(bookId: book.id, repository: repo, progressStore: progressStore)
        reader.book = book
        reader.archive = try EPUBArchive(url: repo.archiveURL(slug: book.id))
        reader.isRestoring = false
        reader.latestScrollProgress = 0.42
        let source = try XCTUnwrap(reader.readAloudSource())
        XCTAssertTrue(reader.isReadAloudSourceCurrent(source))
        let input = try await source.load()
        XCTAssertEqual(input.bookTitle, book.title)
        XCTAssertFalse(input.plainText.isEmpty)
        XCTAssertNil(progressStore.position(for: book))
        XCTAssertEqual(reader.latestScrollProgress, 0.42)
        let replacement = try repo.stageImport(from: sourceURL)
        try repo.commitImport(replacement)
        XCTAssertFalse(reader.isReadAloudSourceCurrent(source))
    }

    func testReadAloudContinuationSkipsNonLinearSpineEntry() async throws {
        let url = tempDir.appendingPathComponent("auxiliary.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: url, includeNonLinearNotes: true)
        let repo = FileEPUBRepository(root: repoRoot)
        let staged = try repo.stageImport(from: url)
        try repo.commitImport(staged)
        let book = staged.book
        XCTAssertEqual(book.spine.map(\.linear), [true, false, true])
        let archive = try EPUBArchive(url: repo.archiveURL(slug: book.id))
        let source = EPUBReadAloudSource(book: book, archive: archive, spineIndex: 0, generation: 0, sectionTitle: "")
        let next = try await source.nextChapter(after: 0)
        XCTAssertEqual(try XCTUnwrap(next).index, 2)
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

extension EPUBRepositoryTests {
    func testStudyLoopStoreTransactionsDedupDeleteCascadeCorruptSidecarAndRevisionLock() throws {
        let epubURL = tempDir.appendingPathComponent("loop.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "Sách Học Tập")
        let repo = FileEPUBRepository(root: repoRoot)
        let stagedV1 = try repo.stageImport(from: epubURL)
        try repo.commitImport(stagedV1)
        let slug = stagedV1.book.id
        let v1Id = stagedV1.book.importId
        let storeA = StudyLoopStore(epubsRoot: repoRoot, pdfsRoot: tempDir.appendingPathComponent("pdfs"))
        let storeB = StudyLoopStore(epubsRoot: repoRoot, pdfsRoot: tempDir.appendingPathComponent("pdfs"))

        let proposal = StudyLessonProposal(
            sessionId: 7,
            proposalId: "p-1",
            bookKey: BookFormat.epub.bookKey(slug: slug),
            importId: v1Id.uuidString,
            goal: "Hiểu cơ chế chiết khấu",
            steps: [
                StudyLessonProposalStep(id: "s1", title: "Bước 1", checkQuestion: "Q1?", rationale: "R1", unitIndex: 0),
                StudyLessonProposalStep(id: "s2", title: "Bước 2", checkQuestion: "Q2?", rationale: "R2", unitIndex: 1),
            ],
            practicePrompt: StudyLessonProposalPractice(id: "pr1", prompt: "Vận dụng?", rationale: "R3", unitIndex: 1)
        )
        guard case let .created(lesson, card, snap1) = try storeA.saveProposal(
            proposal, format: .epub, slug: slug, expectedImportId: v1Id
        ), case let .existing(dupLesson, snap2) = try storeB.saveProposal(
            proposal, format: .epub, slug: slug, expectedImportId: v1Id
        ) else { return XCTFail("Expected .created then .existing") }
        XCTAssertEqual(dupLesson.id, lesson.id)
        XCTAssertEqual(snap1.lessons.count, 1)
        XCTAssertEqual(snap2.practiceCards.count, 1)

        _ = try storeA.recordStepAttempt(
            format: .epub, slug: slug, expectedImportId: v1Id, lessonId: lesson.id,
            stepId: lesson.steps[0].id, learnerAnswer: "Lý do A", revealedBeforeAttempt: false, outcome: .understood
        )
        let afterCard = try storeB.recordPracticeAttempt(
            format: .epub, slug: slug, expectedImportId: v1Id, cardId: card.id,
            learnerAnswer: "Lý do B", revealedBeforeAttempt: false, outcome: .needsReview
        )
        XCTAssertEqual(afterCard.attempts.count, 2)
        XCTAssertEqual(afterCard.lessons[0].steps[0].status, .understood)
        XCTAssertEqual(afterCard.practiceCards[0].status, .needsReview)

        let afterDel = try storeA.deleteLesson(format: .epub, slug: slug, expectedImportId: v1Id, lessonId: lesson.id)
        XCTAssertTrue(afterDel.lessons.isEmpty && afterDel.practiceCards.isEmpty && afterDel.attempts.isEmpty)

        // Corrupt sidecar fails closed without overwriting bytes; overwrite/delete reject stale writes
        let sidecarURL = repoRoot.appendingPathComponent(slug).appendingPathComponent("study_loop.json")
        let corrupt = Data("{bad-study-loop".utf8)
        try corrupt.write(to: sidecarURL, options: .atomic)
        XCTAssertThrowsError(try storeA.saveProposal(proposal, format: .epub, slug: slug, expectedImportId: v1Id)) {
            XCTAssertEqual($0 as? StudyLoopStoreError, .corruptSidecar)
        }
        XCTAssertEqual(try Data(contentsOf: sidecarURL), corrupt)

        let stagedV2 = try repo.stageImport(from: epubURL)
        try repo.commitImport(stagedV2)
        XCTAssertThrowsError(try storeA.load(format: .epub, slug: slug, expectedImportId: v1Id)) {
            XCTAssertEqual($0 as? StudyLoopStoreError, .revisionMismatch)
        }
        try repo.deleteBook(slug: slug, expectedImportId: stagedV2.book.importId)
        XCTAssertThrowsError(try storeA.load(format: .epub, slug: slug, expectedImportId: stagedV2.book.importId)) {
            XCTAssertEqual($0 as? StudyLoopStoreError, .bookNotFound)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent(slug).path))
    }

    private func lessonParams(
        bookId: String?,
        stepUnit: Int,
        goal: String = "Mục tiêu",
        practiceUnit: Any? = nil,
        sessionId: Any? = 9
    ) -> [String: Any] {
        let capDict: [String: Any] = ["generation": 1, "turnId": "t1", "providerId": "openai", "capabilityToken": "tok"]
        var practice: [String: Any] = ["id": "p1", "prompt": "P?", "rationale": "RP"]
        if let practiceUnit {
            practice["unitIndex"] = practiceUnit
        }
        var dict: [String: Any] = [
            "capability": capDict, "proposalId": "prop-1", "goal": goal,
            "steps": [
                ["id": "s1", "title": "T1", "checkQuestion": "Q1?", "rationale": "R1", "unitIndex": stepUnit],
                ["id": "s2", "title": "T2", "checkQuestion": "Q2?", "rationale": "R2"],
            ],
            "practicePrompt": practice,
        ]
        if let sessionId {
            dict["sessionId"] = sessionId
        }
        if let bookId {
            dict["bookId"] = bookId
        }
        return dict
    }

    func testStudyToolServiceLessonProposalValidationSpoilerBoundsReplayAndCorruptStore() throws {
        let sessionsDir = tempDir.appendingPathComponent("sessions", isDirectory: true)
        let service = StudyToolService(sessionsDirectory: sessionsDir)
        let cap = TurnCapability(generation: 1, turnId: "t1", providerId: "openai", capabilityToken: "tok")
        let scopeB1 = StudyArmedBookScope(
            alias: "b1", bookKey: "epub:a", importId: "imp-a", totalUnits: 3, maxAllowedUnit: 1,
            spoilerGuardEnabled: true
        )
        let scopeB2 = StudyArmedBookScope(
            alias: "b2", bookKey: "pdf:b", importId: "imp-b", totalUnits: 2, maxAllowedUnit: 0,
            spoilerGuardEnabled: false
        )
        service.arm(capability: cap, sessionId: 9, bookKey: "epub:a", armedBooks: [scopeB1, scopeB2])

        func err(_ params: [String: Any]) throws -> String? {
            try service.handle(method: "study_propose_lesson", params: params)["error"] as? String
        }
        XCTAssertEqual(try err(lessonParams(bookId: nil, stepUnit: 0)), "book_id_required")
        XCTAssertEqual(try err(lessonParams(bookId: "b1", stepUnit: 2)), "spoiler_blocked")
        XCTAssertEqual(try err(lessonParams(bookId: "b2", stepUnit: 2)), "unit_out_of_range")
        XCTAssertEqual(
            try err(lessonParams(bookId: "b1", stepUnit: 0, practiceUnit: NSNumber(value: Double(Int.max)))),
            "invalid_lesson_payload"
        )
        XCTAssertEqual(try err(lessonParams(bookId: "b1", stepUnit: 0, sessionId: nil)), "session_mismatch")
        XCTAssertEqual(try err(lessonParams(bookId: "b1", stepUnit: 2, practiceUnit: 5)), "unit_out_of_range")

        let ok = try service.handle(method: "study_propose_lesson", params: lessonParams(bookId: "b1", stepUnit: 1))
        XCTAssertEqual(ok["presented"] as? Bool, true)
        XCTAssertEqual(ok["duplicate"] as? Bool, false)
        let replay = try service.handle(method: "study_propose_lesson", params: lessonParams(bookId: "b1", stepUnit: 1))
        XCTAssertEqual(replay["duplicate"] as? Bool, true)
        XCTAssertEqual(
            try err(lessonParams(bookId: "b1", stepUnit: 1, goal: "Khác")),
            "conflicting_proposal_id"
        )

        // Same proposalId targeting a different revision MUST conflict
        let scopeB1V2 = StudyArmedBookScope(
            alias: "b1", bookKey: "epub:a", importId: "imp-a-v2", totalUnits: 3, maxAllowedUnit: 1,
            spoilerGuardEnabled: true
        )
        service.arm(capability: cap, sessionId: 9, bookKey: "epub:a", armedBooks: [scopeB1V2])
        XCTAssertEqual(try err(lessonParams(bookId: "b1", stepUnit: 1)), "conflicting_proposal_id")

        let lessonURL = sessionsDir.appendingPathComponent("presented_lessons.json")
        let corrupt = Data("{bad-lessons".utf8)
        try corrupt.write(to: lessonURL, options: .atomic)
        XCTAssertTrue(service.lessons(forSessionId: 9).isEmpty)
        XCTAssertEqual(try err(lessonParams(bookId: "b1", stepUnit: 1)), "store_unreadable")
        XCTAssertEqual(try Data(contentsOf: lessonURL), corrupt)
    }
}

// swiftlint:enable trailing_comma
