@testable import abook
import Foundation
import XCTest

private final class StubProbeService: AIProviderProbing, @unchecked Sendable {
    var modelsToReturn: [String] = []
    var testResultToReturn = AIProviderTestResult(modelId: "stub-model", latencyMs: 42, statusCode: 200)
    var errorToThrow: Error?

    func fetchModels(baseUrl: String, useExactRequestURL: Bool, apiKey: String?) async throws -> [String] {
        if let errorToThrow {
            throw errorToThrow
        }
        return modelsToReturn
    }

    func testConnection(
        baseUrl: String,
        useExactRequestURL: Bool,
        apiKey: String?,
        modelId: String?
    ) async throws -> AIProviderTestResult {
        if let errorToThrow {
            throw errorToThrow
        }
        return testResultToReturn
    }
}

@MainActor
final class AIProviderConfigAndProbeTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var settingsStore: SettingsStore!
    private var keyStore: InMemoryAPIKeyStore!
    private var server: MockOpenAILoopbackServer!

    override func setUpWithError() throws {
        suiteName = "provider-probe-tests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        settingsStore = SettingsStore(userDefaults: defaults)
        keyStore = InMemoryAPIKeyStore()
    }

    override func tearDownWithError() throws {
        server?.stop()
        server = nil
        defaults?.removePersistentDomain(forName: suiteName)
    }

    func testURLResolverAppendsV1ByDefaultAndPreservesVersionedAndExactPaths() throws {
        let openAI = try AIProviderURLResolver.resolve(baseUrl: "https://api.openai.com", useExactRequestURL: false)
        XCTAssertEqual(openAI.engineBaseURL.absoluteString, "https://api.openai.com/v1")
        XCTAssertEqual(openAI.chatCompletionsURL.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(openAI.modelsURL?.absoluteString, "https://api.openai.com/v1/models")

        let zhipu = try AIProviderURLResolver.resolve(
            baseUrl: "https://open.bigmodel.cn/api/paas/v4",
            useExactRequestURL: false
        )
        XCTAssertEqual(zhipu.engineBaseURL.absoluteString, "https://open.bigmodel.cn/api/paas/v4")
        XCTAssertEqual(
            zhipu.chatCompletionsURL.absoluteString,
            "https://open.bigmodel.cn/api/paas/v4/chat/completions"
        )
        XCTAssertEqual(zhipu.modelsURL?.absoluteString, "https://open.bigmodel.cn/api/paas/v4/models")

        let dashscope = try AIProviderURLResolver.resolve(
            baseUrl: "https://dashscope.aliyuncs.com/compatible-mode/v1/",
            useExactRequestURL: false
        )
        XCTAssertEqual(dashscope.engineBaseURL.absoluteString, "https://dashscope.aliyuncs.com/compatible-mode/v1")

        let pastedChat = try AIProviderURLResolver.resolve(
            baseUrl: "https://proxy.example.com/v1/chat/completions",
            useExactRequestURL: false
        )
        XCTAssertEqual(pastedChat.engineBaseURL.absoluteString, "https://proxy.example.com/v1")
        XCTAssertEqual(pastedChat.chatCompletionsURL.absoluteString, "https://proxy.example.com/v1/chat/completions")

        let exact = try AIProviderURLResolver.resolve(
            baseUrl: "https://gateway.example.com/custom/llm",
            useExactRequestURL: true
        )
        XCTAssertEqual(exact.engineBaseURL.absoluteString, "https://gateway.example.com/custom/llm")
        XCTAssertEqual(exact.chatCompletionsURL.absoluteString, "https://gateway.example.com/custom/llm")
        XCTAssertNil(exact.modelsURL)

        XCTAssertThrowsError(try AIProviderURLResolver.resolve(
            baseUrl: "https://user:pass@api.openai.com/v1",
            useExactRequestURL: false
        ))
        XCTAssertThrowsError(try AIProviderURLResolver.resolve(
            baseUrl: "https://api.openai.com/v1?key=secret",
            useExactRequestURL: true
        ))
        XCTAssertThrowsError(try AIProviderURLResolver.resolve(
            baseUrl: "https://api.openai.com/v1/../admin",
            useExactRequestURL: false
        ))
    }

    func testArmedProviderTransportEnforcesExactPathWhenExactModeEnabled() throws {
        let cap = TurnCapability(generation: 1, turnId: "t1", providerId: "custom", capabilityToken: "tok")
        let exactBase = try XCTUnwrap(URL(string: "https://gateway.example.com/team/completions"))
        let transport = ArmedProviderTransport(
            capability: cap,
            baseURL: exactBase,
            authHeaderStyle: .bearer,
            apiKey: "sk-123",
            useExactRequestURL: true
        )

        XCTAssertTrue(transport.allows(targetURL: exactBase))
        XCTAssertFalse(
            try transport
                .allows(targetURL: XCTUnwrap(URL(string: "https://gateway.example.com/team/completions/extra")))
        )
        XCTAssertFalse(
            try transport.allows(targetURL: XCTUnwrap(URL(string: "https://gateway.example.com/team/models")))
        )
        XCTAssertFalse(
            try transport.allows(targetURL: XCTUnwrap(URL(string: "https://gateway.example.com/team/completions?a=1")))
        )
    }

    func testProbeServiceFetchModelsTestConnectionRedirectRejectionAndRedaction() async throws {
        server = MockOpenAILoopbackServer()
        try await server.start()
        let probe = AIProviderProbeService()
        let rootURL = "http://127.0.0.1:\(server.port)"

        // 1. Fetch Models appends /v1/models and sorts/deduplicates IDs
        server.enqueue(.jsonResponse(
            status: 200,
            body: "{\"data\":[{\"id\":\"gpt-4.1\"},{\"id\":\"gpt-4.1-mini\"},{\"id\":\"gpt-4.1\"}]}"
        ))
        let models = try await probe.fetchModels(baseUrl: rootURL, useExactRequestURL: false, apiKey: "sk-probe-1")
        XCTAssertEqual(models, ["gpt-4.1", "gpt-4.1-mini"])
        XCTAssertEqual(server.requests().last?.method, "GET")
        XCTAssertEqual(server.requests().last?.path, "/v1/models")
        XCTAssertEqual(server.requests().last?.headers["authorization"], "Bearer sk-probe-1")

        // 2. Test Connection with auto-selected first model + max_completion_tokens retry fallback
        server.enqueue(.jsonResponse(status: 200, body: "{\"data\":[{\"id\":\"o4-mini\"}]}"))
        server.enqueue(.jsonResponse(
            status: 400,
            body: "{\"error\":{\"message\":\"Use max_completion_tokens instead of max_tokens\"}}"
        ))
        server.enqueue(.jsonResponse(status: 200, body: "{\"id\":\"c1\",\"choices\":[]}"))

        let result = try await probe.testConnection(
            baseUrl: rootURL,
            useExactRequestURL: false,
            apiKey: "sk-probe-1",
            modelId: nil
        )
        XCTAssertEqual(result.modelId, "o4-mini")
        XCTAssertEqual(result.statusCode, 200)
        XCTAssertEqual(server.requests().last?.path, "/v1/chat/completions")
        XCTAssertTrue(server.requests().last?.body.contains("max_completion_tokens") == true)

        // 3. Exact URL mode sends directly to exact path without /v1/chat/completions
        let exactURL = "\(rootURL)/custom/gateway"
        server.enqueue(.jsonResponse(status: 200, body: "{\"id\":\"c2\",\"choices\":[]}"))
        let exactResult = try await probe.testConnection(
            baseUrl: exactURL,
            useExactRequestURL: true,
            apiKey: nil,
            modelId: "local-llama"
        )
        XCTAssertEqual(exactResult.modelId, "local-llama")
        XCTAssertEqual(server.requests().last?.path, "/custom/gateway")
        XCTAssertNil(server.requests().last?.headers["authorization"])

        // 4. Redirect strictly rejected
        server.enqueue(.redirect(location: "https://evil.example/steal"))
        do {
            _ = try await probe.fetchModels(baseUrl: rootURL, useExactRequestURL: false, apiKey: "sk-secret")
            XCTFail("Expected redirect to be rejected")
        } catch let error as AIProviderProbeError {
            XCTAssertEqual(error, .redirectRejected)
        }

        // 5. Reflected API key in HTTP error body is redacted
        let secret = "sk-never-echo-99999"
        server.enqueue(.errorEchoingAuth(status: 401))
        do {
            _ = try await probe.fetchModels(baseUrl: rootURL, useExactRequestURL: false, apiKey: secret)
            XCTFail("Expected 401 error")
        } catch let error as AIProviderProbeError {
            let desc = error.localizedDescription
            XCTAssertFalse(desc.contains(secret), "Secret must be redacted from probe error")
            XCTAssertTrue(desc.contains("[REDACTED]"))
        }
    }

    func testSettingsViewModelUnifiedProviderCRUDPresetsFetchAndThinkingLevel() async throws {
        let probe = StubProbeService()
        probe.modelsToReturn = ["deepseek-chat", "deepseek-reasoner"]
        let vm = AISettingsViewModel(
            settingsStore: settingsStore,
            keyStore: keyStore,
            coordinator: PiEngineCoordinator.shared,
            probeService: probe
        )

        // Thinking level persists across SettingsStore reload
        vm.setThinkingLevel(.high)
        XCTAssertEqual(settingsStore.aiThinkingLevel, .high)
        let reloadedStore = SettingsStore(userDefaults: defaults)
        XCTAssertEqual(reloadedStore.aiThinkingLevel, .high)

        // Add provider & apply DeepSeek preset
        let added = try XCTUnwrap(vm.addProvider(from: AIProviderPreset.all[1]))
        XCTAssertEqual(added.name, "DeepSeek")
        XCTAssertEqual(vm.finalRequestURLPreview, "https://api.deepseek.com/v1/chat/completions")

        // Draft API key commits strictly to origin-scoped Keychain (never UserDefaults)
        let secret = "sk-deepseek-keychain-777"
        vm.draftAPIKey = secret
        vm.commitDraftAPIKey()
        XCTAssertEqual(try keyStore.readKey(for: added), secret)
        for (_, value) in defaults.dictionaryRepresentation() {
            XCTAssertFalse(String(describing: value).contains(secret))
        }

        // Manual model add + Fetch Models merge + remove model
        vm.draftManualModelId = "custom-r1"
        XCTAssertTrue(vm.addManualModelToSelectedProvider())
        await vm.fetchModelsForSelectedProvider()
        let updated = try XCTUnwrap(vm.selectedProvider)
        XCTAssertTrue(updated.models.contains(where: { $0.id == "custom-r1" }))
        XCTAssertTrue(updated.models.contains(where: { $0.id == "deepseek-reasoner" }))

        // Test connection surfaces success message
        await vm.testConnectionForSelectedProvider()
        XCTAssertNotNil(vm.probeStatusMessage)
        XCTAssertNil(vm.probeErrorMessage)

        // Consent distinguishes standard mode vs exact request URL mode
        let standardProvider = AIProviderConfig(
            id: "gw",
            name: "Gateway",
            baseUrl: "https://proxy.example.com/custom",
            models: [AIModelConfig(id: "m1")],
            useExactRequestURL: false
        )
        let exactProvider = AIProviderConfig(
            id: "gw",
            name: "Gateway",
            baseUrl: "https://proxy.example.com/custom",
            models: [AIModelConfig(id: "m1")],
            useExactRequestURL: true
        )
        settingsStore.recordConsent(forProvider: standardProvider)
        XCTAssertTrue(settingsStore.hasConsented(toProvider: standardProvider))
        XCTAssertFalse(settingsStore.hasConsented(toProvider: exactProvider))

        // Delete provider cleans up Keychain
        vm.deleteProvider(id: added.id)
        XCTAssertNil(try keyStore.readKey(for: added))
    }

    func testAIStudyViewModelClampsAndForwardsThinkingLevelByModelCapability() async throws {
        let recorder = ThinkingLevelRecorderController()
        try keyStore.saveKey("sk-thinking-key", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")

        let vm = AIStudyViewModel(
            format: .pdf,
            slug: "sample",
            importId: UUID().uuidString,
            bookTitle: "Sample",
            committedSpoilerUnitProvider: { 0 },
            coordinator: recorder,
            settingsStore: settingsStore,
            keyStore: keyStore
        )
        defer { vm.teardown() }

        // Default model gpt-4.1-mini is non-reasoning -> clamps requested thinking to .off
        settingsStore.aiThinkingLevel = .high
        vm.refreshConfigurationState()
        XCTAssertEqual(vm.supportedThinkingLevels, [.off])
        XCTAssertEqual(vm.thinkingLevel, .off)
        vm.draftText = "Hỏi bằng gpt-4.1-mini"
        await vm.sendDraft()
        XCTAssertEqual(recorder.recordedThinkingLevels, [.off])

        // Switching to o4-mini supports off/low/medium/high -> clamps .xhigh to .high
        settingsStore.aiActiveModel = ActiveModelSelection(providerId: "openai", modelId: "o4-mini")
        vm.refreshConfigurationState()
        XCTAssertEqual(vm.supportedThinkingLevels, [.off, .low, .medium, .high])
        vm.setThinkingLevel(.xhigh)
        XCTAssertEqual(vm.thinkingLevel, .high)
        vm.draftText = "Phân tích sâu chương 1"
        await vm.sendDraft()
        XCTAssertEqual(recorder.recordedThinkingLevels, [.off, .high])
    }
}

@MainActor
private final class ThinkingLevelRecorderController: StudyEngineControlling {
    var isTurnActive = false
    var recordedThinkingLevels: [AIThinkingLevel] = []

    func registerEventHandler(ownerId: UUID, handler: @escaping (PiEngineStreamEvent) -> Void) {}
    func unregisterEventHandler(ownerId: UUID) {}
    func registerTerminationHandler(ownerId: UUID, handler: @escaping (PiOpenSnapshot?) -> Void) {}
    func unregisterTerminationHandler(ownerId: UUID) {}

    func ensureStarted(providers: [AIProviderConfig]) async throws -> PiOpenSnapshot {
        PiOpenSnapshot(sessions: [], interruptedIds: [])
    }

    func syncProvidersIfIdle(_ providers: [AIProviderConfig]) async {}

    func listSessions(bookKey: String) async throws -> [StudySessionSummary] {
        []
    }

    func transcript(sessionId: Int) async throws -> PiTranscriptSnapshot {
        PiTranscriptSnapshot(session: nil, items: [], quizzes: [], interrupted: false)
    }

    func createSession(
        context: TurnBookContext,
        title: String,
        presetId: StudyPromptPresetID,
        model: ActiveModelSelection
    ) async throws -> StudySessionSummary {
        StudySessionSummary(
            id: 1,
            bookKey: context.bookKey,
            importId: context.importId,
            title: title,
            createdAt: 1,
            lastActiveAt: 1,
            spoilerGuardEnabled: context.spoilerGuardEnabled,
            presetId: presetId.rawValue,
            modelProvider: model.providerId,
            modelId: model.modelId,
            interruptedTurn: nil
        )
    }

    func deleteSession(sessionId: Int) async throws {}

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
        recordedThinkingLevels.append(thinkingLevel)
        return PiTurnResult(status: "done", text: "OK", error: nil, reason: nil)
    }

    func stopTurn(ownerId: UUID, sessionId: Int?) async {}
}
