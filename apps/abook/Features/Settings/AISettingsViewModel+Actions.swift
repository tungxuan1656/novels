import Foundation

extension AISettingsViewModel {
    @discardableResult
    func addProvider(from preset: AIProviderPreset = AIProviderPreset.all[0]) -> AIProviderConfig {
        if selectedProviderId != nil {
            _ = flushPendingDraftsForCurrentProvider()
        }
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
        selectedProviderId = providerId
        showAPIKey = false
        draftManualModelId = ""
        selectedTestModelId = nil
        loadDrafts(forProviderId: providerId)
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
        statusMessage = nil
        probeErrorMessage = nil
        probeStatusMessage = nil

        let previous = providers[index]
        guard clearCredentialIfOriginChanged(
            providerId: previous.id,
            oldURL: previous.baseUrl,
            newURL: preset.baseUrl
        ) else {
            return
        }

        var updated = previous
        updated.name = preset.name
        updated.baseUrl = preset.baseUrl
        updated.useExactRequestURL = false
        updated.requiresAPIKey = preset.requiresAPIKey
        updated.authHeaderStyle = (preset.requiresAPIKey || hasStoredKey(forProviderId: updated.id)) ? .bearer : .none
        if !preset.defaultModels.isEmpty {
            updated.models = preset.defaultModels
        }
        providers[index] = updated
        bumpEditGeneration(forProviderId: updated.id)
        persistProviders()
        loadDrafts(forProviderId: updated.id)
        reconcileActiveModel(for: updated)
    }

    @discardableResult
    func commitSelectedProviderEdits(silently: Bool = false) -> Bool {
        guard let provider = selectedProvider,
              let index = providers.firstIndex(where: { $0.id == provider.id })
        else { return true }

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
            return false
        }

        let previous = providers[index]
        guard clearCredentialIfOriginChanged(
            providerId: previous.id,
            oldURL: previous.baseUrl,
            newURL: trimmedURL,
            preserveDistinctDraftKey: true
        ) else {
            return false
        }

