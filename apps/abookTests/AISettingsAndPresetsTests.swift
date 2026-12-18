@testable import abook
import Foundation
import XCTest

@MainActor
private final class SpyProviderSyncController: StudyEngineControlling {
    var isTurnActive = false
    var syncedBatches: [[AIProviderConfig]] = []

    func registerEventHandler(ownerId: UUID, handler: @escaping (PiEngineStreamEvent) -> Void) {}
    func unregisterEventHandler(ownerId: UUID) {}
    func registerTerminationHandler(ownerId: UUID, handler: @escaping (PiOpenSnapshot?) -> Void) {}
    func unregisterTerminationHandler(ownerId: UUID) {}

    func ensureStarted(providers: [AIProviderConfig]) async throws -> PiOpenSnapshot {
        PiOpenSnapshot(sessions: [], interruptedIds: [])
    }

    func syncProvidersIfIdle(_ providers: [AIProviderConfig]) async {
        syncedBatches.append(providers)
    }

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
        throw StudyCoordinatorError.missingEngineBundle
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
        throw StudyCoordinatorError.missingEngineBundle
    }

    func stopTurn(ownerId: UUID, sessionId: Int?) async {}
}

@MainActor
final class AISettingsAndPresetsTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var settingsStore: SettingsStore!
    private var keyStore: InMemoryAPIKeyStore!
    private var spyController: SpyProviderSyncController!

    override func setUpWithError() throws {
        suiteName = "ai-settings-tests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        settingsStore = SettingsStore(userDefaults: defaults)
        keyStore = InMemoryAPIKeyStore()
        spyController = SpyProviderSyncController()
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: suiteName)
    }

    func testAPIKeysStayStrictlyInKeychainAndNeverAppearInUserDefaults() throws {
        let vm = AISettingsViewModel(
            settingsStore: settingsStore,
            keyStore: keyStore,
            coordinator: spyController
        )
        let secret = "sk-keychain-only-never-defaults-424242"
        vm.saveAPIKey(secret, forProviderId: "openai")
        let openAI = try XCTUnwrap(settingsStore.provider(withId: "openai"))

        XCTAssertEqual(vm.builtInKeyStatus["openai"], true)
        XCTAssertEqual(try keyStore.readKey(for: openAI), secret)
        XCTAssertNil(try keyStore.readKey(forProvider: "openai"), "Settings saves must be origin-scoped, not bare ID")

        // Inspect EVERY persisted UserDefaults value to prove zero credential leakage
        for (key, value) in defaults.dictionaryRepresentation() {
            let serialized = String(describing: value)
            XCTAssertFalse(serialized.contains(secret), "Secret leaked into UserDefaults key \(key)")
            if let data = value as? Data, let utf8 = String(bytes: data, encoding: .utf8) {
                XCTAssertFalse(utf8.contains(secret), "Secret leaked into Data blob for key \(key)")
            }
        }

        vm.clearAPIKey(forProviderId: "openai")
        XCTAssertEqual(vm.builtInKeyStatus["openai"], false)
        XCTAssertNil(try keyStore.readKey(for: openAI))
    }

    func testCustomOpenAICompatibleServerValidationCRUDAndPresetPerItemReset() throws {
        let vm = AISettingsViewModel(
            settingsStore: settingsStore,
            keyStore: keyStore,
            coordinator: spyController
        )

        // Reject invalid scheme & empty models
        XCTAssertFalse(vm.saveCustomProvider(
            name: "Bad",
            baseUrl: "ftp://127.0.0.1/v1",
            modelIdsCSV: "llama3",
            requiresAPIKey: false,
            apiKey: ""
        ))
        XCTAssertFalse(vm.saveCustomProvider(
            name: "No Models",
            baseUrl: "http://127.0.0.1:11434/v1",
            modelIdsCSV: " , ",
            requiresAPIKey: false,
            apiKey: ""
        ))

        // Valid keyless local Ollama server
        XCTAssertTrue(vm.saveCustomProvider(
            name: "Ollama Mac",
            baseUrl: "http://127.0.0.1:11434/v1",
            modelIdsCSV: "qwen3:8b, llama3.3",
            requiresAPIKey: false,
            apiKey: ""
        ))
        XCTAssertEqual(vm.customProviders.count, 1)
        let saved = try XCTUnwrap(vm.customProviders.first)
        XCTAssertEqual(saved.authHeaderStyle, .none)
        XCTAssertEqual(saved.models.map(\.id), ["qwen3:8b", "llama3.3"])
        XCTAssertEqual(vm.activeModel, ActiveModelSelection(providerId: saved.id, modelId: "qwen3:8b"))

        // Delete removes provider and clears active model pointing to it
        vm.deleteCustomProvider(id: saved.id)
        XCTAssertTrue(vm.customProviders.isEmpty)
        XCTAssertNil(vm.activeModel)

        // 3 fixed presets edit + independent per-preset reset
        vm.updatePrompt("Custom QA prompt", for: .qaTutor)
        vm.updatePrompt("Custom Quiz prompt", for: .mcqQuiz)
        XCTAssertEqual(settingsStore.promptText(for: .qaTutor), "Custom QA prompt")
        XCTAssertEqual(settingsStore.promptText(for: .mcqQuiz), "Custom Quiz prompt")

        vm.resetPrompt(for: .qaTutor)
        XCTAssertEqual(settingsStore.promptText(for: .qaTutor), StudyPromptPresetID.qaTutor.defaultPrompt)
        XCTAssertEqual(settingsStore.promptText(for: .mcqQuiz), "Custom Quiz prompt")
    }

    func testCustomProviderRejectsUserinfoQueryAndFragmentInURL() {
        let vm = AISettingsViewModel(
            settingsStore: settingsStore,
            keyStore: keyStore,
            coordinator: spyController
        )

        let badURLs = [
            "https://user:secretpass@proxy.example.com/v1",
            "https://token@proxy.example.com/v1",
            "https://proxy.example.com/v1?api_key=leak123",
            "https://proxy.example.com/v1#frag", // swiftlint:disable:this trailing_comma
        ]
        for url in badURLs {
            XCTAssertFalse(
                vm.saveCustomProvider(
                    name: "Bad",
                    baseUrl: url,
                    modelIdsCSV: "llama3",
                    requiresAPIKey: false,
                    apiKey: ""
                ),
                "Should reject unsafe URL: \(url)"
            )
            XCTAssertNotNil(vm.errorMessage)
        }
        XCTAssertTrue(vm.customProviders.isEmpty)
        for (_, value) in defaults.dictionaryRepresentation() {
            let serialized = String(describing: value)
            XCTAssertFalse(serialized.contains("secretpass"))
            XCTAssertFalse(serialized.contains("leak123"))
        }
    }

    func testConsentKeyPreservesCaseSensitivePathAndInvalidatesOldLossyKey() {
        // Pre-populate legacy lossy key to prove V2 does not trust it
        defaults.set(["https://proxy.example.com/teama/v1"], forKey: "aiConsentedDestinations")
        let freshStore = SettingsStore(userDefaults: defaults)
        XCTAssertFalse(freshStore.hasConsented(toDestination: "https://proxy.example.com/TeamA/v1"))
        XCTAssertFalse(freshStore.hasConsented(toDestination: "https://proxy.example.com/teama/v1"))

        freshStore.recordConsent(forDestination: "HTTPS://Proxy.Example.COM:443/TeamA/v1/")
        // Equivalent scheme/host/default-port/trailing-slash matches
        XCTAssertTrue(freshStore.hasConsented(toDestination: "https://proxy.example.com/TeamA/v1"))
        // Distinct path case MUST require fresh consent
        XCTAssertFalse(freshStore.hasConsented(toDestination: "https://proxy.example.com/teama/v1"))
        // Distinct port MUST require fresh consent
        XCTAssertFalse(freshStore.hasConsented(toDestination: "https://proxy.example.com:8443/TeamA/v1"))
    }
}
