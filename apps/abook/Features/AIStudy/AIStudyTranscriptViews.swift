// swiftlint:disable switch_case_alignment
import SwiftUI

struct AIStudyTranscriptListView: View {
    @Bindable var viewModel: AIStudyViewModel
    var onOpenSource: ((StudySourcePeekRequest) -> Void)?
    var onFollowUp: ((Int) -> Void)?
    @State private var isPinnedToBottom = true
    @State private var hasUnreadStreamingOutput = false

    private var quizPlacement: StudyTranscriptQuizPlacement {
        StudyTranscriptQuizPlacement.build(
            items: viewModel.transcriptItems,
            durableQuizzes: viewModel.quizzes,
            liveQuizzes: viewModel.pendingLiveQuizzes,
            hasMoreOlderTranscript: viewModel.hasMoreOlderTranscript
        )
    }

    private var lessonPlacement: StudyTranscriptLessonPlacement {
        StudyTranscriptLessonPlacement.build(
            items: viewModel.transcriptItems,
            durableProposals: viewModel.lessonProposals
        )
    }

    private var isEmptyTranscript: Bool {
        viewModel.transcriptItems.isEmpty
            && !viewModel.isStreaming
            && quizPlacement.fallbackQuizzes.isEmpty
            && quizPlacement.liveQuizzes.isEmpty
    }

    var body: some View {
        ScrollViewReader { proxy in
            let placement = quizPlacement
            let lessons = lessonPlacement
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DesignTokens.spacing12) {
                    if viewModel.hasMoreOlderTranscript {
                        loadOlderButton(proxy: proxy)
                    }

                    if viewModel.isBooting || viewModel.isLoadingTranscript {
                        loadingIndicator
                    } else if isEmptyTranscript {
                        emptyPromptView
                    }

                    ForEach(viewModel.transcriptItems) { item in
                        if let answerId = item.learnAnswerId,
                           let question = viewModel.selectedSession?.learning?.questions
                           .first(where: { $0.id == answerId })
                        { // swiftlint:disable:this opening_brace
                            LearningAnswerCard(question: question).id(item.id)
                        } else {
                            transcriptRow(item).id(item.id)
                        }
                        if viewModel.sessionKind == .learn, item.kind == .assistant,
                           !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           item.errorMessage == nil, let onFollowUp
                        { // swiftlint:disable:this opening_brace
                            Button {
                                onFollowUp(item.id)
                            } label: {
                                Label(
                                    String(localized: "learn.followUp", defaultValue: "Hỏi thêm về đoạn này"),
                                    systemImage: "bubble.left.and.text.bubble.right"
                                )
                                .font(.subheadline)
                            }
                            .buttonStyle(.borderless)
                            .disabled(viewModel.isStreaming || viewModel.isCreatingSession)
                        }
                        if let anchoredQuiz = placement.anchoredByItemId[item.id] {
                            quizCard(anchoredQuiz)
                        }
                        if let anchoredProposal = lessons.anchoredByItemId[item.id] {
                            GuidedLessonProposalCard(
                                proposal: anchoredProposal,
                                isSaved: viewModel.savedProposalKeys.contains(anchoredProposal.id),
                                canSave: viewModel.canSaveLessonProposal(anchoredProposal),
                                errorMessage: viewModel.proposalSaveErrors[anchoredProposal.id],
                                onSave: { viewModel.saveLessonProposal(anchoredProposal) }
                            )
                        }
                    }

                    ForEach(placement.fallbackQuizzes) { quiz in
                        quizCard(quiz)
                    }

                    ForEach(placement.liveQuizzes) { quiz in
                        quizCard(quiz)
                    }

                    if viewModel.isStreaming {
                        streamingBubble
                            .id("streaming-anchor")
                    }

                    Color.clear
                        .frame(height: 1)
                        .id("bottom-anchor")
                }
                .padding(.horizontal, DesignTokens.sidePadding)
                .padding(.vertical, DesignTokens.spacing12)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                let maxOffsetY = max(0, geometry.contentSize.height - geometry.containerSize.height)
                let currentOffsetY = geometry.contentOffset.y + geometry.contentInsets.top
                return (maxOffsetY - currentOffsetY) <= 44
            } action: { _, nearBottom in
                isPinnedToBottom = nearBottom
                if nearBottom {
                    hasUnreadStreamingOutput = false
                }
            }
            .onChange(of: viewModel.isStreaming) { wasStreaming, nowStreaming in
                if !wasStreaming && nowStreaming {
                    isPinnedToBottom = true
                    hasUnreadStreamingOutput = false
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
            .onChange(of: viewModel.streamingText) { _, _ in
                handleStreamingUpdate(proxy: proxy)
            }
            .onChange(of: viewModel.streamingThinking) { _, _ in
                handleStreamingUpdate(proxy: proxy)
            }
            .onChange(of: viewModel.pendingLiveQuizzes.count) { _, _ in
                handleStreamingUpdate(proxy: proxy)
            }
            .overlay(alignment: .bottomTrailing) {
                if showJumpToBottomButton {
                    jumpToBottomButton(proxy: proxy)
                        .padding(DesignTokens.spacing12)
                }
            }
        }
    }

