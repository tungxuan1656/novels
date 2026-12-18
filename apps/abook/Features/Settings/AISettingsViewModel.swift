import Foundation
import Observation

@MainActor
@Observable
final class AISettingsViewModel {
    struct ProviderDraftBaseline: Equatable {
        let providerId: String
        var name: String
        var baseUrl: String
        var useExactRequestURL: Bool
        var requiresAPIKey: Bool
        var apiKey: String
        var keyEndpointBaseUrl: String
        var keyEndpointUseExactRequestURL: Bool
    }

    enum ProbeFeedback: Equatable {
        case success(String)
        case failure(String)
    }

    let settingsStore: SettingsStore
    let keyStore: any APIKeyStore
    let coordinator: any StudyEngineControlling
    let probeService: any AIProviderProbing
    @ObservationIgnored private var settingsObserver: NSObjectProtocol?
    @ObservationIgnored var draftBaseline: ProviderDraftBaseline?
    @ObservationIgnored var lastObservedProbeKey = ""
    @ObservationIgnored var fetchGeneration = 0
    @ObservationIgnored var testGeneration = 0

    var providers: [AIProviderConfig] = []
    var activeProviderId: String?
    var selectedProviderId: String?
    var builtInKeyStatus: [String: Bool] = [:]
    var activeModel: ActiveModelSelection?
    var thinkingLevel: AIThinkingLevel = .off
    var promptTexts: [StudyPromptPresetID: String] = [:]
    var guidedPhasePrompts: [GuidedStudyPhase: String] = [:]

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
    var fetchFeedback: ProbeFeedback?
    var testFeedback: ProbeFeedback?
    var statusMessage: String?
    var errorMessage: String?

