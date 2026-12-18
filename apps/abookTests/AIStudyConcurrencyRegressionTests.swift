@testable import abook
import Foundation
import XCTest

@MainActor
private final class ConcurrencyProbeController: StudyEngineControlling {
    var isTurnActive = false
    var sessions: [StudySessionSummary] = []
    var transcriptsBySessionId: [Int: PiTranscriptSnapshot] = [:]
    var transcriptErrorsBySessionId: [Int: Error] = [:]
    var nextSessionId = 200
    var sendCallCount = 0
    var recordedSendContexts: [TurnBookContext] = []
    var createdSessionContexts: [TurnBookContext] = []
    var nextSendResult = PiTurnResult(status: "done", text: "OK", error: nil, reason: nil)

    var suspendNextEnsureStarted = false
    var ensureStartedGates: [CheckedContinuation<Void, Never>] = []
    var suspendNextCreateSession = false
    var createSessionGates: [CheckedContinuation<Void, Never>] = []
    var suspendNextSendTurn = false
    var sendTurnGates: [CheckedContinuation<Void, Never>] = []
    var suspendNextStopTurn = false
    var stopTurnGates: [CheckedContinuation<Void, Never>] = []
    var suspendedTranscriptSessionIds: Set<Int> = []
    var transcriptGates: [Int: CheckedContinuation<Void, Never>] = [:]

    func registerEventHandler(ownerId: UUID, handler: @escaping (PiEngineStreamEvent) -> Void) {}
    func unregisterEventHandler(ownerId: UUID) {}
    func registerTerminationHandler(ownerId: UUID, handler: @escaping (PiOpenSnapshot?) -> Void) {}
    func unregisterTerminationHandler(ownerId: UUID) {}

    func ensureStarted(providers: [AIProviderConfig]) async throws -> PiOpenSnapshot {
        if suspendNextEnsureStarted {
            suspendNextEnsureStarted = false
            await withCheckedContinuation { continuation in
                ensureStartedGates.append(continuation)
            }
        }
        return PiOpenSnapshot(sessions: sessions, interruptedIds: [])
    }

    func syncProvidersIfIdle(_ providers: [AIProviderConfig]) async {}

    func listSessions(bookKey: String) async throws -> [StudySessionSummary] {
        sessions.filter { $0.bookKey == bookKey }
    }

    func transcript(sessionId: Int) async throws -> PiTranscriptSnapshot {
        if suspendedTranscriptSessionIds.contains(sessionId) {
            suspendedTranscriptSessionIds.remove(sessionId)
            await withCheckedContinuation { continuation in
                transcriptGates[sessionId] = continuation
            }
        }
        if let err = transcriptErrorsBySessionId[sessionId] {
            throw err
        }
        if let snap = transcriptsBySessionId[sessionId] {
            return snap
        }
        return PiTranscriptSnapshot(
            session: sessions.first { $0.id == sessionId },
            items: [],
            quizzes: [],
            interrupted: false
        )
    }

    func createSession(
        context: TurnBookContext,
        title: String,
        presetId: StudyPromptPresetID,
        model: ActiveModelSelection
    ) async throws -> StudySessionSummary {
        if suspendNextCreateSession {
            suspendNextCreateSession = false
            await withCheckedContinuation { continuation in
                createSessionGates.append(continuation)
            }
        }
        createdSessionContexts.append(context)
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
        sendCallCount += 1
        recordedSendContexts.append(context)
        if suspendNextSendTurn {
            suspendNextSendTurn = false
            await withCheckedContinuation { continuation in
                sendTurnGates.append(continuation)
            }
        }
        return nextSendResult
    }

    func stopTurn(ownerId: UUID, sessionId: Int?) async {
        if suspendNextStopTurn {
            suspendNextStopTurn = false
            await withCheckedContinuation { continuation in
                stopTurnGates.append(continuation)
            }
        }
    }
}