        var updated = previous
        if !trimmedName.isEmpty {
            updated.name = trimmedName
        }
        updated.baseUrl = trimmedURL
        updated.useExactRequestURL = draftUseExactRequestURL
        updated.requiresAPIKey = draftRequiresAPIKey
        updated.authHeaderStyle = (draftRequiresAPIKey || hasStoredKey(forProviderId: updated.id)) ? .bearer : .none
        guard updated != previous else { return true }
        providers[index] = updated
        bumpEditGeneration(forProviderId: updated.id)
        persistProviders()
        return true
    }

    @discardableResult
    func commitDraftAPIKey() -> Bool {
        guard let provider = selectedProvider else { return true }
        return persistDraftAPIKeyIfChanged(forProviderId: provider.id)
    }

    @discardableResult
    func saveAPIKey(_ rawKey: String, forProviderId providerId: String) -> Bool {
        errorMessage = nil
        statusMessage = nil
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = String(
                localized: "settings.ai.emptyKey",
                defaultValue: "Vui lòng nhập API key hợp lệ."
            )
            return false
        }
        do {
            try keyStore.saveKey(trimmed, forProvider: providerId)
            builtInKeyStatus[providerId] = true
            if let index = providers.firstIndex(where: { $0.id == providerId }) {
                providers[index].authHeaderStyle = .bearer
                bumpEditGeneration(forProviderId: providerId)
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
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func clearAPIKey(forProviderId providerId: String) -> Bool {
        errorMessage = nil
        statusMessage = nil
        do {
            try keyStore.deleteKey(forProvider: providerId)
            builtInKeyStatus[providerId] = false
            if let index = providers.firstIndex(where: { $0.id == providerId }) {
                providers[index].authHeaderStyle = providers[index].requiresAPIKey ? .bearer : .none
                bumpEditGeneration(forProviderId: providerId)
                persistProviders()
            }
            if selectedProviderId == providerId {
                draftAPIKey = ""
            }
            statusMessage = String(
                localized: "settings.ai.keyCleared",
                defaultValue: "Đã xóa API key khỏi Keychain."
            )
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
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
            let inferredReasoning = AIModelConfig.infersReasoningSupport(modelId: trimmed)
            updated.models.append(AIModelConfig(id: trimmed, name: trimmed, reasoning: inferredReasoning))
            providers[index] = updated
            bumpEditGeneration(forProviderId: updated.id)
            persistProviders()
            ensureDefaultActiveModelIfUnset(forProviderId: updated.id)
        }
        draftManualModelId = ""
        return true
    }

    func toggleModelReasoning(modelId: String, forProviderId providerId: String) {
        guard let providerIndex = providers.firstIndex(where: { $0.id == providerId }),
              let modelIndex = providers[providerIndex].models.firstIndex(where: { $0.id == modelId })
        else { return }
        providers[providerIndex].models[modelIndex].reasoning.toggle()
        bumpEditGeneration(forProviderId: providerId)
        persistProviders()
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
        bumpEditGeneration(forProviderId: providerId)
        persistProviders()
    }

    func deleteProvider(id: String) {
        bumpEditGeneration(forProviderId: id)
        providers.removeAll { $0.id == id }
        try? keyStore.deleteKey(forProvider: id)
        builtInKeyStatus.removeValue(forKey: id)
        if settingsStore.aiActiveModel?.providerId == id {
            settingsStore.aiActiveModel = nil
            activeModel = nil
        }
        persistProviders()
        if selectedProviderId == id {
            selectedProviderId = nil
            if let next = providers.first?.id {
                selectedProviderId = next
                loadDrafts(forProviderId: next)
            } else {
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
        guard let modelIDs = parseValidatedModelIDs(fromCSV: modelIdsCSV) else { return false }

        let providerId = existingId ?? "custom-\(UUID().uuidString.prefix(8).lowercased())"
        if let existing = providers.first(where: { $0.id == providerId }),
           !clearCredentialIfOriginChanged(providerId: providerId, oldURL: existing.baseUrl, newURL: trimmedURL)
        { // swiftlint:disable:this opening_brace
            return false
        }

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
            models: modelIDs.map {
                AIModelConfig(id: $0, name: $0, reasoning: AIModelConfig.infersReasoningSupport(modelId: $0))
            },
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
        bumpEditGeneration(forProviderId: providerId)
        persistProviders()
        ensureDefaultActiveModelIfUnset(forProviderId: providerId)
        return true
    }

    private func parseValidatedModelIDs(fromCSV csv: String) -> [String]? {
        var seen = Set<String>()
        let ids = csv
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !ids.isEmpty else {
            errorMessage = String(
                localized: "settings.ai.invalidModels",
                defaultValue: "Vui lòng nhập ít nhất một mã mô hình (phân cách bởi dấu phẩy)."
            )
            return nil
        }
        return ids
    }

    func fetchModelsForSelectedProvider() async {
        guard let provider = selectedProvider, !isFetchingModels else { return }
        let targetId = provider.id
        // Commit endpoint/origin first (clears old key if origin changed), then persist draft key.
        guard commitSelectedProviderEdits(), persistDraftAPIKeyIfChanged(forProviderId: targetId) else { return }
        guard let snapshot = providers.first(where: { $0.id == targetId }) else { return }

        isFetchingModels = true
        probeErrorMessage = nil
        probeStatusMessage = nil
        defer { isFetchingModels = false }

        let startGen = editGeneration(forProviderId: targetId)
        let apiKey = (try? keyStore.readKey(forProvider: targetId))?.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            let fetchedIDs = try await probeService.fetchModels(
                baseUrl: snapshot.baseUrl,
                useExactRequestURL: snapshot.useExactRequestURL,
                apiKey: apiKey
            )
            // Fence stale completions: discard if provider was edited, rotated, or deleted while in flight.
            guard editGeneration(forProviderId: targetId) == startGen,
                  let index = providers.firstIndex(where: { $0.id == targetId }),
                  providers[index].baseUrl == snapshot.baseUrl,
                  providers[index].useExactRequestURL == snapshot.useExactRequestURL
            else { return }
            if let apiKey, !apiKey.isEmpty, fetchedIDs.contains(where: { $0.contains(apiKey) }) {
                if selectedProviderId == targetId {
                    probeErrorMessage = AIProviderProbeError.secretReflectedInResponse.localizedDescription
                }
                return
            }

            var updated = providers[index]
            var merged = updated.models
            for modelID in fetchedIDs where !merged.contains(where: { $0.id == modelID }) {
                let reasoning = AIModelConfig.infersReasoningSupport(modelId: modelID)
                merged.append(AIModelConfig(id: modelID, name: modelID, reasoning: reasoning))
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
            if editGeneration(forProviderId: targetId) == startGen, selectedProviderId == targetId {
                probeErrorMessage = error.localizedDescription
            }
        }
    }

    func testConnectionForSelectedProvider() async {
        guard let provider = selectedProvider, !isTestingConnection else { return }
        let targetId = provider.id
        guard commitSelectedProviderEdits(), persistDraftAPIKeyIfChanged(forProviderId: targetId) else { return }
        guard let snapshot = providers.first(where: { $0.id == targetId }) else { return }

        isTestingConnection = true
        probeErrorMessage = nil
        probeStatusMessage = nil
        defer { isTestingConnection = false }

        let startGen = editGeneration(forProviderId: targetId)
        let capturedSelectedTestModel = selectedTestModelId
        let apiKey = (try? keyStore.readKey(forProvider: targetId))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitModel = capturedSelectedTestModel ?? (snapshot.useExactRequestURL ? snapshot.models.first?.id : nil)

        do {
            let result = try await probeService.testConnection(
                baseUrl: snapshot.baseUrl,
                useExactRequestURL: snapshot.useExactRequestURL,
                apiKey: apiKey,
                modelId: explicitModel
            )
            guard editGeneration(forProviderId: targetId) == startGen,
                  selectedProviderId == targetId,
                  selectedTestModelId == capturedSelectedTestModel,
                  draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines) == snapshot.baseUrl,
                  draftUseExactRequestURL == snapshot.useExactRequestURL
            else { return }
            probeStatusMessage = String(
                localized: "settings.ai.testConnectionSuccess",
                defaultValue: "Kết nối thành công (\(result.modelId) • \(result.latencyMs) ms)."
            )
        } catch {
            guard editGeneration(forProviderId: targetId) == startGen,
                  selectedProviderId == targetId,
                  selectedTestModelId == capturedSelectedTestModel
            else { return }
            probeErrorMessage = error.localizedDescription
        }
    }

    /// Never carries a saved credential across distinct server origins (`scheme://host:port`).
    /// If deleting the old credential fails, aborts the origin change so the key can never leak.
    private func clearCredentialIfOriginChanged(
        providerId: String,
        oldURL: String,
        newURL: String,
        preserveDistinctDraftKey: Bool = false
    ) -> Bool {
        let oldOrigin = AIProviderURLResolver.authorityKey(for: oldURL)
        let newOrigin = AIProviderURLResolver.authorityKey(for: newURL)
        guard oldOrigin != newOrigin else { return true }
        let storedKey: String
        do {
            storedKey = try (keyStore.readKey(forProvider: providerId) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        let storedExists = !storedKey.isEmpty
        let trimmedDraft = draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDistinctNewDraft = preserveDistinctDraftKey && !trimmedDraft.isEmpty && trimmedDraft != storedKey
        guard storedExists || (!trimmedDraft.isEmpty && !hasDistinctNewDraft) else { return true }

        if storedExists {
            do {
                try keyStore.deleteKey(forProvider: providerId)
                builtInKeyStatus[providerId] = false
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
        if selectedProviderId == providerId, !hasDistinctNewDraft {
            draftAPIKey = ""
        }
        if !hasDistinctNewDraft {
            statusMessage = String(
                localized: "settings.ai.keyClearedOriginChanged",
                defaultValue: "Đã xóa API key cũ vì thay đổi địa chỉ máy chủ. Vui lòng nhập khóa mới nếu cần."
            )
        }
        return true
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
