import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

struct AIProviderEditorSection: View {
    @Bindable var viewModel: AISettingsViewModel
    let provider: AIProviderConfig
    @FocusState private var focusedField: Field?
    @State private var copiedURL = false
    @State private var showModelsList = false

    private enum Field: Hashable {
        case name
        case apiKey
        case baseURL
        case manualModel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            presetSelectorRow
            providerNameRow
            apiKeyRow
            baseURLRow
            exactURLToggleRow
            finalRequestURLCard
            modelsActionBlock
            Toggle(
                String(localized: "settings.ai.requiresKey", defaultValue: "Yêu cầu API key"),
                isOn: $viewModel.draftRequiresAPIKey
            )
            .onChange(of: viewModel.draftRequiresAPIKey) { _, _ in
                viewModel.commitSelectedProviderEdits()
            }
            Divider()
            deleteProviderButton
        }
        .padding(.vertical, 8)
        .onChange(of: focusedField) { previous, _ in
            if previous == .apiKey {
                viewModel.commitDraftAPIKey(forProviderId: provider.id)
            } else if previous == .name {
                viewModel.commitSelectedProviderName()
            } else if previous == .baseURL {
                viewModel.commitSelectedProviderEdits()
            }
        }
    }
}

private extension AIProviderEditorSection {
    var presetSelectorRow: some View {
        HStack(spacing: 8) {
            Text(String(localized: "settings.ai.providerType", defaultValue: "Loại"))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer()
            ForEach(AIProviderPreset.all) { preset in
                let matched = isPresetMatched(preset)
                Button {
                    focusedField = nil
                    viewModel.applyPreset(preset)
                } label: {
                    Text(preset.name)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(
                            matched ? DesignTokens.accent.opacity(0.16) : Color.secondary.opacity(0.08),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .stroke(
                                    matched ? DesignTokens.accent : Color.secondary.opacity(0.25),
                                    lineWidth: 1
                                )
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    var providerNameRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "settings.ai.providerName", defaultValue: "Tên nhà cung cấp"))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            TextField(
                String(localized: "settings.ai.serverName", defaultValue: "VD: OpenAI Cá nhân, Ollama Mac"),
                text: $viewModel.draftName
            )
            .textFieldStyle(.roundedBorder)
            .focused($focusedField, equals: .name)
            .onSubmit { viewModel.commitSelectedProviderName() }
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
                .textFieldStyle(.roundedBorder)
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                #endif
                    .focused($focusedField, equals: .apiKey)
                    .onSubmit { viewModel.commitDraftAPIKey(forProviderId: provider.id) }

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
                .textFieldStyle(.roundedBorder)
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
        VStack(alignment: .leading, spacing: 4) {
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
                            defaultValue: "Không tự động gắn /v1, /chat/completions hoặc /models."
                        )
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
            .onChange(of: viewModel.draftUseExactRequestURL) { _, _ in
                viewModel.commitSelectedProviderEdits()
            }
        }
    }

    var finalRequestURLCard: some View {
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

            if !provider.models.isEmpty {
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
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    var modelsActionBlock: some View {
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

            modelsListContent
        }
    }

    @ViewBuilder
    var modelsListContent: some View {
        if provider.models.isEmpty {
            Text(
                String(
                    localized: "settings.ai.noModelsForProvider",
                    defaultValue: "Chưa có mô hình. Nhấn Tải mô hình để lấy từ /models hoặc nhập thủ công."
                )
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
            DisclosureGroup(
                String(
                    localized: "settings.ai.loadedModelsList",
                    defaultValue: "Danh sách mô hình (\(provider.models.count))"
                ),
                isExpanded: $showModelsList
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(provider.models) { model in
                        HStack {
                            Text(model.id)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                            Spacer()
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
                .padding(.top, 4)
            }
            .font(.caption.weight(.medium))
        }

        HStack(spacing: 8) {
            TextField(
                String(localized: "settings.ai.addModelPlaceholder", defaultValue: "Thêm mô hình thủ công..."),
                text: $viewModel.draftManualModelId
            )
            .textFieldStyle(.roundedBorder)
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
    }

    var deleteProviderButton: some View {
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
        .buttonStyle(.bordered)
    }

    func isPresetMatched(_ preset: AIProviderPreset) -> Bool {
        let current = viewModel.draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let openAIBase = AIProviderPreset.openAI.baseUrl.lowercased()
        let isOpenAI = current == openAIBase || current == "\(openAIBase)/v1"
        return preset.id == AIProviderPreset.openAI.id ? isOpenAI : !isOpenAI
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
