import SwiftUI

struct AIStudyPanelView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(iOS)
    @State private var isComposerFocused = false
    #else
    @FocusState private var isComposerFocused: Bool
    #endif
    @State var showsLearningPlan = false
    @State var showsSources = false
    @State private var answerDraft = LearningAnswerDraft()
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
                mainPanel(height: geometry.size.height)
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
        .presentationDetents(viewModel.sessionKind == .learn || dynamicTypeSize.isAccessibilitySize
            ? [.large] : [.medium, .large])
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
        .sheet(isPresented: $showsSources) {
            sourcesSheet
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
    func mainPanel(height: CGFloat) -> some View {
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
                isComposerFocused: isComposerFocused,
                onDismissKeyboard: { isComposerFocused = false },
                onFollowUp: { entryId in
                    Task {
                        if let session = await viewModel.openLearnFollowUp(entryId: entryId) {
                            openFollowUp(session)
                        }
                    }
                }
            )
            .frame(minHeight: viewModel.visibleLearnQuestion == nil ? 72 : 0)
            if let question = viewModel.visibleLearnQuestion {
                LearningQuestionDock(
                    question: question,
                    draft: $answerDraft,
                    canSubmit: !viewModel.isBusyForTurn && !viewModel.isSelectedSessionReadOnly,
                    maxOptionsHeight: height * 0.5
                ) { answer in
                    Task { await viewModel.submitLearnAnswer(answer) }
                }
                .id(question.id)
                .layoutPriority(1)
            } else if viewModel.sessionKind == .learn, viewModel.isStreaming, pendingQuestion != nil {
                HStack {
                    Text(String(localized: "learn.answer.waiting", defaultValue: "Đang xem câu trả lời…"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    stopButton
                }
                .padding(.horizontal, DesignTokens.sidePadding)
            } else if pendingQuestion == nil {
                composerArea
            }
        }
        .onChange(of: pendingQuestion?.id) { _, _ in
            answerDraft = LearningAnswerDraft()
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
            panelHeader
                .padding(.horizontal, DesignTokens.sidePadding)
                .padding(.top, showsCloseButton && horizontalSizeClass == .compact ? DesignTokens.spacing12 : 0)
                .padding(.bottom, DesignTokens.spacing4)
                .background(DesignTokens.surface)
            Divider()
            bannersSection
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
                composerField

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

    @ViewBuilder
    var composerField: some View {
        #if os(iOS)
        Text(verbatim: "\(viewModel.draftText) ")
            .font(.body)
            .lineLimit(1 ... (dynamicTypeSize.isAccessibilitySize ? 2 : 5))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, DesignTokens.spacing12)
            .hidden()
            .accessibilityHidden(true)
            .overlay(alignment: .leading) {
                StudyComposerTextView(
                    text: $viewModel.draftText, isEditing: $isComposerFocused, label: composerPlaceholder
                )
            }
            .overlay(alignment: .leading) {
                if viewModel.draftText.isEmpty {
                    Text(composerPlaceholder)
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, DesignTokens.spacing4)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, DesignTokens.spacing12)
            .disabled(viewModel.isStreaming || viewModel.isSelectedSessionReadOnly)
        #else
        TextField(composerPlaceholder, text: $viewModel.draftText, axis: .vertical)
            .lineLimit(1 ... 5)
            .font(.body)
            .textFieldStyle(.plain)
            .focused($isComposerFocused)
            .padding(.leading, DesignTokens.spacing16)
            .padding(.vertical, DesignTokens.spacing12)
            .frame(minHeight: 44)
            .disabled(viewModel.isStreaming || viewModel.isSelectedSessionReadOnly)
            .accessibilityIdentifier("aiComposerTextField")
        #endif
    }
}
