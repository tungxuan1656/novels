import Foundation

extension AIStudyViewModel {
    var activeModelConfig: AIModelConfig? {
        guard let selection = activeModelSelection,
              let provider = activeProvider
        else { return nil }
        return provider.models.first { $0.id == selection.modelId }
    }

    var supportedThinkingLevels: [AIThinkingLevel] {
        activeModelConfig?.supportedThinkingLevels ?? [.off]
    }

    var thinkingLevel: AIThinkingLevel {
        _ = configurationVersion
        guard let model = activeModelConfig else { return settingsStore.aiThinkingLevel }
        return model.clampedThinkingLevel(settingsStore.aiThinkingLevel)
    }

    func setThinkingLevel(_ level: AIThinkingLevel) {
        let clamped = activeModelConfig?.clampedThinkingLevel(level) ?? level
        settingsStore.aiThinkingLevel = clamped
        settingsStore.save()
        configurationVersion += 1
    }
}
