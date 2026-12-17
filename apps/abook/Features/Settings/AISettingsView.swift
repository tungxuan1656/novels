import SwiftUI

struct AISettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: AISettingsViewModel
    @State private var editingKeyProvider: AIProviderConfig?
    @State private var keyDraft = ""
    @State private var showCustomProviderSheet = false
    @State private var editingCustomProvider: AIProviderConfig?

    init(
        settingsStore: SettingsStore? = nil,
        keyStore: (any APIKeyStore)? = nil,
        coordinator: (any StudyEngineControlling)? = nil
    ) {
        _viewModel = State(initialValue: AISettingsViewModel(
            settingsStore: settingsStore,
            keyStore: keyStore,
            coordinator: coordinator
        ))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error = viewModel.errorMessage {
                    Section {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                if let status = viewModel.statusMessage {
                    Section {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }

                activeModelSection
                builtInProvidersSection
                customProvidersSection
                promptPresetsSection
            }
            .navigationTitle(String(localized: "settings.title", defaultValue: "Cài đặt AI"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.done", defaultValue: "Xong")) {
                        dismiss()
                    }
                }
            }
            .sheet(item: $editingKeyProvider) { provider in
                apiKeyEditorSheet(for: provider)
            }
            .sheet(isPresented: $showCustomProviderSheet) {
                CustomProviderEditorSheet(
                    existing: editingCustomProvider,
                    errorMessage: viewModel.errorMessage,
                    onSave: { name, baseUrl, modelsCSV, requiresKey, apiKey in
                        viewModel.saveCustomProvider(
                            existingId: editingCustomProvider?.id,
                            name: name,
                            baseUrl: baseUrl,
                            modelIdsCSV: modelsCSV,
                            requiresAPIKey: requiresKey,
                            apiKey: apiKey
                        )
                    }
                )
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 540)
        #endif
    }
}

private extension AISettingsView {
    var activeModelSection: some View {
        Section(String(localized: "settings.ai.activeModelSection", defaultValue: "Mô hình mặc định")) {
            let options = viewModel.selectableModels
            if options.isEmpty {
                Text(
                    String(
                        localized: "settings.ai.noModels",
                        defaultValue: "Chưa có mô hình nào."
                    )
                )
                .foregroundStyle(.secondary)
            } else {
                Picker(
                    String(localized: "settings.ai.activeModel", defaultValue: "Mô hình đang dùng"),
                    selection: Binding<ActiveModelSelection?>(
                        get: { viewModel.activeModel },
                        set: { value in
                            if let value {
                                viewModel.selectActiveModel(providerId: value.providerId, modelId: value.modelId)
                            } else {
                                viewModel.clearActiveModel()
                            }
                        }
                    )
                ) {
                    Text(String(localized: "settings.ai.autoSelect", defaultValue: "Tự động chọn"))
                        .tag(ActiveModelSelection?.none)
                    ForEach(options) { item in
                        Text("\(item.provider.name) — \(item.model.name)")
                            .tag(ActiveModelSelection?.some(
                                ActiveModelSelection(providerId: item.provider.id, modelId: item.model.id)
                            ))
                    }
                }
            }
        }
    }

