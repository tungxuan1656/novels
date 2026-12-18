import SwiftUI

struct AIStudyTranscriptListView: View {
    @Bindable var viewModel: AIStudyViewModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DesignTokens.spacing12) {
                    if viewModel.isBooting || viewModel.isLoadingTranscript {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                        .padding(.vertical, 24)
                    } else if viewModel.transcriptItems.isEmpty && !viewModel.isStreaming && viewModel.quizzes.isEmpty {
                        emptyPromptView
                    }

                    ForEach(viewModel.transcriptItems) { item in
                        transcriptRow(item)
                    }

                    ForEach(viewModel.quizzes) { quiz in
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

                    if viewModel.isStreaming {
                        streamingBubble
                            .id("streaming-anchor")
                    }
                }
                .padding(DesignTokens.spacing12)
            }
            .onChange(of: viewModel.streamingText) { _, _ in
                proxy.scrollTo("streaming-anchor", anchor: .bottom)
            }
        }
    }

    private var emptyPromptView: some View {
        VStack(spacing: DesignTokens.spacing8) {
            Image(systemName: "sparkles")
                .font(.title2)
                .foregroundStyle(DesignTokens.accent)
            Text(
                String(
                    localized: "ai.empty.title",
                    defaultValue: "Hỏi đáp, phân tích chương hoặc tạo câu hỏi ôn tập"
                )
            )
            .font(.subheadline.weight(.medium))
            .multilineTextAlignment(.center)
            Text(
                String(
                    localized: "ai.empty.subtitle",
                    defaultValue: "Bôi đen đoạn văn trong sách để chọn “Hỏi AI” hoặc nhập câu hỏi bên dưới."
                )
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    @ViewBuilder
    private func transcriptRow(_ item: StudyTranscriptItem) -> some View {
        // swiftlint:disable switch_case_alignment
        switch item.kind {
            case .user:
                HStack {
                    Spacer(minLength: 28)
                    Text(item.text)
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(DesignTokens.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                }
            case .assistant:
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
                        markdownText(item.text)
                            .font(.subheadline)
                            .textSelection(.enabled)
                    }
                    if let err = item.errorMessage, !err.isEmpty {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .tool:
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
            case .compaction:
                Text(item.text)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .italic()
        }
        // swiftlint:enable switch_case_alignment
    }

    private var streamingBubble: some View {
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

    private func markdownText(_ source: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: source,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(source)
    }

    private func toolLabel(name: String?, isError: Bool) -> String {
        // swiftlint:disable switch_case_alignment
        let base: String = switch name {
            case "book_outline": String(localized: "ai.tool.outline", defaultValue: "Đã xem mục lục")
            case "book_read": String(localized: "ai.tool.read", defaultValue: "Đã đọc nội dung sách")
            case "book_search": String(localized: "ai.tool.search", defaultValue: "Đã tìm trong sách")
            case "codemode": String(localized: "ai.tool.codemode", defaultValue: "Đã chạy mã tổng hợp")
            case "study_present_quiz": String(localized: "ai.tool.quiz", defaultValue: "Đã tạo câu hỏi ôn tập")
            default: name ?? "tool"
        }
        // swiftlint:enable switch_case_alignment
        if isError {
            return "\(base) (\(String(localized: "ai.tool.blocked", defaultValue: "bị giới hạn")))"
        }
        return base
    }
}
