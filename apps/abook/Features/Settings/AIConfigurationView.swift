import SwiftUI

struct AIConfigurationSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: AISettingsViewModel

    init(
        settingsStore: SettingsStore? = nil,
        keyStore: (any APIKeyStore)? = nil,
        coordinator: (any StudyEngineControlling)? = nil,
        probeService: (any AIProviderProbing)? = nil
    ) {
        _viewModel = State(initialValue: AISettingsViewModel(
            settingsStore: settingsStore,
            keyStore: keyStore,
            coordinator: coordinator,
            probeService: probeService
        ))
    }

    var body: some View {
        NavigationStack {
            AIConfigurationView(viewModel: viewModel)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "common.done", defaultValue: "Xong")) {
                            viewModel.flushCurrentDrafts()
                            dismiss()
                        }
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 620)
        #endif
    }
}

struct AIConfigurationView: View {
    @Bindable var viewModel: AISettingsViewModel

    var body: some View {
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

            activeUsageSection
            providersSection
        }
        .navigationTitle(String(localized: "settings.general.aiConfig", defaultValue: "Cấu hình AI"))
        .onDisappear {
            viewModel.flushCurrentDrafts()
        }
    }
}

private extension AIConfigurationView {
    var activeUsageSection: some View {
        Section(String(localized: "settings.ai.activeUsageSection", defaultValue: "Đang sử dụng")) {
            if viewModel.providers.isEmpty {
                Text(
                    String(
                        localized: "settings.ai.noProvidersYet",
                        defaultValue: "Chưa có nhà cung cấp nào. Thêm một nhà cung cấp bên dưới."
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Picker(
                    String(localized: "settings.ai.activeProvider", defaultValue: "Nhà cung cấp"),
                    selection: Binding<String>(
                        get: { viewModel.activeProviderId ?? viewModel.providers.first?.id ?? "" },
                        set: { viewModel.selectActiveProvider(id: $0) }
                    )
                ) {
                    ForEach(viewModel.providers) { provider in
                        Text(provider.name).tag(provider.id)
                    }
                }

                let models = viewModel.activeProviderModels
                if models.isEmpty {
                    HStack {
                        Text(String(localized: "settings.ai.activeModel", defaultValue: "Mô hình đang dùng"))
                        Spacer()
                        Text(String(localized: "settings.ai.noModelsShort", defaultValue: "Chưa tải mô hình"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Picker(
                        String(localized: "settings.ai.activeModel", defaultValue: "Mô hình đang dùng"),
                        selection: Binding<String?>(
                            get: {
                                guard let active = viewModel.activeModel,
                                      active.providerId == viewModel.activeProviderId else { return nil }
                                return active.modelId
                            },
                            set: { modelId in
                                if let modelId, let providerId = viewModel.activeProviderId {
                                    viewModel.selectActiveModel(providerId: providerId, modelId: modelId)
                                } else {
                                    viewModel.clearActiveModel()
                                }
                            }
                        )
                    ) {
                        Text(String(localized: "settings.ai.autoSelect", defaultValue: "Tự động chọn"))
                            .tag(String?.none)
                        ForEach(models) { model in
                            Text(model.name).tag(String?.some(model.id))
                        }
                    }
                }
            }

            Picker(
                String(localized: "settings.ai.thinkingLevel", defaultValue: "Mức suy luận (Thinking / Effort)"),
                selection: Binding(
                    get: { viewModel.thinkingLevel },
                    set: { viewModel.setThinkingLevel($0) }
                )
            ) {
                ForEach(AIThinkingLevel.allCases) { level in
                    Text(level.displayName).tag(level)
                }
            }
        }
    }

    var providersSection: some View {
        Section {
            ForEach(viewModel.providers) { provider in
                DisclosureGroup(
                    isExpanded: Binding(
                        get: { viewModel.selectedProviderId == provider.id },
                        set: { expanded in
                            if expanded {
                                viewModel.selectProvider(id: provider.id)
                            } else if viewModel.selectedProviderId == provider.id {
                                viewModel.toggleProviderExpanded(id: provider.id)
                            }
                        }
                    )
                ) {
                    AIProviderEditorSection(viewModel: viewModel, provider: provider)
                } label: {
                    providerRowHeader(provider)
                }
            }

            Menu {
                ForEach(AIProviderPreset.all) { preset in
                    Button {
                        _ = viewModel.addProvider(from: preset)
                    } label: {
                        Label(
                            preset.name,
                            systemImage: preset.id == AIProviderPreset.openAI.id ? "sparkles" : "server.rack"
                        )
                    }
                }
            } label: {
                Label(
                    String(localized: "settings.ai.addProviderMenu", defaultValue: "Thêm nhà cung cấp"),
                    systemImage: "plus.circle.fill"
                )
                .font(.subheadline.weight(.medium))
            }
        } header: {
            Text(String(localized: "settings.ai.providersList", defaultValue: "Nhà cung cấp AI"))
        } footer: {
            Text(
                String(
                    localized: "settings.ai.providersFooter",
                    defaultValue: """
                    Hỗ trợ OpenAI và máy chủ tùy chỉnh tương thích OpenAI. \
                    Mở từng nhà cung cấp để nhập API key, đổi tên và tải danh sách mô hình từ /models. \
                    API key được lưu an toàn trong Apple Keychain.
                    """
                )
            )
        }
    }

    func providerRowHeader(_ provider: AIProviderConfig) -> some View {
        let isReady = viewModel.builtInKeyStatus[provider.id] == true || !provider.requiresAPIKey
        let isActive = viewModel.activeProviderId == provider.id
        return HStack(spacing: 10) {
            Circle()
                .fill(isReady ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(provider.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if isActive {
                        Text(String(localized: "settings.ai.activeBadge", defaultValue: "Đang dùng"))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(DesignTokens.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(DesignTokens.accent.opacity(0.14), in: Capsule())
                    }
                }
                Text(providerSubtitle(provider))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    func providerSubtitle(_ provider: AIProviderConfig) -> String {
        let host = URL(string: provider.baseUrl)?.host ?? provider.baseUrl
        let cleanHost = host.isEmpty || host == "https://"
            ? String(localized: "settings.ai.urlNotSet", defaultValue: "Chưa nhập URL")
            : host
        let countText = String(
            localized: "settings.ai.modelCount",
            defaultValue: "\(provider.models.count) mô hình"
        )
        return "\(cleanHost) · \(countText)"
    }
}
