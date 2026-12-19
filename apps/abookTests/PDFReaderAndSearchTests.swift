// swiftlint:disable trailing_comma
@testable import abook
import Foundation
import PDFKit
import XCTest

@MainActor
final class PDFReaderAndSearchTests: XCTestCase {
    private var tempDir: URL!
    private var pdfsRoot: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-reader-\(UUID().uuidString)")
        pdfsRoot = tempDir.appendingPathComponent("pdfs", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuiteName = "pdf-reader-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuiteName))
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: defaultsSuiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testPinnedPDFSearchSurvivesOverwriteAndDeleteAndCleansPinOnRelease() async throws {
        let v1URL = tempDir.appendingPathComponent("search-v1.pdf")
        let v2URL = tempDir.appendingPathComponent("search-v2.pdf")
        try PDFTestBuilder.writePDF(
            to: v1URL,
            title: "Tài Liệu Tìm Kiếm",
            pages: ["Trang một chứa từ khóa ĐộcNhấtV1 rõ ràng.", "Trang hai kết thúc."]
        )
        try PDFTestBuilder.writePDF(
            to: v2URL,
            title: "Tài Liệu Tìm Kiếm",
            pages: ["Trang một phiên bản hai BetaOnlyV2."]
        )

        let repo = FilePDFRepository(root: pdfsRoot)
        let stagedV1 = try repo.stageImport(from: v1URL)
        try repo.commitImport(stagedV1)

        var pinnedURLToCheck: URL?
        do {
            let handle = try repo.openPinnedHandle(slug: stagedV1.book.id)
            pinnedURLToCheck = handle.pinnedURL

            let stagedV2 = try repo.stageImport(from: v2URL)
            try repo.commitImport(stagedV2)
            try repo.deleteBook(slug: stagedV2.book.id, expectedImportId: stagedV2.book.importId)

            let matches = await collectPDFMatches(
                source: .pdf(book: handle.book, handle: handle),
                query: "docnhatv1",
                ignoreDiacritics: true
            )
            XCTAssertEqual(matches.count, 1)
            let leakedV2 = await collectPDFMatches(
                source: .pdf(book: handle.book, handle: handle),
                query: "BetaOnlyV2",
                ignoreDiacritics: false
            )
            XCTAssertTrue(leakedV2.isEmpty)
        }
        XCTAssertFalse(try FileManager.default.fileExists(atPath: XCTUnwrap(pinnedURLToCheck).path))
    }

    func testScannedImageOnlyPDFReportsNoExtractableText() async throws {
        let scannedURL = tempDir.appendingPathComponent("scanned.pdf")
        try PDFTestBuilder.writePDF(to: scannedURL, title: "Sách Scan", pages: ["", ""])
        let repo = FilePDFRepository(root: pdfsRoot)
        let staged = try repo.stageImport(from: scannedURL)
        try repo.commitImport(staged)

        let handle = try repo.openPinnedHandle(slug: staged.book.id)
        var extractableFlag = true
        let stream = BookSearchService.search(
            source: .pdf(book: handle.book, handle: handle),
            query: "hello",
            ignoreDiacritics: false
        )
        for await event in stream {
            if case let .completed(_, _, _, hasText) = event {
                extractableFlag = hasText
            }
        }
        XCTAssertFalse(extractableFlag)
    }

    func testPeekSuppressesAllSavesUntilStayCommitsAndReturnRestoresOrigin() throws {
        let pdfURL = tempDir.appendingPathComponent("peek.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Sách Peek", pages: ["Trang 1", "Trang 2", "Trang 3"])
        let repo = FilePDFRepository(root: pdfsRoot)
        let staged = try repo.stageImport(from: pdfURL)
        try repo.commitImport(staged)

        let store = EPUBProgressStore(defaults: defaults, pdfRepository: repo)
        let vm = PDFReaderViewModel(bookId: staged.book.id, repository: repo, progressStore: store)
        vm.loadBookIfNeeded()
        vm.markRestoreCompleted()
        vm.handleViewportChanged(pageIndex: 0, verticalOffset: 0.35)
        vm.flushProgress()
        XCTAssertEqual(store.pdfPosition(for: staged.book)?.pageIndex, 0)

        let match = BookSearchMatch(
            id: "pdf-2-0",
            sectionTitle: "Trang 3",
            snippet: "Trang 3",
            matchUTF16Location: 0,
            matchUTF16Length: 7,
            target: .pdf(pageIndex: 2, utf16Start: 0, utf16Length: 7, witness: "Trang 3")
        )
        vm.jumpToSearchMatch(match)
        XCTAssertTrue(vm.isSearchPeeking)
        vm.handleViewportChanged(pageIndex: 2, verticalOffset: 0.8)
        vm.flushProgress()
        XCTAssertEqual(store.pdfPosition(for: staged.book)?.pageIndex, 0)

        vm.returnToSearchOrigin()
        XCTAssertFalse(vm.isSearchPeeking)
        XCTAssertEqual(vm.currentPageIndex, 0)

        vm.jumpToSearchMatch(match)
        vm.liveAnchorSampler = { (2, 0.6) }
        vm.confirmStayAtCurrentLocation()
        XCTAssertEqual(store.pdfPosition(for: staged.book)?.pageIndex, 2)
    }

    func testSourcePreviewNeverWritesProgressAndRejectsStaleRevision() throws {
        let suiteName = "abook-test-source-preview-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let pdfURL = tempDir.appendingPathComponent("peek.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Peek", pages: ["P1", "P2", "P3"], outlineTitles: [])
        let pdfRepo = FilePDFRepository(root: tempDir.appendingPathComponent("pdfs", isDirectory: true))
        let stagedPDF = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(stagedPDF)
        let pdfStore = EPUBProgressStore(defaults: defaults, pdfRepository: pdfRepo)

        let pdfPreview = PDFReaderViewModel(
            bookId: stagedPDF.book.id, repository: pdfRepo, progressStore: pdfStore,
            isPreviewOnly: true, previewImportId: stagedPDF.book.importId, previewPageIndex: 1
        )
        pdfPreview.loadBookIfNeeded()
        XCTAssertNil(pdfPreview.errorMessage)
        XCTAssertEqual(pdfPreview.currentPageIndex, 1)
        pdfPreview.markRestoreCompleted()
        pdfPreview.handleViewportChanged(pageIndex: 2, verticalOffset: 0.5)
        pdfPreview.flushProgress()
        XCTAssertNil(pdfStore.pdfPosition(for: stagedPDF.book))

        let stalePDF = PDFReaderViewModel(
            bookId: stagedPDF.book.id, repository: pdfRepo, progressStore: pdfStore,
            isPreviewOnly: true, previewImportId: UUID(), previewPageIndex: 1
        )
        stalePDF.loadBookIfNeeded()
        XCTAssertNotNil(stalePDF.errorMessage)
        XCTAssertNil(stalePDF.book)

        let epubURL = tempDir.appendingPathComponent("peek.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "EPUB Peek")
        let epubRepo = FileEPUBRepository(root: tempDir.appendingPathComponent("epubs", isDirectory: true))
        let stagedEPUB = try epubRepo.stageImport(from: epubURL)
        try epubRepo.commitImport(stagedEPUB)
        let epubStore = EPUBProgressStore(defaults: defaults, repository: epubRepo)

        let epubPreview = EPUBReaderViewModel(
            bookId: stagedEPUB.book.id, repository: epubRepo, progressStore: epubStore,
            isPreviewOnly: true, previewImportId: stagedEPUB.book.importId, previewSpineIndex: 1
        )
        epubPreview.loadBookIfNeeded()
        XCTAssertNil(epubPreview.errorMessage)
        XCTAssertEqual(epubPreview.spineIndex, 1)
        epubPreview.handleBridgeReady(generation: epubPreview.loadGeneration, progress: 0.5)
        epubPreview.handleBridgeScroll(generation: epubPreview.loadGeneration, progress: 0.8)
        epubPreview.flushProgress()
        XCTAssertNil(epubStore.position(for: stagedEPUB.book))
    }

    private func collectPDFMatches(
        source: BookSearchSource,
        query: String,
        ignoreDiacritics: Bool
    ) async -> [BookSearchMatch] {
        var matches: [BookSearchMatch] = []
        for await event in BookSearchService.search(source: source, query: query, ignoreDiacritics: ignoreDiacritics) {
            if case let .batch(_, _, batch) = event {
                matches.append(contentsOf: batch)
            }
        }
        return matches
    }
}

extension PDFReaderAndSearchTests {
    func testAnnotationStoreTransactionsRevisionLockCorruptSidecarAndMarkdownExport() throws {
        let pdfURL = tempDir.appendingPathComponent("ann.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Sách Ghi Chú", pages: ["Alpha beta gamma.", "Delta epsilon."])
        let repo = FilePDFRepository(root: pdfsRoot)
        let stagedV1 = try repo.stageImport(from: pdfURL)
        try repo.commitImport(stagedV1)
        let storeA = AnnotationStore(epubsRoot: tempDir.appendingPathComponent("epubs"), pdfsRoot: pdfsRoot)
        let storeB = AnnotationStore(epubsRoot: tempDir.appendingPathComponent("epubs"), pdfsRoot: pdfsRoot)
        let slug = stagedV1.book.id
        let v1Id = stagedV1.book.importId
        let loc1 = AnnotationLocator(unitIndex: 0, utf16Start: 0, utf16Length: 5, witness: "Alpha", quote: "Alpha")
        let loc2 = AnnotationLocator(unitIndex: 1, utf16Start: 0, utf16Length: 5, witness: "Delta", quote: "Delta")
        let overlap = AnnotationLocator(unitIndex: 0, utf16Start: 3, utf16Length: 4, witness: "ha b", quote: "ha b")

        guard case let .created(first, _) = try storeA.upsertHighlight(
            format: .pdf, slug: slug, expectedImportId: v1Id, locator: loc1, note: "Ý 1"
        ), case let .existing(dup, _) = try storeB.upsertHighlight(
            format: .pdf, slug: slug, expectedImportId: v1Id, locator: loc1
        ), case let .created(second, allAfterTwo) = try storeB.upsertHighlight(
            format: .pdf, slug: slug, expectedImportId: v1Id, locator: loc2
        ) else { return XCTFail("Unexpected upsert outcomes") }
        XCTAssertEqual(dup.id, first.id)
        XCTAssertEqual(allAfterTwo.count, 2)
        XCTAssertThrowsError(try storeB.upsertHighlight(
            format: .pdf, slug: slug, expectedImportId: v1Id, locator: overlap
        )) { XCTAssertEqual($0 as? AnnotationStoreError, .overlappingHighlight) }

        let (updated, _) = try storeA.updateNote(
            format: .pdf, slug: slug, expectedImportId: v1Id, id: second.id, note: "Ý 2"
        )
        XCTAssertEqual(updated.note, "Ý 2")
        let staleModel = BookAnnotationsModel(store: storeA)
        staleModel.beginAddNote(for: loc2)
        staleModel.draftNote = "Draft mới"
        XCTAssertFalse(staleModel.saveNoteEditor(format: .pdf, slug: slug, importId: v1Id))
        XCTAssertNotNil(staleModel.editorError)
        XCTAssertEqual(staleModel.draftNote, "Draft mới")
        XCTAssertEqual(staleModel.annotations.first { $0.id == second.id }?.note, "Ý 2")
        let md = try AnnotationMarkdownExporter.export(
            bookTitle: "Sách Ghi Chú",
            format: .pdf,
            annotations: storeA.load(format: .pdf, slug: slug, expectedImportId: v1Id),
            unitTitleProvider: { "Trang \($0 + 1)" }
        )
        XCTAssertTrue(md.contains("> Alpha") && md.contains("Ý 1") && md.contains("> Delta") && md.contains("Ý 2"))

        _ = try storeB.delete(format: .pdf, slug: slug, expectedImportId: v1Id, id: first.id)
        XCTAssertThrowsError(try storeA.updateNote(
            format: .pdf, slug: slug, expectedImportId: v1Id, id: first.id, note: "Revive"
        )) { XCTAssertEqual($0 as? AnnotationStoreError, .annotationNotFound) }

        try assertSidecarFailClosedAndRevisionLock(
            store: storeA, repo: repo, pdfURL: pdfURL, book: stagedV1.book, loc: loc1
        )
    }

    private func assertSidecarFailClosedAndRevisionLock(
        store: AnnotationStore,
        repo: FilePDFRepository,
        pdfURL: URL,
        book: PDFBook,
        loc: AnnotationLocator
    ) throws {
        let slug = book.id
        let v1Id = book.importId
        let sidecarURL = pdfsRoot.appendingPathComponent(slug).appendingPathComponent("annotations.json")
        let overflowSidecar = try JSONEncoder().encode(BookAnnotationFile(
            version: 1,
            importId: v1Id,
            items: [BookAnnotation(
                id: UUID(), unitIndex: 0, utf16Start: Int.max, utf16Length: 1,
                witness: "x", quote: "x", note: nil, createdAt: Date(), updatedAt: Date()
            )]
        ))
        try overflowSidecar.write(to: sidecarURL, options: .atomic)
        XCTAssertThrowsError(try store.load(format: .pdf, slug: slug, expectedImportId: v1Id)) {
            XCTAssertEqual($0 as? AnnotationStoreError, .corruptSidecar)
        }
        XCTAssertEqual(try Data(contentsOf: sidecarURL), overflowSidecar)

        let stagedV2 = try repo.stageImport(from: pdfURL)
        try repo.commitImport(stagedV2)
        XCTAssertThrowsError(try store.load(format: .pdf, slug: slug, expectedImportId: v1Id)) {
            XCTAssertEqual($0 as? AnnotationStoreError, .revisionMismatch)
        }
        try repo.deleteBook(slug: slug, expectedImportId: stagedV2.book.importId)
        XCTAssertThrowsError(try store.upsertHighlight(
            format: .pdf, slug: slug, expectedImportId: stagedV2.book.importId, locator: loc
        )) { XCTAssertEqual($0 as? AnnotationStoreError, .bookNotFound) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: pdfsRoot.appendingPathComponent(slug).path))
    }

    func testPDFHighlightRangeExtractionAndCrossPageRejection() throws {
        let pdfURL = tempDir.appendingPathComponent("ranges.pdf")
        try PDFTestBuilder.writePDF(
            to: pdfURL,
            title: "Range Test",
            pages: ["hello world hello again", "second page text"]
        )
        let doc = try XCTUnwrap(PDFDocument(url: pdfURL))
        let page0 = try XCTUnwrap(doc.page(at: 0))
        let page1 = try XCTUnwrap(doc.page(at: 1))
        let page0Text = try XCTUnwrap(page0.string as NSString?)
        let firstRange = page0Text.range(of: "hello")
        let secondRange = page0Text.range(
            of: "hello",
            options: [],
            range: NSRange(location: NSMaxRange(firstRange), length: page0Text.length - NSMaxRange(firstRange))
        )
        XCTAssertNotEqual(firstRange.location, secondRange.location)

        let firstSel = try XCTUnwrap(page0.selection(for: firstRange))
        let secondSel = try XCTUnwrap(page0.selection(for: secondRange))
        XCTAssertFalse(PDFHighlightMath.matchesProgrammaticSelection(secondSel, firstSel))
        XCTAssertTrue(try PDFHighlightMath.matchesProgrammaticSelection(
            firstSel,
            XCTUnwrap(page0.selection(for: firstRange))
        ))

        let outcome = PDFHighlightMath.extractSelection(from: secondSel, in: doc)
        guard case let .valid(pageIndex, text, locator) = outcome else {
            return XCTFail("Expected .valid outcome, got \(outcome)")
        }
        XCTAssertEqual(pageIndex, 0)
        XCTAssertEqual(text, "hello")
        XCTAssertEqual(locator.utf16Start, secondRange.location)
        XCTAssertEqual(locator.utf16Length, secondRange.length)
        XCTAssertEqual(locator.witness, "hello")

        let crossPage = try XCTUnwrap(doc.selection(from: page0, atCharacterIndex: 0, to: page1, atCharacterIndex: 5))
        XCTAssertEqual(PDFHighlightMath.extractSelection(from: crossPage, in: doc), .crossPage)
    }

    func testSavedFutureHighlightWithNoteRespectsSpoilerGuardWithoutLeakingDraft() async throws {
        let pdfURL = tempDir.appendingPathComponent("notes-guard.pdf")
        try PDFTestBuilder.writePDF(
            to: pdfURL, title: "Notes", pages: ["Trang 1 mở đầu.", "Trang 2 tiết lộ cốt truyện."], outlineTitles: []
        )
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let staged = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(staged)

        let center = NotificationCenter()
        let settingsStore = SettingsStore(userDefaults: defaults, notificationCenter: center)
        let keyStore = InMemoryAPIKeyStore()
        _ = settingsStore.addManualModel("gpt-test", toProviderId: "openai")
        settingsStore.setActiveModel(ActiveModelSelection(providerId: "openai", modelId: "gpt-test"))
        try keyStore.saveKey("sk-test", forProvider: "openai")
        if let provider = settingsStore.provider(withId: "openai") {
            settingsStore.recordConsent(forProvider: provider)
        }

        let coordinator = GatedStudyCoordinator()
        let vm = AIStudyViewModel(
            format: .pdf, slug: staged.book.id, importId: staged.book.importId.uuidString, bookTitle: "Notes",
            committedSpoilerUnitProvider: { 0 },
            coordinator: coordinator, settingsStore: settingsStore, keyStore: keyStore,
            pdfRepository: pdfRepo, notificationCenter: center
        )
        let futureWithNote = PassageSelection(
            bookKey: staged.book.bookKey,
            importId: staged.book.importId.uuidString,
            unitIndex: 1,
            text: "Trang 2 tiết lộ cốt truyện.",
            noteText: "Ghi chú bí mật không được lộ"
        )
        vm.requestAskAI(passage: futureWithNote)
        XCTAssertNil(vm.attachedPassage)
        XCTAssertEqual(vm.pendingSpoilerPassage, futureWithNote)
        XCTAssertEqual(vm.draftText, "")

        await vm.sendDraft()
        XCTAssertEqual(coordinator.sendTurnCalls, 0)
        XCTAssertNil(coordinator.lastSentText)

        vm.cancelUnlockSpoilerForPassage() // The alert binding clears pending state on dismissal.
        await vm.confirmUnlockSpoilerForPassage(futureWithNote)
        XCTAssertEqual(vm.attachedPassage, futureWithNote)
        XCTAssertNil(vm.pendingSpoilerPassage)

        await vm.sendDraft()
        XCTAssertEqual(coordinator.sendTurnCalls, 1)
        let sent = try XCTUnwrap(coordinator.lastSentText)
        XCTAssertTrue(sent.contains("Trang 2 tiết lộ cốt truyện."))
        XCTAssertTrue(sent.contains("Ghi chú bí mật không được lộ"))
    }

    func testBookStudyLoopOfflineFlowRepairRevealPlacementAndGuidedPromptCaps() throws {
        let pdfURL = tempDir.appendingPathComponent("guided.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Tài Chính", pages: ["Trang 1", "Trang 2"])
        let repo = FilePDFRepository(root: pdfsRoot)
        let staged = try repo.stageImport(from: pdfURL)
        try repo.commitImport(staged)
        let store = StudyLoopStore(epubsRoot: tempDir.appendingPathComponent("epubs"), pdfsRoot: pdfsRoot)
        let proposal = makeBondProposal(for: staged.book)
        _ = try store.saveProposal(proposal, format: .pdf, slug: staged.book.id, expectedImportId: staged.book.importId)

        let model = BookStudyLoopModel(store: store, notificationCenter: NotificationCenter())
        model.load(format: .pdf, slug: staged.book.id, importId: staged.book.importId)
        let lessonId = try XCTUnwrap(model.activeLesson?.id)
        let stepId = try XCTUnwrap(model.activeStep?.id)
        XCTAssertFalse(model.submitStepReasoning(" \n", lessonId: lessonId, stepId: stepId))
        model.revealStepWithoutAttempt()
        XCTAssertFalse(model.submitStepReasoning("Gõ sau khi đã xem", lessonId: lessonId, stepId: stepId))
        XCTAssertTrue(model.recordStepOutcome(
            .needsReview, format: .pdf, slug: staged.book.id, importId: staged.book.importId
        ))
        XCTAssertEqual(model.snapshot.attempts.last?.revealedBeforeAttempt, true)
        XCTAssertNil(model.snapshot.attempts.last?.learnerAnswer)

        model.startStepRepair()
        XCTAssertTrue(model.submitStepReasoning("Vì chiết khấu lớn hơn", lessonId: lessonId, stepId: stepId))
        XCTAssertTrue(model.recordStepOutcome(
            .skipped, format: .pdf, slug: staged.book.id, importId: staged.book.importId
        ))
        XCTAssertEqual(model.activeStep?.status, .skipped)
        XCTAssertTrue(model.advanceToNextStep(format: .pdf, slug: staged.book.id, importId: staged.book.importId))
        XCTAssertEqual(model.activeLesson?.currentStepIndex, 1)
        XCTAssertFalse(model.submitStepReasoning("Trả lời cho bước cũ", lessonId: lessonId, stepId: stepId))
        XCTAssertFalse(model.stepRevealed)
        XCTAssertTrue(model.stepDraftText.isEmpty)

        model.openTransferPractice(for: lessonId)
        let cardId = try XCTUnwrap(model.activePracticeCard?.id)
        XCTAssertFalse(model.submitPracticeReasoning("Trả lời cho thẻ cũ", cardId: UUID()))
        XCTAssertFalse(model.practiceRevealed)
        XCTAssertTrue(model.practiceDraftText.isEmpty)
        XCTAssertTrue(model.submitPracticeReasoning("Kỳ hạn dài nhạy lãi suất hơn", cardId: cardId))
        XCTAssertTrue(model.recordPracticeOutcome(
            .understood, format: .pdf, slug: staged.book.id, importId: staged.book.importId
        ))
        XCTAssertEqual(model.activePracticeCard?.status, .understood)
        assertPlacementAndGuidedPromptCaps(proposal: proposal)
    }

    private func makeBondProposal(for book: PDFBook) -> StudyLessonProposal {
        StudyLessonProposal(
            sessionId: 3, proposalId: "prop-bond", bookKey: book.bookKey,
            importId: book.importId.uuidString, goal: "Giá trái phiếu và lãi suất",
            steps: [
                StudyLessonProposalStep(
                    id: "s1",
                    title: "Dòng tiền",
                    checkQuestion: "Q1?",
                    rationale: "R1",
                    unitIndex: 0
                ),
                StudyLessonProposalStep(
                    id: "s2",
                    title: "Chiết khấu",
                    checkQuestion: "Q2?",
                    rationale: "R2",
                    unitIndex: 1
                ),
            ],
            practicePrompt: StudyLessonProposalPractice(
                id: "pr1", prompt: "Kỳ hạn 2 vs 10 năm?", rationale: "R3", unitIndex: 1
            )
        )
    }

    private func assertPlacementAndGuidedPromptCaps(proposal: StudyLessonProposal) {
        let origRow = StudyTranscriptItem(
            id: 10, kind: .tool, text: "{}", thinking: "", toolName: "study_propose_lesson",
            isError: false, errorMessage: nil, lessonProposalId: "prop-bond", lessonPresented: true,
            lessonDuplicate: false
        )
        let dupRow = StudyTranscriptItem(
            id: 11, kind: .tool, text: "{}", thinking: "", toolName: "study_propose_lesson",
            isError: false, errorMessage: nil, lessonProposalId: "prop-bond", lessonPresented: true,
            lessonDuplicate: true
        )
        XCTAssertEqual(
            StudyTranscriptLessonPlacement.build(items: [origRow, dupRow], durableProposals: [proposal])
                .anchoredByItemId.keys.sorted(),
            [10]
        )
        XCTAssertEqual(
            StudyTranscriptLessonPlacement.build(items: [dupRow], durableProposals: [proposal])
                .anchoredByItemId.keys.sorted(),
            [11]
        )
        let settings = SettingsStore(userDefaults: defaults, notificationCenter: NotificationCenter())
        settings.setGuidedPhasePrompt(String(repeating: "x", count: 700), for: .measure)
        XCTAssertEqual(settings.guidedPhasePrompt(for: .measure).count, GuidedStudyPhase.maxCustomChars)
        XCTAssertTrue(settings.promptText(for: .guidedStudy).contains("[1. Đo lường (Measure)]"))
        settings.setPromptText(String(repeating: "y", count: 1700), for: .qaTutor)
        XCTAssertEqual(settings.promptText(for: .qaTutor).count, StudyPromptPresetID.maxCustomChars)
        settings.resetAllGuidedPhasePrompts()
        XCTAssertEqual(settings.guidedPhasePrompt(for: .measure), GuidedStudyPhase.measure.defaultPrompt)
    }
}

// swiftlint:enable trailing_comma
