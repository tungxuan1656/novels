import SwiftUI

struct AIStudyPanelView: View {
    @Bindable var viewModel: AIStudyViewModel
    let settingsStore: SettingsStore
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            panelHeader
            Divider()
            controlsStrip
            Divider()
            bannersSection
            AIStudyTranscriptListView(viewModel: viewModel)
            Divider()
            composerArea
        }
        .background(DesignTokens.backgroundWhite)
        .task {
            await viewModel.onPanelOpened()
        }
        .sheet(isPresented: $viewModel.showSettingsSheet) {
            viewModel.refreshConfigurationState()
        } content: {
            AISettingsView(settingsStore: settingsStore)
        }
        .alert(
            String(localized: "ai.consent.title", defaultValue: "Gửi nội dung sách tới nhà cung cấp AI?"),
            isPresented: $viewModel.showOutboundConsentAlert
        ) {
            Button(String(localized: "ai.consent.confirm", defaultValue: "Đồng ý & Gửi")) {
                Task { await viewModel.acceptOutboundConsentAndContinue() }
            }
            Button(String(localized: "common.cancel", defaultValue: "Hủy"), role: .cancel) {
                viewModel.cancelOutboundConsent()
            }
        } message: {
            if let provider = viewModel.outboundConsentProvider {
                Text(
                    String(
                        localized: "ai.consent.message",
                        defaultValue: """
                        Câu hỏi, đoạn trích đã chọn, lịch sử hội thoại trong phiên và các phần sách mà AI đọc qua \
                        công cụ sẽ được gửi tới \(provider.name) (\(provider
                            .finalChatCompletionsURLString)). Bạn có muốn tiếp tục không?
                        """
                    )
                )
            }
        }
        .alert(
            String(localized: "ai.spoiler.unlockTitle", defaultValue: "Đoạn trích ở phần chưa đọc"),
            isPresented: Binding(
                get: { viewModel.pendingSpoilerPassage != nil },
                set: {
                    if !$0 {
                        viewModel.cancelUnlockSpoilerForPassage()
                    }
                }
            )
        ) {
            Button(String(localized: "ai.spoiler.unlockConfirm", defaultValue: "Bật chế độ Cả quyển sách")) {
                viewModel.confirmUnlockSpoilerForPassage()
            }
            Button(String(localized: "common.cancel", defaultValue: "Hủy"), role: .cancel) {
                viewModel.cancelUnlockSpoilerForPassage()
            }
        } message: {
            Text(
                String(
                    localized: "ai.spoiler.unlockMessage",
                    defaultValue: "Đoạn bạn chọn nằm sau vị trí đọc đã lưu. Tắt chống tiết lộ để hỏi AI về đoạn này?"
                )
            )
        }
        .alert(
            String(localized: "ai.session.deleteTitle", defaultValue: "Xóa phiên học này?"),
            isPresented: $viewModel.showDeleteSessionConfirm
        ) {
            Button(String(localized: "common.delete", defaultValue: "Xóa"), role: .destructive) {
                Task { await viewModel.deleteSelectedSession() }
            }
            Button(String(localized: "common.cancel", defaultValue: "Hủy"), role: .cancel) {}
        } message: {
            Text(
                String(
                    localized: "ai.session.deleteMessage",
                    defaultValue: "Toàn bộ hội thoại và câu hỏi trắc nghiệm trong phiên này sẽ bị xóa vĩnh viễn."
                )
            )
        }
        .accessibilityIdentifier("aiStudyPanel")
    }
}

