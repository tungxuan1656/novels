import Foundation

extension Notification.Name {
    static let abookSettingsDidChange = Notification.Name("com.tungxuan.abook.settingsDidChange")
}

nonisolated struct AIProviderFieldPatch: Equatable, Sendable {
    var name: String?
    var baseUrl: String?
    var useExactRequestURL: Bool?
    var requiresAPIKey: Bool?
    var authHeaderStyle: AIAuthHeaderStyle?

    var isEmpty: Bool {
        name == nil
            && baseUrl == nil
            && useExactRequestURL == nil
            && requiresAPIKey == nil
            && authHeaderStyle == nil
    }
}

extension SettingsStore {
    private func commitCanonicalProviders(_ updated: [AIProviderConfig]) {
        aiProviders = updated
        aiCustomProviders = []
        saveAISettings()
        notifySettingsDidChange()
    }

    func addProvider(_ provider: AIProviderConfig) {
        var current = allProviders()
        guard !current.contains(where: { $0.id == provider.id }) else { return }
        current.append(provider)
        commitCanonicalProviders(current)
    }

    @discardableResult
    func patchProvider(id: String, patch: AIProviderFieldPatch) -> AIProviderConfig? {
        var current = allProviders()
        guard let idx = current.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        guard !patch.isEmpty else {
            return current[idx]
        }
        if let name = patch.name {
            current[idx].name = name
        }
        if let baseUrl = patch.baseUrl {
            current[idx].baseUrl = baseUrl
        }
        if let useExactRequestURL = patch.useExactRequestURL {
            current[idx].useExactRequestURL = useExactRequestURL
        }
        if let requiresAPIKey = patch.requiresAPIKey {
            current[idx].requiresAPIKey = requiresAPIKey
        }
        if let authHeaderStyle = patch.authHeaderStyle {
            current[idx].authHeaderStyle = authHeaderStyle
        }
        let updated = current[idx]
        commitCanonicalProviders(current)
        return updated
    }

    func deleteProvider(id: String) {
        var current = allProviders()
        let beforeCount = current.count
        current.removeAll { $0.id == id }
        let removedActive = aiActiveModel?.providerId == id
        if removedActive {
            aiActiveModel = nil
        }
        guard current.count != beforeCount || removedActive else { return }
        commitCanonicalProviders(current)
    }

    @discardableResult
    func mergeFetchedModels(
        forProviderId id: String,
        modelIds: [String],
        expectedBaseUrl: String,
        expectedUseExactRequestURL: Bool,
        expectedModelIds: [String]? = nil
    ) -> AIProviderConfig? {
        var current = allProviders()
        guard let idx = current.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        guard current[idx].baseUrl == expectedBaseUrl,
              current[idx].useExactRequestURL == expectedUseExactRequestURL
        else {
            return nil
        }
        if let expectedModelIds, current[idx].models.map(\.id) != expectedModelIds {
            return nil
        }
        var didChange = false
        for modelId in modelIds where !current[idx].models.contains(where: { $0.id == modelId }) {
            current[idx].models.append(AIModelConfig(id: modelId, name: modelId))
            didChange = true
        }
        let updated = current[idx]
        if didChange {
            commitCanonicalProviders(current)
        }
        return updated
    }

    @discardableResult
    func addManualModel(_ modelId: String, toProviderId id: String) -> AIProviderConfig? {
        let trimmed = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var current = allProviders()
        guard let idx = current.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        if !current[idx].models.contains(where: { $0.id == trimmed }) {
            current[idx].models.append(AIModelConfig(id: trimmed, name: trimmed))
            let updated = current[idx]
            commitCanonicalProviders(current)
            return updated
        }
        return current[idx]
    }

    @discardableResult
    func removeModel(_ modelId: String, fromProviderId id: String) -> AIProviderConfig? {
        var current = allProviders()
        guard let idx = current.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let before = current[idx].models.count
        current[idx].models.removeAll { $0.id == modelId }
        guard current[idx].models.count != before else {
            return current[idx]
        }
        if let active = aiActiveModel, active.providerId == id, active.modelId == modelId {
            if let first = current[idx].models.first {
                aiActiveModel = ActiveModelSelection(providerId: id, modelId: first.id)
            } else {
                aiActiveModel = nil
            }
        }
        let updated = current[idx]
        commitCanonicalProviders(current)
        return updated
    }

    func setActiveModel(_ selection: ActiveModelSelection?) {
        if let selection, !allProviders().contains(where: { $0.id == selection.providerId }) {
            return
        }
        aiActiveModel = selection
        saveAISettings()
        notifySettingsDidChange()
    }

    func setThinkingLevel(_ level: AIThinkingLevel) {
        aiThinkingLevel = level
        saveAISettings()
        notifySettingsDidChange()
    }
}
