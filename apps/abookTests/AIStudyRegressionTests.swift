@testable import abook
import Foundation
import XCTest

@MainActor
final class ControllableStudyController: StudyEngineControlling {
    var isTurnActive = false
    var sessions: [StudySessionSummary] = []
    var transcriptsBySessionId: [Int: PiTranscriptSnapshot] = [:]
    var nextSessionId = 100
    var sendCallCount = 0
    var createdSessionContexts: [TurnBookContext] = []
    var stoppedCalls: [(ownerId: UUID, sessionId: Int?)] = []
    var nextSendResult = PiTurnResult(status: "done", text: "OK", error: nil, reason: nil)
    var listSessionsError: Error?

    var ensureStartedGate: CheckedContinuation<Void, Never>?
    var shouldSuspendEnsureStarted = false
    var listSessionsGate: CheckedContinuation<Void, Never>?
    var shouldSuspendListSessions = false
    var sendTurnGate: CheckedContinuation<Void, Never>?
    var shouldSuspendSendTurn = false
    var transcriptGate: CheckedContinuation<Void, Never>?
    var shouldSuspendTranscript = false

    func registerEventHandler(ownerId: UUID, handler: @escaping (PiEngineStreamEvent) -> Void) {}
    func unregisterEventHandler(ownerId: UUID) {}
    func registerTerminationHandler(ownerId: UUID, handler: @escaping (PiOpenSnapshot?) -> Void) {}
    func unregisterTerminationHandler(ownerId: UUID) {}

    func ensureStarted(providers: [AIProviderConfig]) async throws -> PiOpenSnapshot {
        if shouldSuspendEnsureStarted {
            shouldSuspendEnsureStarted = false
            await withCheckedContinuation { continuation in
                ensureStartedGate = continuation
            }
        }
        return PiOpenSnapshot(sessions: sessions, interruptedIds: [])
    }

    func syncProvidersIfIdle(_ providers: [AIProviderConfig]) async {}

    func listSessions(bookKey: String?) async throws -> [StudySessionSummary] {
        let snapshot = bookKey == nil ? sessions : sessions
            .filter { $0.attachments.contains(where: { $0.bookKey == bookKey }) }
        if shouldSuspendListSessions {
            shouldSuspendListSessions = false
            await withCheckedContinuation { continuation in
                listSessionsGate = continuation
            }
        }
        if let listSessionsError {
            throw listSessionsError
        }
        return snapshot
    }

    func transcript(sessionId: Int, limit: Int?, beforeEntryId: Int?) async throws -> PiTranscriptSnapshot {
        if shouldSuspendTranscript {
            shouldSuspendTranscript = false
            await withCheckedContinuation { continuation in
                transcriptGate = continuation
            }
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
        context: TurnBookContext?,
        bookTitle: String,
        title: String,
        presetId: StudyPromptPresetID,
        model: ActiveModelSelection
    ) async throws -> StudySessionSummary {
        if let context {
            createdSessionContexts.append(context)
        }
        let created = StudySessionSummary(
            id: nextSessionId,
            bookKey: context?.bookKey ?? "",
            importId: context?.importId ?? "",
            title: title,
            createdAt: Date().timeIntervalSince1970,
            lastActiveAt: Date().timeIntervalSince1970,
            spoilerGuardEnabled: context?.spoilerGuardEnabled ?? true,
            presetId: presetId.rawValue,
            modelProvider: model.providerId,
            modelId: model.modelId,
            interruptedTurn: nil
        )
        nextSessionId += 1
        sessions.insert(created, at: 0)
        return created
    }

    // swiftlint:disable:next function_parameter_count
    func updateAttachment(
        sessionId: Int,
        expectedAlias: String?,
        expectedNextAliasIndex: Int,
        oldBookKey: String?,
        newContext: TurnBookContext?,
        newBookTitle: String
    ) async throws -> StudySessionSummary {
        guard let existing = sessions.first(where: { $0.id == sessionId }) else {
            throw PiEngineError.commandFailed("session.updateAttachment", "Not found")
        }
        return existing
    }

    func deleteSession(sessionId: Int) async throws {
        sessions.removeAll { $0.id == sessionId }
    }

    // swiftlint:disable:next function_parameter_count
    func sendTurn(
        ownerId: UUID,
        sessionId: Int,
        context: TurnBookContext?,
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
        if shouldSuspendSendTurn {
            shouldSuspendSendTurn = false
            await withCheckedContinuation { continuation in
                sendTurnGate = continuation
            }
        }
        return nextSendResult
    }

    func stopTurn(ownerId: UUID, sessionId: Int?) async {
        stoppedCalls.append((ownerId, sessionId))
    }
}

@MainActor
final class AIStudyRegressionTests: XCTestCase {
    private var tempDir: URL!
    private var pdfsRoot: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!
    var settingsStore: SettingsStore!
    var keyStore: InMemoryAPIKeyStore!
    var controller: ControllableStudyController!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ai-regress-\(UUID().uuidString)")
        pdfsRoot = tempDir.appendingPathComponent("pdfs", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "ai-regress-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        settingsStore = SettingsStore(userDefaults: defaults)
        if var openAI = settingsStore.aiProviders.first {
            openAI.models = [AIModelConfig(id: "gpt-4.1-mini", name: "GPT-4.1 mini")]
            settingsStore.aiProviders = [openAI]
            settingsStore.save()
        }
        keyStore = InMemoryAPIKeyStore()
        controller = ControllableStudyController()
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: suiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func makeBookAndViewModel(
        center: NotificationCenter = NotificationCenter(),
        committedUnit: @escaping () -> Int = { 0 }
    ) throws -> (PDFBook, AIStudyViewModel) {
        let pdfURL = tempDir.appendingPathComponent("regress.pdf")
        try PDFTestBuilder.writePDF(
            to: pdfURL,
            title: "Sách Kiểm Thử",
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
            committedSpoilerUnitProvider: committedUnit,
            coordinator: controller,
            settingsStore: settingsStore,
            keyStore: keyStore,
            bookToolService: toolService,
            notificationCenter: center
        )
        return (staged.book, vm)
    }

    func testStopDuringSuspendedStartupPreventsPaidSendAdmission() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")
        let (_, vm) = try makeBookAndViewModel()
        defer { vm.teardown() }

        controller.shouldSuspendEnsureStarted = true
        vm.draftText = "Câu hỏi bị dừng sớm"

        let sendTask = Task { await vm.sendDraft() }
        while controller.ensureStartedGate == nil {
            await Task.yield()
        }

        // Tap Stop before ensureStarted completes (and before any sessionId exists!)
        await vm.stopStreaming()
        controller.ensureStartedGate?.resume()
        controller.ensureStartedGate = nil
        await sendTask.value

        XCTAssertEqual(controller.sendCallCount, 0, "Stopped attempt MUST NOT admit sendTurn")
        XCTAssertEqual(controller.stoppedCalls.count, 1)
    }

