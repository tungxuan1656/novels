@testable import abook
import Foundation
import XCTest

@MainActor
final class AIProviderProbeFeedbackTests: XCTestCase {
    func testConnectionUsesSavedModelAndKeepsFetchFeedbackSeparate() async throws {
        let suiteName = "probe-feedback-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = SettingsStore(userDefaults: defaults, notificationCenter: NotificationCenter())
        let probe = GatedProbeService()
        let vm = AISettingsViewModel(settingsStore: settingsStore, keyStore: InMemoryAPIKeyStore(), probeService: probe)
        let provider = vm.addProvider(from: .custom)
        vm.draftBaseURL = "http://127.0.0.1:11434"
        XCTAssertTrue(vm.commitSelectedProviderEdits())
        _ = settingsStore.addManualModel("saved-model", toProviderId: provider.id)

        for fetchFinishesFirst in [false, true] {
            await probe.configure(models: ["fetched-model"], resetGate: true, testError: .invalidResponse)
            let fetch = Task { await vm.fetchModelsForSelectedProvider() }
            await probe.waitUntilStarted()
            if fetchFinishesFirst {
                await probe.releaseFetch()
                await fetch.value
            }

            let expectedModel = settingsStore.provider(withId: provider.id)?.models.first?.id
            await vm.testConnectionForSelectedProvider()
            let modelId = await probe.lastTestModelId
            XCTAssertNotNil(expectedModel)
            XCTAssertEqual(modelId, expectedModel)

            if !fetchFinishesFirst {
                await probe.releaseFetch()
                await fetch.value
            }
            guard case .success? = vm.fetchFeedback else { return XCTFail("Missing successful fetch feedback") }
            XCTAssertEqual(vm.testFeedback, .failure(AIProviderProbeError.invalidResponse.localizedDescription))
        }
        let testCalls = await probe.testCalls
        XCTAssertEqual(testCalls, 2)
    }
}
