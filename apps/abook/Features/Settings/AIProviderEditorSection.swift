import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

struct AIProviderEditorSection: View {
    @Bindable var viewModel: AISettingsViewModel
    @FocusState private var focusedField: Field?
    @State private var copiedURL = false

    private enum Field: Hashable {
        case name
        case apiKey
        case baseURL
        case manualModel
    }

    var body: some View {
        if let provider = viewModel.selectedProvider {
            Section {
                presetChipsGrid
                providerNameRow
                apiKeyRow
                baseURLRow
                exactURLToggleRow
                finalRequestURLCard(provider: provider)
                modelsActionSection(provider: provider)
                Toggle(
                    String(localized: "settings.ai.requiresKey", defaultValue: "Yêu cầu API key"),
                    isOn: $viewModel.draftRequiresAPIKey
                )
                .onChange(of: viewModel.draftRequiresAPIKey) { _, _ in
                    viewModel.commitSelectedProviderEdits()
                }
                deleteProviderButton(provider: provider)
            } header: {
                Text(String(localized: "settings.ai.providerConfigHeader", defaultValue: "Cấu hình OpenAI-compatible"))
            } footer: {
                Text(
                    String(
                        localized: "settings.ai.keychainFooter",
                        defaultValue: "API key được lưu an toàn trong Apple Keychain trên thiết bị này."
                    )
                )
            }
            .onChange(of: focusedField) { previous, _ in
                if previous == .apiKey {
                    viewModel.commitDraftAPIKey()
                } else if previous == .name || previous == .baseURL {
                    viewModel.commitSelectedProviderEdits()
                }
            }
        }
    }
}