    func testPassageRevalidatedAfterAsyncStartupBlocksSpoilerDrift() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")
        let (book, vm) = try makeBookAndViewModel(committedUnit: { 0 })
        defer { vm.teardown() }

        // User initially turned Spoiler Guard OFF and attached a page-2 passage
        vm.spoilerGuardEnabled = false
        vm.requestAskAI(passage: PassageSelection(
            bookKey: BookFormat.pdf.bookKey(slug: book.id),
            importId: book.importId.uuidString,
            unitIndex: 1,
            text: "Nội dung trang hai chưa đọc."
        ))
        XCTAssertNotNil(vm.attachedPassage)

        controller.shouldSuspendEnsureStarted = true
        vm.draftText = "Giải thích đoạn trang 2"
        let sendTask = Task { await vm.sendDraft() }
        while controller.ensureStartedGate == nil {
            await Task.yield()
        }

        // While startup is suspended, Spoiler Guard flips back ON
        vm.spoilerGuardEnabled = true
        controller.ensureStartedGate?.resume()
        controller.ensureStartedGate = nil
        await sendTask.value

        XCTAssertEqual(controller.sendCallCount, 0, "Quote past committed unit MUST NOT be sent with Guard ON")
        XCTAssertNotNil(vm.pendingSpoilerPassage)
    }

    func testReturnedTurnFailureRestoresDraftWhilePostSendRefreshFailureDoesNot() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")
        let (book, vm) = try makeBookAndViewModel(committedUnit: { 0 })
        defer { vm.teardown() }

        let passage = PassageSelection(
            bookKey: BookFormat.pdf.bookKey(slug: book.id),
            importId: book.importId.uuidString,
            unitIndex: 0,
            text: "Nội dung trang một."
        )

        // 1. Returned non-done result (not thrown) MUST restore draft & passage
        controller.nextSendResult = PiTurnResult(status: "error", text: "", error: "HTTP 502", reason: "unanswered")
        vm.draftText = "Giữ lại nháp khi lỗi"
        vm.attachedPassage = passage
        await vm.sendDraft()
        XCTAssertEqual(vm.draftText, "Giữ lại nháp khi lỗi")
        XCTAssertEqual(vm.attachedPassage, passage)
        XCTAssertEqual(vm.errorMessage, "HTTP 502")

