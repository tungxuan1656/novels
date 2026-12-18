// swiftlint:disable trailing_comma
@testable import abook
import Foundation
import XCTest

@MainActor
private final class MockStudyEngineController: StudyEngineControlling {
    struct RecordedSend {
        let sessionId: Int
        let text: String?
        let continueInterrupted: Bool
        let providerId: String
        let thinkingLevel: AIThinkingLevel
    }

    var isTurnActive = false
    var eventHandlers: [UUID: (PiEngineStreamEvent) -> Void] = [:]
    var terminationHandlers: [UUID: (PiOpenSnapshot?) -> Void] = [:]
    var sessions: [StudySessionSummary] = []
    var transcriptsBySessionId: [Int: PiTranscriptSnapshot] = [:]
    var nextSessionId = 1
    var recordedSends: [RecordedSend] = []
    var stoppedOwners: [(ownerId: UUID, sessionId: Int?)] = []
    var syncedProviderCounts: [Int] = []
    var nextSendResult = PiTurnResult(status: "done", text: "Câu trả lời mẫu", error: nil, reason: nil)
    var onSendHook: ((UUID, Int) -> Void)?

    func registerEventHandler(ownerId: UUID, handler: @escaping (PiEngineStreamEvent) -> Void) {
        eventHandlers[ownerId] = handler
    }

    func unregisterEventHandler(ownerId: UUID) {
        eventHandlers.removeValue(forKey: ownerId)
    }

    func registerTerminationHandler(ownerId: UUID, handler: @escaping (PiOpenSnapshot?) -> Void) {
        terminationHandlers[ownerId] = handler
    }

    func unregisterTerminationHandler(ownerId: UUID) {
        terminationHandlers.removeValue(forKey: ownerId)
    }

    func ensureStarted(providers: [AIProviderConfig]) async throws -> PiOpenSnapshot {
        let interrupted = sessions.filter { $0.interruptedTurn != nil }.map(\.id)
        return PiOpenSnapshot(sessions: sessions, interruptedIds: interrupted)
    }

    func syncProvidersIfIdle(_ providers: [AIProviderConfig]) async {
        syncedProviderCounts.append(providers.count)
    }

    func listSessions(bookKey: String) async throws -> [StudySessionSummary] {
        sessions.filter { $0.bookKey == bookKey }
    }

    func transcript(sessionId: Int) async throws -> PiTranscriptSnapshot {
        if let snap = transcriptsBySessionId[sessionId] {
            return snap
        }
        let session = sessions.first { $0.id == sessionId }
        return PiTranscriptSnapshot(
            session: session,
            items: [],
            quizzes: [],
            interrupted: session?.interruptedTurn != nil
        )
    }

    func createSession(
        context: TurnBookContext,
        title: String,
        presetId: StudyPromptPresetID,
        model: ActiveModelSelection
    ) async throws -> StudySessionSummary {
        let created = StudySessionSummary(
            id: nextSessionId,
            bookKey: context.bookKey,
            importId: context.importId,
            title: title,
            createdAt: Date().timeIntervalSince1970,
            lastActiveAt: Date().timeIntervalSince1970,
            spoilerGuardEnabled: context.spoilerGuardEnabled,
            presetId: presetId.rawValue,
            modelProvider: model.providerId,
            modelId: model.modelId,
            interruptedTurn: nil
        )
        nextSessionId += 1
        sessions.insert(created, at: 0)
        return created
    }

    func deleteSession(sessionId: Int) async throws {
        sessions.removeAll { $0.id == sessionId }
        transcriptsBySessionId.removeValue(forKey: sessionId)
    }

    // swiftlint:disable:next function_parameter_count
    func sendTurn(
        ownerId: UUID,
        sessionId: Int,
        context: TurnBookContext,
        text: String?,
        continueInterrupted: Bool,
        presetId: StudyPromptPresetID,
        presetPrompt: String,
        model: ActiveModelSelection,
        provider: AIProviderConfig,
        providers: [AIProviderConfig],
        thinkingLevel: AIThinkingLevel
    ) async throws -> PiTurnResult {
        recordedSends.append(RecordedSend(
            sessionId: sessionId,
            text: text,
            continueInterrupted: continueInterrupted,
            providerId: provider.id,
            thinkingLevel: thinkingLevel
        ))
        onSendHook?(ownerId, sessionId)
        return nextSendResult
    }

    func stopTurn(ownerId: UUID, sessionId: Int?) async {
        stoppedOwners.append((ownerId, sessionId))
    }
}

