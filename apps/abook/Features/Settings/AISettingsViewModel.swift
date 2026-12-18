import Foundation
import Observation

@MainActor
@Observable
final class AISettingsViewModel {
    private let settingsStore: SettingsStore
    private let keyStore: any APIKeyStore
    private let coordinator: any StudyEngineControlling
    private let probeService: any AIProviderProbing

    var providers: [AIProviderConfig] = []
    var activeProviderId: String?
    var selectedProviderId: String?
    var builtInKeyStatus: [String: Bool] = [:]
    var activeModel: ActiveModelSelection?
    var thinkingLevel: AIThinkingLevel = .off
    var promptTexts: [StudyPromptPresetID: String] = [:]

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

    var activeProvider: AIProviderConfig? {
        guard let activeProviderId else { return nil }
        return providers.first { $0.id == activeProviderId }
    }

    var activeProviderModels: [AIModelConfig] {
        activeProvider?.models ?? []
    }

    var selectedProvider: AIProviderConfig? {
        guard let selectedProviderId else { return nil }
        return providers.first { $0.id == selectedProviderId }
    }

    var activeSummaryText: String {
        if let active = activeModel, let provider = providers.first(where: { $0.id == active.providerId }) {
            let modelName = provider.models.first(where: { $0.id == active.modelId })?.name ?? active.modelId
            return "\(provider.name) · \(modelName)"
        }
        if let provider = activeProvider {
            return String(localized: "settings.ai.summaryNoModel", defaultValue: "\(provider.name) · Chưa chọn mô hình")
        }
        return String(localized: "settings.ai.summaryNotConfigured", defaultValue: "Chưa cấu hình")
    }

    var finalRequestURLPreview: String {
        AIProviderURLResolver.previewFinalRequestURL(baseUrl: draftBaseURL, useExactRequestURL: draftUseExactRequestURL)
    }

    func reload() {
        providers = settingsStore.allProviders()
        activeModel = settingsStore.aiActiveModel
        thinkingLevel = settingsStore.aiThinkingLevel
        builtInKeyStatus = Dictionary(
            uniqueKeysWithValues: providers.map { ($0.id, hasStoredKey(forProviderId: $0.id)) }
        )
        promptTexts = Dictionary(
            uniqueKeysWithValues: StudyPromptPresetID.allCases.map { ($0, settingsStore.promptText(for: $0)) }
        )
        if let activeId = activeModel?.providerId, providers.contains(where: { $0.id == activeId }) {
            activeProviderId = activeId
        } else if let current = activeProviderId, providers.contains(where: { $0.id == current }) {
            activeProviderId = current
        } else {
            activeProviderId = providers.first?.id
        }

        if let current = selectedProviderId, providers.contains(where: { $0.id == current }) {
            loadDrafts(forProviderId: current)
        } else {
            selectedProviderId = nil
            clearDrafts()
        }
    }

    func toggleProviderExpanded(id: String) {
        if selectedProviderId == id {
            flushCurrentDrafts()
            selectedProviderId = nil
            clearTransientState()
            clearDrafts()
        } else {
            selectProvider(id: id)
        }
    }

    func selectProvider(id: String) {
        guard selectedProviderId != id else { return }
        flushCurrentDrafts()
        selectedProviderId = id
        clearTransientState()
        loadDrafts(forProviderId: id)
    }

    func flushCurrentDrafts() {
        guard let currentId = selectedProviderId else { return }
        commitSelectedProviderName()
        commitSelectedProviderEdits(silently: true)
        commitDraftAPIKey(forProviderId: currentId)
    }

