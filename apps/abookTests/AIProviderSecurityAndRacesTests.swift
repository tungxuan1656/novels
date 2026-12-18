@testable import abook
import Foundation
import XCTest

private final class ControllableKeyStore: APIKeyStore, @unchecked Sendable {
    enum Failure: LocalizedError {
        case denied
        var errorDescription: String? {
            "Keychain denied"
        }
    }

    private let lock = NSLock()
    private var storage: [String: String] = [:]
    var failSave = false
    var failDelete = false

    func readKey(forProvider providerId: String) throws -> String? {
        lock.withLock { storage[providerId] }
    }

    func hasKey(forProvider providerId: String) -> Bool {
        lock.withLock { !(storage[providerId] ?? "").isEmpty }
    }

    func saveKey(_ key: String, forProvider providerId: String) throws {
        try lock.withLock {
            if failSave {
                throw Failure.denied
            }
            storage[providerId] = key
        }
    }

    func deleteKey(forProvider providerId: String) throws {
        try lock.withLock {
            if failDelete {
                throw Failure.denied
            }
            storage.removeValue(forKey: providerId)
        }
    }
}

private final class SuspendedProbeService: AIProviderProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var fetchContinuation: CheckedContinuation<[String], Error>?
    private var testContinuation: CheckedContinuation<AIProviderTestResult, Error>?
    private var onFetchEntered: (@Sendable () -> Void)?
    private var onTestEntered: (@Sendable () -> Void)?
    private(set) var fetchCallCount = 0
    private(set) var testCallCount = 0

    func waitForFetchStart() async {
        await withCheckedContinuation { cont in
            let alreadyStarted: Bool = lock.withLock {
                if fetchContinuation != nil {
                    return true
                }
                onFetchEntered = { cont.resume() }
                return false
            }
            if alreadyStarted {
                cont.resume()
            }
        }
    }

    func waitForTestStart() async {
        await withCheckedContinuation { cont in
            let alreadyStarted: Bool = lock.withLock {
                if testContinuation != nil {
                    return true
                }
                onTestEntered = { cont.resume() }
                return false
            }
            if alreadyStarted {
                cont.resume()
            }
        }
    }

    func resumeFetch(with result: Result<[String], Error>) {
        let cont: CheckedContinuation<[String], Error>? = lock.withLock {
            let current = fetchContinuation
            fetchContinuation = nil
            return current
        }
        cont?.resume(with: result)
    }

    func resumeTest(with result: Result<AIProviderTestResult, Error>) {
        let cont: CheckedContinuation<AIProviderTestResult, Error>? = lock.withLock {
            let current = testContinuation
            testContinuation = nil
            return current
        }
        cont?.resume(with: result)
    }

    func fetchModels(baseUrl: String, useExactRequestURL: Bool, apiKey: String?) async throws -> [String] {
        try await withCheckedThrowingContinuation { cont in
            let notify: (@Sendable () -> Void)? = lock.withLock {
                fetchCallCount += 1
                fetchContinuation = cont
                let cb = onFetchEntered
                onFetchEntered = nil
                return cb
            }
            notify?()
        }
    }

    func testConnection(
        baseUrl: String,
        useExactRequestURL: Bool,
        apiKey: String?,
        modelId: String?
    ) async throws -> AIProviderTestResult {
        try await withCheckedThrowingContinuation { cont in
            let notify: (@Sendable () -> Void)? = lock.withLock {
                testCallCount += 1
                testContinuation = cont
                let cb = onTestEntered
                onTestEntered = nil
                return cb
            }
            notify?()
        }
    }
}

