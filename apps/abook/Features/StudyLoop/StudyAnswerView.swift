import SwiftUI

struct StudyRecallActions: View {
    let question: String
    let placeholder: String
    let onSubmit: (String) -> Bool
    let onReveal: () -> Void

    private let writeAnswerTitle = String(localized: "studyLoop.action.writeAnswer", defaultValue: "Viết câu trả lời")

    var body: some View {
        VStack(spacing: DesignTokens.spacing8) {
            NavigationLink {
                StudyAnswerView(
                    title: writeAnswerTitle,
                    question: question,
                    placeholder: placeholder,
                    onSubmit: onSubmit
                )
            } label: {
                Label(writeAnswerTitle, systemImage: "pencil")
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

private struct StudyAnswerView: View {
    let title: String
    let question: String
    let placeholder: String
    let onSubmit: (String) -> Bool

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isAnswerFocused: Bool
    @State private var draft = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.spacing24) {
                StudyQuestionPanel(question: question) { EmptyView() }

                VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
                    Text(String(localized: "studyLoop.yourReasoning", defaultValue: "Lập luận của bạn"))
                        .font(.headline)
                    TextField(placeholder, text: $draft, axis: .vertical)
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
        .navigationTitle(title)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button {
                    if onSubmit(draft) {
                        dismiss()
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