@MainActor
final class AIStudyViewModelTests: XCTestCase {
    private var tempDir: URL!
    private var pdfsRoot: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var settingsStore: SettingsStore!
    private var keyStore: InMemoryAPIKeyStore!
    private var controller: MockStudyEngineController!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ai-study-vm-\(UUID().uuidString)")
        pdfsRoot = tempDir.appendingPathComponent("pdfs", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "ai-study-vm-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        settingsStore = SettingsStore(userDefaults: defaults)
        if var openAI = settingsStore.aiProviders.first {
            openAI.models = [AIModelConfig(id: "gpt-4.1-mini", name: "GPT-4.1 mini")]
            settingsStore.aiProviders = [openAI]
            settingsStore.save()
        }
        keyStore = InMemoryAPIKeyStore()
        controller = MockStudyEngineController()
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: suiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeSeededPDF() throws -> (book: PDFBook, toolService: BookToolService) {
        let pdfURL = tempDir.appendingPathComponent("study.pdf")
        try PDFTestBuilder.writePDF(
            to: pdfURL,
            title: "Giải Tích",
            pages: [
                "Trang 1: Định nghĩa giới hạn dãy số.",
                "Trang 2: Nội dung chương sau về tích phân suy rộng.",
            ],
            outlineTitles: [("Chương 1", 0), ("Chương 2", 1)]
        )
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let staged = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(staged)
        let toolService = BookToolService(pdfRepository: pdfRepo)
        return (staged.book, toolService)
    }

    func testUnconfiguredProviderOpensSettingsAndConsentBindsToDestination() async throws {
        let (book, toolService) = try makeSeededPDF()
        let vm = AIStudyViewModel(
            format: .pdf,
            slug: book.id,
            importId: book.importId.uuidString,
            bookTitle: book.title,
            committedSpoilerUnitProvider: { 0 },
            coordinator: controller,
            settingsStore: settingsStore,
            keyStore: keyStore,
            bookToolService: toolService
        )
        defer { vm.teardown() }

        XCTAssertFalse(vm.isProviderConfigured)
        vm.draftText = "Giải thích trang 1"
        await vm.sendDraft()
        XCTAssertTrue(vm.showSettingsSheet)
        XCTAssertTrue(controller.recordedSends.isEmpty)

        // Configure OpenAI key -> first send MUST prompt destination-bound outbound consent
        try keyStore.saveKey("sk-test-key", forProvider: "openai")
        XCTAssertTrue(vm.isProviderConfigured)
        vm.showSettingsSheet = false
        await vm.sendDraft()
        XCTAssertTrue(vm.showOutboundConsentAlert)
        XCTAssertEqual(vm.outboundConsentProvider?.baseUrl, "https://api.openai.com")
        XCTAssertEqual(vm.outboundConsentProvider?.resolvedEngineBaseURLString, "https://api.openai.com/v1")
        XCTAssertTrue(controller.recordedSends.isEmpty)

        // Accepting consent records destination and executes the pending send
        await vm.acceptOutboundConsentAndContinue()
        XCTAssertEqual(controller.recordedSends.count, 1)
        XCTAssertTrue(settingsStore.hasConsented(toDestination: "https://api.openai.com/v1"))

        // Switching to a brand-new self-hosted endpoint requires fresh disclosure for THAT destination
        let localServer = AIProviderConfig(
            id: "custom-ollama",
            name: "Ollama Local",
            baseUrl: "http://127.0.0.1:11434/v1",
            protocolType: .openAICompletions,
            models: [AIModelConfig(id: "qwen3:8b")],
            isBuiltIn: false,
            requiresAPIKey: false,
            authHeaderStyle: .none
        )
        settingsStore.aiCustomProviders = [localServer]
        settingsStore.aiActiveModel = ActiveModelSelection(providerId: localServer.id, modelId: "qwen3:8b")
        vm.draftText = "Hỏi máy chủ nội bộ"
        await vm.sendDraft()
        XCTAssertTrue(vm.showOutboundConsentAlert)
        XCTAssertEqual(vm.outboundConsentProvider?.baseUrl, "http://127.0.0.1:11434/v1")
    }

    func testPassageSelectionEnforcesSpoilerGuardOnPickAndRevalidatesAtSend() async throws {
        let (book, toolService) = try makeSeededPDF()
        try keyStore.saveKey("sk-test-key", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")

        let vm = AIStudyViewModel(
            format: .pdf,
            slug: book.id,
            importId: book.importId.uuidString,
            bookTitle: book.title,
            committedSpoilerUnitProvider: { 0 },
            coordinator: controller,
            settingsStore: settingsStore,
            keyStore: keyStore,
            bookToolService: toolService
        )
        defer { vm.teardown() }

        let futureQuote = PassageSelection(
            bookKey: BookFormat.pdf.bookKey(slug: book.id),
            importId: book.importId.uuidString,
            unitIndex: 1,
            text: "tích phân suy rộng"
        )

        // Picking a quote past committed page 0 triggers Spoiler Guard unlock confirmation
        vm.requestAskAI(passage: futureQuote)
        XCTAssertNil(vm.attachedPassage)
        XCTAssertEqual(vm.pendingSpoilerPassage, futureQuote)

        // Confirming unlock disables Spoiler Guard and attaches the quote
        vm.confirmUnlockSpoilerForPassage()
        XCTAssertFalse(vm.spoilerGuardEnabled)
        XCTAssertEqual(vm.attachedPassage, futureQuote)

        // Toggling Spoiler Guard back ON before Send MUST revalidate and block instead of leaking!
        vm.spoilerGuardEnabled = true
        await vm.sendDraft()
        XCTAssertTrue(controller.recordedSends.isEmpty)
        XCTAssertEqual(vm.pendingSpoilerPassage, futureQuote)

        // Turning Spoiler Guard back OFF allows the quote to send cleanly
        vm.confirmUnlockSpoilerForPassage()
        await vm.sendDraft()
        XCTAssertEqual(controller.recordedSends.count, 1)
        XCTAssertTrue(controller.recordedSends[0].text?.contains("tích phân suy rộng") == true)
    }

    func testHistoricalReadOnlySessionAndSeparateInterruptedContinueVsDraftSend() async throws {
        let (book, toolService) = try makeSeededPDF()
        try keyStore.saveKey("sk-test-key", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")

        let oldSession = StudySessionSummary(
            id: 10,
            bookKey: BookFormat.pdf.bookKey(slug: book.id),
            importId: UUID().uuidString,
            title: "Phiên bản cũ",
            createdAt: 100,
            lastActiveAt: 100,
            spoilerGuardEnabled: true,
            presetId: StudyPromptPresetID.qaTutor.rawValue,
            modelProvider: "openai",
            modelId: "gpt-4.1-mini",
            interruptedTurn: nil
        )
        let currentSession = StudySessionSummary(
            id: 11,
            bookKey: BookFormat.pdf.bookKey(slug: book.id),
            importId: book.importId.uuidString,
            title: "Phiên hiện tại",
            createdAt: 200,
            lastActiveAt: 200,
            spoilerGuardEnabled: true,
            presetId: StudyPromptPresetID.qaTutor.rawValue,
            modelProvider: "openai",
            modelId: "gpt-4.1-mini",
            interruptedTurn: StudyInterruptedTurn(requestId: "interrupted-1", timestamp: 200, reason: "interrupted")
        )
        controller.sessions = [currentSession, oldSession]

        let vm = AIStudyViewModel(
            format: .pdf,
            slug: book.id,
            importId: book.importId.uuidString,
            bookTitle: book.title,
            committedSpoilerUnitProvider: { 0 },
            coordinator: controller,
            settingsStore: settingsStore,
            keyStore: keyStore,
            bookToolService: toolService
        )
        defer { vm.teardown() }

        await vm.onPanelOpened()
        XCTAssertEqual(vm.selectedSessionId, 11)
        XCTAssertTrue(vm.isSessionInterrupted)

        // Switching to old importId session marks it strictly read-only
        await vm.selectSession(10)
        XCTAssertTrue(vm.isSelectedSessionReadOnly)
        vm.draftText = "Không được gửi vào phiên cũ"
        await vm.sendDraft()
        XCTAssertTrue(controller.recordedSends.isEmpty)

        // Back to current session: Continue interrupted does NOT consume draftText
        await vm.selectSession(11)
        XCTAssertFalse(vm.isSelectedSessionReadOnly)
        vm.draftText = "Bản nháp giữ nguyên"
        await vm.retryInterruptedTurn()
        XCTAssertEqual(controller.recordedSends.count, 1)
        XCTAssertTrue(controller.recordedSends[0].continueInterrupted)
        XCTAssertNil(controller.recordedSends[0].text)
        XCTAssertEqual(vm.draftText, "Bản nháp giữ nguyên")
    }

    func testStreamingQuizEventAndOwnerScopedStop() async throws {
        let (book, toolService) = try makeSeededPDF()
        let vm = AIStudyViewModel(
            format: .pdf,
            slug: book.id,
            importId: book.importId.uuidString,
            bookTitle: book.title,
            committedSpoilerUnitProvider: { 0 },
            coordinator: controller,
            settingsStore: settingsStore,
            keyStore: keyStore,
            bookToolService: toolService
        )
        defer { vm.teardown() }
        vm.selectedSessionId = 11

        let quiz = StudyQuizPresentation(
            sessionId: 11,
            bookKey: BookFormat.pdf.bookKey(slug: book.id),
            quizId: "q-1",
            questions: [
                StudyQuizQuestion(
                    id: "item-1",
                    question: "Trang 1 nói về gì?",
                    options: ["Giới hạn dãy số", "Hình học"],
                    correctIndex: 0,
                    explanation: "Trang 1 nêu định nghĩa giới hạn dãy số.",
                    citation: "Trang 1"
                ),
            ]
        )
        controller.eventHandlers[vm.ownerId]?(.quizPresented(generation: 1, sessionId: 11, turnId: "t", quiz: quiz))
        XCTAssertEqual(vm.quizzes.count, 1)
        vm.selectQuizOption(quizId: quiz.id, questionId: "item-1", optionIndex: 0)
        XCTAssertEqual(vm.selectedOption(quizId: quiz.id, questionId: "item-1"), 0)
        vm.resetQuiz(quiz)
        XCTAssertNil(vm.selectedOption(quizId: quiz.id, questionId: "item-1"))

        await vm.stopStreaming()
        XCTAssertEqual(controller.stoppedOwners.first?.ownerId, vm.ownerId)
    }

    func testOverwriteNotificationMarksRevisionStaleAndBlocksNewSession() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        let (book, toolService) = try makeSeededPDF()
        let bookKey = BookFormat.pdf.bookKey(slug: book.id)
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")
        let center = NotificationCenter()

        let vm = AIStudyViewModel(
            format: .pdf,
            slug: book.id,
            importId: book.importId.uuidString,
            bookTitle: book.title,
            committedSpoilerUnitProvider: { 0 },
            coordinator: controller,
            settingsStore: settingsStore,
            keyStore: keyStore,
            bookToolService: toolService,
            notificationCenter: center
        )
        defer { vm.teardown() }

        vm.attachedPassage = PassageSelection(
            bookKey: bookKey,
            importId: book.importId.uuidString,
            unitIndex: 0,
            text: "Trang một"
        )

        // Sibling window overwrites the book with a new importId
        let newRevision = UUID().uuidString
        center.post(
            name: .abookLibraryDidChange,
            object: nil,
            userInfo: ["bookKey": bookKey, "action": "overwritten", "importId": newRevision]
        )

        XCTAssertTrue(vm.isBookRevisionStale)
        XCTAssertTrue(vm.isSelectedSessionReadOnly)
        XCTAssertNil(vm.attachedPassage)
        XCTAssertEqual(vm.currentImportId, book.importId.uuidString)

        // Cannot create a new session or send against stale loaded revision
        let initialSessionCount = vm.sessions.count
        await vm.createNewSession()
        XCTAssertEqual(vm.sessions.count, initialSessionCount)

        vm.draftText = "Không được gửi khi bản sách đã cũ"
        await vm.sendDraft()
        XCTAssertTrue(controller.recordedSends.isEmpty)
    }

    func testEnsureBoundRestoresHandlersAfterTeardown() throws {
        let (book, toolService) = try makeSeededPDF()
        let center = NotificationCenter()
        let vm = AIStudyViewModel(
            format: .pdf,
            slug: book.id,
            importId: book.importId.uuidString,
            bookTitle: book.title,
            committedSpoilerUnitProvider: { 0 },
            coordinator: controller,
            settingsStore: settingsStore,
            keyStore: keyStore,
            bookToolService: toolService,
            notificationCenter: center
        )
        defer { vm.teardown() }
        vm.selectedSessionId = 21

        // Simulate pushing TOC (triggers .onDisappear -> teardown) and returning (.onAppear -> ensureBound)
        vm.teardown()
        XCTAssertNil(controller.eventHandlers[vm.ownerId])

        vm.ensureBound()
        XCTAssertNotNil(controller.eventHandlers[vm.ownerId])
        controller.eventHandlers[vm.ownerId]?(.textDelta(generation: 1, sessionId: 21, turnId: "t", delta: "Xin chào"))
        XCTAssertEqual(vm.streamingText, "Xin chào")

        center.post(
            name: .abookLibraryDidChange,
            object: nil,
            userInfo: ["bookKey": BookFormat.pdf.bookKey(slug: book.id), "action": "deleted"]
        )
        XCTAssertTrue(vm.isBookDeleted)
    }
}

// swiftlint:enable trailing_comma
