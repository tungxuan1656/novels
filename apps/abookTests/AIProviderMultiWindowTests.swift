@testable import abook
import Foundation
import XCTest

private final class BlockingKeyStore: APIKeyStore, @unchecked Sendable {
    enum Failure: LocalizedError {
        case denied
        var errorDescription: String? {
            "Keychain error"
        }
    }

    private let lock = NSLock()
    private var storage: [String: String] = [:]
    var failDelete = false
    var failRead = false

    func saveKey(_ key: String, forProvider providerId: String) throws {
        lock.withLock { storage[providerId] = key }
    }

    func readKey(forProvider providerId: String) throws -> String? {
        try lock.withLock {
            if failRead {
                throw Failure.denied
            }
            return storage[providerId]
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

    func hasKey(forProvider providerId: String) -> Bool {
        lock.withLock { !(storage[providerId] ?? "").isEmpty }
    }
}

private final class GateProbeService: AIProviderProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[String], Error>?
    private var onStart: (@Sendable () -> Void)?

    func waitForStart() async {
        await withCheckedContinuation { cont in
            let ready: Bool = lock.withLock {
                if continuation != nil {
                    return true
                }
                onStart = { cont.resume() }
                return false
            }
            if ready {
                cont.resume()
            }
        }
    }

    func resume(with result: Result<[String], Error>) {
        let cont: CheckedContinuation<[String], Error>? = lock.withLock {
            let current = continuation
            continuation = nil
            return current
        }
        cont?.resume(with: result)
    }

    func fetchModels(baseUrl: String, useExactRequestURL: Bool, apiKey: String?) async throws -> [String] {
        try await withCheckedThrowingContinuation { cont in
            let cb: (@Sendable () -> Void)? = lock.withLock {
                continuation = cont
                let current = onStart
                onStart = nil
                return current
            }
            cb?()
        }
    }

    func testConnection(
        baseUrl: String,
        useExactRequestURL: Bool,
        apiKey: String?,
        modelId: String?
    ) async throws -> AIProviderTestResult {
        AIProviderTestResult(modelId: modelId ?? "m", latencyMs: 1, statusCode: 200)
    }
}

@MainActor
final class AIProviderMultiWindowTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var settingsStore: SettingsStore!
    private var keyStore: BlockingKeyStore!