@MainActor
final class AIProviderSecurityAndRacesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var settingsStore: SettingsStore!
    private var keyStore: ControllableKeyStore!
    private var server: MockOpenAILoopbackServer!

    override func setUpWithError() throws {
        suiteName = "provider-security-tests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        settingsStore = SettingsStore(userDefaults: defaults)
        keyStore = ControllableKeyStore()
    }

    override func tearDownWithError() throws {
        server?.stop()
        server = nil
        defaults?.removePersistentDomain(forName: suiteName)
    }

    func testFetchModelsRejectsSuccessResponseReflectingAPIKeyAndEnforcesByteCap() async throws {
        server = MockOpenAILoopbackServer()
        try await server.start()
        let rootURL = "http://127.0.0.1:\(server.port)"
        let secret = "sk-reflected-in-model-id-88888"

        // 1. Success response reflecting the API key inside model IDs must be rejected before Settings/Defaults
        server.enqueue(.jsonResponse(
            status: 200,
            body: "{\"data\":[{\"id\":\"safe-model\"},{\"id\":\"leak-\(secret)\"}]}"
        ))
        let probe = AIProviderProbeService()
        do {
            _ = try await probe.fetchModels(baseUrl: rootURL, useExactRequestURL: false, apiKey: secret)
            XCTFail("Expected reflected secret in success model list to be rejected")
        } catch let error as AIProviderProbeError {
            XCTAssertEqual(error, .secretReflectedInResponse)
        }

        // Auto Test Connection uses the same parser and must also reject reflected secrets
        server.enqueue(.jsonResponse(
            status: 200,
            body: "{\"data\":[{\"id\":\"\(secret)\"}]}"
        ))
        do {
            _ = try await probe.testConnection(
                baseUrl: rootURL,
                useExactRequestURL: false,
                apiKey: secret,
                modelId: nil
            )
            XCTFail("Expected reflected secret in Auto Test Connection to be rejected")
        } catch let error as AIProviderProbeError {
            XCTAssertEqual(error, .secretReflectedInResponse)
        }

        // 2. Streaming download byte cap rejects oversized body incrementally
        let hugeBody = "{\"data\":[{\"id\":\"" + String(repeating: "a", count: 4096) + "\"}]}"
        server.enqueue(.jsonResponse(status: 200, body: hugeBody))
        let smallCapProbe = AIProviderProbeService(maxResponseBytes: 256)
        do {
            _ = try await smallCapProbe.fetchModels(baseUrl: rootURL, useExactRequestURL: false, apiKey: nil)
            XCTFail("Expected oversized response to fail with responseTooLarge")
        } catch let error as AIProviderProbeError {
            XCTAssertEqual(error, .responseTooLarge)
        }
    }

    func testExactModeConsentAndTransportEnforceWireFaithfulPaths() throws {
        let noSlash = AIProviderConfig(
            id: "exact",
            name: "Exact",
            baseUrl: "https://gateway.example.com/chat",
            models: [AIModelConfig(id: "m1")],
            useExactRequestURL: true
        )
        let withSlash = AIProviderConfig(
            id: "exact",
            name: "Exact",
            baseUrl: "https://gateway.example.com/chat/",
            models: [AIModelConfig(id: "m1")],
            useExactRequestURL: true
        )
        let doubleSlash = AIProviderConfig(
            id: "exact",
            name: "Exact",
            baseUrl: "https://gateway.example.com//chat",
            models: [AIModelConfig(id: "m1")],
            useExactRequestURL: true
        )

        // Old incompatible "exact|" key must not satisfy "exact-v2|"
        settingsStore.aiConsentedDestinations.insert("exact|https://gateway.example.com/chat")
        XCTAssertFalse(settingsStore.hasConsented(toProvider: noSlash))

        settingsStore.recordConsent(forProvider: noSlash)
        XCTAssertTrue(settingsStore.hasConsented(toProvider: noSlash))
        XCTAssertFalse(settingsStore.hasConsented(toProvider: withSlash))
        XCTAssertFalse(settingsStore.hasConsented(toProvider: doubleSlash))

        let cap = TurnCapability(generation: 1, turnId: "t1", providerId: "exact", capabilityToken: "tok")
        let transport = try ArmedProviderTransport(
            capability: cap,
            baseURL: XCTUnwrap(URL(string: "https://gateway.example.com/chat")),
            authHeaderStyle: .bearer,
            apiKey: "sk-123",
            useExactRequestURL: true
        )
        XCTAssertTrue(try transport.allows(targetURL: XCTUnwrap(URL(string: "https://gateway.example.com/chat"))))
        XCTAssertFalse(try transport.allows(targetURL: XCTUnwrap(URL(string: "https://gateway.example.com/chat/"))))
        XCTAssertFalse(try transport.allows(targetURL: XCTUnwrap(URL(string: "https://gateway.example.com//chat"))))
    }

    func testOriginChangeClearsSavedKeyAndAbortsIfKeychainDeleteFails() throws {
        let vm = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore)
        let openAIId = try XCTUnwrap(vm.selectedProviderId)
        let openAI = try XCTUnwrap(vm.selectedProvider)
        XCTAssertTrue(vm.saveAPIKey("sk-openai-origin-secret", forProviderId: openAIId))
        XCTAssertEqual(try keyStore.readKey(for: openAI), "sk-openai-origin-secret")

        // If Keychain delete fails, preset switch MUST abort and keep old URL
        keyStore.failDelete = true
        vm.applyPreset(AIProviderPreset.all[2]) // Ollama
        XCTAssertNotNil(vm.errorMessage)
        XCTAssertEqual(vm.selectedProvider?.baseUrl, "https://api.openai.com/v1")
        XCTAssertEqual(try keyStore.readKey(for: openAI), "sk-openai-origin-secret")

        // When delete succeeds, switching preset clears old origin's key so it never carries to Ollama
        keyStore.failDelete = false
        vm.applyPreset(AIProviderPreset.all[2]) // Ollama
        XCTAssertNil(try keyStore.readKey(for: openAI))
        let ollama = try XCTUnwrap(vm.selectedProvider)
        XCTAssertNil(try keyStore.readKey(for: ollama))
        XCTAssertEqual(vm.draftAPIKey, "")
        XCTAssertEqual(ollama.baseUrl, "http://127.0.0.1:11434")
    }

    func testSuspendedProbeCompletionsAreDiscardedAfterEditsOrDeletion() async throws {
        let probe = SuspendedProbeService()
        let vm = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore, probeService: probe)
        let target = try XCTUnwrap(vm.addProvider(from: AIProviderPreset.all[2])) // Ollama (empty models)

        // 1. Uncommitted draft Base URL edit mid-Fetch discards stale models
        let fetchTask = Task { await vm.fetchModelsForSelectedProvider() }
        await probe.waitForFetchStart()
        vm.draftBaseURL = "http://127.0.0.1:1234"
        probe.resumeFetch(with: .success(["stale-ollama-model"]))
        await fetchTask.value
        XCTAssertTrue(vm.selectedProvider?.models.isEmpty == true, "Uncommitted draft edit must fence stale models")
        XCTAssertNil(vm.probeStatusMessage)

        // 2. Provider deletion mid-Fetch discards stale completion
        vm.draftBaseURL = "http://127.0.0.1:11434"
        let deleteFetchTask = Task { await vm.fetchModelsForSelectedProvider() }
        await probe.waitForFetchStart()
        XCTAssertTrue(vm.deleteProvider(id: target.id))
        probe.resumeFetch(with: .success(["zombie-model"]))
        await deleteFetchTask.value
        XCTAssertNil(settingsStore.provider(withId: target.id))
        XCTAssertNil(vm.probeStatusMessage)

        // 3. Uncommitted draft Base URL edit mid-Test Connection discards stale failure error
        let second = try XCTUnwrap(vm.addProvider(from: AIProviderPreset.all[2]))
        vm.draftManualModelId = "model-a"
        XCTAssertTrue(vm.addManualModelToSelectedProvider())
        let testTask = Task { await vm.testConnectionForSelectedProvider() }
        await probe.waitForTestStart()
        vm.draftBaseURL = "http://127.0.0.1:5555"
        probe.resumeTest(with: .failure(AIProviderProbeError.invalidResponse))
        await testTask.value
        XCTAssertNil(vm.probeErrorMessage, "Uncommitted URL edit must fence stale test failure")
        XCTAssertEqual(second.id, vm.selectedProviderId)
    }

    func testReselectNoOpKeychainFailureGatingAndLegacyMigration() async throws {
        // 1. Legacy unversioned custom provider preserves its exact /chat/completions route on migration
        let legacyProvider = AIProviderConfig(
            id: "legacy-gw",
            name: "Legacy Gateway",
            baseUrl: "https://proxy.example.com/gateway",
            models: [AIModelConfig(id: "legacy-model")],
            isBuiltIn: false,
            requiresAPIKey: false,
            authHeaderStyle: .none,
            useExactRequestURL: false
        )
        try defaults.set(JSONEncoder().encode([legacyProvider]), forKey: DefaultsKeys.aiCustomProviders)
        try defaults.set(
            JSONEncoder().encode(ActiveModelSelection(providerId: "anthropic", modelId: "claude-sonnet-4-5")),
            forKey: DefaultsKeys.aiActiveModel
        )
        let migratedStore = SettingsStore(userDefaults: defaults)
        let migrated = try XCTUnwrap(migratedStore.provider(withId: "legacy-gw"))
        XCTAssertTrue(migrated.useExactRequestURL)
        XCTAssertEqual(migrated.finalChatCompletionsURLString, "https://proxy.example.com/gateway/chat/completions")
        XCTAssertNil(migratedStore.aiActiveModel, "Removed built-in anthropic selection must clear on load")

        // 2. Reselecting current provider chip does not wipe unsaved drafts
        let probe = SuspendedProbeService()
        let vm = AISettingsViewModel(settingsStore: migratedStore, keyStore: keyStore, probeService: probe)
        let selectedId = try XCTUnwrap(vm.selectedProviderId)
        vm.draftBaseURL = "https://unsaved.example.com/v1"
        vm.selectProvider(id: selectedId)
        XCTAssertEqual(vm.draftBaseURL, "https://unsaved.example.com/v1")

        // 3. Keychain save failure aborts Fetch Models and keeps error visible
        keyStore.failSave = true
        vm.draftBaseURL = "https://api.openai.com/v1"
        vm.draftAPIKey = "sk-cannot-save"
        await vm.fetchModelsForSelectedProvider()
        XCTAssertNotNil(vm.errorMessage)
        XCTAssertEqual(probe.fetchCallCount, 0, "Probe must not fire when Keychain persistence failed")

        // 4. Reasoning inference & per-model toggle
        XCTAssertFalse(AIModelConfig.infersReasoningSupport(modelId: "gpt-4.1-mini"))
        XCTAssertTrue(AIModelConfig.infersReasoningSupport(modelId: "o4-mini"))
        XCTAssertTrue(AIModelConfig.infersReasoningSupport(modelId: "deepseek-reasoner"))
        let beforeReasoning = vm.selectedProvider?.models.first?.reasoning
        if let firstModelId = vm.selectedProvider?.models.first?.id {
            vm.toggleModelReasoning(modelId: firstModelId, forProviderId: selectedId)
            XCTAssertNotEqual(vm.selectedProvider?.models.first?.reasoning, beforeReasoning)
        }
    }
}
