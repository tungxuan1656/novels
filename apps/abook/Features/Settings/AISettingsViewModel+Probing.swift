import Foundation

extension AISettingsViewModel {
    @discardableResult
    func saveAPIKey(_ rawKey: String, forProviderId providerId: String) -> Bool {
        errorMessage = nil
        guard let live = settingsStore.provider(withId: providerId) else { return false }
        do {
            _ = try AIProviderURLResolver.resolve(baseUrl: live.baseUrl, useExactRequestURL: live.useExactRequestURL)
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = String(localized: "settings.ai.emptyKey", defaultValue: "Vui lòng nhập API key hợp lệ.")
            return false
        }
        do {
            try keyStore.saveKey(trimmed, forProvider: providerId)
            builtInKeyStatus[providerId] = true
            _ = settingsStore.patchProvider(id: providerId, patch: AIProviderFieldPatch(authHeaderStyle: .bearer))
            settingsStore.notifySettingsDidChange()
            if selectedProviderId == providerId {
                draftAPIKey = trimmed
                draftBaseline?.apiKey = trimmed
                if let live = settingsStore.provider(withId: providerId) {
                    draftBaseline?.keyEndpointBaseUrl = live.baseUrl
                    draftBaseline?.keyEndpointUseExactRequestURL = live.useExactRequestURL
                }
            }
            statusMessage = String(localized: "settings.ai.keySaved", defaultValue: "Đã lưu API key vào Keychain.")
            ensureDefaultActiveModelIfUnset(forProviderId: providerId)
            syncCoordinatorProviders()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func clearAPIKey(forProviderId providerId: String) -> Bool {
        errorMessage = nil
        guard let live = settingsStore.provider(withId: providerId) else { return false }
        do {
            try keyStore.deleteKey(forProvider: providerId)
            builtInKeyStatus[providerId] = false
            let authStyle: AIAuthHeaderStyle = live.requiresAPIKey ? .bearer : .none
            _ = settingsStore.patchProvider(id: providerId, patch: AIProviderFieldPatch(authHeaderStyle: authStyle))
            settingsStore.notifySettingsDidChange()
            if selectedProviderId == providerId {
                draftAPIKey = ""
                draftBaseline?.apiKey = ""
                draftBaseline?.keyEndpointBaseUrl = live.baseUrl
                draftBaseline?.keyEndpointUseExactRequestURL = live.useExactRequestURL
            }
            statusMessage = String(localized: "settings.ai.keyCleared", defaultValue: "Đã xóa API key khỏi Keychain.")
            syncCoordinatorProviders()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func selectActiveProvider(id: String) {
        guard let provider = settingsStore.provider(withId: id) else { return }
        activeProviderId = id
        if activeModel?.providerId == id {
            return
        }
        if let firstModel = provider.models.first {
            selectActiveModel(providerId: id, modelId: firstModel.id)
        } else {
            clearActiveModel()
        }
    }

    @discardableResult
    func addManualModelToSelectedProvider() -> Bool {
        guard let id = selectedProviderId else { return false }
        let trimmed = draftManualModelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard settingsStore.addManualModel(trimmed, toProviderId: id) != nil else { return false }
        syncCoordinatorProviders()
        ensureDefaultActiveModelIfUnset(forProviderId: id)
        draftManualModelId = ""
        return true
    }

    func removeModel(modelId: String, fromProviderId providerId: String) {
        guard settingsStore.removeModel(modelId, fromProviderId: providerId) != nil else { return }
        if selectedTestModelId == modelId {
            selectedTestModelId = nil
        }
        syncCoordinatorProviders()
    }

    func deleteProvider(id: String) {
        settingsStore.deleteProvider(id: id)
        try? keyStore.deleteKey(forProvider: id)
        builtInKeyStatus.removeValue(forKey: id)
        if activeProviderId == id {
            activeProviderId = settingsStore.allProviders().first?.id
        }
        if selectedProviderId == id {
            selectedProviderId = nil
            draftBaseline = nil
            clearTransientState()
            clearDrafts()
        }
        syncCoordinatorProviders()
    }

    func selectActiveModel(providerId: String, modelId: String) {
        guard settingsStore.provider(withId: providerId) != nil else { return }
        let selection = ActiveModelSelection(providerId: providerId, modelId: modelId)
        activeProviderId = providerId
        settingsStore.setActiveModel(selection)
    }

    func clearActiveModel() {
        settingsStore.setActiveModel(nil)
    }

    func setThinkingLevel(_ level: AIThinkingLevel) {
        settingsStore.setThinkingLevel(level)
    }

    func updatePrompt(_ text: String, for preset: StudyPromptPresetID, replacing original: String) -> Bool {
        guard settingsStore.promptText(for: preset) == original else { return false }
        settingsStore.setPromptText(text, for: preset)
        promptTexts[preset] = settingsStore.promptText(for: preset)
        settingsStore.notifySettingsDidChange()
        return true
    }

    func resetPrompt(for preset: StudyPromptPresetID) {
        settingsStore.resetPrompt(for: preset)
        promptTexts[preset] = settingsStore.promptText(for: preset)
        settingsStore.notifySettingsDidChange()
    }

    func updateGuidedPhasePrompt(_ text: String, for phase: GuidedStudyPhase, replacing original: String) -> Bool {
        guard settingsStore.guidedPhasePrompt(for: phase) == original else { return false }
        settingsStore.setGuidedPhasePrompt(text, for: phase)
        guidedPhasePrompts[phase] = settingsStore.guidedPhasePrompt(for: phase)
        settingsStore.notifySettingsDidChange()
        return true
    }

    func resetGuidedPhasePrompt(for phase: GuidedStudyPhase) {
        settingsStore.resetGuidedPhasePrompt(for: phase)
        guidedPhasePrompts[phase] = settingsStore.guidedPhasePrompt(for: phase)
        settingsStore.notifySettingsDidChange()
    }

    func resetAllGuidedPhasePrompts() {
        settingsStore.resetAllGuidedPhasePrompts()
        for phase in GuidedStudyPhase.allCases {
            guidedPhasePrompts[phase] = settingsStore.guidedPhasePrompt(for: phase)
        }
        settingsStore.notifySettingsDidChange()
    }

    private func prepareSelectedProviderForProbe() -> AIProviderConfig? {
        guard let id = selectedProviderId,
              commitSelectedProviderEdits(),
              commitDraftAPIKey(forProviderId: id),
              let live = settingsStore.provider(withId: id)
        else { return nil }
        do {
            _ = try AIProviderURLResolver.resolve(baseUrl: live.baseUrl, useExactRequestURL: live.useExactRequestURL)
            return live
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    private func resolveProbeKey(for provider: AIProviderConfig) throws -> String? {
        if !provider.requiresAPIKey, provider.authHeaderStyle == .none {
            return nil
        }
        let stored = try keyStore.readKey(forProvider: provider.id)
        let trimmed = stored?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    private func currentProbeKeySignature(forProviderId id: String) -> String? {
        guard let live = settingsStore.provider(withId: id) else { return nil }
        do {
            return try resolveProbeKey(for: live) ?? ""
        } catch {
            return nil
        }
    }

    func fetchModelsForSelectedProvider() async {
        guard !isFetchingModels else { return }
        fetchFeedback = nil
        guard let live = prepareSelectedProviderForProbe() else { return }
        let id = live.id
        let probedKey: String?
        do {
            probedKey = try resolveProbeKey(for: live)
        } catch {
            fetchFeedback = .failure(error.localizedDescription)
            return
        }

        fetchGeneration += 1
        let gen = fetchGeneration
        let probedBaseURL = live.baseUrl
        let probedExact = live.useExactRequestURL
        let probedKeyNormalized = probedKey ?? ""
        let originalModelIds = live.models.map(\.id)
        isFetchingModels = true
        defer {
            if fetchGeneration == gen {
                isFetchingModels = false
            }
        }

        do {
            let fetched = try await probeService.fetchModels(
                baseUrl: probedBaseURL,
                useExactRequestURL: probedExact,
                apiKey: probedKey
            )
            guard currentProbeKeySignature(forProviderId: id) == probedKeyNormalized,
                  settingsStore.mergeFetchedModels(
                      forProviderId: id,
                      modelIds: fetched,
                      expectedBaseUrl: probedBaseURL,
                      expectedUseExactRequestURL: probedExact,
                      expectedModelIds: originalModelIds
                  ) != nil
            else { return }
            syncCoordinatorProviders()
            ensureDefaultActiveModelIfUnset(forProviderId: id)
            if fetchGeneration == gen, selectedProviderId == id {
                fetchFeedback = .success(String(
                    localized: "settings.ai.fetchModelsSuccess",
                    defaultValue: "Đã tải \(fetched.count) mô hình từ máy chủ."
                ))
            }
        } catch {
            if fetchGeneration == gen,
               probeMatchesSelectedProvider(
                   id: id,
                   baseUrl: probedBaseURL,
                   useExact: probedExact,
                   normalizedKey: probedKeyNormalized
               )
            { // swiftlint:disable:this opening_brace
                fetchFeedback = .failure(error.localizedDescription)
            }
        }
    }

    private func probeMatchesSelectedProvider(
        id: String,
        baseUrl: String,
        useExact: Bool,
        normalizedKey: String
    ) -> Bool {
        selectedProviderId == id
            && selectedProvider?.baseUrl == baseUrl
            && selectedProvider?.useExactRequestURL == useExact
            && currentProbeKeySignature(forProviderId: id) == normalizedKey
    }

    func testConnectionForSelectedProvider() async {
        guard !isTestingConnection else { return }
        testFeedback = nil
        guard let live = prepareSelectedProviderForProbe(), let firstModel = live.models.first else { return }
        let id = live.id
        let probedKey: String?
        do {
            probedKey = try resolveProbeKey(for: live)
        } catch {
            testFeedback = .failure(error.localizedDescription)
            return
        }

        testGeneration += 1
        let gen = testGeneration
        let probedBaseURL = live.baseUrl
        let probedExact = live.useExactRequestURL
        let probedKeyNormalized = probedKey ?? ""
        let modelId = selectedTestModelId ?? firstModel.id
        isTestingConnection = true
        defer {
            if testGeneration == gen {
                isTestingConnection = false
            }
        }

        do {
            let result = try await probeService.testConnection(
                baseUrl: probedBaseURL,
                useExactRequestURL: probedExact,
                apiKey: probedKey,
                modelId: modelId
            )
            if testGeneration == gen,
               probeMatchesSelectedProvider(
                   id: id,
                   baseUrl: probedBaseURL,
                   useExact: probedExact,
                   normalizedKey: probedKeyNormalized
               )
            { // swiftlint:disable:this opening_brace
                testFeedback = .success(String(
                    localized: "settings.ai.testConnectionSuccess",
                    defaultValue: "Kết nối thành công (\(result.modelId) • \(result.latencyMs) ms)."
                ))
            }
        } catch {
            if testGeneration == gen,
               probeMatchesSelectedProvider(
                   id: id,
                   baseUrl: probedBaseURL,
                   useExact: probedExact,
                   normalizedKey: probedKeyNormalized
               )
            { // swiftlint:disable:this opening_brace
                testFeedback = .failure(error.localizedDescription)
            }
        }
    }

    func clearStoredKeyForOriginChange(
        providerId id: String,
        effectiveRequiresKey: Bool,
        patch: inout AIProviderFieldPatch,
        baseline: inout ProviderDraftBaseline
    ) throws -> Bool {
        let hadKey = builtInKeyStatus[id] == true || hasStoredKey(forProviderId: id)
        // Always perform an idempotent, throwing delete on origin change rather than inferring absence from read.
        try keyStore.deleteKey(forProvider: id)
        builtInKeyStatus[id] = false
        if draftAPIKey == baseline.apiKey {
            draftAPIKey = ""
        }
        baseline.apiKey = ""
        let authStyle: AIAuthHeaderStyle = effectiveRequiresKey ? .bearer : .none
        patch.authHeaderStyle = authStyle
        return hadKey
    }

    func syncCleanDraftFields(from live: AIProviderConfig, baseline: inout ProviderDraftBaseline) {
        if draftName == baseline.name {
            draftName = live.name
            baseline.name = live.name
        }
        if draftBaseURL == baseline.baseUrl {
            draftBaseURL = live.baseUrl
            baseline.baseUrl = live.baseUrl
        }
        if draftUseExactRequestURL == baseline.useExactRequestURL {
            draftUseExactRequestURL = live.useExactRequestURL
            baseline.useExactRequestURL = live.useExactRequestURL
        }
        if draftRequiresAPIKey == baseline.requiresAPIKey {
            draftRequiresAPIKey = live.requiresAPIKey
            baseline.requiresAPIKey = live.requiresAPIKey
        }
        let liveKey = (!live.requiresAPIKey && live.authHeaderStyle == .none)
            ? ""
            : ((try? keyStore.readKey(forProvider: live.id)) ?? "")
        if liveKey != lastObservedProbeKey {
            clearProbeFeedback()
            lastObservedProbeKey = liveKey
        }
        if draftAPIKey == baseline.apiKey {
            draftAPIKey = liveKey
            baseline.apiKey = liveKey
            baseline.keyEndpointBaseUrl = live.baseUrl
            baseline.keyEndpointUseExactRequestURL = live.useExactRequestURL
        }
    }

    func applyCommittedBaseline(
        _ updated: AIProviderConfig,
        patch: AIProviderFieldPatch,
        baseline: inout ProviderDraftBaseline
    ) {
        if patch.name != nil {
            draftName = updated.name
            baseline.name = updated.name
        }
        if patch.baseUrl != nil {
            draftBaseURL = updated.baseUrl
            baseline.baseUrl = updated.baseUrl
            baseline.keyEndpointBaseUrl = updated.baseUrl
        }
        if patch.useExactRequestURL != nil {
            draftUseExactRequestURL = updated.useExactRequestURL
            baseline.useExactRequestURL = updated.useExactRequestURL
            baseline.keyEndpointUseExactRequestURL = updated.useExactRequestURL
        }
        if patch.requiresAPIKey != nil {
            draftRequiresAPIKey = updated.requiresAPIKey
            baseline.requiresAPIKey = updated.requiresAPIKey
        }
    }

    func clearTransientState() {
        showAPIKey = false
        draftManualModelId = ""
        selectedTestModelId = nil
        clearProbeFeedback()
        errorMessage = nil
        statusMessage = nil
    }

    func clearProbeFeedback() {
        fetchFeedback = nil
        testFeedback = nil
    }

    func nextUniqueName(base: String, excludingId: String? = nil) -> String {
        let existing = Set(settingsStore.allProviders().filter { $0.id != excludingId }
            .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        guard existing.contains(base.lowercased()) else { return base }
        var index = 2
        while existing.contains("\(base) \(index)".lowercased()) {
            index += 1
        }
        return "\(base) \(index)"
    }

    func hasStoredKey(forProviderId providerId: String) -> Bool {
        !((try? keyStore.readKey(forProvider: providerId)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    func loadDrafts(forProviderId id: String) {
        guard let provider = settingsStore.provider(withId: id) else {
            draftBaseline = nil
            clearDrafts()
            return
        }
        let storedKey = (!provider.requiresAPIKey && provider.authHeaderStyle == .none)
            ? ""
            : ((try? keyStore.readKey(forProvider: id)) ?? "")
        draftName = provider.name
        draftBaseURL = provider.baseUrl
        draftUseExactRequestURL = provider.useExactRequestURL
        draftRequiresAPIKey = provider.requiresAPIKey
        draftAPIKey = storedKey
        lastObservedProbeKey = storedKey
        draftBaseline = ProviderDraftBaseline(
            providerId: id,
            name: provider.name,
            baseUrl: provider.baseUrl,
            useExactRequestURL: provider.useExactRequestURL,
            requiresAPIKey: provider.requiresAPIKey,
            apiKey: storedKey,
            keyEndpointBaseUrl: provider.baseUrl,
            keyEndpointUseExactRequestURL: provider.useExactRequestURL
        )
        if let testId = selectedTestModelId, !provider.models.contains(where: { $0.id == testId }) {
            selectedTestModelId = nil
        }
    }

    func clearDrafts() {
        draftName = ""
        draftAPIKey = ""
        draftBaseURL = ""
        draftManualModelId = ""
        draftUseExactRequestURL = false
        draftRequiresAPIKey = true
        selectedTestModelId = nil
    }

    func syncCoordinatorProviders() {
        let snapshot = settingsStore.allProviders()
        Task { await coordinator.syncProvidersIfIdle(snapshot) }
    }

    func ensureDefaultActiveModelIfUnset(forProviderId providerId: String) {
        guard settingsStore.aiActiveModel == nil,
              let firstModel = settingsStore.provider(withId: providerId)?.models.first
        else { return }
        if activeProviderId == nil || activeProviderId == providerId || activeProviderModels.isEmpty {
            selectActiveModel(providerId: providerId, modelId: firstModel.id)
        }
    }
}
