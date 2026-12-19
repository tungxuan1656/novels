@testable import abook
import Foundation
import XCTest

@MainActor
final class AIProviderConfigAndProbeTests: XCTestCase {
    private var server: MockOpenAILoopbackServer!

    override func tearDownWithError() throws {
        server?.stop()
        server = nil
    }

    func testURLResolverStandardVersionedAndExactModes() throws {
        let openAI = try AIProviderURLResolver.resolve(baseUrl: "https://api.openai.com", useExactRequestURL: false)
        XCTAssertEqual(openAI.engineBaseURL.absoluteString, "https://api.openai.com/v1")
        XCTAssertEqual(openAI.chatCompletionsURL.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(openAI.modelsURL?.absoluteString, "https://api.openai.com/v1/models")

        let zhipu = try AIProviderURLResolver.resolve(
            baseUrl: "https://open.bigmodel.cn/api/paas/v4",
            useExactRequestURL: false
        )
        XCTAssertEqual(zhipu.chatCompletionsURL.absoluteString, "https://open.bigmodel.cn/api/paas/v4/chat/completions")

        let exact = try AIProviderURLResolver.resolve(
            baseUrl: "https://gateway.example.com/custom/llm",
            useExactRequestURL: true
        )
        XCTAssertEqual(exact.chatCompletionsURL.absoluteString, "https://gateway.example.com/custom/llm")
        XCTAssertNil(exact.modelsURL)

        let exactRoot = try AIProviderURLResolver.resolve(
            baseUrl: "https://gateway.example.com",
            useExactRequestURL: true
        )
        XCTAssertEqual(exactRoot.chatCompletionsURL.absoluteString, "https://gateway.example.com/")
    }

    func testProbeServiceFetchModelsTestConnectionAndErrorRedaction() async throws {
        server = MockOpenAILoopbackServer()
        try await server.start()
        let probe = AIProviderProbeService()
        let rootURL = "http://127.0.0.1:\(server.port)"

        // Fetch Models
        server.enqueue(.jsonResponse(
            status: 200,
            body: "{\"data\":[{\"id\":\"gpt-4.1\"},{\"id\":\"gpt-4.1-mini\"},{\"id\":\"gpt-4.1\"}]}"
        ))
        let models = try await probe.fetchModels(baseUrl: rootURL, useExactRequestURL: false, apiKey: "sk-probe-1")
        XCTAssertEqual(models, ["gpt-4.1", "gpt-4.1-mini"])
        XCTAssertEqual(server.requests().last?.path, "/v1/models")

        // Test Connection (auto-select first model + max_completion_tokens fallback)
        server.enqueue(.jsonResponse(status: 200, body: "{\"data\":[{\"id\":\"o4-mini\"}]}"))
        server.enqueue(.jsonResponse(status: 400, body: "{\"error\":{\"message\":\"Use max_completion_tokens\"}}"))
        server.enqueue(.jsonResponse(
            status: 200,
            body: "{\"id\":\"c1\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"ok\"}}]}"
        ))
        let result = try await probe.testConnection(
            baseUrl: rootURL,
            useExactRequestURL: false,
            apiKey: "sk-probe-1",
            modelId: nil
        )
        XCTAssertEqual(result.modelId, "o4-mini")
        XCTAssertTrue(server.requests().last?.body.contains("max_completion_tokens") == true)

        // Exact URL mode
        server.enqueue(.jsonResponse(
            status: 200,
            body: "{\"id\":\"c2\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"ok\"}}]}"
        ))
        let exactResult = try await probe.testConnection(
            baseUrl: "\(rootURL)/custom/gateway",
            useExactRequestURL: true,
            apiKey: nil,
            modelId: "local-llama"
        )
        XCTAssertEqual(exactResult.modelId, "local-llama")
        XCTAssertEqual(server.requests().last?.path, "/custom/gateway")

        // Reflected secret in HTTP error is redacted
        let secret = "sk-never-echo-99999"
        server.enqueue(.errorEchoingAuth(status: 401))
        do {
            _ = try await probe.fetchModels(baseUrl: rootURL, useExactRequestURL: false, apiKey: secret)
            XCTFail("Expected 401")
        } catch let error as AIProviderProbeError {
            XCTAssertFalse(error.localizedDescription.contains(secret))
            XCTAssertTrue(error.localizedDescription.contains("[REDACTED]"))
        }
    }

    func testProbeBlocksRedirectsOnModelsPingAndRetry() async throws {
        server = MockOpenAILoopbackServer()
        try await server.start()
        let probe = AIProviderProbeService()
        let rootURL = "http://127.0.0.1:\(server.port)"
        let redirectTarget = "\(rootURL)/leaked-target"

        // Redirect on GET /models is blocked without a second request
        server.enqueue(.redirect(location: redirectTarget))
        do {
            _ = try await probe.fetchModels(baseUrl: rootURL, useExactRequestURL: false, apiKey: "sk-secret-redir")
            XCTFail("Expected redirectBlocked on GET /models")
        } catch let error as AIProviderProbeError {
            XCTAssertEqual(error, .redirectBlocked(statusCode: 302))
        }
        XCTAssertEqual(server.requests().count, 1)

        // Redirect on POST /chat/completions is blocked without following
        server.enqueue(.redirect(location: redirectTarget))
        do {
            _ = try await probe.testConnection(
                baseUrl: rootURL,
                useExactRequestURL: false,
                apiKey: "sk-secret-redir",
                modelId: "gpt-4.1"
            )
            XCTFail("Expected redirectBlocked on POST /chat/completions")
        } catch let error as AIProviderProbeError {
            XCTAssertEqual(error, .redirectBlocked(statusCode: 302))
        }
        XCTAssertEqual(server.requests().count, 2)

        // Redirect on max_completion_tokens retry is also blocked without following
        server.enqueue(.jsonResponse(status: 400, body: "{\"error\":{\"message\":\"Use max_completion_tokens\"}}"))
        server.enqueue(.redirect(location: redirectTarget))
        do {
            _ = try await probe.testConnection(
                baseUrl: rootURL,
                useExactRequestURL: false,
                apiKey: "sk-secret-redir",
                modelId: "o4-mini"
            )
            XCTFail("Expected redirectBlocked on retry")
        } catch let error as AIProviderProbeError {
            XCTAssertEqual(error, .redirectBlocked(statusCode: 302))
        }
        XCTAssertEqual(server.requests().count, 4)
        XCTAssertFalse(server.requests().contains(where: { $0.path == "/leaked-target" }))
    }

    func testProbeRejectsNonCompletion2xxAndAcceptsEmptyReasoningContent() async throws {
        server = MockOpenAILoopbackServer()
        try await server.start()
        let probe = AIProviderProbeService()
        let rootURL = "http://127.0.0.1:\(server.port)"

        // 200 HTML, 204 empty, empty choices, and malformed assistant messages rejected
        server.enqueue(.rawResponse(status: 200, contentType: "text/html", body: "<html><body>Login</body></html>"))
        await assertInvalidCompletion(probe: probe, baseUrl: rootURL)

        server.enqueue(.rawResponse(status: 204, contentType: "text/plain", body: ""))
        await assertInvalidCompletion(probe: probe, baseUrl: rootURL)

        // 200 error JSON rejected with secret redaction
        let secret = "sk-redact-200-err"
        server.enqueue(.jsonResponse(status: 200, body: "{\"error\":{\"message\":\"Rejected key \(secret)\"}}"))
        do {
            _ = try await probe.testConnection(
                baseUrl: rootURL,
                useExactRequestURL: false,
                apiKey: secret,
                modelId: "m1"
            )
            XCTFail("Expected httpError for 200 error envelope")
        } catch let error as AIProviderProbeError {
            XCTAssertFalse(error.localizedDescription.contains(secret))
            XCTAssertTrue(error.localizedDescription.contains("[REDACTED]"))
        }

        // swiftlint:disable trailing_comma
        let invalidPayloads = [
            "{\"id\":\"c-empty\",\"choices\":[]}",
            "{\"id\":\"c-msg\",\"choices\":[{\"index\":0,\"message\":{}}]}",
            "{\"id\":\"c-obj\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":{}}}]}",
            "{\"id\":\"c-tc\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"tool_calls\":[17]}}]}",
        ]
        // swiftlint:enable trailing_comma
        for invalidBody in invalidPayloads {
            server.enqueue(.jsonResponse(status: 200, body: invalidBody))
            await assertInvalidCompletion(probe: probe, baseUrl: rootURL)
        }

        // 200 reasoning/tool-only response with null or empty content ACCEPTED
        server.enqueue(.jsonResponse(
            status: 200,
            body: "{\"id\":\"c-r\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":null}}]}"
        ))
        let reasoningResult = try await probe.testConnection(
            baseUrl: rootURL,
            useExactRequestURL: false,
            apiKey: nil,
            modelId: "o4-mini"
        )
        XCTAssertEqual(reasoningResult.statusCode, 200)
    }

    private func assertInvalidCompletion(probe: AIProviderProbeService, baseUrl: String) async {
        do {
            _ = try await probe.testConnection(baseUrl: baseUrl, useExactRequestURL: false, apiKey: nil, modelId: "m1")
            XCTFail("Expected invalidCompletionResponse")
        } catch let error as AIProviderProbeError {
            XCTAssertEqual(error, .invalidCompletionResponse)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

actor GatedProbeService: AIProviderProbing {
    var modelsToReturn: [String] = []
    var fetchCalls = 0
    var testCalls = 0
    var lastFetchAPIKey: String?
    var lastTestAPIKey: String?
    var lastTestModelId: String?
    private var testError: AIProviderProbeError?
    private var continuation: CheckedContinuation<[String], any Error>?
    private var waitingReady: CheckedContinuation<Void, Never>?
    private var didStart = false
    private var didReleaseEarly = false

    func configure(models: [String], resetGate: Bool = false, testError: AIProviderProbeError? = nil) {
        modelsToReturn = models
        self.testError = testError
        if resetGate {
            continuation = nil
            waitingReady = nil
            didStart = false
            didReleaseEarly = false
        }
    }

    func waitUntilStarted() async {
        if didStart {
            return
        }
        await withCheckedContinuation { waitingReady = $0 }
    }

    func releaseFetch() {
        if let cont = continuation {
            continuation = nil
            cont.resume(returning: modelsToReturn)
        } else {
            didReleaseEarly = true
        }
    }

    func fetchModels(baseUrl: String, useExactRequestURL: Bool, apiKey: String?) async throws -> [String] {
        fetchCalls += 1
        lastFetchAPIKey = apiKey
        if didReleaseEarly {
            didReleaseEarly = false
            didStart = true
            waitingReady?.resume()
            waitingReady = nil
            return modelsToReturn
        }
        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            didStart = true
            waitingReady?.resume()
            waitingReady = nil
        }
    }

    func testConnection(
        baseUrl: String,
        useExactRequestURL: Bool,
        apiKey: String?,
        modelId: String?
    ) async throws -> AIProviderTestResult {
        testCalls += 1
        lastTestAPIKey = apiKey
        lastTestModelId = modelId
        if let testError {
            throw testError
        }
        return AIProviderTestResult(modelId: modelId ?? "stub", latencyMs: 10, statusCode: 200)
    }
}

final class FaultingAPIKeyStore: APIKeyStore, @unchecked Sendable {
    enum Fault: Error { case denied }
    private var storage: [String: String] = [:]
    var failRead = false
    var failSave = false
    var failDelete = false
    var readCalls = 0
    var readCallsByProvider: [String: Int] = [:]
    var deleteCalls = 0

    func rawValue(forProvider id: String) -> String? {
        storage[id]
    }

    func seed(_ key: String, forProvider id: String) {
        storage[id] = key
    }

    func readKey(forProvider providerId: String) throws -> String? {
        readCalls += 1
        readCallsByProvider[providerId, default: 0] += 1
        if failRead {
            throw Fault.denied
        }
        return storage[providerId]
    }

    func saveKey(_ key: String, forProvider providerId: String) throws {
        if failSave {
            throw Fault.denied
        }
        storage[providerId] = key
    }

    func deleteKey(forProvider providerId: String) throws {
        deleteCalls += 1
        if failDelete {
            throw Fault.denied
        }
        storage.removeValue(forKey: providerId)
    }

    func hasKey(forProvider providerId: String) -> Bool {
        (try? readKey(forProvider: providerId)) != nil
    }
}

@MainActor
final class GatedStudyCoordinator: StudyEngineControlling {
    var isTurnActive = false
    var sessions: [StudySessionSummary] = []
    var transcriptItems: [StudyTranscriptItem] = []
    var sendTurnCalls = 0
    var lastSentText: String?
    var admittedLearnRequestIds: Set<String> = []
    var onSend: ((StudyTurnMode?) async throws -> Void)?
    var listError: (any Error)?
    var turnResult = PiTurnResult(status: "done", text: "ok", error: nil, reason: nil)
    var lastSentContexts: [TurnBookContext] = []
    var lastSentUserSources: [StudySourceReference] = []
    var listCalls = 0
    private var nextSessionId = 1
    var gateCreate = false
    var gateList = false
    private var createCont: CheckedContinuation<Void, Never>?
    private var createReady: CheckedContinuation<Void, Never>?
    private var createStarted = false
    private var listCont: CheckedContinuation<Void, Never>?
    private var listReady: CheckedContinuation<Void, Never>?
    private var listStarted = false

    func waitForCreateStart() async {
        if createStarted {
            return
        }
        await withCheckedContinuation { createReady = $0 }
    }

    func releaseCreate() {
        createStarted = false
        let cont = createCont
        createCont = nil
        cont?.resume()
    }

    func waitForListStart() async {
        if listStarted {
            return
        }
        await withCheckedContinuation { listReady = $0 }
    }

    func releaseList() {
        listStarted = false
        let cont = listCont
        listCont = nil
        cont?.resume()
    }

    func registerEventHandler(ownerId: UUID, handler: @escaping (PiEngineStreamEvent) -> Void) {}
    func unregisterEventHandler(ownerId: UUID) {}
    func registerTerminationHandler(ownerId: UUID, handler: @escaping (PiOpenSnapshot?) -> Void) {}
    func unregisterTerminationHandler(ownerId: UUID) {}
    func syncProvidersIfIdle(_ providers: [AIProviderConfig]) async {}
    func stopTurn(ownerId: UUID, sessionId: Int?) async {}
    func renameSession(sessionId: Int, title: String) async throws {}

    func deleteSession(sessionId: Int) async throws {
        sessions.removeAll { $0.id == sessionId }
    }

    func ensureStarted(providers: [AIProviderConfig]) async throws -> PiOpenSnapshot {
        PiOpenSnapshot(sessions: sessions, interruptedIds: [], pendingPurgeIds: [])
    }

    func listSessions(bookKey: String?) async throws -> [StudySessionSummary] {
        if let listError {
            throw listError
        }
        listCalls += 1
        if gateList {
            await withCheckedContinuation { cont in
                listCont = cont
                listStarted = true
                listReady?.resume()
                listReady = nil
            }
        }
        return sessions
    }

    func transcript(
        sessionId: Int, limit: Int?, beforeEntryId: Int?, learnRequestId: String?
    ) async throws -> PiTranscriptSnapshot {
        PiTranscriptSnapshot(
            session: sessions.first { $0.id == sessionId }, items: transcriptItems, quizzes: [], interrupted: false,
            admittedLearnRequest: learnRequestId.map(admittedLearnRequestIds.contains) ?? false
        )
    }

    // swiftlint:disable:next function_parameter_count
    func createSession(
        context: TurnBookContext?, bookTitle: String, title: String,
        presetId: StudyPromptPresetID, model: ActiveModelSelection, kind: StudySessionKind,
        followUp: LearnFollowUpReference?
    ) async throws -> StudySessionSummary {
        if gateCreate {
            await withCheckedContinuation { cont in
                createCont = cont
                createStarted = true
                createReady?.resume()
                createReady = nil
            }
        }
        let id = nextSessionId
        nextSessionId += 1
        let attachments = context.map {
            [BookAttachment(
                alias: "b1", bookKey: $0.bookKey, importId: $0.importId,
                title: bookTitle, spoilerGuardEnabled: $0.spoilerGuardEnabled
            )]
        } ?? []
        let summary = StudySessionSummary(
            id: id,
            bookKey: context?.bookKey ?? "",
            importId: context?.importId ?? "",
            attachments: attachments,
            nextAttachmentAliasIndex: attachments.isEmpty ? 1 : 2,
            title: title,
            createdAt: Date().timeIntervalSince1970,
            lastActiveAt: nil,
            spoilerGuardEnabled: context?.spoilerGuardEnabled ?? true,
            presetId: presetId.rawValue,
            modelProvider: model.providerId,
            modelId: model.modelId,
            interruptedTurn: nil,
            kind: kind
        )
        sessions.insert(summary, at: 0)
        return summary
    }

    func updateAttachments(
        sessionId: Int,
        expectedAliases: [String],
        expectedNextAliasIndex: Int,
        fencedBookKeys: Set<String>,
        action: StudyAttachmentMutationAction
    ) async throws -> StudySessionSummary {
        guard let existing = sessions.first(where: { $0.id == sessionId }) else { throw BookToolError.bookNotFound }
        return existing
    }

    // swiftlint:disable:next function_parameter_count
    func sendTurn(
        ownerId: UUID, sessionId: Int, contexts: [TurnBookContext], userSources: [StudySourceReference],
        text: String?, continueInterrupted: Bool, presetId: StudyPromptPresetID, presetPrompt: String,
        model: ActiveModelSelection, provider: AIProviderConfig,
        providers: [AIProviderConfig], thinkingLevel: AIThinkingLevel, mode: StudyTurnMode?
    ) async throws -> PiTurnResult {
        sendTurnCalls += 1
        lastSentText = text
        lastSentContexts = contexts
        lastSentUserSources = userSources
        try await onSend?(mode)
        return turnResult
    }
}
