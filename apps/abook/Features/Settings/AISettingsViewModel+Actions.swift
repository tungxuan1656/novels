import Foundation

extension AISettingsViewModel {
    @discardableResult
    func addProvider(from preset: AIProviderPreset = AIProviderPreset.all[0]) -> AIProviderConfig {
        errorMessage = nil
        statusMessage = nil
        probeStatusMessage = nil
        probeErrorMessage = nil

        let providerId = "provider-\(UUID().uuidString.prefix(8).lowercased())"
        let created = AIProviderConfig(
            id: providerId,
            name: preset.name,
            baseUrl: preset.baseUrl,
            protocolType: .openAICompletions,
            models: preset.defaultModels,
            isBuiltIn: false,
            requiresAPIKey: preset.requiresAPIKey,
            authHeaderStyle: preset.requiresAPIKey ? .bearer : .none,
            useExactRequestURL: false
        )
        providers.append(created)
        builtInKeyStatus[providerId] = false
        persistProviders()
        selectProvider(id: providerId)
        return created
    }

    func applyPreset(_ preset: AIProviderPreset) {
        guard let provider = selectedProvider,
              let index = providers.firstIndex(where: { $0.id == provider.id })
        else {
            _ = addProvider(from: preset)
            return
        }
        errorMessage = nil
        probeErrorMessage = nil
        probeStatusMessage = nil

        var updated = providers[index]
        updated.name = preset.name
        updated.baseUrl = preset.baseUrl
        updated.useExactRequestURL = false
        updated.requiresAPIKey = preset.requiresAPIKey
        updated.authHeaderStyle = (preset.requiresAPIKey || hasStoredKey(forProviderId: updated.id)) ? .bearer : .none
        if !preset.defaultModels.isEmpty {
            updated.models = preset.defaultModels
        }
        providers[index] = updated
        persistProviders()
        loadDrafts(forProviderId: updated.id)
        reconcileActiveModel(for: updated)
    }

    func commitSelectedProviderEdits(silently: Bool = false) {
        guard let provider = selectedProvider,
              let index = providers.firstIndex(where: { $0.id == provider.id })
        else { return }

        if !silently {
            errorMessage = nil
        }
        let trimmedName = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            _ = try AIProviderURLResolver.resolve(
                baseUrl: trimmedURL,
                useExactRequestURL: draftUseExactRequestURL
            )
        } catch {
            if !silently {
                errorMessage = error.localizedDescription
            }
            return
        }

