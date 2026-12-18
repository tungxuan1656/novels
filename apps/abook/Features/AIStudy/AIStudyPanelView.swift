import SwiftUI

struct AIStudyPanelView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var isComposerFocused: Bool
    @Bindable var viewModel: AIStudyViewModel
    let settingsStore: SettingsStore
    var showsCloseButton = true
    var onOpenSource: ((StudySourcePeekRequest) -> Void)?
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: DesignTokens.spacing8) {
                panelHeader
                controlsStrip
            }
            .padding(.horizontal, DesignTokens.sidePadding)
            .padding(
                .top,
                showsCloseButton && horizontalSizeClass == .compact ? DesignTokens.spacing24 : DesignTokens.spacing8
            )
            .padding(.bottom, DesignTokens.spacing12)
            .background(DesignTokens.surface)
            Divider()
            bannersSection
            AIStudyTranscriptListView(viewModel: viewModel, onOpenSource: onOpenSource)
            composerArea
        }
        .background(DesignTokens.backgroundWhite)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .task {
            await viewModel.onPanelOpened()
        }
        .sheet(isPresented: $viewModel.showSettingsSheet) {
            viewModel.refreshConfigurationState()
        } content: {
            AIConfigurationSheetView(settingsStore: settingsStore)
        }
        .sheet(isPresented: $viewModel.showAttachBookSheet) {
            BookAttachmentPickerSheet(
                epubRepository: viewModel.epubRepository,
                pdfRepository: viewModel.pdfRepository,
                excludedBookKeys: viewModel.attachedBookKeys
            ) { item in
                Task { await viewModel.attachBook(item) }
            }
        }
        .alert(
            attachmentMutationAlertTitle,
            isPresented: Binding(
                get: { viewModel.pendingAttachmentMutation != nil },
                set: {
                    if !$0 {
                        viewModel.cancelPendingAttachmentMutation()
                    }
                }
            )
        ) {
            Button(attachmentMutationConfirmLabel) {
                let capturedMutation = viewModel.pendingAttachmentMutation
                let capturedSession = viewModel.selectedSession
                Task {
                    await viewModel.confirmPendingAttachmentMutation(
                        capturedMutation,
                        expectedSession: capturedSession
                    )
                }
            }
            Button(String(localized: "common.cancel", defaultValue: "Hủy"), role: .cancel) {
                viewModel.cancelPendingAttachmentMutation()
            }
        } message: {
            Text(attachmentMutationAlertMessage)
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
                Task { await viewModel.confirmUnlockSpoilerForPassage() }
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
    var controlsStrip: some View {
        let scopeLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DesignTokens.spacing8))
            : AnyLayout(HStackLayout(spacing: DesignTokens.spacing8))
        return VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
            scopeLayout {
                if viewModel.selectedSession == nil, !viewModel.isStandaloneMode {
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
                    .controlSize(.small)
                    .tint(DesignTokens.accent)
                    .disabled(viewModel.isStreaming || viewModel.isSelectedSessionReadOnly)
                    .accessibilityIdentifier("aiSpoilerGuardToggle")
                } else {
                    Label(
                        viewModel.attachmentStatuses.isEmpty
                            ? String(localized: "conversations.badge.standalone", defaultValue: "Hội thoại độc lập")
                            : String(
                                localized: "ai.attachment.bookCount",
                                defaultValue: "\(viewModel.attachmentStatuses.count) sách đính kèm"
                            ),
                        systemImage: viewModel.attachmentStatuses.isEmpty ? "bubble.left" : "books.vertical"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                    if viewModel.canAttachMoreBooks {
                        Button {
                            viewModel.showAttachBookSheet = true
                        } label: {
                            Label(
                                String(localized: "ai.attachment.addShort", defaultValue: "Thêm sách"),
                                systemImage: "plus"
                            )
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(DesignTokens.accent.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(DesignTokens.accent)
                        .disabled(viewModel.isStreaming || viewModel.isUpdatingAttachment)
                        .accessibilityIdentifier("aiAddBookButton")
                    }
                    if !dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: 0)
                    }
                }

                Menu {
                    ForEach(AIThinkingLevel.allCases) { level in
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
                    .foregroundStyle(.primary)
                    .padding(.horizontal, DesignTokens.spacing8)
                    .padding(.vertical, 6)
                    .background(.primary.opacity(0.06), in: Capsule())
                    .frame(minHeight: 32)
                    .contentShape(.rect)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .tint(.primary)
                .disabled(viewModel.isStreaming || viewModel.isSelectedSessionReadOnly)
                .accessibilityLabel(String(localized: "ai.thinking.menuLabel", defaultValue: "Mức suy luận"))
                .accessibilityIdentifier("aiThinkingLevelMenu")
            }

            if !viewModel.attachmentStatuses.isEmpty {
                attachedBooksStrip
            }

            if dynamicTypeSize.isAccessibilitySize {
                presetPicker.pickerStyle(.menu)
            } else {
                presetPicker.pickerStyle(.segmented)
            }
        }
    }

    var presetPicker: some View {
        Picker(
            String(localized: "ai.preset.label", defaultValue: "Chế độ học"),
            selection: $viewModel.selectedPreset
        ) {
            ForEach(StudyPromptPresetID.allCases) { preset in
                Text(preset.shortName).tag(preset)
            }
        }
        .disabled(viewModel.isStreaming || viewModel.isSelectedSessionReadOnly)
        .accessibilityIdentifier("aiPresetPicker")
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
            .modifier(StudyBannerStyle(color: .orange))
            .accessibilityIdentifier("aiUnconfiguredBanner")
        }

        if let missingAtt = viewModel.attachmentStatuses.compactMap({ status -> BookAttachment? in
            if case let .missingBook(att) = status {
                return att
            }
            return nil
        }).first {
            HStack(spacing: 8) {
                Image(systemName: "book.closed")
                    .foregroundStyle(.secondary)
                Text(
                    String(
                        localized: "ai.missingBook.banner",
                        defaultValue: "Sách không còn trên máy (chỉ xem)."
                    )
                )
                .font(.caption)
                Spacer()
                Button(String(localized: "ai.attachment.detachShort", defaultValue: "Gỡ đính kèm")) {
                    viewModel.requestDetachBook(missingAtt)
                }
                .font(.caption.weight(.semibold))
                .disabled(viewModel.isStreaming || viewModel.isUpdatingAttachment)
            }
            .modifier(StudyBannerStyle(color: .secondary))
            .accessibilityIdentifier("aiMissingBookBanner")
        } else if viewModel.isSelectedSessionReadOnly {
            HStack(spacing: 8) {
                Image(systemName: "lock.doc")
                    .foregroundStyle(.secondary)
                Text(
                    !viewModel.isStandaloneMode && viewModel.isBookRevisionStale
                        ? String(
                            localized: "ai.readOnly.staleReaderBanner",
                            defaultValue: """
                            Sách đã cập nhật bản mới — mở lại sách từ Thư viện hoặc tiếp tục ở tab Hội thoại.
                            """
                        )
                        : String(
                            localized: "ai.readOnly.banner",
                            defaultValue: "Phiên thuộc bản sách cũ (chỉ xem)."
                        )
                )
                .font(.caption)
                Spacer()
                if viewModel.canUpgradeStaleAttachmentInPlace {
                    Button(String(localized: "ai.attachment.upgrade", defaultValue: "Cập nhật bản mới")) {
                        viewModel.requestUpgradeAttachment()
                    }
                    .font(.caption.weight(.semibold))
                    .disabled(viewModel.isStreaming || viewModel.isUpdatingAttachment)
                }
                if !viewModel.isStandaloneMode, !viewModel.isBookDeleted {
                    Button(String(localized: "ai.session.new", defaultValue: "Phiên mới")) {
                        Task { await viewModel.createNewSession() }
                    }
                    .font(.caption.weight(.semibold))
                }
            }
            .modifier(StudyBannerStyle(color: .secondary))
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
            .modifier(StudyBannerStyle(color: .orange))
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
            .modifier(StudyBannerStyle(color: .red))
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
                        if let note = passage.noteText, !note.isEmpty {
                            Text(note)
                                .font(.caption2)
                                .lineLimit(1)
                                .foregroundStyle(.primary)
                        }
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
                .padding(DesignTokens.spacing12)
                .background(DesignTokens.accent.opacity(0.10), in: .rect(cornerRadius: DesignTokens.radiusMedium))
            }

            HStack(alignment: .bottom, spacing: DesignTokens.spacing4) {
                TextField(
                    viewModel.hasActiveBookAttachment
                        ? String(localized: "ai.composer.placeholder", defaultValue: "Hỏi AI về cuốn sách...")
                        : String(
                            localized: "ai.composer.standalonePlaceholder",
                            defaultValue: "Nhập câu hỏi cho AI..."
                        ),
                    text: $viewModel.draftText,
                    axis: .vertical
                )
                .lineLimit(1 ... 5)
                .font(.body)
                .textFieldStyle(.plain)
                .focused($isComposerFocused)
                .padding(.leading, DesignTokens.spacing16)
                .padding(.vertical, DesignTokens.spacing12)
                .frame(minHeight: 44)
                .disabled(viewModel.isStreaming || viewModel.isSelectedSessionReadOnly)
                .accessibilityIdentifier("aiComposerTextField")

                if viewModel.isStreaming {
                    Button {
                        Task { await viewModel.stopStreaming() }
                    } label: {
                        panelActionIcon("stop.fill", background: DesignTokens.error, foreground: .white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "ai.composer.stop", defaultValue: "Dừng"))
                    .accessibilityIdentifier("aiStopButton")
                } else {
                    Button {
                        Task { await viewModel.sendDraft() }
                    } label: {
                        panelActionIcon(
                            "arrow.up",
                            background: viewModel.canSendDraft ? DesignTokens.accent : .primary.opacity(0.08),
                            foreground: viewModel.canSendDraft ? .white : .secondary
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.canSendDraft)
                    .accessibilityLabel(String(localized: "ai.composer.send", defaultValue: "Gửi"))
                    .accessibilityIdentifier("aiSendButton")
                }
            }
            .padding(DesignTokens.spacing4)
            .background(DesignTokens.surface, in: .rect(cornerRadius: DesignTokens.radiusSheet))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.radiusSheet)
                    .strokeBorder(isComposerFocused ? DesignTokens.accent : DesignTokens.border)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, DesignTokens.sidePadding)
        .padding(.vertical, DesignTokens.spacing8)
    }
}

private struct StudyBannerStyle: ViewModifier {
    let color: Color

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .padding(DesignTokens.spacing12)
            .background(color.opacity(0.12), in: .rect(cornerRadius: DesignTokens.radiusMedium))
            .padding(.horizontal, DesignTokens.sidePadding)
            .padding(.top, DesignTokens.spacing8)
    }
}