        // 2. Successful send followed by listSessions failure MUST NOT restore draft (prevents duplicate send)
        controller.nextSendResult = PiTurnResult(status: "done", text: "Xong", error: nil, reason: nil)
        controller.listSessionsError = NSError(domain: "Refresh", code: 500)
        await vm.sendDraft()
        XCTAssertEqual(vm.draftText, "")
        XCTAssertNil(vm.attachedPassage)
    }

    func testNewSessionDefaultsSpoilerGuardOnAndAbortsIfBookDeletedDuringStartup() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        let center = NotificationCenter()
        let (book, vm) = try makeBookAndViewModel(center: center)
        defer { vm.teardown() }

        // Start from Guard OFF -> createNewSession MUST default Spoiler Guard ON
        vm.spoilerGuardEnabled = false
        await vm.createNewSession()
        XCTAssertTrue(vm.spoilerGuardEnabled)
        XCTAssertEqual(controller.createdSessionContexts.last?.spoilerGuardEnabled, true)

        // Park a second createNewSession during startup, delete book meanwhile -> ZERO orphan created
        let countBefore = controller.createdSessionContexts.count
        controller.shouldSuspendEnsureStarted = true
        let createTask = Task { await vm.createNewSession() }
        while controller.ensureStartedGate == nil {
            await Task.yield()
        }
        center.post(
            name: .abookLibraryDidChange,
            object: nil,
            userInfo: ["bookKey": BookFormat.pdf.bookKey(slug: book.id), "action": "deleted"]
        )
        controller.ensureStartedGate?.resume()
        controller.ensureStartedGate = nil
        await createTask.value

        XCTAssertEqual(controller.createdSessionContexts.count, countBefore)
    }

    func testDistinctCaseSensitiveEndpointTriggersDisclosureForBothDraftAndRetry() async throws {
        let custom = AIProviderConfig(
            id: "custom-case",
            name: "Case Proxy",
            baseUrl: "https://proxy.example.com/TeamA/v1",
            protocolType: .openAICompletions,
            models: [AIModelConfig(id: "m1", name: "m1")],
            isBuiltIn: false,
            requiresAPIKey: false,
            authHeaderStyle: .none
        )
        settingsStore.aiCustomProviders = [custom]
        settingsStore.aiActiveModel = ActiveModelSelection(providerId: custom.id, modelId: "m1")
        settingsStore.recordConsent(forDestination: "https://proxy.example.com/teama/v1")

        let (book, vm) = try makeBookAndViewModel()
        defer { vm.teardown() }
        let session = StudySessionSummary(
            id: 55,
            bookKey: BookFormat.pdf.bookKey(slug: book.id),
            importId: book.importId.uuidString,
            title: "Phiên bị gián đoạn",
            createdAt: 1,
            lastActiveAt: 1,
            spoilerGuardEnabled: true,
            presetId: StudyPromptPresetID.qaTutor.rawValue,
            modelProvider: custom.id,
            modelId: "m1",
            interruptedTurn: StudyInterruptedTurn(requestId: "t1", timestamp: 1, reason: "interrupted")
        )
        controller.sessions = [session]
        await vm.onPanelOpened()

        // Draft send to /TeamA/v1 MUST prompt even though /teama/v1 was consented
        vm.draftText = "Hỏi thử"
        await vm.sendDraft()
        XCTAssertTrue(vm.showOutboundConsentAlert)
        XCTAssertEqual(controller.sendCallCount, 0)
        vm.cancelOutboundConsent()

        // Interrupted retry to /TeamA/v1 MUST ALSO prompt
        await vm.retryInterruptedTurn()
        XCTAssertTrue(vm.showOutboundConsentAlert)
        XCTAssertEqual(controller.sendCallCount, 0)
    }

    func testPreAdmissionAbortFromNativeAndJSRestoresDraftAndPassageWithoutError() async throws {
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

        // Native pre-admission abort (status = done, reason = pre_admission_aborted)
        controller.nextSendResult = PiTurnResult(status: "done", text: "", error: nil, reason: "pre_admission_aborted")
        vm.draftText = "Nháp chưa gửi"
        vm.attachedPassage = passage
        await vm.sendDraft()
        XCTAssertEqual(vm.draftText, "Nháp chưa gửi")
        XCTAssertEqual(vm.attachedPassage, passage)
        XCTAssertNil(vm.errorMessage)

        // JS pre-submit abort (status = unanswered, reason = pre_admission_aborted)
        controller.nextSendResult = PiTurnResult(
            status: "unanswered",
            text: "",
            error: "aborted",
            reason: "pre_admission_aborted"
        )
        await vm.sendDraft()
        XCTAssertEqual(vm.draftText, "Nháp chưa gửi")
        XCTAssertEqual(vm.attachedPassage, passage)
        XCTAssertNil(vm.errorMessage)
    }

    func testDeletingLastWholeBookSessionResetsImplicitNewSessionToSpoilerGuardOn() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")
        let (book, vm) = try makeBookAndViewModel()
        defer { vm.teardown() }
        let bookKey = BookFormat.pdf.bookKey(slug: book.id)

        controller.sessions = [StudySessionSummary(
            id: 9,
            bookKey: bookKey,
            importId: book.importId.uuidString,
            title: "Phiên 9",
            createdAt: 9,
            lastActiveAt: 9,
            spoilerGuardEnabled: false,
            presetId: StudyPromptPresetID.qaTutor.rawValue,
            modelProvider: "openai",
            modelId: "gpt-4.1-mini",
            interruptedTurn: nil
        )]
        await vm.onPanelOpened()
        XCTAssertFalse(vm.spoilerGuardEnabled)

        await vm.deleteSelectedSession()
        XCTAssertNil(vm.selectedSessionId)
        XCTAssertTrue(vm.spoilerGuardEnabled)

        vm.draftText = "Câu hỏi đầu tiên ở phiên mới"
        await vm.sendDraft()
        XCTAssertEqual(controller.createdSessionContexts.last?.spoilerGuardEnabled, true)
    }
}