        var updated = providers[index]
        if !trimmedName.isEmpty {
            updated.name = trimmedName
        }
        updated.baseUrl = trimmedURL
        updated.useExactRequestURL = draftUseExactRequestURL
        updated.requiresAPIKey = draftRequiresAPIKey
        updated.authHeaderStyle = (draftRequiresAPIKey || hasStoredKey(forProviderId: updated.id)) ? .bearer : .none
        guard updated != providers[index] else { return }
        providers[index] = updated
        persistProviders()
    }

    func commitDraftAPIKey() {
        guard let provider = selectedProvider else { return }
        let trimmed = draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            clearAPIKey(forProviderId: provider.id)
        } else {
            saveAPIKey(trimmed, forProviderId: provider.id)
        }
    }

    func saveAPIKey(_ rawKey: String, forProviderId providerId: String) {
        errorMessage = nil
        statusMessage = nil
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = String(
                localized: "settings.ai.emptyKey",
                defaultValue: "Vui lòng nhập API key hợp lệ."
            )
            return
        }
        do {
            try keyStore.saveKey(trimmed, forProvider: providerId)
            builtInKeyStatus[providerId] = true
            if let index = providers.firstIndex(where: { $0.id == providerId }) {
                providers[index].authHeaderStyle = .bearer
                persistProviders()
            }
            if selectedProviderId == providerId {
                draftAPIKey = trimmed
            }
            statusMessage = String(
                localized: "settings.ai.keySaved",
                defaultValue: "Đã lưu API key vào Keychain."
            )
            ensureDefaultActiveModelIfUnset(forProviderId: providerId)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearAPIKey(forProviderId providerId: String) {
        errorMessage = nil
        statusMessage = nil
        do {
            try keyStore.deleteKey(forProvider: providerId)
            builtInKeyStatus[providerId] = false
            if let index = providers.firstIndex(where: { $0.id == providerId }) {
                providers[index].authHeaderStyle = providers[index].requiresAPIKey ? .bearer : .none
                persistProviders()
            }
            if selectedProviderId == providerId {
                draftAPIKey = ""
            }
            statusMessage = String(
                localized: "settings.ai.keyCleared",
                defaultValue: "Đã xóa API key khỏi Keychain."
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func addManualModelToSelectedProvider() -> Bool {
        guard let provider = selectedProvider,
              let index = providers.firstIndex(where: { $0.id == provider.id })
        else { return false }
        let trimmed = draftManualModelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        var updated = providers[index]
        if !updated.models.contains(where: { $0.id == trimmed }) {
            updated.models.append(AIModelConfig(id: trimmed, name: trimmed))
            providers[index] = updated
            persistProviders()
            ensureDefaultActiveModelIfUnset(forProviderId: updated.id)
        }
        draftManualModelId = ""
        return true
    }

    func removeModel(modelId: String, fromProviderId providerId: String) {
        guard let index = providers.firstIndex(where: { $0.id == providerId }) else { return }
        var updated = providers[index]
        updated.models.removeAll { $0.id == modelId }
        providers[index] = updated
        if selectedTestModelId == modelId {
            selectedTestModelId = nil
        }
        reconcileActiveModel(for: updated)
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
        persistProviders()
        if selectedProviderId == id {
            if let next = providers.first?.id {
                selectProvider(id: next)
            } else {
                selectedProviderId = nil
                clearDrafts()
            }
        }
    }

    func deleteCustomProvider(id: String) {
        deleteProvider(id: id)
    }

    @discardableResult
    func saveCustomProvider(
        existingId: String? = nil,
        name: String,
        baseUrl: String,
        modelIdsCSV: String,
        requiresAPIKey: Bool,
        apiKey: String
    ) -> Bool {
        errorMessage = nil
        statusMessage = nil

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = String(localized: "settings.ai.invalidName", defaultValue: "Vui lòng nhập tên máy chủ.")
            return false
        }
        let trimmedURL = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try AIProviderURLResolver.resolve(baseUrl: trimmedURL, useExactRequestURL: false)
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        var seenModelIDs = Set<String>()
        let modelIDs = modelIdsCSV
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seenModelIDs.insert($0).inserted }
        guard !modelIDs.isEmpty else {
            errorMessage = String(
                localized: "settings.ai.invalidModels",
                defaultValue: "Vui lòng nhập ít nhất một mã mô hình (phân cách bởi dấu phẩy)."
            )
            return false
        }

        let providerId = existingId ?? "custom-\(UUID().uuidString.prefix(8).lowercased())"
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            do {
                try keyStore.saveKey(trimmedKey, forProvider: providerId)
                builtInKeyStatus[providerId] = true
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }

        let config = AIProviderConfig(
            id: providerId,
            name: trimmedName,
            baseUrl: trimmedURL,
            protocolType: .openAICompletions,
            models: modelIDs.map { AIModelConfig(id: $0, name: $0) },
            isBuiltIn: false,
            requiresAPIKey: requiresAPIKey,
            authHeaderStyle: (requiresAPIKey || hasStoredKey(forProviderId: providerId)) ? .bearer : .none,
            useExactRequestURL: false
        )
        if let idx = providers.firstIndex(where: { $0.id == providerId }) {
            providers[idx] = config
        } else {
            providers.append(config)
        }
        persistProviders()
        ensureDefaultActiveModelIfUnset(forProviderId: providerId)
        return true
    }

    func fetchModelsForSelectedProvider() async {
        guard let provider = selectedProvider, !isFetchingModels else { return }
        let targetId = provider.id
        persistDraftAPIKeyIfChanged(forProviderId: targetId)
        commitSelectedProviderEdits()
        guard errorMessage == nil else { return }

        isFetchingModels = true
        probeErrorMessage = nil
        probeStatusMessage = nil
        defer { isFetchingModels = false }

        let baseURL = draftBaseURL
        let exactMode = draftUseExactRequestURL
        let apiKey = effectiveAPIKeyForProbe(providerId: targetId)

        do {
            let fetchedIDs = try await probeService.fetchModels(
                baseUrl: baseURL,
                useExactRequestURL: exactMode,
                apiKey: apiKey
            )
            guard let index = providers.firstIndex(where: { $0.id == targetId }) else { return }
            var updated = providers[index]
            var merged = updated.models
            for modelID in fetchedIDs where !merged.contains(where: { $0.id == modelID }) {
                merged.append(AIModelConfig(id: modelID, name: modelID))
            }
            updated.models = merged
            providers[index] = updated
            persistProviders()
            ensureDefaultActiveModelIfUnset(forProviderId: targetId)
            if selectedProviderId == targetId {
                probeStatusMessage = String(
                    localized: "settings.ai.fetchModelsSuccess",
                    defaultValue: "Đã tải \(fetchedIDs.count) mô hình từ máy chủ."
                )
            }
        } catch {
            if selectedProviderId == targetId {
                probeErrorMessage = error.localizedDescription
            }
        }
    }

    func testConnectionForSelectedProvider() async {
        guard let provider = selectedProvider, !isTestingConnection else { return }
        let targetId = provider.id
        persistDraftAPIKeyIfChanged(forProviderId: targetId)
        commitSelectedProviderEdits()
        guard errorMessage == nil else { return }

        isTestingConnection = true
        probeErrorMessage = nil
        probeStatusMessage = nil
        defer { isTestingConnection = false }

        let baseURL = draftBaseURL
        let exactMode = draftUseExactRequestURL
        let apiKey = effectiveAPIKeyForProbe(providerId: targetId)
        let explicitModel = selectedTestModelId
            ?? (exactMode ? providers.first(where: { $0.id == targetId })?.models.first?.id : nil)

        do {
            let result = try await probeService.testConnection(
                baseUrl: baseURL,
                useExactRequestURL: exactMode,
                apiKey: apiKey,
                modelId: explicitModel
            )
            if selectedProviderId == targetId {
                probeStatusMessage = String(
                    localized: "settings.ai.testConnectionSuccess",
                    defaultValue: "Kết nối thành công (\(result.modelId) • \(result.latencyMs) ms)."
                )
            }
        } catch {
            if selectedProviderId == targetId {
                probeErrorMessage = error.localizedDescription
            }
        }
    }

    private func effectiveAPIKeyForProbe(providerId: String) -> String? {
        let draftTrimmed = draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draftTrimmed.isEmpty {
            return draftTrimmed
        }
        return try? keyStore.readKey(forProvider: providerId)
    }

    private func reconcileActiveModel(for updated: AIProviderConfig) {
        if let active = activeModel,
           active.providerId == updated.id,
           !updated.models.contains(where: { $0.id == active.modelId })
        { // swiftlint:disable:this opening_brace
            if let first = updated.models.first {
                selectActiveModel(providerId: updated.id, modelId: first.id)
            } else {
                clearActiveModel()
            }
        }
    }
}
