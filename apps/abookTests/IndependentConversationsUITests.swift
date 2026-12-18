// swiftlint:disable trailing_comma
@testable import abook
import Foundation
import XCTest

@MainActor
final class IndependentConversationsUITests: XCTestCase {
    private var tempDir: URL!
    private var epubsRoot: URL!
    private var pdfsRoot: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var settingsStore: SettingsStore!
    private var keyStore: InMemoryAPIKeyStore!
    private var controller: MockStudyEngineController!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("indep-conv-\(UUID().uuidString)")
        epubsRoot = tempDir.appendingPathComponent("epubs", isDirectory: true)
        pdfsRoot = tempDir.appendingPathComponent("pdfs", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "indep-conv-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        settingsStore = SettingsStore(userDefaults: defaults)
        keyStore = InMemoryAPIKeyStore()
        controller = MockStudyEngineController()

        let provider = AIProviderConfig(
            id: "openai",
            name: "OpenAI",
            baseUrl: "https://api.openai.com",
            models: [AIModelConfig(id: "gpt-4.1-mini", name: "GPT-4.1 mini")]
        )
        settingsStore.aiProviders = [provider]
        settingsStore.aiActiveModel = ActiveModelSelection(providerId: "openai", modelId: "gpt-4.1-mini")
        settingsStore.recordConsent(forProvider: provider)
        try keyStore.saveKey("sk-test-4a", forProvider: "openai")
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: suiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeSession(id: Int, bookKey: String, importId: String, title: String) -> StudySessionSummary {
        StudySessionSummary(
            id: id,
            bookKey: bookKey,
            importId: importId,
            title: title,
            createdAt: 1_700_000_000,
            lastActiveAt: 1_700_000_000,
            spoilerGuardEnabled: true,
            presetId: StudyPromptPresetID.qaTutor.rawValue,
            modelProvider: "openai",
            modelId: "gpt-4.1-mini",
            interruptedTurn: nil
        )
    }

    func testBookDeletionPreservesTranscriptAndAllowsDetachToContinueZeroBook() async throws {
        let pdfURL = tempDir.appendingPathComponent("keep-chat.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Sách Giải Tích", pages: ["Trang 1"])
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let staged = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(staged)

        let bookKey = BookFormat.pdf.bookKey(slug: staged.book.id)
        let session = makeSession(
            id: 7,
            bookKey: bookKey,
            importId: staged.book.importId.uuidString,
            title: "Phiên Giải Tích"
        )
        controller.sessions = [session]
        let item = StudyTranscriptItem(
            id: 1, kind: .assistant, text: "Lịch sử cũ vẫn còn nguyên", thinking: "",
            toolName: nil, isError: false, errorMessage: nil
        )
        controller.transcriptsBySessionId[7] = PiTranscriptSnapshot(
            session: session, items: [item], quizzes: [], interrupted: false
        )

        let center = NotificationCenter()
        let vm = AIStudyViewModel(
            pinnedSessionId: 7, coordinator: controller, settingsStore: settingsStore, keyStore: keyStore,
            epubRepository: FileEPUBRepository(root: epubsRoot), pdfRepository: pdfRepo,
            progressStore: EPUBProgressStore(defaults: defaults, pdfRepository: pdfRepo),
            notificationCenter: center
        )
        await vm.onPanelOpened()
        XCTAssertEqual(vm.transcriptItems.count, 1)
        XCTAssertFalse(vm.isSelectedSessionReadOnly)

        try pdfRepo.deleteBook(slug: staged.book.id, expectedImportId: staged.book.importId)
        center.post(name: .abookLibraryDidChange, object: nil, userInfo: ["bookKey": bookKey, "action": "deleted"])

        XCTAssertEqual(vm.transcriptItems.count, 1, "Deleting book MUST preserve conversation transcript")
        guard case .missingBook = vm.activeAttachmentStatus else {
            return XCTFail("Expected missingBook attachment status, got \(vm.activeAttachmentStatus)")
        }
        XCTAssertTrue(vm.isSelectedSessionReadOnly)

        // Simulate SwiftUI alert dismissal clearing pendingAttachmentMutation BEFORE confirm Task runs
        vm.requestDetachBook()
        let capturedMutation = try XCTUnwrap(vm.pendingAttachmentMutation)
        let capturedSession = try XCTUnwrap(vm.selectedSession)
        vm.cancelPendingAttachmentMutation()
        await vm.confirmPendingAttachmentMutation(capturedMutation, expectedSession: capturedSession)
        XCTAssertEqual(vm.activeAttachmentStatus, .none)
        XCTAssertFalse(vm.isSelectedSessionReadOnly)

        vm.draftText = "Tiếp tục hỏi không cần sách"
        await vm.sendDraft()
        XCTAssertEqual(controller.recordedSends.count, 1)

        // Sibling deleting pinned session clears metadata and signals parent to pop
        controller.sessions = []
        controller.transcriptsBySessionId.removeValue(forKey: 7)
        try await vm.refreshSessions(selectFirstIfNeeded: false, changedSessionId: 7)
        XCTAssertTrue(vm.didDeletePinnedSession)
        XCTAssertNil(vm.selectedSession)
    }

    func testStaleRevisionAttachmentUpgradesToLiveImportWithFreshAlias() async throws {
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let pdf1 = tempDir.appendingPathComponent("algo.pdf")
        try PDFTestBuilder.writePDF(to: pdf1, title: "Thuật Toán", pages: ["Bản 1"])
        let staged1 = try pdfRepo.stageImport(from: pdf1)
        try pdfRepo.commitImport(staged1)

        let bookKey = BookFormat.pdf.bookKey(slug: staged1.book.id)
        controller.sessions = [
            makeSession(
                id: 11,
                bookKey: bookKey,
                importId: staged1.book.importId.uuidString,
                title: "Phiên Thuật Toán"
            ),
        ]

        // Overwrite with v2 on disk
        let pdf2 = tempDir.appendingPathComponent("algo.pdf")
        try PDFTestBuilder.writePDF(to: pdf2, title: "Thuật Toán", pages: ["Bản 2"])
        let staged2 = try pdfRepo.stageImport(from: pdf2)
        try pdfRepo.commitImport(staged2)

        // Stale v1 Reader MUST remain read-only and refuse in-place upgrade (cannot pair v2 ID with v1 page)
        let v1Reader = AIStudyViewModel(
            format: .pdf,
            slug: staged1.book.id,
            importId: staged1.book.importId.uuidString,
            bookTitle: staged1.book.title,
            committedSpoilerUnitProvider: { 20 },
            coordinator: controller,
            settingsStore: settingsStore,
            keyStore: keyStore,
            epubRepository: FileEPUBRepository(root: epubsRoot),
            pdfRepository: pdfRepo,
            progressStore: EPUBProgressStore(defaults: defaults, pdfRepository: pdfRepo)
        )
        await v1Reader.onPanelOpened()
        v1Reader.isBookRevisionStale = true
        v1Reader.refreshAttachmentStatus()
        XCTAssertFalse(v1Reader.canUpgradeStaleAttachmentInPlace)
        v1Reader.requestUpgradeAttachment()
        XCTAssertNil(v1Reader.pendingAttachmentMutation)

        // Standalone Conversations tab CAN safely upgrade to v2 (uses v2's real committed progress)
        let vm = AIStudyViewModel(
            pinnedSessionId: 11,
            coordinator: controller,
            settingsStore: settingsStore,
            keyStore: keyStore,
            epubRepository: FileEPUBRepository(root: epubsRoot),
            pdfRepository: pdfRepo,
            progressStore: EPUBProgressStore(defaults: defaults, pdfRepository: pdfRepo)
        )
        await vm.onPanelOpened()
        if case let .staleRevision(_, liveImportId, _) = vm.activeAttachmentStatus {
            XCTAssertEqual(liveImportId, staged2.book.importId.uuidString)
        } else {
            XCTFail("Expected staleRevision status")
        }
        XCTAssertTrue(vm.isSelectedSessionReadOnly)
        XCTAssertTrue(vm.canUpgradeStaleAttachmentInPlace)

        vm.requestUpgradeAttachment()
        await vm.confirmPendingAttachmentMutation()
        XCTAssertEqual(vm.selectedSession?.primaryAttachment?.alias, "b2")
        XCTAssertEqual(vm.selectedSession?.primaryAttachment?.importId, staged2.book.importId.uuidString)
        XCTAssertFalse(vm.isSelectedSessionReadOnly)
    }

    func testLibrarySearchMatchesVietnameseTitleAndAuthorCaseAndDiacriticInsensitively() async throws {
        let epubRepo = FileEPUBRepository(root: epubsRoot)
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let epubURL = tempDir.appendingPathComponent("dac-nhan-tam.epub")
        try EPUBTestZIPBuilder.writeSimpleEPUB3(to: epubURL, title: "Đắc Nhân Tâm", author: "Dale Carnegie")
        let stagedEPUB = try epubRepo.stageImport(from: epubURL)
        try epubRepo.commitImport(stagedEPUB)

        let pdfURL = tempDir.appendingPathComponent("giai-thuat.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Nhập Môn Giải Thuật", author: "Nguyễn Văn An", pages: ["P1"])
        let stagedPDF = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(stagedPDF)

        let vm = LibraryViewModel(
            epubRepository: epubRepo,
            pdfRepository: pdfRepo,
            epubProgressStore: EPUBProgressStore(defaults: defaults, repository: epubRepo, pdfRepository: pdfRepo)
        )
        await vm.load(force: true)
        XCTAssertEqual(vm.filteredItems.count, 2)

        // Match Vietnamese đ/Đ without diacritics
        vm.searchText = "dac nhan"
        XCTAssertEqual(vm.filteredItems.map(\.sortTitle), ["Đắc Nhân Tâm"])

        // Match by author without diacritics
        vm.searchText = "nguyen van an"
        XCTAssertEqual(vm.filteredItems.map(\.sortTitle), ["Nhập Môn Giải Thuật"])

        // No match
        vm.searchText = "khong ton tai"
        XCTAssertTrue(vm.filteredItems.isEmpty)
        XCTAssertTrue(vm.isSearchActive)
    }
}

// swiftlint:enable trailing_comma