    private var showJumpToBottomButton: Bool {
        !isPinnedToBottom
            && (viewModel.isStreaming || hasUnreadStreamingOutput || !viewModel.transcriptItems.isEmpty)
    }

    private func handleStreamingUpdate(proxy: ScrollViewProxy) {
        guard viewModel.isStreaming else { return }
        if isPinnedToBottom {
            proxy.scrollTo("bottom-anchor", anchor: .bottom)
        } else {
            hasUnreadStreamingOutput = true
        }
    }

    private var loadingIndicator: some View {
        HStack {
            Spacer()
            ProgressView()
            Spacer()
        }
        .padding(.vertical, 24)
    }

    private func loadOlderButton(proxy: ScrollViewProxy) -> some View {
        HStack {
            Spacer()
            Button {
                let anchorId = viewModel.transcriptItems.first?.id
                Task {
                    await viewModel.loadOlderTranscriptPage()
                    if let anchorId {
                        proxy.scrollTo(anchorId, anchor: .top)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if viewModel.isLoadingOlderTranscript {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(
                        String(
                            localized: "ai.transcript.loadOlder",
                            defaultValue: "Tải tin nhắn cũ hơn"
                        )
                    )
                    .font(.caption.weight(.medium))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(viewModel.isLoadingOlderTranscript)
            Spacer()
        }
    }

    private func jumpToBottomButton(proxy: ScrollViewProxy) -> some View {
        Button {
            isPinnedToBottom = true
            hasUnreadStreamingOutput = false
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
        } label: {
            Label(
                hasUnreadStreamingOutput
                    ? String(localized: "ai.transcript.newReply", defaultValue: "Nội dung mới")
                    : String(localized: "ai.transcript.scrollBottom", defaultValue: "Cuộn xuống cuối"),
                systemImage: "arrow.down"
            )
            .font(.caption.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: Color.black.opacity(0.12), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
    }

    private func quizCard(_ quiz: StudyQuizPresentation) -> some View {
        QuizCardView(
            quiz: quiz,
            selectedOptionProvider: { qId in
                viewModel.selectedOption(quizId: quiz.id, questionId: qId)
            },
            onSelectOption: { qId, idx in
                viewModel.selectQuizOption(quizId: quiz.id, questionId: qId, optionIndex: idx)
            },
            onReset: { viewModel.resetQuiz(quiz) }
        )
    }
}

private extension AIStudyTranscriptListView {
    var emptyPromptView: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing12) {
            Image(systemName: "book.pages")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 40, height: 40)
                .background(DesignTokens.accent.opacity(0.12), in: .rect(cornerRadius: DesignTokens.radiusMedium))
                .accessibilityHidden(true)
            Text(
                String(
                    localized: "ai.empty.title",
                    defaultValue: "Hỏi, trao đổi hoặc tìm hiểu sâu hơn cùng AI"
                )
            )
            .font(.system(.title3, design: .serif).weight(.semibold))
            .accessibilityAddTraits(.isHeader)
            Text(
                String(
                    localized: "ai.empty.subtitle",
                    defaultValue: "Bôi đen đoạn văn trong sách để chọn “Hỏi AI” hoặc nhập câu hỏi bên dưới."
                )
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .padding(DesignTokens.spacing16)
        .frame(maxWidth: 420, alignment: .leading)
        .background(DesignTokens.surface, in: .rect(cornerRadius: DesignTokens.radiusLarge))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.radiusLarge)
                .strokeBorder(DesignTokens.border)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    func transcriptRow(_ item: StudyTranscriptItem) -> some View {
        switch item.kind {
            case .user:
                userTranscriptRow(item)
            case .assistant:
                assistantTranscriptRow(item)
            case .tool:
                toolTranscriptRow(item)
            case .compaction:
                Text(item.text)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .italic()
        }
    }

    func userTranscriptRow(_ item: StudyTranscriptItem) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack {
                Spacer(minLength: 28)
                Text(item.text)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(DesignTokens.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            }
            if !item.sources.isEmpty {
                sourceChipsStrip(for: item.sources, alignment: .trailing)
            }
        }
    }

    func assistantTranscriptRow(_ item: StudyTranscriptItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !item.thinking.isEmpty {
                DisclosureGroup(
                    String(localized: "ai.thinking.label", defaultValue: "Quá trình suy nghĩ")
                ) {
                    Text(item.thinking)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption.weight(.medium))
            }
            if !item.text.isEmpty {
                StudyMarkdownBlockView(source: item.text)
                    .textSelection(.enabled)
            }
            if let err = item.errorMessage, !err.isEmpty {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func toolTranscriptRow(_ item: StudyTranscriptItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: item.isError ? "exclamationmark.circle" : "wrench.and.screwdriver")
                    .font(.caption2)
                    .foregroundStyle(item.isError ? .red : .secondary)
                Text(toolLabel(name: item.toolName, isError: item.isError))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.secondary.opacity(0.08), in: Capsule())

            if !item.isError, !item.sources.isEmpty {
                sourceChipsStrip(for: item.sources, alignment: .leading)
            }
        }
    }

    var streamingBubble: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !viewModel.streamingThinking.isEmpty {
                Text(viewModel.streamingThinking)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
            if !viewModel.streamingText.isEmpty {
                markdownText(viewModel.streamingText)
                    .font(.subheadline)
            } else {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(String(localized: "ai.streaming.thinking", defaultValue: "AI đang trả lời..."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func markdownText(_ source: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: source,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(source)
    }

    func toolLabel(name: String?, isError: Bool) -> String {
        let base: String = switch name {
            case "book_outline": String(localized: "ai.tool.outline", defaultValue: "Đã xem mục lục")
            case "book_read": String(localized: "ai.tool.read", defaultValue: "Đã đọc nội dung sách")
            case "book_search": String(localized: "ai.tool.search", defaultValue: "Đã tìm trong sách")
            case "codemode": String(localized: "ai.tool.codemode", defaultValue: "Đã chạy mã tổng hợp")
            case "learn_ask_question": String(localized: "learn.check", defaultValue: "Kiểm tra hiểu bài")
            case "learn_set_plan": String(localized: "learn.plan", defaultValue: "Kế hoạch học")
            case "study_present_quiz": String(localized: "ai.tool.quiz", defaultValue: "Đã tạo câu hỏi ôn tập")
            case "study_propose_lesson":
                String(localized: "ai.tool.lessonProposal", defaultValue: "Đã đề xuất lộ trình học")
            default: name ?? "tool"
        }
        if isError {
            return "\(base) (\(String(localized: "ai.tool.blocked", defaultValue: "bị giới hạn")))"
        }
        return base
    }

    @ViewBuilder
    func sourceChipsStrip(for sources: [StudySourceReference], alignment: HorizontalAlignment) -> some View {
        let showBookPrefix = viewModel.isStandaloneMode
            || (viewModel.selectedSession?.attachments.count ?? 0) > 1
            || sources.contains { $0.bookKey != viewModel.bookKey }
        VStack(alignment: alignment, spacing: 4) {
            Text(String(localized: "ai.sources.drewOn", defaultValue: "Đã dựa trên"))
                .font(.caption2)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(sources) { source in
                        sourceChipButton(source: source, showBookPrefix: showBookPrefix)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aiSourceChipsStrip")
    }

    @ViewBuilder
    func sourceChipButton(source: StudySourceReference, showBookPrefix: Bool) -> some View {
        let jump = viewModel.resolveSourceJump(for: source)
        let label = sourceChipLabel(source: source, showBookPrefix: showBookPrefix)
        if let jump, let onOpenSource {
            Button {
                onOpenSource(jump)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: source.resolvedFormat == .pdf ? "doc.text" : "book.pages")
                        .font(.caption2)
                    Text(label)
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(DesignTokens.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(DesignTokens.accent.opacity(0.1), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("aiSourceChip.\(source.unitIndex)")
        } else {
            HStack(spacing: 4) {
                Image(systemName: "lock")
                    .font(.caption2)
                Text(label)
                    .font(.caption2)
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.secondary.opacity(0.1), in: Capsule())
            .accessibilityIdentifier("aiSourceChipDisabled.\(source.unitIndex)")
        }
    }

    func sourceChipLabel(source: StudySourceReference, showBookPrefix: Bool) -> String {
        let unitLabel = source.resolvedFormat == .pdf
            ? String(localized: "ai.sources.page", defaultValue: "Trang \(source.unitIndex + 1)")
            : String(localized: "ai.sources.chapter", defaultValue: "Chương \(source.unitIndex + 1)")
        let trimmedUnitTitle = source.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let unitPart = trimmedUnitTitle.isEmpty ? unitLabel : "\(unitLabel) · \(trimmedUnitTitle)"
        if showBookPrefix,
           let rawBook = source.bookTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawBook.isEmpty
        { // swiftlint:disable:this opening_brace
            let shortBook = rawBook.count > 24 ? "\(rawBook.prefix(24))…" : rawBook
            return "\(shortBook) · \(unitPart)"
        }
        return unitPart
    }
}

// swiftlint:enable switch_case_alignment
