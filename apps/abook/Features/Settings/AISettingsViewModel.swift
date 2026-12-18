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
    private let settingsStore: SettingsStore
    private let keyStore: any APIKeyStore
    private let coordinator: any StudyEngineControlling

    var builtInKeyStatus: [String: Bool] = [:]
    var customProviders: [AIProviderConfig] = []
    var activeModel: ActiveModelSelection?
    var promptTexts: [StudyPromptPresetID: String] = [:]
    var statusMessage: String?
    var errorMessage: String?

    init(
        settingsStore: SettingsStore? = nil,
        keyStore: (any APIKeyStore)? = nil,
        coordinator: (any StudyEngineControlling)? = nil
    ) {
        self.settingsStore = settingsStore ?? .shared
        self.keyStore = keyStore ?? KeychainService()
        self.coordinator = coordinator ?? PiEngineCoordinator.shared
        reload()
    }

    var allProviders: [AIProviderConfig] {
        AIProviderConfig.builtInProviders + customProviders
    }

    var selectableModels: [SelectableModelOption] {
        allProviders.flatMap { provider in
            provider.models.map { SelectableModelOption(provider: provider, model: $0) }
        }
    }

    func reload() {
        customProviders = settingsStore.aiCustomProviders
        activeModel = settingsStore.aiActiveModel
        var statuses: [String: Bool] = [:]
        for provider in allProviders {
            statuses[provider.id] = hasStoredKey(forProviderId: provider.id)
        }
        builtInKeyStatus = statuses
        var prompts: [StudyPromptPresetID: String] = [:]
        for preset in StudyPromptPresetID.allCases {
            prompts[preset] = settingsStore.promptText(for: preset)
        }
        promptTexts = prompts
    }

    func hasStoredKey(forProviderId providerId: String) -> Bool {
        let key = try? keyStore.readKey(forProvider: providerId)
        return !(key ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
            statusMessage = String(
                localized: "settings.ai.keyCleared",
                defaultValue: "Đã xóa API key khỏi Keychain."
            )
        } catch {
            errorMessage = error.localizedDescription
        }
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

        guard let validated = validateCustomProvider(name: name, baseUrl: baseUrl, modelIdsCSV: modelIdsCSV) else {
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
            name: validated.name,
            baseUrl: validated.baseUrl,
            protocolType: .openAICompletions,
            models: validated.modelIDs.map { AIModelConfig(id: $0, name: $0) },
            isBuiltIn: false,
            requiresAPIKey: requiresAPIKey,
            authHeaderStyle: (requiresAPIKey || hasStoredKey(forProviderId: providerId)) ? .bearer : .none
        )

        if let idx = customProviders.firstIndex(where: { $0.id == providerId }) {
            customProviders[idx] = config
        } else {
            customProviders.append(config)
        }
        settingsStore.aiCustomProviders = customProviders
        settingsStore.save()
        ensureDefaultActiveModelIfUnset(forProviderId: providerId)
        syncProvidersInBackground()
        return true
    }

    private struct ValidatedCustomProvider {
        let name: String
        let baseUrl: String
        let modelIDs: [String]
    }

    private func validateCustomProvider(
        name: String,
        baseUrl: String,
        modelIdsCSV: String
    ) -> ValidatedCustomProvider? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = String(localized: "settings.ai.invalidName", defaultValue: "Vui lòng nhập tên máy chủ.")
            return nil
        }
        let trimmedURL = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmedURL),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty
        else {
            errorMessage = String(
                localized: "settings.ai.invalidURL",
                defaultValue: "URL máy chủ phải bắt đầu bằng http:// hoặc https:// hợp lệ."
            )
            return nil
        }
        let hasUnsafeComponents = components.user != nil
            || components.password != nil
            || components.query != nil
            || components.fragment != nil
        if hasUnsafeComponents {
            errorMessage = String(
                localized: "settings.ai.urlNoCredentials",
                defaultValue: """
                URL máy chủ không được chứa thông tin đăng nhập, tham số truy vấn hoặc dấu #. \
                Hãy nhập API key ở ô bảo mật riêng.
                """
            )
            return nil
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
            return nil
        }
        return ValidatedCustomProvider(name: trimmedName, baseUrl: trimmedURL, modelIDs: modelIDs)
    }

    func deleteCustomProvider(id: String) {
        customProviders.removeAll { $0.id == id }
        try? keyStore.deleteKey(forProvider: id)
        builtInKeyStatus.removeValue(forKey: id)
        settingsStore.aiCustomProviders = customProviders
        if settingsStore.aiActiveModel?.providerId == id {
            settingsStore.aiActiveModel = nil
            activeModel = nil
        }
        settingsStore.save()
        syncProvidersInBackground()
    }

    func updatePrompt(_ text: String, for preset: StudyPromptPresetID) {
        promptTexts[preset] = text
        settingsStore.setPromptText(text, for: preset)
    }

    func resetPrompt(for preset: StudyPromptPresetID) {
        settingsStore.resetPrompt(for: preset)
        promptTexts[preset] = settingsStore.promptText(for: preset)
    }

    private func ensureDefaultActiveModelIfUnset(forProviderId providerId: String) {
        guard settingsStore.aiActiveModel == nil,
              let provider = allProviders.first(where: { $0.id == providerId }),
              let firstModel = provider.models.first
        else { return }
        selectActiveModel(providerId: provider.id, modelId: firstModel.id)
    }

    private func syncProvidersInBackground() {
        let providers = allProviders
        Task { await coordinator.syncProvidersIfIdle(providers) }
    }
}