    @discardableResult
    func addProvider(from preset: AIProviderPreset = .openAI) -> AIProviderConfig {
        flushCurrentDrafts()
        let id = "provider-\(UUID().uuidString.prefix(8).lowercased())"
        let created = AIProviderConfig(
            id: id,
            name: nextUniqueName(base: preset.name),
            baseUrl: preset.baseUrl,
            protocolType: .openAICompletions,
            models: [],
            isBuiltIn: false,
            requiresAPIKey: preset.requiresAPIKey,
            authHeaderStyle: preset.requiresAPIKey ? .bearer : .none,
            useExactRequestURL: false
        )
        providers.append(created)
        builtInKeyStatus[id] = false
        if activeProviderId == nil {
            activeProviderId = id
        }
        persistProviders()
        selectedProviderId = id
        clearTransientState()
        loadDrafts(forProviderId: id)
        return created
    }

    func applyPreset(_ preset: AIProviderPreset) {
        guard let id = selectedProvider?.id, let idx = providers.firstIndex(where: { $0.id == id }) else {
            _ = addProvider(from: preset)
            return
        }
        errorMessage = nil
        probeErrorMessage = nil
        probeStatusMessage = nil
        let currentName = providers[idx].name.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDefaultName = currentName.isEmpty || AIProviderPreset.all.contains { presetItem in
            currentName == presetItem.name
                || (currentName.hasPrefix("\(presetItem.name) ")
                    && Int(currentName.dropFirst(presetItem.name.count + 1)) != nil)
        }
        if isDefaultName {
            providers[idx].name = nextUniqueName(base: preset.name, excludingId: id)
        }
        providers[idx].baseUrl = preset.baseUrl
        providers[idx].useExactRequestURL = false
        providers[idx].requiresAPIKey = preset.requiresAPIKey
        providers[idx].authHeaderStyle = (preset.requiresAPIKey || hasStoredKey(forProviderId: id)) ? .bearer : .none
        persistProviders()
        loadDrafts(forProviderId: id)
    }

    func commitSelectedProviderName() {
        guard let id = selectedProvider?.id, let idx = providers.firstIndex(where: { $0.id == id }) else { return }
        let trimmedName = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, providers[idx].name != trimmedName else { return }
        providers[idx].name = trimmedName
        persistProviders()
    }

