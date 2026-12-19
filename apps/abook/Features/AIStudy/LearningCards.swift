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
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
                    Text(question.prompt)
                        .font(.headline)
                    ForEach(question.options.indices, id: \.self) { index in
                        option(question.options[index], index: index)
                    }
                    option(String(localized: "learn.unknown", defaultValue: "Tôi chưa biết"), index: -1)
                    VStack(alignment: .leading) {
                        Text(String(localized: "learn.confidence", defaultValue: "Độ tự tin: \(Int(confidence))%"))
                            .font(.subheadline)
                        Slider(value: $confidence, in: 0 ... 100, step: 5) {
                            Text(String(localized: "learn.confidence.label", defaultValue: "Độ tự tin"))
                        }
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
                    Button(String(localized: "learn.submit", defaultValue: "Nộp câu trả lời")) {
                        guard let selection else { return }
                        submit(LearnAnswer(
                            questionId: question.id,
                            option: selection >= 0 ? selection : nil,
                            confidence: Int(confidence),
                            reasoning: reasoning
                        ))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit || selection == nil || reasoning.utf16.count > 2000)
                }
                .padding(.top, DesignTokens.spacing8)
            }
            .defaultScrollAnchor(.top)
            .frame(maxHeight: 296)
        } label: {
            Label(title, systemImage: "questionmark.circle")
                .font(.headline)
        }
        .padding(DesignTokens.spacing12)
        .background(DesignTokens.surface)
        .accessibilityIdentifier("learnQuestionDock")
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
        Button {
            selection = index
        } label: {
            Label(label, systemImage: selection == index ? "largecircle.fill.circle" : "circle")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == index ? .isSelected : [])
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