private extension AIStudyPanelView {
    var panelHeader: some View {
        HStack(spacing: DesignTokens.spacing8) {
            Menu {
                ForEach(viewModel.sessions) { session in
                    Button {
                        Task { await viewModel.selectSession(session.id) }
                    } label: {
                        HStack {
                            Text(session.title)
                            if session.id == viewModel.selectedSessionId {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                Divider()
                Button {
                    Task { await viewModel.createNewSession() }
                } label: {
                    Label(
                        String(localized: "ai.session.new", defaultValue: "Phiên mới"),
                        systemImage: "plus"
                    )
                }
                .disabled(
                    viewModel.isBookDeleted
                        || viewModel.isBookRevisionStale
                        || viewModel.isStreaming
                        || viewModel.isBooting
                        || viewModel.isCreatingSession
                )
                if viewModel.selectedSessionId != nil {
                    Button(role: .destructive) {
                        viewModel.showDeleteSessionConfirm = true
                    } label: {
                        Label(
                            String(localized: "ai.session.delete", defaultValue: "Xóa phiên hiện tại"),
                            systemImage: "trash"
                        )
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(DesignTokens.accent)
                    Text(
                        viewModel.selectedSession?.title
                            ?? String(localized: "ai.panel.title", defaultValue: "Trợ lý học tập AI")
                    )
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(viewModel.isStreaming || viewModel.isCreatingSession)
            .accessibilityIdentifier("aiSessionMenu")

            Spacer()

            Button {
                viewModel.showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.subheadline)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "settings.title", defaultValue: "Cài đặt AI"))
            .accessibilityIdentifier("aiPanelSettingsButton")

            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "common.close", defaultValue: "Đóng"))
            .accessibilityIdentifier("aiPanelCloseButton")
        }
        .padding(.horizontal, DesignTokens.spacing12)
        .padding(.vertical, DesignTokens.spacing8)
    }

    var controlsStrip: some View {
        VStack(spacing: DesignTokens.spacing8) {
            HStack(spacing: DesignTokens.spacing8) {
                Toggle(isOn: $viewModel.spoilerGuardEnabled) {
                    Label(
                        viewModel.spoilerGuardEnabled
                            ? String(localized: "ai.spoiler.guarded", defaultValue: "Chỉ tới vị trí đã đọc")
                            : String(localized: "ai.spoiler.wholeBook", defaultValue: "Cả quyển sách"),
                        systemImage: viewModel.spoilerGuardEnabled ? "eye.slash" : "book"
                    )
                    .font(.caption.weight(.medium))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(viewModel.isStreaming || viewModel.isSelectedSessionReadOnly)
                .accessibilityIdentifier("aiSpoilerGuardToggle")

                Menu {
                    ForEach(viewModel.supportedThinkingLevels) { level in
                        Button {
                            viewModel.setThinkingLevel(level)
                        } label: {
                            HStack {
                                Text(level.displayName)
                                if level == viewModel.thinkingLevel {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "brain")
                            .font(.caption2)
                        Text(viewModel.thinkingLevel.displayName)
                            .font(.caption2.weight(.medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        viewModel.thinkingLevel == .off
                            ? Color.secondary.opacity(0.1)
                            : DesignTokens.accent.opacity(0.16),
                        in: Capsule()
                    )
                }
                .disabled(
                    viewModel.isStreaming
                        || viewModel.isSelectedSessionReadOnly
                        || viewModel.supportedThinkingLevels.count <= 1
                )
                .accessibilityLabel(String(localized: "ai.thinking.menuLabel", defaultValue: "Mức suy luận"))
                .accessibilityIdentifier("aiThinkingLevelMenu")
            }

            Picker(
                String(localized: "ai.preset.label", defaultValue: "Chế độ học"),
                selection: $viewModel.selectedPreset
            ) {
                ForEach(StudyPromptPresetID.allCases) { preset in
                    Text(preset.shortName).tag(preset)
                }
            }
            .pickerStyle(.segmented)
            .disabled(viewModel.isStreaming || viewModel.isSelectedSessionReadOnly)
            .accessibilityIdentifier("aiPresetPicker")
        }
        .padding(.horizontal, DesignTokens.spacing12)
        .padding(.vertical, DesignTokens.spacing8)
    }

    @ViewBuilder
    var bannersSection: some View {
        if !viewModel.isProviderConfigured {
            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .foregroundStyle(.orange)
                Text(
                    String(
                        localized: "ai.unconfigured.banner",
                        defaultValue: "Chưa cấu hình API key hoặc máy chủ AI."
                    )
                )
                .font(.caption)
                Spacer()
                Button(String(localized: "ai.unconfigured.configure", defaultValue: "Cài đặt")) {
                    viewModel.showSettingsSheet = true
                }
                .font(.caption.weight(.semibold))
            }
            .padding(DesignTokens.spacing8)
            .background(Color.orange.opacity(0.12))
            .accessibilityIdentifier("aiUnconfiguredBanner")
        }

        if viewModel.isSelectedSessionReadOnly {
            HStack(spacing: 8) {
                Image(systemName: "lock.doc")
                    .foregroundStyle(.secondary)
                Text(
                    String(
                        localized: "ai.readOnly.banner",
                        defaultValue: "Phiên thuộc bản sách cũ (chỉ xem)."
                    )
                )
                .font(.caption)
                Spacer()
                if !viewModel.isBookDeleted {
                    Button(String(localized: "ai.session.new", defaultValue: "Phiên mới")) {
                        Task { await viewModel.createNewSession() }
                    }
                    .font(.caption.weight(.semibold))
                }
            }
            .padding(DesignTokens.spacing8)
            .background(Color.secondary.opacity(0.12))
            .accessibilityIdentifier("aiReadOnlyBanner")
        }

        if viewModel.isSessionInterrupted, !viewModel.isStreaming, !viewModel.isSelectedSessionReadOnly {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.arrow.trianglehead.counterclockwise")
                    .foregroundStyle(.orange)
                Text(
                    String(
                        localized: "ai.interrupted.banner",
                        defaultValue: "Lượt trước bị gián đoạn."
                    )
                )
                .font(.caption)
                Spacer()
                Button(String(localized: "common.retry", defaultValue: "Thử lại")) {
                    Task { await viewModel.retryInterruptedTurn() }
                }
                .font(.caption.weight(.semibold))
                Button(String(localized: "ai.interrupted.dismiss", defaultValue: "Bỏ qua")) {
                    viewModel.dismissInterruptedBanner()
                }
                .font(.caption)
            }
            .padding(DesignTokens.spacing8)
            .background(Color.orange.opacity(0.12))
            .accessibilityIdentifier("aiInterruptedBanner")
        }

        if let error = viewModel.errorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(error)
                    .font(.caption)
                    .lineLimit(3)
                Spacer()
                Button(String(localized: "common.close", defaultValue: "Đóng")) {
                    viewModel.errorMessage = nil
                }
                .font(.caption)
            }
            .padding(DesignTokens.spacing8)
            .background(Color.red.opacity(0.12))
        }
    }

    var composerArea: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
            if let passage = viewModel.attachedPassage {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            String(localized: "ai.passage.attached", defaultValue: "Đoạn trích đính kèm")
                        )
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(DesignTokens.accent)
                        Text(passage.text)
                            .font(.caption)
                            .lineLimit(2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        viewModel.removeAttachedPassage()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
                .background(DesignTokens.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(alignment: .bottom, spacing: DesignTokens.spacing8) {
                TextField(
                    String(localized: "ai.composer.placeholder", defaultValue: "Hỏi AI về cuốn sách..."),
                    text: $viewModel.draftText,
                    axis: .vertical
                )
                .lineLimit(1 ... 5)
                .textFieldStyle(.roundedBorder)
                .disabled(viewModel.isStreaming || viewModel.isSelectedSessionReadOnly)
                .accessibilityIdentifier("aiComposerTextField")

                if viewModel.isStreaming {
                    Button {
                        Task { await viewModel.stopStreaming() }
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "ai.composer.stop", defaultValue: "Dừng"))
                    .accessibilityIdentifier("aiStopButton")
                } else {
                    Button {
                        Task { await viewModel.sendDraft() }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .foregroundStyle(viewModel.canSendDraft ? DesignTokens.accent : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.canSendDraft)
                    .accessibilityLabel(String(localized: "ai.composer.send", defaultValue: "Gửi"))
                    .accessibilityIdentifier("aiSendButton")
                }
            }
        }
        .padding(DesignTokens.spacing12)
    }
}