@MainActor
final class AIStudyConcurrencyRegressionTests: XCTestCase {
    private var tempDir: URL!
    private var pdfsRoot: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var settingsStore: SettingsStore!
    private var keyStore: InMemoryAPIKeyStore!
    private var controller: ConcurrencyProbeController!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ai-conc-\(UUID().uuidString)")
        pdfsRoot = tempDir.appendingPathComponent("pdfs", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "ai-conc-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        settingsStore = SettingsStore(userDefaults: defaults)
        if var openAI = settingsStore.aiProviders.first {
            openAI.models = [AIModelConfig(id: "gpt-4.1-mini", name: "GPT-4.1 mini")]
            settingsStore.aiProviders = [openAI]
            settingsStore.save()
        }
        keyStore = InMemoryAPIKeyStore()
        controller = ConcurrencyProbeController()
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: suiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeBookAndViewModel() throws -> (PDFBook, AIStudyViewModel) {
        let pdfURL = tempDir.appendingPathComponent("conc.pdf")
        try PDFTestBuilder.writePDF(
            to: pdfURL,
            title: "Sách Đồng Thời",
            pages: ["Nội dung trang một.", "Nội dung trang hai chưa đọc."]
        )
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let staged = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(staged)
        let toolService = BookToolService(
            epubRepository: FileEPUBRepository(root: tempDir.appendingPathComponent("epubs")),
            pdfRepository: pdfRepo
        )
        let vm = AIStudyViewModel(
            format: .pdf,
            slug: staged.book.id,
            importId: staged.book.importId.uuidString,
            bookTitle: staged.book.title,
            committedSpoilerUnitProvider: { 0 },
            coordinator: controller,
            settingsStore: settingsStore,
            keyStore: keyStore,
            bookToolService: toolService
        )
        return (staged.book, vm)
    }

    func testMidStartupProviderDestinationEditAbortsAndRepromptsForBothSendAndRetry() async throws {
        let customV1 = AIProviderConfig(
            id: "custom-edit",
            name: "Local Proxy",
            baseUrl: "http://127.0.0.1:8080/v1",
            protocolType: .openAICompletions,
            models: [AIModelConfig(id: "m1", name: "m1")],
            isBuiltIn: false,
            requiresAPIKey: false,
            authHeaderStyle: .none
        )
        settingsStore.aiCustomProviders = [customV1]
        settingsStore.aiActiveModel = ActiveModelSelection(providerId: customV1.id, modelId: "m1")
        settingsStore.recordConsent(forDestination: customV1.baseUrl)

        let (book, vm) = try makeBookAndViewModel()
        defer { vm.teardown() }
        let bookKey = BookFormat.pdf.bookKey(slug: book.id)
        let interruptedSession = StudySessionSummary(
            id: 40,
            bookKey: bookKey,
            importId: book.importId.uuidString,
            title: "Phiên 1",
            createdAt: 1,
            lastActiveAt: 1,
            spoilerGuardEnabled: true,
            presetId: StudyPromptPresetID.qaTutor.rawValue,
            modelProvider: customV1.id,
            modelId: "m1",
            interruptedTurn: StudyInterruptedTurn(requestId: "r1", timestamp: 1, reason: "interrupted")
        )
        controller.sessions = [interruptedSession]
        await vm.onPanelOpened()

        // 1. Draft Send: suspend startup, edit provider URL to /v1/team in sibling window
        controller.suspendNextEnsureStarted = true
        vm.draftText = "Hỏi thử"
        let draftTask = Task { await vm.sendDraft() }
        while controller.ensureStartedGates.isEmpty {
            await Task.yield()
        }
        var edited = customV1
        edited.baseUrl = "http://127.0.0.1:8080/v1/team"
        settingsStore.aiCustomProviders = [edited]
        controller.ensureStartedGates.removeFirst().resume()
        await draftTask.value

        XCTAssertEqual(controller.sendCallCount, 0)
        XCTAssertTrue(vm.showOutboundConsentAlert)
        XCTAssertEqual(vm.outboundConsentProvider?.baseUrl, "http://127.0.0.1:8080/v1/team")
        XCTAssertEqual(vm.draftText, "Hỏi thử")
        vm.cancelOutboundConsent()

        // 2. Interrupted Retry: restore /v1, suspend startup, edit to /v1/team
        settingsStore.aiCustomProviders = [customV1]
        controller.suspendNextEnsureStarted = true
        let retryTask = Task { await vm.retryInterruptedTurn() }
        while controller.ensureStartedGates.isEmpty {
            await Task.yield()
        }
        settingsStore.aiCustomProviders = [edited]
        controller.ensureStartedGates.removeFirst().resume()
        await retryTask.value

        XCTAssertEqual(controller.sendCallCount, 0)
        XCTAssertTrue(vm.showOutboundConsentAlert)
        XCTAssertEqual(vm.outboundConsentProvider?.baseUrl, "http://127.0.0.1:8080/v1/team")
    }

    func testStopKeepsComposerLockedUntilPreAdmissionResultRestoresDraftAndPassage() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")
        let (book, vm) = try makeBookAndViewModel()
        defer { vm.teardown() }

        let passage = PassageSelection(
            bookKey: BookFormat.pdf.bookKey(slug: book.id),
            importId: book.importId.uuidString,
            unitIndex: 0,
            text: "Nội dung trang một."
        )
        controller.suspendNextSendTurn = true
        controller.nextSendResult = PiTurnResult(
            status: "unanswered",
            text: "",
            error: "aborted",
            reason: "pre_admission_aborted"
        )
        vm.draftText = "Nháp chưa admit"
        vm.attachedPassage = passage
        let sendTask = Task { await vm.sendDraft() }
        while controller.sendTurnGates.isEmpty {
            await Task.yield()
        }

        // Tap Stop before admission settles -> composer MUST stay locked (isStreaming == true) so typing cannot clobber
        // restore
        await vm.stopStreaming()
        XCTAssertTrue(vm.isStreaming, "Composer must stay locked until stopped send processes its admission result")
        XCTAssertFalse(vm.canSendDraft)

        // Release pre_admission_aborted -> restores BOTH draft and passage cleanly, then unlocks composer
        controller.sendTurnGates.removeFirst().resume()
        await sendTask.value
        XCTAssertFalse(vm.isStreaming)
        XCTAssertEqual(vm.draftText, "Nháp chưa admit")
        XCTAssertEqual(vm.attachedPassage, passage)
        XCTAssertNil(vm.errorMessage)
    }

