@testable import abook
import Foundation
import XCTest

@MainActor
final class AISettingsAndPresetsTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var settingsStore: SettingsStore!
    private var keyStore: InMemoryAPIKeyStore!

    override func setUpWithError() throws {
        suiteName = "ai-settings-tests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        settingsStore = SettingsStore(userDefaults: defaults)
        keyStore = InMemoryAPIKeyStore()
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: suiteName)
    }

    func testAPIKeysStayStrictlyInKeychainAndNeverAppearInUserDefaults() throws {
        let vm = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore)
        let secret = "sk-keychain-only-never-defaults-424242"
        vm.saveAPIKey(secret, forProviderId: "openai")

        XCTAssertEqual(vm.builtInKeyStatus["openai"], true)
        XCTAssertEqual(try keyStore.readKey(forProvider: "openai"), secret)

        for (key, value) in defaults.dictionaryRepresentation() {
            XCTAssertFalse(String(describing: value).contains(secret), "Secret leaked into \(key)")
            if let data = value as? Data, let utf8 = String(bytes: data, encoding: .utf8) {
                XCTAssertFalse(utf8.contains(secret), "Secret leaked into blob \(key)")
            }
        }

        vm.clearAPIKey(forProviderId: "openai")
        XCTAssertEqual(vm.builtInKeyStatus["openai"], false)
        XCTAssertNil(try keyStore.readKey(forProvider: "openai"))
    }

    func testProviderURLValidationCRUDAndPresetPerItemReset() throws {
        XCTAssertEqual(AIProviderPreset.all.map(\.id), ["openai", "custom"])
        let vm = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore)
        XCTAssertEqual(vm.providers.first?.models, [])
        XCTAssertNil(vm.selectedProviderId)

        // Multiple OpenAI providers with custom names and distinct Keychain keys
        let secondOpenAI = vm.addProvider(from: .openAI)
        XCTAssertEqual(secondOpenAI.name, "OpenAI 2")
        XCTAssertEqual(secondOpenAI.models, [])
        vm.draftName = "OpenAI Công việc"
        vm.draftAPIKey = "sk-work-account-key"
        vm.toggleProviderExpanded(id: secondOpenAI.id)
        XCTAssertNil(vm.selectedProviderId)
        XCTAssertEqual(settingsStore.provider(withId: secondOpenAI.id)?.name, "OpenAI Công việc")
        XCTAssertEqual(try keyStore.readKey(forProvider: secondOpenAI.id), "sk-work-account-key")

        let added = vm.addProvider(from: .custom)
        XCTAssertEqual(added.name, "Custom")
        vm.draftName = "Ollama Mac"
        vm.commitSelectedProviderName()
        XCTAssertEqual(settingsStore.provider(withId: added.id)?.name, "Ollama Mac")

        // Reject invalid scheme, userinfo, query, and fragment
        for bad in [
            "ftp://127.0.0.1/v1",
            "https://user:secretpass@proxy.example.com/v1",
            "https://proxy.example.com/v1?api_key=leak123",
            "https://proxy.example.com/v1#frag", // swiftlint:disable:this trailing_comma
        ] {
            vm.draftBaseURL = bad
            XCTAssertFalse(vm.commitSelectedProviderEdits(), "Should reject \(bad)")
            XCTAssertNotNil(vm.errorMessage)
        }

        // Valid URL + manual model + cascading active provider/model + delete provider
        vm.draftBaseURL = "http://127.0.0.1:11434/v1"
        XCTAssertTrue(vm.commitSelectedProviderEdits())
        vm.draftManualModelId = "qwen3:8b"
        XCTAssertTrue(vm.addManualModelToSelectedProvider())
        XCTAssertEqual(vm.activeProviderId, added.id)
        XCTAssertEqual(vm.activeModel, ActiveModelSelection(providerId: added.id, modelId: "qwen3:8b"))

        vm.deleteProvider(id: added.id)
        XCTAssertNil(settingsStore.provider(withId: added.id))
        XCTAssertNil(vm.activeModel)
        XCTAssertEqual(vm.activeProviderId, "openai")

        // 3 fixed presets edit + independent per-preset reset
        vm.updatePrompt("Custom QA prompt", for: .qaTutor)
        vm.updatePrompt("Custom Quiz prompt", for: .mcqQuiz)
        XCTAssertEqual(settingsStore.promptText(for: .qaTutor), "Custom QA prompt")
        vm.resetPrompt(for: .qaTutor)
        XCTAssertEqual(settingsStore.promptText(for: .qaTutor), StudyPromptPresetID.qaTutor.defaultPrompt)
        XCTAssertEqual(settingsStore.promptText(for: .mcqQuiz), "Custom Quiz prompt")
    }

    func testConsentKeyPreservesCaseSensitivePath() {
        settingsStore.recordConsent(forDestination: "HTTPS://Proxy.Example.COM:443/TeamA/v1/")
        XCTAssertTrue(settingsStore.hasConsented(toDestination: "https://proxy.example.com/TeamA/v1"))
        XCTAssertFalse(settingsStore.hasConsented(toDestination: "https://proxy.example.com/teama/v1"))
        XCTAssertFalse(settingsStore.hasConsented(toDestination: "https://proxy.example.com:8443/TeamA/v1"))
    }
}
