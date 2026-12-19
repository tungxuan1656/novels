import SwiftUI

struct LearningAnswerDraft {
    var selection: Int?
    var confidence = 50.0
    var reasoning = ""
}

struct LearningQuestionDock: View {
    let question: LearningState.Question
    let canSubmit: Bool
    let maxHeight: CGFloat
    let submit: (LearnAnswer) -> Void

    @Binding var draft: LearningAnswerDraft
    @State private var isExpanded: Bool
    @State private var showsReasoning = false
    @State private var showsFullPrompt = false

    init(
        question: LearningState.Question,
        draft: Binding<LearningAnswerDraft>,
        canSubmit: Bool,
        maxHeight: CGFloat,
        submit: @escaping (LearnAnswer) -> Void
    ) {
        self.question = question
        _draft = draft
        self.canSubmit = canSubmit
        self.maxHeight = maxHeight
        self.submit = submit
        _isExpanded = State(initialValue: question.stage == .probe || question.stage == .prediction)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
                prompt
                ScrollView { answerOptions }
                answerControls.layoutPriority(1)
                submitButton.layoutPriority(1)
            }
            .padding(.top, DesignTokens.spacing8)
        } label: {
            Label(title, systemImage: "questionmark.circle")
                .font(.footnote.weight(.semibold))
        }
        .padding(DesignTokens.spacing12)
        .frame(maxHeight: isExpanded ? maxHeight : nil)
        .background(DesignTokens.surface, in: .rect(cornerRadius: DesignTokens.radiusSheet))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.radiusSheet)
                .strokeBorder(DesignTokens.accent.opacity(0.32))
                .allowsHitTesting(false)
        }
        .padding(.horizontal, DesignTokens.spacing8)
        .padding(.bottom, DesignTokens.spacing8)
        .accessibilityIdentifier("learnQuestionDock")
    }

    private var prompt: some View {
        ViewThatFits(in: .vertical) {
            Text(question.prompt)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                showsFullPrompt = true
            } label: {
                HStack {
                    Text(question.prompt).lineLimit(2)
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
        }
        .font(.system(.footnote, design: .serif).weight(.semibold))
        .multilineTextAlignment(.leading)
        .accessibilityAddTraits(.isHeader)
        .frame(maxHeight: maxHeight * 0.27)
        .layoutPriority(1)
        .sheet(isPresented: $showsFullPrompt) {
            NavigationStack {
                ScrollView { Text(question.prompt).frame(maxWidth: .infinity, alignment: .leading).padding() }
                    .navigationTitle(title)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(String(localized: "common.done", defaultValue: "Xong")) { showsFullPrompt = false }
                        }
                    }
            }
            .modifier(LearnFollowUpSheetSize())
        }
    }

    private var answerOptions: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing4) {
            ForEach(question.options.indices, id: \.self) { index in
                option(question.options[index], index: index)
            }
            option(String(localized: "learn.unknown", defaultValue: "Tôi chưa biết"), index: -1)
        }
    }

    private var answerControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DesignTokens.spacing12) {
                confidenceControl.frame(minWidth: 115)
                reasoningButton
            }
            VStack(alignment: .leading, spacing: 0) {
                confidenceControl
                reasoningButton
            }
        }
        .sheet(isPresented: $showsReasoning) {
            NavigationStack {
                TextEditor(text: $draft.reasoning)
                    .padding()
                    .accessibilityLabel(String(localized: "learn.reasoning.title", defaultValue: "Giải thích thêm"))
                    .navigationTitle(String(localized: "learn.reasoning.title", defaultValue: "Giải thích thêm"))
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(String(localized: "common.done", defaultValue: "Xong")) { showsReasoning = false }
                        }
                    }
            }
            .modifier(LearnFollowUpSheetSize())
        }
    }

    private var confidenceControl: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(String(localized: "learn.confidence", defaultValue: "Độ tự tin: \(Int(draft.confidence))%"))
                .font(.footnote)
            Slider(value: $draft.confidence, in: 0 ... 100, step: 5) {
                Text(String(localized: "learn.confidence.label", defaultValue: "Độ tự tin"))
            }
        }
    }

    private var reasoningButton: some View {
        Button {
            showsReasoning = true
        } label: {
            Label(
                String(localized: "learn.reasoning.title", defaultValue: "Giải thích thêm"),
                systemImage: draft.reasoning.isEmpty ? "square.and.pencil" : "checkmark.bubble"
            )
            .font(.footnote.weight(.medium))
            .frame(minHeight: 44)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.borderless)
    }

    private var submitButton: some View {
        Button {
            guard let selection = draft.selection else { return }
            submit(LearnAnswer(
                questionId: question.id,
                option: selection >= 0 ? selection : nil,
                confidence: Int(draft.confidence),
                reasoning: draft.reasoning
            ))
        } label: {
            Text(String(localized: "learn.submit", defaultValue: "Nộp câu trả lời"))
                .font(.footnote.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.borderedProminent)
        .disabled(!canSubmit || draft.selection == nil || draft.reasoning.utf16.count > 2000)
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
        let selected = draft.selection == index
        let badge = index >= 0 ? String(UnicodeScalar(65 + index) ?? "?") : "?"
        return Button {
            draft.selection = index
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.spacing8) {
                Text(verbatim: badge)
                    .font(.footnote.monospaced().weight(.semibold))
                    .foregroundStyle(selected ? Color.white : Color.secondary)
                    .padding(.horizontal, DesignTokens.spacing8)
                    .padding(.vertical, DesignTokens.spacing4)
                    .background(selected ? DesignTokens.accent : .primary.opacity(0.07), in: .capsule)
                    .accessibilityHidden(true)
                Text(label)
                    .font(.footnote)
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
