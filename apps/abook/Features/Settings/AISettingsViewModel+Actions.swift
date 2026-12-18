import Foundation

extension AISettingsViewModel {
    @discardableResult
    func addProvider(from preset: AIProviderPreset = AIProviderPreset.all[0]) -> AIProviderConfig? {
        if selectedProviderId != nil {
            guard flushPendingDraftsForCurrentProvider() else { return nil }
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
        settingsStore.upsertProvider(created)
        syncFromLiveStore()
        syncProvidersInBackground()
        selectedProviderId = providerId
        showAPIKey = false
        draftManualModelId = ""
        selectedTestModelId = nil
        loadDrafts(forProviderId: providerId)
        return created
    }

    func applyPreset(_ preset: AIProviderPreset) {
        guard let targetId = selectedProvider?.id else {
            _ = addProvider(from: preset)
            return
        }
        guard let live = settingsStore.provider(withId: targetId) else {
            errorMessage = staleProviderConflictMessage()
            reload()
            return
        }
        if let expected = loadedAuthorityForSelectedProvider,
           AIProviderURLResolver.authorityKey(for: live.baseUrl) != expected
        { // swiftlint:disable:this opening_brace
            errorMessage = staleProviderConflictMessage()
            reload()
            return
        }

        errorMessage = nil
        statusMessage = nil
        probeErrorMessage = nil
        probeStatusMessage = nil

        guard clearCredentialIfOriginChanged(
            liveProvider: live,
            newURL: preset.baseUrl,
            preserveDistinctDraftKey: false
        ) else {
            return
        }

        let updated = settingsStore.updateProvider(
            id: targetId,
            expectedAuthority: AIProviderURLResolver.authorityKey(for: live.baseUrl)
        ) { item in
            item.name = preset.name
            item.baseUrl = preset.baseUrl
            item.useExactRequestURL = false
            item.requiresAPIKey = preset.requiresAPIKey
            if !preset.defaultModels.isEmpty {
                item.models = preset.defaultModels
            }
            item.authHeaderStyle = (preset.requiresAPIKey || keyStore.hasKey(for: item)) ? .bearer : .none
        }
        guard let updated else {
            errorMessage = staleProviderConflictMessage()
            reload()
            return
        }
        bumpEditGeneration(forProviderId: updated.id)
        syncFromLiveStore()
        syncProvidersInBackground()
        loadDrafts(forProviderId: updated.id)
        reconcileActiveModel(for: updated)
    }

    @discardableResult
    func commitSelectedProviderEdits(silently: Bool = false) -> Bool {
        guard let targetId = selectedProvider?.id else { return true }
        guard let (live, liveAuthority) = resolveMatchingLiveProvider(id: targetId, silently: silently) else {
            return false
        }
        if !silently {
            errorMessage = nil
        }
        let trimmedName = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try AIProviderURLResolver.resolve(baseUrl: trimmedURL, useExactRequestURL: draftUseExactRequestURL)
        } catch {
            if !silently {
                errorMessage = error.localizedDescription
            }
            return false
        }
        guard clearCredentialIfOriginChanged(
            liveProvider: live,
            newURL: trimmedURL,
            preserveDistinctDraftKey: true
        ) else {
            return false
        }
        var candidate = live
        if !trimmedName.isEmpty {
            candidate.name = trimmedName
        }
        candidate.baseUrl = trimmedURL
        candidate.useExactRequestURL = draftUseExactRequestURL
        candidate.requiresAPIKey = draftRequiresAPIKey
        candidate.authHeaderStyle = (draftRequiresAPIKey || keyStore.hasKey(for: candidate)) ? .bearer : .none
        guard candidate != live else { return true }
        guard let committed = settingsStore.updateProvider(id: targetId, expectedAuthority: liveAuthority, mutate: {
            $0 = candidate
        }) else {
            if !silently {
                errorMessage = staleProviderConflictMessage()
            }
            reload()
            return false
        }
        loadedAuthorityForSelectedProvider = AIProviderURLResolver.authorityKey(for: committed.baseUrl)
        bumpEditGeneration(forProviderId: targetId)
        syncFromLiveStore()
        syncProvidersInBackground()
        return true
    }

