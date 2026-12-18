import Foundation
import Observation

struct SelectableModelOption: Identifiable, Hashable {
    let provider: AIProviderConfig
    let model: AIModelConfig

    var id: String {
        "\(provider.id)::\(model.id)"
    }
}

@MainActor
@Observable
final class AISettingsViewModel {
    let settingsStore: SettingsStore
    let keyStore: any APIKeyStore
    let coordinator: any StudyEngineControlling
    let probeService: any AIProviderProbing

    var providers: [AIProviderConfig] = []
    var selectedProviderId: String?
    var builtInKeyStatus: [String: Bool] = [:]
    var activeModel: ActiveModelSelection?
    var thinkingLevel: AIThinkingLevel = .off
    var promptTexts: [StudyPromptPresetID: String] = [:]
    @ObservationIgnored var providerEditGenerations: [String: Int] = [:]

    // Selected provider editor drafts (synced in real time on valid edits; API key stays strictly in Keychain).
    var draftName = ""
    var draftAPIKey = ""
    var showAPIKey = false
    var draftBaseURL = ""
    var draftUseExactRequestURL = false
    var draftRequiresAPIKey = true
    var draftManualModelId = ""
    var selectedTestModelId: String?

    var isFetchingModels = false
    var isTestingConnection = false
    var probeStatusMessage: String?
    var probeErrorMessage: String?
    var statusMessage: String?
    var errorMessage: String?

    init(
        settingsStore: SettingsStore? = nil,
        keyStore: (any APIKeyStore)? = nil,
        coordinator: (any StudyEngineControlling)? = nil,
        probeService: (any AIProviderProbing)? = nil
    ) {
        self.settingsStore = settingsStore ?? .shared
        self.keyStore = keyStore ?? KeychainService()
        self.coordinator = coordinator ?? PiEngineCoordinator.shared
        self.probeService = probeService ?? AIProviderProbeService()
        reload()
    }

    var allProviders: [AIProviderConfig] {
        providers
    }

    var customProviders: [AIProviderConfig] {
        providers.filter { !$0.isBuiltIn }
    }

    var selectedProvider: AIProviderConfig? {
        guard let selectedProviderId else { return providers.first }
        return providers.first { $0.id == selectedProviderId } ?? providers.first
    }

    var selectableModels: [SelectableModelOption] {
        providers.flatMap { provider in
            provider.models.map { SelectableModelOption(provider: provider, model: $0) }
        }
    }

    var finalRequestURLPreview: String {
        AIProviderURLResolver.previewFinalRequestURL(
            baseUrl: draftBaseURL,
            useExactRequestURL: draftUseExactRequestURL
        )
    }

    func editGeneration(forProviderId providerId: String) -> Int {
        providerEditGenerations[providerId, default: 0]
    }

    func bumpEditGeneration(forProviderId providerId: String) {
        providerEditGenerations[providerId, default: 0] += 1
    }

    func reload() {
        providers = settingsStore.allProviders()
        activeModel = settingsStore.aiActiveModel
        thinkingLevel = settingsStore.aiThinkingLevel
        refreshKeyStatuses()

        var prompts: [StudyPromptPresetID: String] = [:]
        for preset in StudyPromptPresetID.allCases {
            prompts[preset] = settingsStore.promptText(for: preset)
        }
        promptTexts = prompts

        if let current = selectedProviderId, providers.contains(where: { $0.id == current }) {
            loadDrafts(forProviderId: current)
        } else if let activeId = activeModel?.providerId, providers.contains(where: { $0.id == activeId }) {
            selectedProviderId = activeId
            loadDrafts(forProviderId: activeId)
        } else if let firstId = providers.first?.id {
            selectedProviderId = firstId
            loadDrafts(forProviderId: firstId)
        } else {
            selectedProviderId = nil
            clearDrafts()
        }
    }