    override func setUpWithError() throws {
        suiteName = "provider-multiwindow-tests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        settingsStore = SettingsStore(userDefaults: defaults)
        keyStore = BlockingKeyStore()
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: suiteName)
    }

    func testTwoSettingsWindowsCannotCrossPairCredentialsAcrossOrigins() async throws {
        let probeA = GateProbeService()
        let windowA = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore, probeService: probeA)
        let windowB = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore)

        let providerId = try XCTUnwrap(windowA.selectedProviderId)
        XCTAssertTrue(windowA.saveAPIKey("sk-origin-a", forProviderId: providerId))
        let originalSnapshot = try XCTUnwrap(settingsStore.provider(withId: providerId))

        // Window A starts a suspended Fetch Models for Origin A (https://api.openai.com/v1)
        let fetchTask = Task { await windowA.fetchModelsForSelectedProvider() }
        await probeA.waitForStart()

        // Window B switches the SAME provider ID to Origin B (DeepSeek) and saves Origin B's credential
        windowB.applyPreset(AIProviderPreset.all[1])
        XCTAssertTrue(windowB.saveAPIKey("sk-origin-b", forProviderId: providerId))
        let originBProvider = try XCTUnwrap(settingsStore.provider(withId: providerId))
        XCTAssertEqual(originBProvider.baseUrl, "https://api.deepseek.com")
        XCTAssertEqual(try keyStore.readKey(for: originBProvider), "sk-origin-b")

        // Window A's suspended Fetch Models completes -> MUST NOT restore Origin A or mutate Origin B!
        probeA.resume(with: .success(["stale-origin-a-model"]))
        await fetchTask.value
        XCTAssertEqual(settingsStore.provider(withId: providerId)?.baseUrl, "https://api.deepseek.com")
        XCTAssertFalse(
            settingsStore.provider(withId: providerId)?.models.contains(where: { $0.id == "stale-origin-a-model" })
                == true
        )

        // Stale Window A manual model add & key save MUST reject and reload live Origin B instead of clobbering
        windowA.draftManualModelId = "stale-manual"
        XCTAssertFalse(windowA.addManualModelToSelectedProvider())
        XCTAssertEqual(settingsStore.provider(withId: providerId)?.baseUrl, "https://api.deepseek.com")
        XCTAssertEqual(try keyStore.readKey(for: originBProvider), "sk-origin-b")

        // Origin A snapshot can NEVER read Origin B's Keychain credential
        XCTAssertNil(try keyStore.readKey(for: originalSnapshot))
    }

    func testExactOriginOnlyURLNormalizesToRootAcrossResolverConsentAndTransport() throws {
        let resolved = try AIProviderURLResolver.resolve(
            baseUrl: "https://gateway.example.com",
            useExactRequestURL: true
        )
        XCTAssertEqual(resolved.engineBaseURL.absoluteString, "https://gateway.example.com/")
        XCTAssertEqual(resolved.chatCompletionsURL.absoluteString, "https://gateway.example.com/")

        let withoutSlash = AIProviderConfig(
            id: "root",
            name: "Root",
            baseUrl: "https://gateway.example.com",
            models: [AIModelConfig(id: "m1")],
            useExactRequestURL: true
        )
        let withSlash = AIProviderConfig(
            id: "root",
            name: "Root",
            baseUrl: "https://gateway.example.com/",
            models: [AIModelConfig(id: "m1")],
            useExactRequestURL: true
        )
        settingsStore.recordConsent(forProvider: withoutSlash)
        XCTAssertTrue(settingsStore.hasConsented(toProvider: withSlash))

        let cap = TurnCapability(generation: 1, turnId: "t1", providerId: "root", capabilityToken: "tok")
        let transport = ArmedProviderTransport(
            capability: cap,
            baseURL: resolved.engineBaseURL,
            authHeaderStyle: .none,
            apiKey: nil,
            useExactRequestURL: true
        )
        // Matches JS `new Request("https://gateway.example.com").url` -> "https://gateway.example.com/"
        XCTAssertTrue(try transport.allows(targetURL: XCTUnwrap(URL(string: "https://gateway.example.com/"))))
        XCTAssertFalse(try transport.allows(targetURL: XCTUnwrap(URL(string: "https://gateway.example.com/other"))))
    }

    func testAddProviderFlushAndDeletePropagateValidationAndKeychainErrors() throws {
        let vm = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore)
        let initialId = try XCTUnwrap(vm.selectedProviderId)

        // Invalid Base URL blocks addProvider and keeps current draft & error visible
        vm.draftBaseURL = "not-a-valid-url"
        XCTAssertTrue(vm.hasPendingUncommittedEdits)
        XCTAssertNil(vm.addProvider())
        XCTAssertEqual(vm.selectedProviderId, initialId)
        XCTAssertEqual(vm.draftBaseURL, "not-a-valid-url")
        XCTAssertNotNil(vm.errorMessage)
        XCTAssertFalse(vm.flushPendingDraftsForCurrentProvider())

        // Restore valid URL, save key, then fail Keychain delete -> deleteProvider must abort & surface error
        vm.draftBaseURL = "https://api.openai.com/v1"
        XCTAssertTrue(vm.flushPendingDraftsForCurrentProvider())
        XCTAssertTrue(vm.saveAPIKey("sk-keep-me", forProviderId: initialId))
        keyStore.failDelete = true
        XCTAssertFalse(vm.deleteProvider(id: initialId))
        XCTAssertNotNil(vm.errorMessage)
        XCTAssertNotNil(settingsStore.provider(withId: initialId))
    }

    func testModelSupportedThinkingLevelsAndClamping() {
        let nonReasoning = AIModelConfig(id: "gpt-4.1-mini", reasoning: false)
        XCTAssertEqual(nonReasoning.supportedThinkingLevels, [.off])
        XCTAssertEqual(nonReasoning.clampedThinkingLevel(.high), .off)

        let o4Mini = AIModelConfig(id: "o4-mini", reasoning: true)
        XCTAssertEqual(o4Mini.supportedThinkingLevels, [.off, .low, .medium, .high])
        XCTAssertEqual(o4Mini.clampedThinkingLevel(.xhigh), .high)
        XCTAssertEqual(o4Mini.clampedThinkingLevel(.minimal), .low)

        let gpt5 = AIModelConfig(id: "gpt-5", reasoning: true)
        XCTAssertEqual(gpt5.supportedThinkingLevels, [.off, .minimal, .low, .medium, .high, .xhigh])
        XCTAssertEqual(gpt5.clampedThinkingLevel(.xhigh), .xhigh)
    }
}
