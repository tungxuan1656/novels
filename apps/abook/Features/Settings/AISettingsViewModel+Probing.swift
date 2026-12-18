import Foundation

private struct ProbeRequestIdentity: Equatable {
    let providerId: String
    let editGeneration: Int
    let baseUrl: String
    let useExactRequestURL: Bool
    let selectedTestModelId: String?
}

extension AISettingsViewModel {
    func fetchModelsForSelectedProvider() async {
        guard let targetId = selectedProvider?.id, !isFetchingModels else { return }
        guard commitSelectedProviderEdits(), persistDraftAPIKeyIfChanged(forProviderId: targetId) else { return }
        guard let snapshot = settingsStore.provider(withId: targetId) else {
            errorMessage = staleProviderConflictMessage()
            reload()
            return
        }
        let apiKey: String?
        do {
            apiKey = try keyStore.readKey(for: snapshot)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        let identity = ProbeRequestIdentity(
            providerId: targetId,
            editGeneration: editGeneration(forProviderId: targetId),
            baseUrl: snapshot.baseUrl,
            useExactRequestURL: snapshot.useExactRequestURL,
            selectedTestModelId: selectedTestModelId
        )
        isFetchingModels = true
        probeErrorMessage = nil
        probeStatusMessage = nil
        defer { isFetchingModels = false }

        do {
            let fetchedIDs = try await probeService.fetchModels(
                baseUrl: snapshot.baseUrl,
                useExactRequestURL: snapshot.useExactRequestURL,
                apiKey: apiKey
            )
            guard isProbeStillCurrent(identity, checkTestModel: false) else { return }
            if let apiKey, !apiKey.isEmpty, fetchedIDs.contains(where: { $0.contains(apiKey) }) {
                probeErrorMessage = AIProviderProbeError.secretReflectedInResponse.localizedDescription
                return
            }
            let expectedAuthority = AIProviderURLResolver.authorityKey(for: snapshot.baseUrl)
            guard settingsStore.updateProvider(id: targetId, expectedAuthority: expectedAuthority, mutate: { item in
                for modelID in fetchedIDs where !item.models.contains(where: { $0.id == modelID }) {
                    let reasoning = AIModelConfig.infersReasoningSupport(modelId: modelID)
                    item.models.append(AIModelConfig(id: modelID, name: modelID, reasoning: reasoning))
                }
            }) != nil else { return }

            syncFromLiveStore()
            syncProvidersInBackground()
            ensureDefaultActiveModelIfUnset(forProviderId: targetId)
            probeStatusMessage = String(
                localized: "settings.ai.fetchModelsSuccess",
                defaultValue: "Đã tải \(fetchedIDs.count) mô hình từ máy chủ."
            )
        } catch {
            guard isProbeStillCurrent(identity, checkTestModel: false) else { return }
            probeErrorMessage = error.localizedDescription
        }
    }

    func testConnectionForSelectedProvider() async {
        guard let targetId = selectedProvider?.id, !isTestingConnection else { return }
        guard commitSelectedProviderEdits(), persistDraftAPIKeyIfChanged(forProviderId: targetId) else { return }
        guard let snapshot = settingsStore.provider(withId: targetId) else {
            errorMessage = staleProviderConflictMessage()
            reload()
            return
        }
        let apiKey: String?
        do {
            apiKey = try keyStore.readKey(for: snapshot)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        let identity = ProbeRequestIdentity(
            providerId: targetId,
            editGeneration: editGeneration(forProviderId: targetId),
            baseUrl: snapshot.baseUrl,
            useExactRequestURL: snapshot.useExactRequestURL,
            selectedTestModelId: selectedTestModelId
        )
        let explicitModel = identity.selectedTestModelId
            ?? (snapshot.useExactRequestURL ? snapshot.models.first?.id : nil)

        isTestingConnection = true
        probeErrorMessage = nil
        probeStatusMessage = nil
        defer { isTestingConnection = false }

        do {
            let result = try await probeService.testConnection(
                baseUrl: snapshot.baseUrl,
                useExactRequestURL: snapshot.useExactRequestURL,
                apiKey: apiKey,
                modelId: explicitModel
            )
            guard isProbeStillCurrent(identity, checkTestModel: true) else { return }
            probeStatusMessage = String(
                localized: "settings.ai.testConnectionSuccess",
                defaultValue: "Kết nối thành công (\(result.modelId) • \(result.latencyMs) ms)."
            )
        } catch {
            guard isProbeStillCurrent(identity, checkTestModel: true) else { return }
            probeErrorMessage = error.localizedDescription
        }
    }

    private func isProbeStillCurrent(_ identity: ProbeRequestIdentity, checkTestModel: Bool) -> Bool {
        guard editGeneration(forProviderId: identity.providerId) == identity.editGeneration,
              selectedProviderId == identity.providerId,
              let live = settingsStore.provider(withId: identity.providerId),
              live.baseUrl == identity.baseUrl,
              live.useExactRequestURL == identity.useExactRequestURL,
              draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines) == identity.baseUrl,
              draftUseExactRequestURL == identity.useExactRequestURL
        else {
            return false
        }
        if checkTestModel, selectedTestModelId != identity.selectedTestModelId {
            return false
        }
        return true
    }
}
