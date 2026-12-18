import Foundation

extension AISettingsViewModel {
    func saveAPIKey(_ rawKey: String, forProviderId providerId: String) {
        errorMessage = nil
        guard settingsStore.provider(withId: providerId) != nil else { return }
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = String(localized: "settings.ai.emptyKey", defaultValue: "Vui lòng nhập API key hợp lệ.")
            return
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
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearAPIKey(forProviderId providerId: String) {
        errorMessage = nil
        guard let live = settingsStore.provider(withId: providerId) else { return }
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
        } catch {
            errorMessage = error.localizedDescription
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

    func updatePrompt(_ text: String, for preset: StudyPromptPresetID) {
        promptTexts[preset] = text
        settingsStore.setPromptText(text, for: preset)
        settingsStore.notifySettingsDidChange()
    }

    func resetPrompt(for preset: StudyPromptPresetID) {
        settingsStore.resetPrompt(for: preset)
        promptTexts[preset] = settingsStore.promptText(for: preset)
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

    func fetchModelsForSelectedProvider() async {
        guard !isFetchingModels, let live = prepareSelectedProviderForProbe() else { return }
        let id = live.id

        fetchGeneration += 1
        let gen = fetchGeneration
        let probedBaseURL = live.baseUrl
        let probedExact = live.useExactRequestURL
        let probedKey = try? keyStore.readKey(forProvider: id)
        let probedKeyNormalized = (probedKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        isFetchingModels = true
        probeErrorMessage = nil
        probeStatusMessage = nil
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
            guard currentNormalizedKey(forProviderId: id) == probedKeyNormalized,
                  settingsStore.mergeFetchedModels(
                      forProviderId: id,
                      modelIds: fetched,
                      expectedBaseUrl: probedBaseURL,
                      expectedUseExactRequestURL: probedExact
                  ) != nil
            else { return }
            syncCoordinatorProviders()
            ensureDefaultActiveModelIfUnset(forProviderId: id)
            if fetchGeneration == gen, selectedProviderId == id {
                probeStatusMessage = String(
                    localized: "settings.ai.fetchModelsSuccess",
                    defaultValue: "Đã tải \(fetched.count) mô hình từ máy chủ."
                )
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
                probeErrorMessage = error.localizedDescription
            }
        }
    }

    private func currentNormalizedKey(forProviderId id: String) -> String {
        ((try? keyStore.readKey(forProvider: id)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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
            && currentNormalizedKey(forProviderId: id) == normalizedKey
    }

    func testConnectionForSelectedProvider() async {
        guard let id = selectedProviderId, !isTestingConnection else { return }
        guard commitSelectedProviderEdits() else { return }
        guard commitDraftAPIKey(forProviderId: id) else { return }
        guard let live = settingsStore.provider(withId: id) else { return }
        do {
            _ = try AIProviderURLResolver.resolve(
                baseUrl: live.baseUrl,
                useExactRequestURL: live.useExactRequestURL
            )
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        testGeneration += 1
        let gen = testGeneration
        let probedBaseURL = live.baseUrl
        let probedExact = live.useExactRequestURL
        let probedKey = try? keyStore.readKey(forProvider: id)
        let probedKeyNormalized = (probedKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let modelId = selectedTestModelId ?? (probedExact ? live.models.first?.id : nil)
        isTestingConnection = true
        probeErrorMessage = nil
        probeStatusMessage = nil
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
            let currentKeyNormalized = ((try? keyStore.readKey(forProvider: id)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if testGeneration == gen,
               selectedProviderId == id,
               selectedProvider?.baseUrl == probedBaseURL,
               selectedProvider?.useExactRequestURL == probedExact,
               currentKeyNormalized == probedKeyNormalized
            { // swiftlint:disable:this opening_brace
                probeStatusMessage = String(
                    localized: "settings.ai.testConnectionSuccess",
                    defaultValue: "Kết nối thành công (\(result.modelId) • \(result.latencyMs) ms)."
                )
            }
        } catch {
            let currentKeyNormalized = ((try? keyStore.readKey(forProvider: id)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if testGeneration == gen,
               selectedProviderId == id,
               selectedProvider?.baseUrl == probedBaseURL,
               selectedProvider?.useExactRequestURL == probedExact,
               currentKeyNormalized == probedKeyNormalized
            { // swiftlint:disable:this opening_brace
                probeErrorMessage = error.localizedDescription
            }
        }
    }

    func clearStoredKeyForOriginChange(
        providerId id: String,
        effectiveRequiresKey: Bool,
        patch: inout AIProviderFieldPatch,
        baseline: inout ProviderDraftBaseline
    ) throws -> Bool {
        let hadKey = hasStoredKey(forProviderId: id)
        if hadKey {
            // Fail closed: if the old credential cannot be removed, the origin change MUST NOT commit.
            try keyStore.deleteKey(forProvider: id)
            builtInKeyStatus[id] = false
        }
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
        let liveKey = (try? keyStore.readKey(forProvider: live.id)) ?? ""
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
        probeStatusMessage = nil
        probeErrorMessage = nil
        errorMessage = nil
        statusMessage = nil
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
        let storedKey = (try? keyStore.readKey(forProvider: id)) ?? ""
        draftName = provider.name
        draftBaseURL = provider.baseUrl
        draftUseExactRequestURL = provider.useExactRequestURL
        draftRequiresAPIKey = provider.requiresAPIKey
        draftAPIKey = storedKey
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
