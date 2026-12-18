import SwiftUI

struct StudyAnswerQuestion: Hashable {
    enum Target: Hashable {
        case step(lessonId: UUID, stepId: UUID)
        case practice(cardId: UUID)
    }

    let target: Target
    let text: String
    let placeholder: String
}

struct StudyRecallActions: View {
    let onWrite: () -> Void
    let onReveal: () -> Void

    var body: some View {
        VStack(spacing: DesignTokens.spacing8) {
            Button(action: onWrite) {
                Label(StudyAnswerView.title, systemImage: "pencil")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(DesignTokens.accent)

            Button(
                String(localized: "studyLoop.action.notSureReveal", defaultValue: "Chưa chắc · Xem giải thích"),
                action: onReveal
            )
            .buttonStyle(.borderless)
            .controlSize(.large)
        }
    }
}

struct StudyAnswerView: View {
    static let title = String(localized: "studyLoop.action.writeAnswer", defaultValue: "Viết câu trả lời")

    let question: StudyAnswerQuestion
    let onSubmit: (String) -> Bool

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isAnswerFocused: Bool
    @State private var draft = ""
    @State private var showUnavailableQuestion = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.spacing24) {
                StudyQuestionPanel(question: question.text) { EmptyView() }

                VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
                    Text(String(localized: "studyLoop.yourReasoning", defaultValue: "Lập luận của bạn"))
                        .font(.headline)
                    TextField(question.placeholder, text: $draft, axis: .vertical)
                        .font(.body)
                        .lineLimit(5 ... 12)
                        .textFieldStyle(.plain)
                        .focused($isAnswerFocused)
                        .padding(DesignTokens.spacing12)
                        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(DesignTokens.spacing16)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .defaultFocus($isAnswerFocused, true)
        .navigationTitle(Self.title)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button {
                    if onSubmit(draft) {
                        dismiss()
                    } else {
                        showUnavailableQuestion = true
                    }
                } label: {
                    Text(String(localized: "studyLoop.action.checkAnswer", defaultValue: "Kiểm tra & Xem giải thích"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(DesignTokens.accent)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .padding(DesignTokens.spacing16)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
                .background(.regularMaterial)
            }
            .alert(
                String(localized: "studyLoop.answerUnavailable.title", defaultValue: "Câu hỏi đã thay đổi"),
                isPresented: $showUnavailableQuestion
            ) {} message: {
                Text(String(
                    localized: "studyLoop.answerUnavailable.message",
                    defaultValue: "Bạn có thể sao chép câu trả lời trước khi quay lại để mở câu hỏi hiện tại."
                ))
            }
    }
}

struct StudyQuestionPanel<Heading: View>: View {
    let question: String
    @ViewBuilder let heading: Heading

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing12) {
            heading
            Text(question)
                .font(.system(.title3, design: .serif))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DesignTokens.spacing16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
    }
}