    init(
        settingsStore: SettingsStore? = nil,
        keyStore: (any APIKeyStore)? = nil,
        coordinator: (any StudyEngineControlling)? = nil,
        probeService: (any AIProviderProbing)? = nil
    ) {
        let resolvedStore = settingsStore ?? .shared
        self.settingsStore = resolvedStore
        self.keyStore = keyStore ?? KeychainService()
        self.coordinator = coordinator ?? PiEngineCoordinator.shared
        self.probeService = probeService ?? AIProviderProbeService()
        reload(preservingDirtyDrafts: false)

        settingsObserver = resolvedStore.notificationCenter.addObserver(
            forName: .abookSettingsDidChange,
            object: resolvedStore,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reload(preservingDirtyDrafts: true)
            }
        }
    }

    deinit {
        if let observer = settingsObserver {
            settingsStore.notificationCenter.removeObserver(observer)
        }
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

    func reload(preservingDirtyDrafts: Bool = false) {
        let previousProvider = selectedProvider
        providers = settingsStore.allProviders()
        activeModel = settingsStore.aiActiveModel
        thinkingLevel = settingsStore.aiThinkingLevel
        builtInKeyStatus = Dictionary(
            uniqueKeysWithValues: providers.map {
                let isKeyless = !$0.requiresAPIKey && $0.authHeaderStyle == .none
                return ($0.id, isKeyless ? false : hasStoredKey(forProviderId: $0.id))
            }
        )
        promptTexts = Dictionary(
            uniqueKeysWithValues: StudyPromptPresetID.standardPresets.map { ($0, settingsStore.promptText(for: $0)) }
        )
        guidedPhasePrompts = Dictionary(
            uniqueKeysWithValues: GuidedStudyPhase.allCases.map { ($0, settingsStore.guidedPhasePrompt(for: $0)) }
        )
        if let activeId = activeModel?.providerId, providers.contains(where: { $0.id == activeId }) {
            activeProviderId = activeId
        } else if let current = activeProviderId, providers.contains(where: { $0.id == current }) {
            activeProviderId = current
        } else {
            activeProviderId = providers.first?.id
        }

        guard let current = selectedProviderId else { return }
        guard let live = providers.first(where: { $0.id == current }) else {
            selectedProviderId = nil
            draftBaseline = nil
            clearTransientState()
            clearDrafts()
            return
        }

        if let previousProvider {
            let connectionChanged = previousProvider.baseUrl != live.baseUrl
                || previousProvider.useExactRequestURL != live.useExactRequestURL
                || previousProvider.requiresAPIKey != live.requiresAPIKey
                || previousProvider.authHeaderStyle != live.authHeaderStyle
            if connectionChanged {
                clearProbeFeedback()
            }
        }

        if preservingDirtyDrafts, var baseline = draftBaseline, baseline.providerId == current {
            syncCleanDraftFields(from: live, baseline: &baseline)
            draftBaseline = baseline
            if let testId = selectedTestModelId, !live.models.contains(where: { $0.id == testId }) {
                selectedTestModelId = nil
            }
        } else {
            loadDrafts(forProviderId: current)
        }
    }

    func toggleProviderExpanded(id: String) {
        if selectedProviderId == id {
            flushCurrentDrafts()
            selectedProviderId = nil
            draftBaseline = nil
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
        guard commitSelectedProviderEdits(silently: true) else { return }
        _ = commitDraftAPIKey(forProviderId: currentId, silently: true)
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
        settingsStore.addProvider(created)
        syncCoordinatorProviders()
        if activeProviderId == nil {
            activeProviderId = id
        }
        selectedProviderId = id
        clearTransientState()
        loadDrafts(forProviderId: id)
        return created
    }

    func applyPreset(_ preset: AIProviderPreset) {
        guard let id = selectedProviderId, let live = settingsStore.provider(withId: id) else {
            _ = addProvider(from: preset)
            return
        }
        errorMessage = nil
        let currentName = live.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDefaultName = currentName.isEmpty || AIProviderPreset.all.contains { presetItem in
            currentName == presetItem.name
                || (currentName.hasPrefix("\(presetItem.name) ")
                    && Int(currentName.dropFirst(presetItem.name.count + 1)) != nil)
        }
        let oldOrigin = AIProviderURLResolver.canonicalOrigin(for: live.baseUrl)
        let newOrigin = AIProviderURLResolver.canonicalOrigin(for: preset.baseUrl)
        let originChanged = newOrigin != oldOrigin
        let hadKeyBefore = builtInKeyStatus[id] == true || hasStoredKey(forProviderId: id)
        if originChanged {
            do {
                try keyStore.deleteKey(forProvider: id)
            } catch {
                errorMessage = error.localizedDescription
                return
            }
            builtInKeyStatus[id] = false
        }
        let hasKeyNow = !originChanged && hadKeyBefore
        let authStyle: AIAuthHeaderStyle = (preset.requiresAPIKey || hasKeyNow) ? .bearer : .none
        var patch = AIProviderFieldPatch(
            baseUrl: preset.baseUrl,
            useExactRequestURL: false,
            requiresAPIKey: preset.requiresAPIKey,
            authHeaderStyle: authStyle
        )
        if isDefaultName {
            patch.name = nextUniqueName(base: preset.name, excludingId: id)
        }
        guard settingsStore.patchProvider(id: id, patch: patch) != nil else { return }
        if originChanged, hadKeyBefore {
            statusMessage = String(
                localized: "settings.ai.keyClearedOriginChange",
                defaultValue: "Đã xóa API key cũ vì đổi máy chủ. Vui lòng nhập lại API key cho máy chủ mới."
            )
        }
        syncCoordinatorProviders()
        loadDrafts(forProviderId: id)
    }
}

extension AISettingsViewModel {
    func commitSelectedProviderName() {
        guard let id = selectedProviderId,
              settingsStore.provider(withId: id) != nil,
              var baseline = draftBaseline,
              baseline.providerId == id,
              draftName != baseline.name
        else { return }
        let trimmedName = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        guard let updated = settingsStore.patchProvider(id: id, patch: AIProviderFieldPatch(name: trimmedName)) else {
            return
        }
        draftName = updated.name
        baseline.name = updated.name
        draftBaseline = baseline
        syncCoordinatorProviders()
    }

    @discardableResult
    func commitSelectedProviderEdits(silently: Bool = false) -> Bool {
        guard let id = selectedProviderId,
              let live = settingsStore.provider(withId: id),
              var baseline = draftBaseline,
              baseline.providerId == id
        else { return true }
        if !silently {
            errorMessage = nil
        }

        var patch = AIProviderFieldPatch()
        if draftName != baseline.name {
            let trimmedName = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty {
                patch.name = trimmedName
            }
        }
        guard let originChanged = applyURLPatchIfDirty(
            live: live,
            baseline: baseline,
            silently: silently,
            patch: &patch
        )
        else { return false }

        var clearedKeyOnOriginChange = false
        if originChanged {
            do {
                clearedKeyOnOriginChange = try clearStoredKeyForOriginChange(
                    providerId: id,
                    effectiveRequiresKey: patch.requiresAPIKey ?? live.requiresAPIKey,
                    patch: &patch,
                    baseline: &baseline
                )
            } catch {
                if !silently {
                    errorMessage = error.localizedDescription
                }
                return false
            }
        }
        if draftRequiresAPIKey != baseline.requiresAPIKey {
            patch.requiresAPIKey = draftRequiresAPIKey
            let hasKey = !originChanged && hasStoredKey(forProviderId: id)
            let authStyle: AIAuthHeaderStyle = (draftRequiresAPIKey || hasKey) ? .bearer : .none
            patch.authHeaderStyle = authStyle
        }

        guard !patch.isEmpty, let updated = settingsStore.patchProvider(id: id, patch: patch) else { return true }
        applyCommittedBaseline(updated, patch: patch, baseline: &baseline)
        draftBaseline = baseline
        if clearedKeyOnOriginChange, !silently {
            statusMessage = String(
                localized: "settings.ai.keyClearedOriginChange",
                defaultValue: "Đã xóa API key cũ vì đổi máy chủ. Vui lòng nhập lại API key cho máy chủ mới."
            )
        }
        syncCoordinatorProviders()
        return true
    }

    private func applyURLPatchIfDirty(
        live: AIProviderConfig,
        baseline: ProviderDraftBaseline,
        silently: Bool,
        patch: inout AIProviderFieldPatch
    ) -> Bool? {
        guard draftBaseURL != baseline.baseUrl || draftUseExactRequestURL != baseline.useExactRequestURL else {
            return false
        }
        let trimmedURL = draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try AIProviderURLResolver.resolve(baseUrl: trimmedURL, useExactRequestURL: draftUseExactRequestURL)
        } catch {
            if !silently {
                errorMessage = error.localizedDescription
            }
            return nil
        }
        var originChanged = false
        if draftBaseURL != baseline.baseUrl {
            patch.baseUrl = trimmedURL
            let oldOrigin = AIProviderURLResolver.canonicalOrigin(for: live.baseUrl)
            originChanged = AIProviderURLResolver.canonicalOrigin(for: trimmedURL) != oldOrigin
        }
        if draftUseExactRequestURL != baseline.useExactRequestURL {
            patch.useExactRequestURL = draftUseExactRequestURL
        }
        return originChanged
    }

    @discardableResult
    func commitDraftAPIKey(forProviderId providerId: String? = nil, silently: Bool = false) -> Bool {
        guard let id = providerId ?? selectedProviderId,
              let initialBaseline = draftBaseline,
              initialBaseline.providerId == id
        else { return true }
        let trimmedDraft = draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBaseline = initialBaseline.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedDraft != trimmedBaseline else { return true }

        let endpointDirty = draftBaseURL != initialBaseline.baseUrl
            || draftUseExactRequestURL != initialBaseline.useExactRequestURL
        if endpointDirty, !commitSelectedProviderEdits(silently: silently) {
            return false
        }

        guard let live = settingsStore.provider(withId: id),
              let baseline = draftBaseline,
              baseline.providerId == id
        else { return false }

        // Prevent a stale or uncommitted draft from binding a key to a different live endpoint.
        let trimmedDraftURL = draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpointChangedExternally = live.baseUrl != baseline.keyEndpointBaseUrl
            || live.useExactRequestURL != baseline.keyEndpointUseExactRequestURL
        if endpointChangedExternally {
            if !silently {
                errorMessage = String(
                    localized: "settings.ai.endpointChangedExternally",
                    defaultValue: """
                    URL của nhà cung cấp đã được thay đổi ở cửa sổ khác. \
                    Vui lòng kiểm tra lại trước khi lưu API key.
                    """
                )
            }
            loadDrafts(forProviderId: id)
            return false
        }
        guard trimmedDraftURL == live.baseUrl, draftUseExactRequestURL == live.useExactRequestURL else {
            return false
        }
        if trimmedDraft.isEmpty {
            return clearAPIKey(forProviderId: id)
        }
        do {
            _ = try AIProviderURLResolver.resolve(baseUrl: live.baseUrl, useExactRequestURL: live.useExactRequestURL)
        } catch {
            if !silently {
                errorMessage = error.localizedDescription
            }
            return false
        }
        return saveAPIKey(trimmedDraft, forProviderId: id)
    }
}
