@testable import abook
import Foundation
import XCTest

@MainActor
final class StudyPromptSettingsTests: XCTestCase {
    func testSavingBlankPromptShowsTheEffectiveDefaultInSettings() throws {
        let suiteName = "study-prompt-settings-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = SettingsStore(userDefaults: defaults, notificationCenter: NotificationCenter())
        let viewModel = AISettingsViewModel(settingsStore: settingsStore, keyStore: InMemoryAPIKeyStore())
        let phase = GuidedStudyPhase.measure
        let preset = StudyPromptPresetID.qaTutor

        viewModel.updateGuidedPhasePrompt("Custom phase prompt", for: phase)
        viewModel.updatePrompt("Custom preset prompt", for: preset)
        XCTAssertEqual(viewModel.guidedPhasePrompts[phase], "Custom phase prompt")
        XCTAssertEqual(viewModel.promptTexts[preset], "Custom preset prompt")

        viewModel.updateGuidedPhasePrompt(" \n", for: phase)
        viewModel.updatePrompt(" \n", for: preset)
        XCTAssertEqual(viewModel.guidedPhasePrompts[phase], phase.defaultPrompt)
        XCTAssertEqual(viewModel.promptTexts[preset], preset.defaultPrompt)
        XCTAssertNil(defaults.string(forKey: phase.defaultsKey))
        XCTAssertNil(defaults.string(forKey: preset.defaultsKey))
    }
}
