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
    @ObservationIgnored var loadedAuthorityForSelectedProvider: String?

    // Selected provider editor drafts (API key stays strictly in Keychain, never UserDefaults).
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

    var supportedThinkingLevelsForActiveModel: [AIThinkingLevel] {
        guard let active = activeModel,
              let provider = providers.first(where: { $0.id == active.providerId }),
              let model = provider.models.first(where: { $0.id == active.modelId })
        else {
            return AIThinkingLevel.allCases
        }
        return model.supportedThinkingLevels
    }

    var effectiveThinkingLevel: AIThinkingLevel {
        guard let active = activeModel,
              let provider = providers.first(where: { $0.id == active.providerId }),
              let model = provider.models.first(where: { $0.id == active.modelId })
        else {
            return thinkingLevel
        }
        return model.clampedThinkingLevel(thinkingLevel)
    }

    var finalRequestURLPreview: String {
        AIProviderURLResolver.previewFinalRequestURL(
            baseUrl: draftBaseURL,
            useExactRequestURL: draftUseExactRequestURL
        )
    }

    var hasPendingUncommittedEdits: Bool {
        if errorMessage != nil {
            return true
        }
        guard let selectedId = selectedProviderId,
              let live = settingsStore.provider(withId: selectedId)
        else {
            return false
        }
        if draftName.trimmingCharacters(in: .whitespacesAndNewlines) != live.name {
            return true
        }
        if draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines) != live.baseUrl {
            return true
        }
        if draftUseExactRequestURL != live.useExactRequestURL {
            return true
        }
        if draftRequiresAPIKey != live.requiresAPIKey {
            return true
        }
        let storedKey = ((try? keyStore.readKey(for: live)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines) != storedKey
    }

    func editGeneration(forProviderId providerId: String) -> Int {
        providerEditGenerations[providerId, default: 0]
    }

    func bumpEditGeneration(forProviderId providerId: String) {
        providerEditGenerations[providerId, default: 0] += 1
    }

    func syncFromLiveStore() {
        providers = settingsStore.allProviders()
        activeModel = settingsStore.aiActiveModel
        thinkingLevel = settingsStore.aiThinkingLevel
        refreshKeyStatuses()
    }

    func reload() {
        syncFromLiveStore()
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
        guard selectedProviderId != id else { return }
        if selectedProviderId != nil {
            guard flushPendingDraftsForCurrentProvider() else { return }
        }
        syncFromLiveStore()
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
              settingsStore.provider(withId: currentId) != nil
        else { return true }
        guard commitSelectedProviderEdits(silently: false) else { return false }
        return persistDraftAPIKeyIfChanged(forProviderId: currentId)
    }

    @discardableResult
    func persistDraftAPIKeyIfChanged(forProviderId providerId: String) -> Bool {
        guard let liveProvider = settingsStore.provider(withId: providerId) else {
            errorMessage = staleProviderConflictMessage()
            reload()
            return false
        }
        if let expected = loadedAuthorityForSelectedProvider,
           selectedProviderId == providerId,
           AIProviderURLResolver.authorityKey(for: liveProvider.baseUrl) != expected
        { // swiftlint:disable:this opening_brace
            errorMessage = staleProviderConflictMessage()
            reload()
            return false
        }
        let trimmed = draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored: String
        do {
            stored = try (keyStore.readKey(for: liveProvider) ?? "")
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
        loadedAuthorityForSelectedProvider = AIProviderURLResolver.authorityKey(for: provider.baseUrl)
        draftName = provider.name
        draftBaseURL = provider.baseUrl
        draftUseExactRequestURL = provider.useExactRequestURL
        draftRequiresAPIKey = provider.requiresAPIKey
        draftAPIKey = (try? keyStore.readKey(for: provider)) ?? ""
        if let testId = selectedTestModelId, !provider.models.contains(where: { $0.id == testId }) {
            selectedTestModelId = nil
        }
    }

    func clearDrafts() {
        loadedAuthorityForSelectedProvider = nil
        draftName = ""
        draftAPIKey = ""
        draftBaseURL = ""
        draftUseExactRequestURL = false
        draftRequiresAPIKey = true
        draftManualModelId = ""
        selectedTestModelId = nil
    }

    func hasStoredKey(forProviderId providerId: String) -> Bool {
        guard let provider = settingsStore.provider(withId: providerId)
            ?? providers.first(where: { $0.id == providerId })
        else { return false }
        return keyStore.hasKey(for: provider)
    }

    func refreshKeyStatuses() {
        var statuses: [String: Bool] = [:]
        for provider in providers {
            statuses[provider.id] = keyStore.hasKey(for: provider)
        }
        builtInKeyStatus = statuses
    }

    func selectActiveModel(providerId: String, modelId: String) {
        let selection = ActiveModelSelection(providerId: providerId, modelId: modelId)
        activeModel = selection
        settingsStore.aiActiveModel = selection
        if let provider = settingsStore.provider(withId: providerId),
           let model = provider.models.first(where: { $0.id == modelId })
        { // swiftlint:disable:this opening_brace
            let clamped = model.clampedThinkingLevel(settingsStore.aiThinkingLevel)
            if clamped != settingsStore.aiThinkingLevel {
                thinkingLevel = clamped
                settingsStore.aiThinkingLevel = clamped
            }
        }
        settingsStore.save()
    }

    func clearActiveModel() {
        activeModel = nil
        settingsStore.aiActiveModel = nil
        settingsStore.save()
    }

    func setThinkingLevel(_ level: AIThinkingLevel) {
        let clamped: AIThinkingLevel
        if let active = activeModel,
           let provider = settingsStore.provider(withId: active.providerId),
           let model = provider.models.first(where: { $0.id == active.modelId })
        { // swiftlint:disable:this opening_brace
            clamped = model.clampedThinkingLevel(level)
        } else {
            clamped = level
        }
        thinkingLevel = clamped
        settingsStore.aiThinkingLevel = clamped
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

    func ensureDefaultActiveModelIfUnset(forProviderId providerId: String) {
        guard settingsStore.aiActiveModel == nil,
              let provider = settingsStore.provider(withId: providerId),
              let firstModel = provider.models.first
        else { return }
        selectActiveModel(providerId: provider.id, modelId: firstModel.id)
    }

    func syncProvidersInBackground() {
        let snapshot = settingsStore.allProviders()
        Task { await coordinator.syncProvidersIfIdle(snapshot) }
    }

    func staleProviderConflictMessage() -> String {
        String(
            localized: "settings.ai.staleProviderConflict",
            defaultValue: "Nhà cung cấp vừa thay đổi ở cửa sổ khác. Đã tải lại cấu hình mới nhất."
        )
    }
}
