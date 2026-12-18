import SwiftUI

struct AISettingsView: View {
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

                activeModelAndThinkingSection
                providerSelectorSection
                AIProviderEditorSection(viewModel: viewModel)
                promptPresetsSection
            }
            .navigationTitle(String(localized: "settings.title", defaultValue: "Cài đặt AI"))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        _ = viewModel.addProvider()
                    } label: {
                        Label(String(localized: "common.add", defaultValue: "Thêm"), systemImage: "plus")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.done", defaultValue: "Xong")) {
                        if viewModel.flushPendingDraftsForCurrentProvider() {
                            dismiss()
                        }
                    }
                }
            }
            .interactiveDismissDisabled(viewModel.hasPendingUncommittedEdits)
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 620)
        #endif
    }
}

private extension AISettingsView {
    var activeModelAndThinkingSection: some View {
        Section(String(localized: "settings.ai.activeModelSection", defaultValue: "Mô hình mặc định")) {
            let options = viewModel.selectableModels
            if options.isEmpty {
                Text(String(localized: "settings.ai.noModels", defaultValue: "Chưa có mô hình nào."))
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

            let supportedLevels = viewModel.supportedThinkingLevelsForActiveModel
            Picker(
                String(localized: "settings.ai.thinkingLevel", defaultValue: "Mức suy luận (Thinking / Effort)"),
                selection: Binding(
                    get: { viewModel.effectiveThinkingLevel },
                    set: { viewModel.setThinkingLevel($0) }
                )
            ) {
                ForEach(supportedLevels) { level in
                    Text(level.displayName).tag(level)
                }
            }
            .disabled(supportedLevels.count <= 1)
        }
    }

    var providerSelectorSection: some View {
        Section {
            if viewModel.providers.isEmpty {
                Button {
                    _ = viewModel.addProvider()
                } label: {
                    Label(
                        String(
                            localized: "settings.ai.addFirstProvider",
                            defaultValue: "Thêm nhà cung cấp OpenAI-compatible"
                        ),
                        systemImage: "plus.circle"
                    )
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(viewModel.providers) { provider in
                            let isSelected = viewModel.selectedProvider?.id == provider.id
                            Button {
                                viewModel.selectProvider(id: provider.id)
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(
                                            (viewModel.builtInKeyStatus[provider.id] == true || !provider
                                                .requiresAPIKey)
                                                ? Color.green
                                                : Color.secondary.opacity(0.4)
                                        )
                                        .frame(width: 7, height: 7)
                                    Text(provider.name)
                                        .font(.caption.weight(isSelected ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    isSelected ? DesignTokens.accent.opacity(0.16) : Color.secondary.opacity(0.08),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .stroke(
                                            isSelected ? DesignTokens.accent : Color.secondary.opacity(0.25),
                                            lineWidth: 1
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text(String(localized: "settings.ai.providersList", defaultValue: "Nhà cung cấp AI"))
        } footer: {
            Text(
                String(
                    localized: "settings.ai.realtimeNote",
                    defaultValue: "Các thay đổi hợp lệ được áp dụng ngay. Hiện hỗ trợ các máy chủ tương thích OpenAI."
                )
            )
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
}
