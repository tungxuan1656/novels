import SwiftUI

struct LearningQuestionDock: View {
    let question: LearningState.Question
    let canSubmit: Bool
    let submit: (LearnAnswer) -> Void

    @State private var selection: Int?
    @State private var confidence = 50.0
    @State private var reasoning = ""
    @State private var isExpanded: Bool

    init(question: LearningState.Question, canSubmit: Bool, submit: @escaping (LearnAnswer) -> Void) {
        self.question = question
        self.canSubmit = canSubmit
        self.submit = submit
        _isExpanded = State(initialValue: question.stage == .probe || question.stage == .prediction)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
                ViewThatFits(in: .vertical) {
                    answerOptions.fixedSize(horizontal: false, vertical: true)
                    ScrollView { answerOptions }
                }
                answerFooter
            }
            .padding(.top, DesignTokens.spacing8)
        } label: {
            Label(title, systemImage: "questionmark.circle")
                .font(.subheadline.weight(.semibold))
        }
        .padding(DesignTokens.spacing12)
        .background(DesignTokens.surface)
        .accessibilityIdentifier("learnQuestionDock")
    }

    private var answerOptions: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing4) {
            Text(question.prompt)
                .font(.system(.headline, design: .serif))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, DesignTokens.spacing8)
            ForEach(question.options.indices, id: \.self) { index in
                option(question.options[index], index: index)
            }
            option(String(localized: "learn.unknown", defaultValue: "Tôi chưa biết"), index: -1)
        }
    }

    private var answerFooter: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
                    Text(String(localized: "learn.confidence", defaultValue: "Độ tự tin: \(Int(confidence))%"))
                        .font(.subheadline)
                    Slider(value: $confidence, in: 0 ... 100, step: 5) {
                        Text(String(localized: "learn.confidence.label", defaultValue: "Độ tự tin"))
                    }
                    TextField(
                        String(
                            localized: "learn.reasoning",
                            defaultValue: "Vì sao bạn chọn đáp án này? (không bắt buộc)"
                        ),
                        text: $reasoning,
                        axis: .vertical
                    )
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1 ... 3)
                }
                .padding(.top, DesignTokens.spacing8)
            } label: {
                Text(String(localized: "learn.answerDetails", defaultValue: "Độ tự tin và giải thích"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 44)
            }
            Button {
                guard let selection else { return }
                submit(LearnAnswer(
                    questionId: question.id,
                    option: selection >= 0 ? selection : nil,
                    confidence: Int(confidence),
                    reasoning: reasoning
                ))
            } label: {
                Text(String(localized: "learn.submit", defaultValue: "Nộp câu trả lời"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canSubmit || selection == nil || reasoning.utf16.count > 2000)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var title: String {
        if question.stage == .probe {
            return String(localized: "learn.probe", defaultValue: "Khảo sát kiến thức")
        }
        if question.stage == .prediction {
            return String(localized: "learn.prediction", defaultValue: "Thử dự đoán")
        }
        return String(localized: "learn.check", defaultValue: "Kiểm tra hiểu bài")
    }

    private func option(_ label: String, index: Int) -> some View {
        let selected = selection == index
        let badge = index >= 0 ? String(UnicodeScalar(65 + index) ?? "?") : "?"
        return Button {
            selection = index
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.spacing8) {
                Text(verbatim: badge)
                    .font(.subheadline.monospaced().weight(.semibold))
                    .foregroundStyle(selected ? Color.white : Color.secondary)
                    .padding(.horizontal, DesignTokens.spacing8)
                    .padding(.vertical, DesignTokens.spacing4)
                    .background(selected ? DesignTokens.accent : .primary.opacity(0.07), in: .capsule)
                    .accessibilityHidden(true)
                Text(label)
                    .font(.subheadline)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, DesignTokens.spacing8)
            .padding(.vertical, DesignTokens.spacing8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(selected ? DesignTokens.accent.opacity(0.14) : .primary.opacity(0.04),
                        in: .rect(cornerRadius: DesignTokens.radiusSmall))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct LearningAnswerCard: View {
    let question: LearningState.Question

    var body: some View {
        if let answer = question.answer {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
                    Text(question.prompt).fontWeight(.semibold)
                    Text(
                        answer.option.flatMap { optionLabel($0) }
                            ?? String(localized: "learn.unknown", defaultValue: "Tôi chưa biết")
                    )
                    Text(String(localized: "learn.confidence", defaultValue: "Độ tự tin: \(answer.confidence)%"))
                    if !answer.reasoning.isEmpty {
                        Text(answer.reasoning)
                    }
                    if let correct = question.correctOption.flatMap({ optionLabel($0) }) {
                        Text(String(localized: "learn.correctOption", defaultValue: "Đáp án: \(correct)"))
                            .fontWeight(.semibold)
                    }
                    if let explanation = question.explanation {
                        Text(explanation)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, DesignTokens.spacing8)
            } label: {
                let correct = answer.option != nil && answer.option == question.correctOption
                Label(
                    correct
                        ? String(localized: "learn.correct", defaultValue: "Đúng")
                        : String(localized: "learn.revisit", defaultValue: "Cần xem lại"),
                    systemImage: correct ? "checkmark.circle" : "arrow.counterclockwise.circle"
                )
            }
            .padding(DesignTokens.spacing12)
            .background(DesignTokens.surface, in: .rect(cornerRadius: DesignTokens.radiusMedium))
        }
    }

    private func optionLabel(_ index: Int) -> String? {
        question.options.indices.contains(index) ? question.options[index] : nil
    }
}

struct LearningPlanView: View {
    let plan: LearningState.Plan
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(plan.topics.indices, id: \.self) { index in
                Label {
                    Text(plan.topics[index])
                } icon: {
                    Image(systemName: index < plan.current ? "checkmark.circle.fill" : index == plan
                        .current ? "circle.inset.filled" : "circle")
                }
                .accessibilityAddTraits(index == plan.current ? .isSelected : [])
            }
            .navigationTitle(String(localized: "learn.plan", defaultValue: "Kế hoạch học"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.close", defaultValue: "Đóng")) { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #endif
    }
}

struct LearnFollowUpSheetSize: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        content.frame(minWidth: 480, minHeight: 440)
        #else
        content.frame(minHeight: 440)
        #endif
    }
}
