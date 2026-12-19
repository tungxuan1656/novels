import SwiftUI

struct AIStudyPanelView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var isComposerFocused: Bool
    @State private var showsLearningPlan = false
    @State private var followUp: AIStudyViewModel?
    @State private var showsCompanion = false
    @State private var showsReaderUnitUnlock = false
    @Bindable var viewModel: AIStudyViewModel
    let settingsStore: SettingsStore
    var showsCloseButton = true
    var readerGoal: LearnReaderGoal?
    var onDiscardReaderGoal: (() -> Void)?
    var onOpenSource: ((StudySourcePeekRequest) -> Void)?
    let onClose: () -> Void

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                mainPanel
                if showsCompanion, let followUp {
                    Divider()
                    followUpPanel(followUp)
                        .frame(width: min(420, geometry.size.width * 0.43))
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 850 } action: { showsCompanion = $0 }
        .sheet(isPresented: Binding(
            get: { !showsCompanion && followUp != nil },
            set: {
                if !$0, !showsCompanion {
                    closeFollowUp()
                }
            }
        )) {
            if let followUp {
                followUpPanel(followUp).modifier(LearnFollowUpSheetSize())
            }
        }
        .onDisappear { closeFollowUp() }
        .background(DesignTokens.backgroundWhite)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .task {
            viewModel.ensureBound()
            await viewModel.onPanelOpened()
        }
        .modifier(LearnReaderUnitUnlock(
            isPresented: $showsReaderUnitUnlock, goal: readerGoal, viewModel: viewModel, discard: onDiscardReaderGoal
        ))
        .onChange(of: viewModel.isSelectedSessionTranscriptReady, initial: true) { _, ready in
            guard ready else { return }
            if viewModel.selectedSession?.learning?.started == true {
                onDiscardReaderGoal?()
            } else if let readerGoal {
                showsReaderUnitUnlock = viewModel.applyReaderGoal(readerGoal)
            }
        }
        .sheet(isPresented: $viewModel.showSettingsSheet) {
            viewModel.refreshConfigurationState()
        } content: {
            AIConfigurationSheetView(settingsStore: settingsStore)
        }
        .sheet(isPresented: $showsLearningPlan) {
            if let plan = viewModel.selectedSession?.learning?.plan {
                LearningPlanView(plan: plan)
            }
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
            ),
            presenting: viewModel.pendingSpoilerPassage
        ) { passage in
            Button(String(localized: "ai.spoiler.unlockConfirm", defaultValue: "Bật chế độ Cả quyển sách")) {
                let sessionId = viewModel.selectedSessionId
                Task {
                    guard sessionId == viewModel.selectedSessionId else { return }
                    await viewModel.confirmUnlockSpoilerForPassage(passage)
                }
            }
            Button(String(localized: "common.cancel", defaultValue: "Hủy"), role: .cancel) {
                viewModel.cancelUnlockSpoilerForPassage()
                if readerGoal?.passage != nil {
                    onDiscardReaderGoal?()
                }
            }
        } message: { _ in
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
    var mainPanel: some View {
        let pendingQuestion = viewModel.selectedSession?.learning?.pendingQuestion
        return VStack(spacing: 0) {
            ViewThatFits(in: .vertical) {
                panelChrome.fixedSize(horizontal: false, vertical: true)
                ScrollView { panelChrome }
                    .scrollDismissesKeyboard(.never)
            }
            .layoutPriority(2)
            AIStudyTranscriptListView(
                viewModel: viewModel,
                onOpenSource: onOpenSource,
                onFollowUp: { entryId in
                    Task {
                        if let session = await viewModel.openLearnFollowUp(entryId: entryId) {
                            openFollowUp(session)
                        }
                    }
                }
            )
            .frame(minHeight: pendingQuestion == nil ? 72 : 0)
            if let question = pendingQuestion {
                Divider()
                LearningQuestionDock(
                    question: question,
                    canSubmit: !viewModel.isBusyForTurn && !viewModel.isSelectedSessionReadOnly
                        && viewModel.isSelectedSessionTranscriptReady
                ) { answer in
                    Task { await viewModel.submitLearnAnswer(answer) }
                }
                .id(question.id)
                .layoutPriority(1)
                if viewModel.isStreaming {
                    stopButton.padding(.bottom, DesignTokens.spacing8)
                }
            } else {
                composerArea
            }
        }
    }

    func openFollowUp(_ session: StudySessionSummary) {
        guard followUp?.selectedSessionId != session.id else { return }
        closeFollowUp()
        followUp = AIStudyViewModel(
            pinnedSessionId: session.id,
            sessionKind: .followUp,
            settingsStore: settingsStore,
            epubRepository: viewModel.epubRepository,
            pdfRepository: viewModel.pdfRepository,
            progressStore: viewModel.progressStore
        )
    }

    func closeFollowUp() {
        followUp?.teardown()
        followUp = nil
    }

    func followUpPanel(_ companion: AIStudyViewModel) -> AnyView {
        AnyView(VStack(spacing: 0) {
            HStack {
                Text(String(localized: "learn.followUp", defaultValue: "Hỏi thêm về đoạn này"))
                    .font(.headline)
                Spacer()
                Button(String(localized: "common.close", defaultValue: "Đóng"), action: closeFollowUp)
                    .buttonStyle(.borderless)
            }
            .padding(DesignTokens.spacing12)
            Divider()
            AIStudyPanelView(
                viewModel: companion,
                settingsStore: settingsStore,
                showsCloseButton: false,
                onClose: closeFollowUp
            )
            .onChange(of: companion.didDeletePinnedSession) { _, deleted in
                if deleted {
                    closeFollowUp()
                }
            }
            .id(companion.ownerId)
        })
    }

    var panelChrome: some View {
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
        }
    }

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

            if let plan = viewModel.selectedSession?.learning?.plan {
                Button {
                    showsLearningPlan = true
                } label: {
                    Label(
                        String(
                            localized: "learn.plan.position",
                            defaultValue: "Kế hoạch học · \(plan.current + 1)/\(plan.topics.count)"
                        ),
                        systemImage: "list.bullet.rectangle"
                    )
                    .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.borderless)
            }
        }
    }

    var composerPlaceholder: String {
        if viewModel.sessionKind == .learn {
            return viewModel.selectedSession?.learning?.started == true
                ? String(localized: "learn.continue.placeholder", defaultValue: "Bạn muốn học tiếp phần nào?")
                : String(
                    localized: "learn.goal.placeholder",
                    defaultValue: "Bạn muốn học gì? Nêu chương, trang hoặc chủ đề…"
                )
        }
        return viewModel.hasActiveBookAttachment
            ? String(localized: "ai.composer.placeholder", defaultValue: "Hỏi AI về cuốn sách...")
            : String(localized: "ai.composer.standalonePlaceholder", defaultValue: "Nhập câu hỏi cho AI...")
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
                        if readerGoal?.passage != nil {
                            onDiscardReaderGoal?()
                        }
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
                    composerPlaceholder,
                    text: $viewModel.draftText,
                    axis: .vertical
                )
                .lineLimit(1 ... (dynamicTypeSize.isAccessibilitySize ? 2 : 5))
                .font(.body)
                .textFieldStyle(.plain)
                .focused($isComposerFocused)
                .padding(.leading, DesignTokens.spacing16)
                .padding(.vertical, DesignTokens.spacing12)
                .frame(minHeight: 44)
                .disabled(viewModel.isStreaming || viewModel.isSelectedSessionReadOnly)
                .accessibilityIdentifier("aiComposerTextField")

                if viewModel.isStreaming {
                    stopButton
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