    func testOverlappingAndFailedTranscriptLoadsFailClosedAndBlockWeakerGuardSend() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")
        let (book, vm) = try makeBookAndViewModel()
        defer { vm.teardown() }
        let bookKey = BookFormat.pdf.bookKey(slug: book.id)

        let sessionA = makeSession(id: 1, bookKey: bookKey, importId: book.importId.uuidString, guardOn: false)
        let sessionB = makeSession(id: 2, bookKey: bookKey, importId: book.importId.uuidString, guardOn: false)
        let sessionC = makeSession(id: 3, bookKey: bookKey, importId: book.importId.uuidString, guardOn: true)
        controller.sessions = [sessionA, sessionB, sessionC]
        await vm.onPanelOpened()
        await vm.selectSession(1)
        XCTAssertFalse(vm.spoilerGuardEnabled)

        vm.requestAskAI(passage: PassageSelection(
            bookKey: bookKey,
            importId: book.importId.uuidString,
            unitIndex: 1,
            text: "Nội dung trang hai chưa đọc."
        ))
        XCTAssertNotNil(vm.attachedPassage)

        // Start overlapping loads: select B then immediately select C; finish B while C stays suspended
        controller.suspendedTranscriptSessionIds = [2, 3]
        let loadB = Task { await vm.selectSession(2) }
        while controller.transcriptGates[2] == nil {
            await Task.yield()
        }
        let loadC = Task { await vm.selectSession(3) }
        while controller.transcriptGates[3] == nil {
            await Task.yield()
        }

        controller.transcriptGates.removeValue(forKey: 2)?.resume()
        await loadB.value

        // C is STILL loading -> isLoadingTranscript MUST remain true and Send MUST be blocked
        XCTAssertTrue(vm.isLoadingTranscript)
        XCTAssertFalse(vm.isSelectedSessionTranscriptReady)
        vm.draftText = "Không được gửi sớm"
        await vm.sendDraft()
        XCTAssertEqual(controller.sendCallCount, 0)

        // Now fail C's load -> MUST fail closed (guard ON, not ready, 0 sends)
        controller.transcriptErrorsBySessionId[3] = NSError(domain: "Transcript", code: 500)
        controller.transcriptGates.removeValue(forKey: 3)?.resume()
        await loadC.value