    private func resolveMatchingLiveProvider(id: String, silently: Bool) -> (AIProviderConfig, String?)? {
        guard let live = settingsStore.provider(withId: id) else {
            if !silently {
                errorMessage = staleProviderConflictMessage()
            }
            reload()
            return nil
        }
        let liveAuthority = AIProviderURLResolver.authorityKey(for: live.baseUrl)
        if let expected = loadedAuthorityForSelectedProvider, liveAuthority != expected {
            if !silently {
                errorMessage = staleProviderConflictMessage()
            }
            reload()
            return nil
        }
        return (live, liveAuthority)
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
            errorMessage = String(localized: "settings.ai.emptyKey", defaultValue: "Vui lòng nhập API key hợp lệ.")
            return false
        }
        guard let liveProvider = settingsStore.provider(withId: providerId) else {
            errorMessage = staleProviderConflictMessage()
            reload()
            return false
        }
        let liveAuthority = AIProviderURLResolver.authorityKey(for: liveProvider.baseUrl)
        if selectedProviderId == providerId,
           let expected = loadedAuthorityForSelectedProvider,
           liveAuthority != expected
        { // swiftlint:disable:this opening_brace
            errorMessage = staleProviderConflictMessage()
            reload()
            return false
        }

        do {
            try keyStore.saveKey(trimmed, for: liveProvider)
            _ = settingsStore.updateProvider(id: providerId, expectedAuthority: liveAuthority) {
                $0.authHeaderStyle = .bearer
            }
            bumpEditGeneration(forProviderId: providerId)
            syncFromLiveStore()
            syncProvidersInBackground()
            if selectedProviderId == providerId {
                draftAPIKey = trimmed
            }
            statusMessage = String(localized: "settings.ai.keySaved", defaultValue: "Đã lưu API key vào Keychain.")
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
        guard let liveProvider = settingsStore.provider(withId: providerId) else {
            errorMessage = staleProviderConflictMessage()
            reload()
            return false
        }
        let liveAuthority = AIProviderURLResolver.authorityKey(for: liveProvider.baseUrl)
        if selectedProviderId == providerId,
           let expected = loadedAuthorityForSelectedProvider,
           liveAuthority != expected
        { // swiftlint:disable:this opening_brace
            errorMessage = staleProviderConflictMessage()
            reload()
            return false
        }
        do {
            try keyStore.deleteKey(for: liveProvider)
            _ = settingsStore.updateProvider(id: providerId, expectedAuthority: liveAuthority) {
                $0.authHeaderStyle = $0.requiresAPIKey ? .bearer : .none
            }
            bumpEditGeneration(forProviderId: providerId)
            syncFromLiveStore()
            syncProvidersInBackground()
            if selectedProviderId == providerId {
                draftAPIKey = ""
            }
            statusMessage = String(localized: "settings.ai.keyCleared", defaultValue: "Đã xóa API key khỏi Keychain.")
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func addManualModelToSelectedProvider() -> Bool {
        guard let targetId = selectedProvider?.id else { return false }
        let trimmed = draftManualModelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        guard let updated = settingsStore.updateProvider(
            id: targetId,
            expectedAuthority: loadedAuthorityForSelectedProvider,
            mutate: { item in
                if !item.models.contains(where: { $0.id == trimmed }) {
                    let inferred = AIModelConfig.infersReasoningSupport(modelId: trimmed)
                    item.models.append(AIModelConfig(id: trimmed, name: trimmed, reasoning: inferred))
                }
            }
        ) else {
            errorMessage = staleProviderConflictMessage()
            reload()
            return false
        }
        bumpEditGeneration(forProviderId: updated.id)
        syncFromLiveStore()
        syncProvidersInBackground()
        ensureDefaultActiveModelIfUnset(forProviderId: updated.id)
        draftManualModelId = ""
        return true
    }

    func toggleModelReasoning(modelId: String, forProviderId providerId: String) {
        let expected = selectedProviderId == providerId ? loadedAuthorityForSelectedProvider : nil
        guard let updated = settingsStore.updateProvider(
            id: providerId,
            expectedAuthority: expected,
            mutate: { item in
                if let idx = item.models.firstIndex(where: { $0.id == modelId }) {
                    item.models[idx].reasoning.toggle()
                }
            }
        ) else {
            errorMessage = staleProviderConflictMessage()
            reload()
            return
        }
        bumpEditGeneration(forProviderId: updated.id)
        syncFromLiveStore()
        syncProvidersInBackground()
    }

    func removeModel(modelId: String, fromProviderId providerId: String) {
        let expected = selectedProviderId == providerId ? loadedAuthorityForSelectedProvider : nil
        guard let updated = settingsStore.updateProvider(
            id: providerId,
            expectedAuthority: expected,
            mutate: { item in
                item.models.removeAll { $0.id == modelId }
            }
        ) else {
            errorMessage = staleProviderConflictMessage()
            reload()
            return
        }
        if selectedTestModelId == modelId {
            selectedTestModelId = nil
        }
        reconcileActiveModel(for: updated)
        bumpEditGeneration(forProviderId: providerId)
        syncFromLiveStore()
        syncProvidersInBackground()
    }

    @discardableResult
    func deleteProvider(id: String) -> Bool {
        errorMessage = nil
        if let liveProvider = settingsStore.provider(withId: id) {
            do {
                try keyStore.deleteKey(for: liveProvider)
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
        bumpEditGeneration(forProviderId: id)
        settingsStore.removeProvider(id: id)
        syncFromLiveStore()
        syncProvidersInBackground()
        if selectedProviderId == id {
            selectedProviderId = nil
            if let next = providers.first?.id {
                selectedProviderId = next
                loadDrafts(forProviderId: next)
            } else {
                clearDrafts()
            }
        }
        return true
    }

    func deleteCustomProvider(id: String) {
        _ = deleteProvider(id: id)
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
        if let existing = settingsStore.provider(withId: providerId),
           !clearCredentialIfOriginChanged(liveProvider: existing, newURL: trimmedURL, preserveDistinctDraftKey: false)
        { // swiftlint:disable:this opening_brace
            return false
        }

        let provisional = AIProviderConfig(
            id: providerId,
            name: trimmedName,
            baseUrl: trimmedURL,
            protocolType: .openAICompletions,
            models: modelIDs.map {
                AIModelConfig(id: $0, name: $0, reasoning: AIModelConfig.infersReasoningSupport(modelId: $0))
            },
            isBuiltIn: false,
            requiresAPIKey: requiresAPIKey,
            authHeaderStyle: requiresAPIKey ? .bearer : .none,
            useExactRequestURL: false
        )
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            do {
                try keyStore.saveKey(trimmedKey, for: provisional)
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
        var finalized = provisional
        finalized.authHeaderStyle = (requiresAPIKey || keyStore.hasKey(for: provisional)) ? .bearer : .none
        settingsStore.upsertProvider(finalized)
        bumpEditGeneration(forProviderId: providerId)
        syncFromLiveStore()
        syncProvidersInBackground()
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

    /// Never carries a saved credential across distinct server origins (`scheme://host:port`).
    /// If deleting the old credential fails, aborts the origin change so the key can never leak.
    private func clearCredentialIfOriginChanged(
        liveProvider: AIProviderConfig,
        newURL: String,
        preserveDistinctDraftKey: Bool
    ) -> Bool {
        let oldOrigin = AIProviderURLResolver.authorityKey(for: liveProvider.baseUrl)
        let newOrigin = AIProviderURLResolver.authorityKey(for: newURL)
        guard oldOrigin != newOrigin else { return true }
        let storedKey: String
        do {
            storedKey = try (keyStore.readKey(for: liveProvider) ?? "")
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
                try keyStore.deleteKey(for: liveProvider)
                builtInKeyStatus[liveProvider.id] = false
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
        if selectedProviderId == liveProvider.id, !hasDistinctNewDraft {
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