private extension AIProviderEditorSection {
    var presetChipsGrid: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "settings.ai.presetsQuickFill", defaultValue: "Mẫu nhanh"))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 102), spacing: 6)], spacing: 6) {
                ForEach(AIProviderPreset.all) { preset in
                    Button {
                        focusedField = nil
                        viewModel.applyPreset(preset)
                    } label: {
                        Text(preset.name)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 8)
                            .background(
                                isPresetMatched(preset)
                                    ? DesignTokens.accent.opacity(0.16)
                                    : Color.secondary.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(
                                        isPresetMatched(preset)
                                            ? DesignTokens.accent
                                            : Color.secondary.opacity(0.25),
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 2)
    }

    var providerNameRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "settings.ai.providerName", defaultValue: "Tên nhà cung cấp"))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            TextField(
                String(localized: "settings.ai.serverName", defaultValue: "Tên máy chủ (VD: Ollama Mac)"),
                text: $viewModel.draftName
            )
            .focused($focusedField, equals: .name)
            .onSubmit { viewModel.commitSelectedProviderEdits() }
        }
    }

    var apiKeyRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "settings.ai.apiKeyLabel", defaultValue: "API Key"))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Group {
                    if viewModel.showAPIKey {
                        TextField("sk-...", text: $viewModel.draftAPIKey)
                    } else {
                        SecureField("sk-...", text: $viewModel.draftAPIKey)
                    }
                }
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
                .focused($focusedField, equals: .apiKey)
                .onSubmit { viewModel.commitDraftAPIKey() }

                Button {
                    viewModel.showAPIKey.toggle()
                } label: {
                    Image(systemName: viewModel.showAPIKey ? "eye.slash" : "eye")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    viewModel.showAPIKey
                        ? String(localized: "settings.ai.hideKey", defaultValue: "Ẩn API key")
                        : String(localized: "settings.ai.showKey", defaultValue: "Hiện API key")
                )
            }
        }
    }

    var baseURLRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "settings.ai.baseURLLabel", defaultValue: "Base URL"))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            TextField("https://api.openai.com", text: $viewModel.draftBaseURL)
            #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            #endif
                .focused($focusedField, equals: .baseURL)
                .onSubmit { viewModel.commitSelectedProviderEdits() }
        }
    }

    var exactURLToggleRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $viewModel.draftUseExactRequestURL) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        String(
                            localized: "settings.ai.exactURLTitle",
                            defaultValue: "Dùng chính xác URL yêu cầu"
                        )
                    )
                    .font(.subheadline.weight(.medium))
                    Text(
                        String(
                            localized: "settings.ai.exactURLSubtitle",
                            defaultValue: """
                            Dùng đúng URL đã nhập, không tự động gắn /v1, /chat/completions hoặc /models.
                            """
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .onChange(of: viewModel.draftUseExactRequestURL) { _, _ in
                viewModel.commitSelectedProviderEdits()
            }

            Text(
                String(
                    localized: "settings.ai.exactURLNote",
                    defaultValue: """
                    Các máy chủ tương thích OpenAI mặc định sẽ gắn /v1. \
                    Bật chế độ này nếu bạn muốn gửi chính xác tới URL đã nhập.
                    """
                )
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    func finalRequestURLCard(provider: AIProviderConfig) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(String(localized: "settings.ai.finalRequestURL", defaultValue: "URL yêu cầu cuối cùng"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(
                    copiedURL
                        ? String(localized: "settings.ai.copied", defaultValue: "Đã chép")
                        : String(localized: "settings.ai.copy", defaultValue: "Sao chép")
                ) {
                    copyToPasteboard(viewModel.finalRequestURLPreview)
                    copiedURL = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedURL = false
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            Text(viewModel.finalRequestURLPreview)
                .font(.caption.monospaced())
                .textSelection(.enabled)

            Picker(
                String(localized: "settings.ai.testModel", defaultValue: "Mô hình kiểm tra"),
                selection: $viewModel.selectedTestModelId
            ) {
                Text(
                    String(
                        localized: "settings.ai.autoSelectFirstModel",
                        defaultValue: "Tự động chọn mô hình đầu tiên"
                    )
                )
                .tag(String?.none)
                ForEach(provider.models) { model in
                    Text(model.id).tag(String?.some(model.id))
                }
            }
            .font(.caption)
        }
        .padding(.vertical, 4)
    }

    func modelsActionSection(provider: AIProviderConfig) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(String(localized: "settings.ai.modelsHeader", defaultValue: "Mô hình"))
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button {
                    focusedField = nil
                    Task { await viewModel.fetchModelsForSelectedProvider() }
                } label: {
                    if viewModel.isFetchingModels {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(String(localized: "settings.ai.fetchModels", defaultValue: "Tải mô hình"))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.isFetchingModels || viewModel.draftUseExactRequestURL)

                Button {
                    focusedField = nil
                    Task { await viewModel.testConnectionForSelectedProvider() }
                } label: {
                    if viewModel.isTestingConnection {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(String(localized: "settings.ai.testConnection", defaultValue: "Kiểm tra kết nối"))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.isTestingConnection)
            }

            if let status = viewModel.probeStatusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            if let error = viewModel.probeErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            modelsListContent(provider: provider)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    func modelsListContent(provider: AIProviderConfig) -> some View {
        HStack(spacing: 8) {
            TextField(
                String(localized: "settings.ai.addModelPlaceholder", defaultValue: "Thêm mô hình thủ công..."),
                text: $viewModel.draftManualModelId
            )
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            #endif
            .focused($focusedField, equals: .manualModel)
            .onSubmit { _ = viewModel.addManualModelToSelectedProvider() }

            Button(String(localized: "common.add", defaultValue: "Thêm")) {
                _ = viewModel.addManualModelToSelectedProvider()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(viewModel.draftManualModelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        if provider.models.isEmpty {
            Text(
                String(
                    localized: "settings.ai.noModelsForProvider",
                    defaultValue: "Chưa có mô hình. Nhấn Tải mô hình hoặc thêm thủ công."
                )
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
            ForEach(provider.models) { model in
                HStack(spacing: 8) {
                    Text(model.id)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                    Spacer()
                    Button {
                        viewModel.toggleModelReasoning(modelId: model.id, forProviderId: provider.id)
                    } label: {
                        Image(systemName: "brain")
                            .font(.caption)
                            .foregroundStyle(model.reasoning ? DesignTokens.accent : .secondary.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        model.reasoning
                            ? String(localized: "settings.ai.reasoningEnabled", defaultValue: "Hỗ trợ suy luận: Bật")
                            : String(localized: "settings.ai.reasoningDisabled", defaultValue: "Hỗ trợ suy luận: Tắt")
                    )
                    Button(role: .destructive) {
                        viewModel.removeModel(modelId: model.id, fromProviderId: provider.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    func deleteProviderButton(provider: AIProviderConfig) -> some View {
        Button(role: .destructive) {
            focusedField = nil
            viewModel.deleteProvider(id: provider.id)
        } label: {
            Label(
                String(localized: "settings.ai.deleteProvider", defaultValue: "Xóa nhà cung cấp"),
                systemImage: "trash"
            )
            .frame(maxWidth: .infinity)
        }
    }

    func isPresetMatched(_ preset: AIProviderPreset) -> Bool {
        let current = viewModel.draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let target = preset.baseUrl.lowercased()
        return current == target || current == "\(target)/v1"
    }

    func copyToPasteboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #elseif canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
    }
}