        XCTAssertFalse(vm.isLoadingTranscript)
        XCTAssertTrue(vm.spoilerGuardEnabled)
        XCTAssertFalse(vm.isSelectedSessionTranscriptReady)
        await vm.sendDraft()
        XCTAssertEqual(controller.sendCallCount, 0)
    }

    func testCreateNewSessionSerializesSelectionAndPublishesSpoilerGuardOn() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")
        let (book, vm) = try makeBookAndViewModel()
        defer { vm.teardown() }
        let bookKey = BookFormat.pdf.bookKey(slug: book.id)

        let wholeBookSession = makeSession(id: 12, bookKey: bookKey, importId: book.importId.uuidString, guardOn: false)
        controller.sessions = [wholeBookSession]
        await vm.onPanelOpened()
        XCTAssertFalse(vm.spoilerGuardEnabled)

        controller.suspendNextCreateSession = true
        let createTask = Task { await vm.createNewSession() }
        while controller.createSessionGates.isEmpty {
            await Task.yield()
        }
        XCTAssertTrue(vm.isCreatingSession)

        // Attempting to switch back to the whole-book session during creation is blocked
        await vm.selectSession(12)
        controller.createSessionGates.removeFirst().resume()
        await createTask.value

        XCTAssertFalse(vm.isCreatingSession)
        XCTAssertTrue(vm.spoilerGuardEnabled)
        vm.draftText = "Kiểm tra Spoiler Guard"
        await vm.sendDraft()
        XCTAssertEqual(controller.recordedSendContexts.last?.spoilerGuardEnabled, true)
    }

    func testLateStopCompletionDoesNotHideReplacementTurnStopButton() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")
        let (_, vm) = try makeBookAndViewModel()
        defer { vm.teardown() }

        controller.suspendNextSendTurn = true
        vm.draftText = "Send A"
        let sendA = Task { await vm.sendDraft() }
        while controller.sendTurnGates.isEmpty {
            await Task.yield()
        }

        // Start Stop A (suspended in coordinator.stopTurn), settle Send A, then start Send B
        controller.suspendNextStopTurn = true
        let stopA = Task { await vm.stopStreaming() }
        while controller.stopTurnGates.isEmpty {
            await Task.yield()
        }
        controller.sendTurnGates.removeFirst().resume()
        await sendA.value

        controller.suspendNextSendTurn = true
        vm.draftText = "Send B"
        let sendB = Task { await vm.sendDraft() }
        while controller.sendTurnGates.isEmpty {
            await Task.yield()
        }
        XCTAssertTrue(vm.isStreaming)

        // Release old Stop A -> MUST NOT hide Send B's streaming/Stop UI
        controller.stopTurnGates.removeFirst().resume()
        await stopA.value
        XCTAssertTrue(vm.isStreaming, "Late Stop completion MUST NOT clear replacement turn's isStreaming")

        controller.sendTurnGates.removeFirst().resume()
        await sendB.value
        XCTAssertFalse(vm.isStreaming)
    }

    func testReopeningPanelDuringSessionCreationDoesNotStrandLoadingTranscript() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")
        let (book, vm) = try makeBookAndViewModel()
        defer { vm.teardown() }
        let bookKey = BookFormat.pdf.bookKey(slug: book.id)

        let oldSession = makeSession(id: 30, bookKey: bookKey, importId: book.importId.uuidString, guardOn: false)
        controller.sessions = [oldSession]
        await vm.onPanelOpened()

        // Start creating a new session (suspended), then simulate panel reopen + competing transcript load
        controller.suspendNextCreateSession = true
        let createTask = Task { await vm.createNewSession() }
        while controller.createSessionGates.isEmpty {
            await Task.yield()
        }

        // Even if an older transcript load is in flight when create completes, create clears isLoadingTranscript
        controller.suspendedTranscriptSessionIds = [30]
        let staleLoad = Task { await vm.loadTranscript(sessionId: 30) }
        while controller.transcriptGates[30] == nil {
            await Task.yield()
        }
        await vm.onPanelOpened()

        controller.createSessionGates.removeFirst().resume()
        await createTask.value
        controller.transcriptGates.removeValue(forKey: 30)?.resume()
        await staleLoad.value

        XCTAssertFalse(vm.isLoadingTranscript)
        XCTAssertTrue(vm.spoilerGuardEnabled)
        XCTAssertTrue(vm.isSelectedSessionTranscriptReady)
        vm.draftText = "Gửi được ngay sau khi tạo phiên"
        XCTAssertTrue(vm.canSendDraft)
    }

    private func makeSession(id: Int, bookKey: String, importId: String, guardOn: Bool) -> StudySessionSummary {
        StudySessionSummary(
            id: id,
            bookKey: bookKey,
            importId: importId,
            title: "Phiên \(id)",
            createdAt: Double(id),
            lastActiveAt: Double(id),
            spoilerGuardEnabled: guardOn,
            presetId: StudyPromptPresetID.qaTutor.rawValue,
            modelProvider: "openai",
            modelId: "gpt-4.1-mini",
            interruptedTurn: nil
        )
    }
}