    var builtInProvidersSection: some View {
        Section {
            ForEach(AIProviderConfig.builtInProviders) { provider in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(provider.name)
                            .font(.subheadline.weight(.medium))
                        Text(provider.baseUrl)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    let configured = viewModel.builtInKeyStatus[provider.id] == true
                    Text(
                        configured
                            ? String(localized: "settings.ai.configured", defaultValue: "Đã lưu khóa")
                            : String(localized: "settings.ai.notConfigured", defaultValue: "Chưa cấu hình")
                    )
                    .font(.caption)
                    .foregroundStyle(configured ? .green : .secondary)

                    Button(String(localized: "settings.ai.editKey", defaultValue: "Khóa API")) {
                        keyDraft = ""
                        editingKeyProvider = provider
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        } header: {
            Text(String(localized: "settings.ai.cloudProviders", defaultValue: "Nhà cung cấp đám mây"))
        } footer: {
            Text(
                String(
                    localized: "settings.ai.keychainFooter",
                    defaultValue: "API key được lưu an toàn trong Apple Keychain trên thiết bị này."
                )
            )
        }
    }

    var customProvidersSection: some View {
        Section {
            ForEach(viewModel.customProviders) { provider in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(provider.name)
                            .font(.subheadline.weight(.medium))
                        Text(provider.baseUrl)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(provider.models.map(\.id).joined(separator: ", "))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button(String(localized: "common.edit", defaultValue: "Sửa")) {
                        editingCustomProvider = provider
                        showCustomProviderSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(role: .destructive) {
                        viewModel.deleteCustomProvider(id: provider.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.plain)
                }
            }

            Button {
                editingCustomProvider = nil
                showCustomProviderSheet = true
            } label: {
                Label(
                    String(
                        localized: "settings.ai.addCustomServer",
                        defaultValue: "Thêm máy chủ OpenAI-compatible (Ollama, vLLM...)"
                    ),
                    systemImage: "plus.circle"
                )
            }
        } header: {
            Text(String(localized: "settings.ai.customServers", defaultValue: "Máy chủ tự host / LAN"))
        }
    }

    var promptPresetsSection: some View {
        Section {
            ForEach(StudyPromptPresetID.allCases) { preset in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(preset.displayName)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Button(
                            String(localized: "settings.ai.resetPreset", defaultValue: "Khôi phục mặc định")
                        ) {
                            viewModel.resetPrompt(for: preset)
                        }
                        .font(.caption)
                    }

                    TextEditor(
                        text: Binding(
                            get: { viewModel.promptTexts[preset] ?? preset.defaultPrompt },
                            set: { viewModel.updatePrompt($0, for: preset) }
                        )
                    )
                    .frame(minHeight: 72)
                    .font(.caption)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text(String(localized: "settings.ai.presetsHeader", defaultValue: "Mẫu lệnh học tập"))
        } footer: {
            Text(
                String(
                    localized: "settings.ai.presetsFooter",
                    defaultValue: """
                    Quy tắc chống tiết lộ nội dung (Spoiler Guard) và phạm vi công cụ luôn được thực thi \
                    tự động ở lớp hệ thống, nằm ngoài phần prompt chỉnh sửa này.
                    """
                )
            )
        }
    }

    func apiKeyEditorSheet(for provider: AIProviderConfig) -> some View {
        NavigationStack {
            Form {
                Section(provider.name) {
                    SecureField(
                        String(localized: "settings.ai.apiKeyPlaceholder", defaultValue: "Nhập API key mới"),
                        text: $keyDraft
                    )
                    if viewModel.builtInKeyStatus[provider.id] == true {
                        Button(
                            String(localized: "settings.ai.clearKey", defaultValue: "Xóa API key đã lưu"),
                            role: .destructive
                        ) {
                            viewModel.clearAPIKey(forProviderId: provider.id)
                            editingKeyProvider = nil
                        }
                    }
                }
            }
            .navigationTitle(provider.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.cancel", defaultValue: "Hủy")) {
                        editingKeyProvider = nil
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.save", defaultValue: "Lưu")) {
                        viewModel.saveAPIKey(keyDraft, forProviderId: provider.id)
                        editingKeyProvider = nil
                    }
                    .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 220)
        #endif
    }
}

private struct CustomProviderEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let existing: AIProviderConfig?
    let errorMessage: String?
    let onSave: (String, String, String, Bool, String) -> Bool

    @State private var name: String
    @State private var baseUrl: String
    @State private var modelIdsCSV: String
    @State private var requiresAPIKey: Bool
    @State private var apiKey = ""

    init(
        existing: AIProviderConfig?,
        errorMessage: String?,
        onSave: @escaping (String, String, String, Bool, String) -> Bool
    ) {
        self.existing = existing
        self.errorMessage = errorMessage
        self.onSave = onSave
        _name = State(initialValue: existing?.name ?? "")
        _baseUrl = State(initialValue: existing?.baseUrl ?? "http://127.0.0.1:11434/v1")
        _modelIdsCSV = State(initialValue: existing?.models.map(\.id).joined(separator: ", ") ?? "")
        _requiresAPIKey = State(initialValue: existing?.requiresAPIKey ?? false)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                TextField(
                    String(localized: "settings.ai.serverName", defaultValue: "Tên máy chủ (VD: Ollama Mac)"),
                    text: $name
                )
                TextField(
                    String(localized: "settings.ai.serverURL", defaultValue: "Base URL (http://... hoặc https://...)"),
                    text: $baseUrl
                )
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
                TextField(
                    String(localized: "settings.ai.serverModels", defaultValue: "Model IDs (phân cách bằng dấu phẩy)"),
                    text: $modelIdsCSV
                )
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
                Toggle(
                    String(localized: "settings.ai.requiresKey", defaultValue: "Yêu cầu API key"),
                    isOn: $requiresAPIKey
                )
                SecureField(
                    String(localized: "settings.ai.optionalKey", defaultValue: "API key (tùy chọn, lưu vào Keychain)"),
                    text: $apiKey
                )
            }
            .navigationTitle(
                existing == nil
                    ? String(localized: "settings.ai.addServerTitle", defaultValue: "Thêm máy chủ AI")
                    : String(localized: "settings.ai.editServerTitle", defaultValue: "Sửa máy chủ AI")
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.cancel", defaultValue: "Hủy")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.save", defaultValue: "Lưu")) {
                        if onSave(name, baseUrl, modelIdsCSV, requiresAPIKey, apiKey) {
                            dismiss()
                        }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #endif
    }
}
