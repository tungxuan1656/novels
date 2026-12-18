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

        XCTAssertTrue(viewModel.updateGuidedPhasePrompt(
            "Custom phase prompt",
            for: phase,
            replacing: phase.defaultPrompt
        ))
        XCTAssertTrue(viewModel.updatePrompt("Custom preset prompt", for: preset, replacing: preset.defaultPrompt))
        XCTAssertEqual(viewModel.guidedPhasePrompts[phase], "Custom phase prompt")
        XCTAssertEqual(viewModel.promptTexts[preset], "Custom preset prompt")

        XCTAssertTrue(viewModel.updateGuidedPhasePrompt(" \n", for: phase, replacing: "Custom phase prompt"))
        XCTAssertTrue(viewModel.updatePrompt(" \n", for: preset, replacing: "Custom preset prompt"))
        XCTAssertEqual(viewModel.guidedPhasePrompts[phase], phase.defaultPrompt)
        XCTAssertEqual(viewModel.promptTexts[preset], preset.defaultPrompt)
        XCTAssertNil(defaults.string(forKey: phase.defaultsKey))
        XCTAssertNil(defaults.string(forKey: preset.defaultsKey))
    }

    func testStalePromptDraftCannotOverwriteAnotherWindow() throws {
        let suiteName = "study-prompt-conflict-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(userDefaults: defaults, notificationCenter: NotificationCenter())
        let first = AISettingsViewModel(settingsStore: store, keyStore: InMemoryAPIKeyStore())
        let second = AISettingsViewModel(settingsStore: store, keyStore: InMemoryAPIKeyStore())
        let phase = GuidedStudyPhase.measure
        let preset = StudyPromptPresetID.qaTutor
        XCTAssertTrue(first.updateGuidedPhasePrompt("Old prompt", for: phase, replacing: phase.defaultPrompt))
        let openedPhase = try XCTUnwrap(first.guidedPhasePrompts[phase])
        let openedPreset = try XCTUnwrap(first.promptTexts[preset])

        second.resetAllGuidedPhasePrompts()
        XCTAssertTrue(second.updatePrompt("New preset prompt", for: preset, replacing: openedPreset))

        XCTAssertFalse(first.updateGuidedPhasePrompt("Stale draft", for: phase, replacing: openedPhase))
        XCTAssertFalse(first.updatePrompt("Stale draft", for: preset, replacing: openedPreset))
        XCTAssertEqual(store.guidedPhasePrompt(for: phase), phase.defaultPrompt)
        XCTAssertEqual(store.promptText(for: preset), "New preset prompt")
        XCTAssertNil(defaults.string(forKey: phase.defaultsKey))
        XCTAssertEqual(defaults.string(forKey: preset.defaultsKey), "New preset prompt")
    }
}
