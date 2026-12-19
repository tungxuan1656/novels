@testable import abook
import Foundation
import XCTest

@MainActor
final class LearnReaderDraftTests: XCTestCase {
    func testLearnDraftSurvivesPreAdmissionAbortButNotAdmittedFailure() async throws {
        let suite = "learn-draft-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = NotificationCenter()
        let settings = SettingsStore(userDefaults: defaults, notificationCenter: center)
        let keys = InMemoryAPIKeyStore()
        let coordinator = GatedStudyCoordinator()
        let model = ActiveModelSelection(providerId: "openai", modelId: "gpt-test")
        _ = settings.addManualModel(model.modelId, toProviderId: model.providerId)
        settings.setActiveModel(model)
        try keys.saveKey("sk-test", forProvider: model.providerId)
        try settings.recordConsent(forProvider: XCTUnwrap(settings.provider(withId: model.providerId)))
        let session = try await coordinator.createSession(
            context: nil, bookTitle: "", title: "Learn", presetId: .qaTutor, model: model, kind: .learn, followUp: nil
        )
        let viewModel = AIStudyViewModel(
            pinnedSessionId: session.id, sessionKind: .learn, coordinator: coordinator,
            settingsStore: settings, keyStore: keys, notificationCenter: center
        )
        await viewModel.onPanelOpened()
        viewModel.draftText = "Learn about counting"
        coordinator.turnResult = PiTurnResult(
            status: "unanswered",
            text: "",
            error: nil,
            reason: "pre_admission_aborted"
        )
        await viewModel.sendDraft()
        XCTAssertEqual(viewModel.draftText, "Learn about counting")
        XCTAssertEqual(coordinator.sendTurnCalls, 1)

        coordinator.turnResult = PiTurnResult(status: "unanswered", text: "", error: "Provider failed", reason: "error")
        await viewModel.sendDraft()
        XCTAssertEqual(viewModel.draftText, "")
        XCTAssertEqual(coordinator.sendTurnCalls, 2)
        XCTAssertFalse(viewModel.canSendDraft)
    }
}