    @discardableResult
    func commitSelectedProviderEdits(silently: Bool = false) -> Bool {
        guard let id = selectedProvider?.id, let idx = providers.firstIndex(where: { $0.id == id }) else { return true }
        if !silently {
            errorMessage = nil
        }
        let trimmedName = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            providers[idx].name = trimmedName
        }
        let trimmedURL = draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try AIProviderURLResolver.resolve(baseUrl: trimmedURL, useExactRequestURL: draftUseExactRequestURL)
        } catch {
            if !silently {
                errorMessage = error.localizedDescription
            }
            return false
        }
        providers[idx].baseUrl = trimmedURL
        providers[idx].useExactRequestURL = draftUseExactRequestURL
        providers[idx].requiresAPIKey = draftRequiresAPIKey
        providers[idx].authHeaderStyle = (draftRequiresAPIKey || hasStoredKey(forProviderId: id)) ? .bearer : .none
        persistProviders()
        return true
    }

    func commitDraftAPIKey(forProviderId providerId: String? = nil) {
        guard let id = providerId ?? selectedProvider?.id else { return }
        let trimmed = draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored = ((try? keyStore.readKey(forProvider: id)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != stored else { return }
        if trimmed.isEmpty {
            clearAPIKey(forProviderId: id)
        } else {
            saveAPIKey(trimmed, forProviderId: id)
        }
    }

    func saveAPIKey(_ rawKey: String, forProviderId providerId: String) {
        errorMessage = nil
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = String(localized: "settings.ai.emptyKey", defaultValue: "Vui lòng nhập API key hợp lệ.")
            return
        }
        do {
            try keyStore.saveKey(trimmed, forProvider: providerId)
            builtInKeyStatus[providerId] = true
            if let idx = providers.firstIndex(where: { $0.id == providerId }) {
                providers[idx].authHeaderStyle = .bearer
                persistProviders()
            }
            if selectedProviderId == providerId {
                draftAPIKey = trimmed
            }
            statusMessage = String(localized: "settings.ai.keySaved", defaultValue: "Đã lưu API key vào Keychain.")
            ensureDefaultActiveModelIfUnset(forProviderId: providerId)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearAPIKey(forProviderId providerId: String) {
        errorMessage = nil
        do {
            try keyStore.deleteKey(forProvider: providerId)
            builtInKeyStatus[providerId] = false
            if let idx = providers.firstIndex(where: { $0.id == providerId }) {
                providers[idx].authHeaderStyle = providers[idx].requiresAPIKey ? .bearer : .none
                persistProviders()
            }
            if selectedProviderId == providerId {
                draftAPIKey = ""
            }
            statusMessage = String(localized: "settings.ai.keyCleared", defaultValue: "Đã xóa API key khỏi Keychain.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

extension AISettingsViewModel {
    func selectActiveProvider(id: String) {
        guard providers.contains(where: { $0.id == id }) else { return }
        activeProviderId = id
        if activeModel?.providerId == id {
            return
        }
        if let firstModel = providers.first(where: { $0.id == id })?.models.first {
            selectActiveModel(providerId: id, modelId: firstModel.id)
        } else {
            clearActiveModel()
        }
    }

    @discardableResult
    func addManualModelToSelectedProvider() -> Bool {
        guard let id = selectedProvider?.id,
              let idx = providers.firstIndex(where: { $0.id == id }) else { return false }
        let trimmed = draftManualModelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if !providers[idx].models.contains(where: { $0.id == trimmed }) {
            providers[idx].models.append(AIModelConfig(id: trimmed, name: trimmed))
            persistProviders()
            ensureDefaultActiveModelIfUnset(forProviderId: id)
        }
        draftManualModelId = ""
        return true
    }

    func removeModel(modelId: String, fromProviderId providerId: String) {
        guard let idx = providers.firstIndex(where: { $0.id == providerId }) else { return }
        providers[idx].models.removeAll { $0.id == modelId }
        if selectedTestModelId == modelId {
            selectedTestModelId = nil
        }
        reconcileActiveModel(for: providers[idx])
        persistProviders()
    }

    func deleteProvider(id: String) {
        providers.removeAll { $0.id == id }
        try? keyStore.deleteKey(forProvider: id)
        builtInKeyStatus.removeValue(forKey: id)
        if settingsStore.aiActiveModel?.providerId == id {
            settingsStore.aiActiveModel = nil
            activeModel = nil
        }
        if activeProviderId == id {
            activeProviderId = providers.first?.id
        }
        persistProviders()
        if selectedProviderId == id {
            selectedProviderId = nil
            clearTransientState()
            clearDrafts()
        }
    }

    func selectActiveModel(providerId: String, modelId: String) {
        let selection = ActiveModelSelection(providerId: providerId, modelId: modelId)
        activeProviderId = providerId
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

    private func clearTransientState() {
        showAPIKey = false
        draftManualModelId = ""
        selectedTestModelId = nil
        probeStatusMessage = nil
        probeErrorMessage = nil
        errorMessage = nil
        statusMessage = nil
    }

    private func nextUniqueName(base: String, excludingId: String? = nil) -> String {
        let existing = Set(providers.filter { $0.id != excludingId }
            .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        guard existing.contains(base.lowercased()) else { return base }
        var index = 2
        while existing.contains("\(base) \(index)".lowercased()) {
            index += 1
        }
        return "\(base) \(index)"
    }

    private func hasStoredKey(forProviderId providerId: String) -> Bool {
        !((try? keyStore.readKey(forProvider: providerId)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    private func loadDrafts(forProviderId id: String) {
        guard let provider = providers.first(where: { $0.id == id }) else { clearDrafts(); return }
        draftName = provider.name
        draftBaseURL = provider.baseUrl
        draftUseExactRequestURL = provider.useExactRequestURL
        draftRequiresAPIKey = provider.requiresAPIKey
        draftAPIKey = (try? keyStore.readKey(forProvider: id)) ?? ""
        if let testId = selectedTestModelId, !provider.models.contains(where: { $0.id == testId }) {
            selectedTestModelId = nil
        }
    }

    private func clearDrafts() {
        draftName = ""; draftAPIKey = ""; draftBaseURL = ""; draftManualModelId = ""
        draftUseExactRequestURL = false; draftRequiresAPIKey = true; selectedTestModelId = nil
    }

    private func persistProviders() {
        settingsStore.aiProviders = providers
        settingsStore.aiCustomProviders = []
        settingsStore.save()
        let snapshot = providers
        Task { await coordinator.syncProvidersIfIdle(snapshot) }
    }

    private func ensureDefaultActiveModelIfUnset(forProviderId providerId: String) {
        guard settingsStore.aiActiveModel == nil,
              let firstModel = providers.first(where: { $0.id == providerId })?.models.first else { return }
        if activeProviderId == nil || activeProviderId == providerId || activeProviderModels.isEmpty {
            selectActiveModel(providerId: providerId, modelId: firstModel.id)
        }
    }

    private func reconcileActiveModel(for updated: AIProviderConfig) {
        guard let active = activeModel, active.providerId == updated.id,
              !updated.models.contains(where: { $0.id == active.modelId }) else { return }
        if let first = updated.models.first {
            selectActiveModel(providerId: updated.id, modelId: first.id)
        } else {
            clearActiveModel()
        }
    }

    func fetchModelsForSelectedProvider() async {
        guard let id = selectedProvider?.id, !isFetchingModels else { return }
        commitDraftAPIKey(forProviderId: id)
        guard commitSelectedProviderEdits() else { return }
        isFetchingModels = true
        probeErrorMessage = nil
        probeStatusMessage = nil
        defer { isFetchingModels = false }

        do {
            let fetched = try await probeService.fetchModels(
                baseUrl: draftBaseURL,
                useExactRequestURL: draftUseExactRequestURL,
                apiKey: try? keyStore.readKey(forProvider: id)
            )
            guard let idx = providers.firstIndex(where: { $0.id == id }) else { return }
            for modelID in fetched where !providers[idx].models.contains(where: { $0.id == modelID }) {
                providers[idx].models.append(AIModelConfig(id: modelID, name: modelID))
            }
            persistProviders()
            ensureDefaultActiveModelIfUnset(forProviderId: id)
            if selectedProviderId == id {
                probeStatusMessage = String(
                    localized: "settings.ai.fetchModelsSuccess",
                    defaultValue: "Đã tải \(fetched.count) mô hình từ máy chủ."
                )
            }
        } catch {
            if selectedProviderId == id {
                probeErrorMessage = error.localizedDescription
            }
        }
    }

    func testConnectionForSelectedProvider() async {
        guard let id = selectedProvider?.id, !isTestingConnection else { return }
        commitDraftAPIKey(forProviderId: id)
        guard commitSelectedProviderEdits() else { return }
        isTestingConnection = true
        probeErrorMessage = nil
        probeStatusMessage = nil
        defer { isTestingConnection = false }

        let modelId = selectedTestModelId ?? (draftUseExactRequestURL ? selectedProvider?.models.first?.id : nil)
        do {
            let result = try await probeService.testConnection(
                baseUrl: draftBaseURL,
                useExactRequestURL: draftUseExactRequestURL,
                apiKey: try? keyStore.readKey(forProvider: id),
                modelId: modelId
            )
            if selectedProviderId == id {
                probeStatusMessage = String(
                    localized: "settings.ai.testConnectionSuccess",
                    defaultValue: "Kết nối thành công (\(result.modelId) • \(result.latencyMs) ms)."
                )
            }
        } catch {
            if selectedProviderId == id {
                probeErrorMessage = error.localizedDescription
            }
        }
    }
}