    func selectProvider(id: String) {
        // Reselecting the already-active provider chip is a no-op so unsaved drafts are never wiped.
        guard selectedProviderId != id else { return }
        if selectedProviderId != nil {
            guard flushPendingDraftsForCurrentProvider() else { return }
        }
        selectedProviderId = id
        showAPIKey = false
        draftManualModelId = ""
        selectedTestModelId = nil
        probeStatusMessage = nil
        probeErrorMessage = nil
        errorMessage = nil
        statusMessage = nil
        loadDrafts(forProviderId: id)
    }

    @discardableResult
    func flushPendingDraftsForCurrentProvider() -> Bool {
        guard let currentId = selectedProviderId,
              providers.contains(where: { $0.id == currentId })
        else { return true }
        guard commitSelectedProviderEdits(silently: false) else { return false }
        return persistDraftAPIKeyIfChanged(forProviderId: currentId)
    }

    @discardableResult
    func persistDraftAPIKeyIfChanged(forProviderId providerId: String) -> Bool {
        let trimmed = draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored: String
        do {
            stored = try (keyStore.readKey(forProvider: providerId) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        guard trimmed != stored else { return true }
        if trimmed.isEmpty {
            return clearAPIKey(forProviderId: providerId)
        }
        return saveAPIKey(trimmed, forProviderId: providerId)
    }

    func loadDrafts(forProviderId id: String) {
        guard let provider = providers.first(where: { $0.id == id }) else {
            clearDrafts()
            return
        }
        draftName = provider.name
        draftBaseURL = provider.baseUrl
        draftUseExactRequestURL = provider.useExactRequestURL
        draftRequiresAPIKey = provider.requiresAPIKey
        draftAPIKey = (try? keyStore.readKey(forProvider: id)) ?? ""
        if let testId = selectedTestModelId, !provider.models.contains(where: { $0.id == testId }) {
            selectedTestModelId = nil
        }
    }

    func clearDrafts() {
        draftName = ""
        draftAPIKey = ""
        draftBaseURL = ""
        draftUseExactRequestURL = false
        draftRequiresAPIKey = true
        draftManualModelId = ""
        selectedTestModelId = nil
    }

    func hasStoredKey(forProviderId providerId: String) -> Bool {
        let key = try? keyStore.readKey(forProvider: providerId)
        return !(key ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func refreshKeyStatuses() {
        var statuses: [String: Bool] = [:]
        for provider in providers {
            statuses[provider.id] = hasStoredKey(forProviderId: provider.id)
        }
        builtInKeyStatus = statuses
    }

    func selectActiveModel(providerId: String, modelId: String) {
        let selection = ActiveModelSelection(providerId: providerId, modelId: modelId)
        activeModel = selection
        settingsStore.aiActiveModel = selection
        settingsStore.save()
    }

    func clearActiveModel() {
        activeModel = nil
        settingsStore.aiActiveModel = nil
        settingsStore.save()
    }

    func setThinkingLevel(_ level: AIThinkingLevel) {
        thinkingLevel = level
        settingsStore.aiThinkingLevel = level
        settingsStore.save()
    }

    func updatePrompt(_ text: String, for preset: StudyPromptPresetID) {
        promptTexts[preset] = text
        settingsStore.setPromptText(text, for: preset)
    }

    func resetPrompt(for preset: StudyPromptPresetID) {
        settingsStore.resetPrompt(for: preset)
        promptTexts[preset] = settingsStore.promptText(for: preset)
    }

    func persistProviders() {
        settingsStore.aiProviders = providers
        settingsStore.aiCustomProviders = []
        settingsStore.save()
        syncProvidersInBackground()
    }

    func ensureDefaultActiveModelIfUnset(forProviderId providerId: String) {
        guard settingsStore.aiActiveModel == nil,
              let provider = providers.first(where: { $0.id == providerId }),
              let firstModel = provider.models.first
        else { return }
        selectActiveModel(providerId: provider.id, modelId: firstModel.id)
    }

    func syncProvidersInBackground() {
        let snapshot = providers
        Task { await coordinator.syncProvidersIfIdle(snapshot) }
    }
}
