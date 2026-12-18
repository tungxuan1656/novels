import SwiftUI

struct QuizCardView: View {
    let quiz: StudyQuizPresentation
    let selectedOptionProvider: (String) -> Int?
    let onSelectOption: (String, Int) -> Void
    let onReset: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing12) {
            HStack {
                Label(
                    String(localized: "ai.quiz.title", defaultValue: "Câu hỏi ôn tập"),
                    systemImage: "checklist"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignTokens.accent)

                Spacer()

                if hasAnyAnswer {
                    Button(String(localized: "ai.quiz.reset", defaultValue: "Làm lại")) {
                        onReset()
                    }
                    .font(.caption.weight(.medium))
                }
            }

            ForEach(Array(quiz.questions.enumerated()), id: \.element.id) { index, item in
                questionBlock(index: index, item: item)
            }
        }
        .padding(DesignTokens.spacing12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(DesignTokens.accent.opacity(0.25), lineWidth: 1)
        )
        .accessibilityIdentifier("quizCard-\(quiz.quizId)")
    }

    private var hasAnyAnswer: Bool {
        quiz.questions.contains { selectedOptionProvider($0.id) != nil }
    }

    @ViewBuilder
    private func questionBlock(index: Int, item: StudyQuizQuestion) -> some View {
        let chosen = selectedOptionProvider(item.id)
        VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
            Text("\(index + 1). \(item.question)")
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 6) {
                ForEach(Array(item.options.enumerated()), id: \.offset) { optionIndex, optionText in
                    optionRow(
                        questionId: item.id,
                        optionIndex: optionIndex,
                        optionText: optionText,
                        correctIndex: item.correctIndex,
                        chosenIndex: chosen
                    )
                }
            }

            if let chosen {
                let isCorrect = chosen == item.correctIndex
                VStack(alignment: .leading, spacing: 4) {
                    Label(
                        isCorrect
                            ? String(localized: "ai.quiz.correct", defaultValue: "Chính xác")
                            : String(localized: "ai.quiz.incorrect", defaultValue: "Chưa đúng"),
                        systemImage: isCorrect ? "checkmark.circle.fill" : "xmark.circle.fill"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isCorrect ? Color.green : Color.red)

                    Text(item.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let citation = item.citation, !citation.isEmpty {
                        Text(citation)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder
    private func optionRow(
        questionId: String,
        optionIndex: Int,
        optionText: String,
        correctIndex: Int,
        chosenIndex: Int?
    ) -> some View {
        let letter = UnicodeScalar(65 + min(optionIndex, 25)).map { String($0) } ?? "\(optionIndex + 1)"
        let bgColor = optionBackground(optionIndex: optionIndex, correctIndex: correctIndex, chosenIndex: chosenIndex)
        let borderColor = optionBorder(optionIndex: optionIndex, correctIndex: correctIndex, chosenIndex: chosenIndex)

        Button {
            onSelectOption(questionId, optionIndex)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Text("\(letter).")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(optionText)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(bgColor, in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(borderColor, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func optionBackground(optionIndex: Int, correctIndex: Int, chosenIndex: Int?) -> Color {
        guard let chosenIndex else { return Color.secondary.opacity(0.06) }
        if optionIndex == correctIndex {
            return Color.green.opacity(0.15)
        }
        if optionIndex == chosenIndex {
            return Color.red.opacity(0.14)
        }
        return Color.secondary.opacity(0.04)
    }

    private func optionBorder(optionIndex: Int, correctIndex: Int, chosenIndex: Int?) -> Color {
        guard let chosenIndex else { return Color.secondary.opacity(0.2) }
        if optionIndex == correctIndex {
            return Color.green.opacity(0.6)
        }
        if optionIndex == chosenIndex {
            return Color.red.opacity(0.6)
        }
        return Color.secondary.opacity(0.12)
    }
}
