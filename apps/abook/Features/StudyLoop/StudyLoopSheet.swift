// swiftlint:disable switch_case_alignment
import SwiftUI

struct StudyLoopSheet: View {
    @Bindable var model: BookStudyLoopModel
    let format: BookFormat
    let slug: String
    let importId: UUID
    let unitTitleProvider: (Int) -> String
    let onOpenSourceUnit: (Int) -> Void
    let onStartGuidedAI: () -> Void
    let onClose: () -> Void

    @State var answerQuestion: StudyAnswerQuestion?
    @State private var pendingDeleteLesson: StudyLesson?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $model.selectedTab) {
                    ForEach(StudyLoopTab.allCases) { tab in
                        Text(tabTitle(tab)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, DesignTokens.spacing16)
                .padding(.vertical, DesignTokens.spacing8)

                if let error = model.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, DesignTokens.spacing16)
                        .padding(.bottom, DesignTokens.spacing8)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: DesignTokens.spacing16) {
                        if model.selectedTab == .lessons {
                            lessonsContent
                        } else {
                            practiceContent
                        }
                    }
                    .padding(DesignTokens.spacing16)
                    .frame(maxWidth: 620)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationDestination(item: $answerQuestion) { question in
                StudyAnswerView(question: question) { answer in
                    switch question.target {
                        case let .step(lessonId, stepId):
                            model.submitStepReasoning(answer, lessonId: lessonId, stepId: stepId)
                        case let .practice(cardId):
                            model.submitPracticeReasoning(answer, cardId: cardId)
                    }
                }
            }
            .navigationTitle(String(localized: "studyLoop.title", defaultValue: "Học tập & Ôn luyện"))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    if !model.snapshot.lessons.isEmpty {
                        ToolbarItem(placement: .primaryAction) {
                            Button(action: onStartGuidedAI) {
                                Label(
                                    String(localized: "studyLoop.empty.openAI", defaultValue: "Mở Học cùng sách"),
                                    systemImage: "graduationcap"
                                )
                            }
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "common.done", defaultValue: "Xong"), action: onClose)
                    }
                }
                .alert(
                    String(localized: "studyLoop.delete.title", defaultValue: "Xóa lộ trình học?"),
                    isPresented: Binding(
                        get: { pendingDeleteLesson != nil },
                        set: {
                            if !$0 {
                                pendingDeleteLesson = nil
                            }
                        }
                    ),
                    presenting: pendingDeleteLesson
                ) { lesson in
                    Button(String(localized: "common.delete", defaultValue: "Xóa"), role: .destructive) {
                        _ = model.deleteLesson(lesson, format: format, slug: slug, importId: importId)
                        pendingDeleteLesson = nil
                    }
                    Button(String(localized: "common.cancel", defaultValue: "Hủy"), role: .cancel) {
                        pendingDeleteLesson = nil
                    }
                } message: { _ in
                    Text(
                        String(
                            localized: "studyLoop.delete.message",
                            defaultValue: "Lộ trình, thẻ vận dụng kèm theo và các lượt luyện của mục này sẽ bị xóa."
                        )
                    )
                }
        }
        .accessibilityIdentifier("studyLoopSheet")
    }

    private func tabTitle(_ tab: StudyLoopTab) -> String {
        if tab == .practice, model.duePracticeCount > 0 {
            return "\(tab.title) (\(model.duePracticeCount))"
        }
        return tab.title
    }
}

private extension StudyLoopSheet {
    @ViewBuilder var lessonsContent: some View {
        if model.snapshot.lessons.isEmpty {
            emptyStateCard(
                icon: "graduationcap",
                title: String(localized: "studyLoop.empty.title", defaultValue: "Chưa có lộ trình học"),
                subtitle: String(
                    localized: "studyLoop.empty.subtitle",
                    defaultValue: "Lộ trình đã lưu xuất hiện ở đây. Mở Học cùng sách để bắt đầu bài học mới."
                ),
                ctaTitle: String(localized: "studyLoop.empty.openAI", defaultValue: "Mở Học cùng sách")
            )
        } else {
            if model.snapshot.lessons.count > 1 {
                lessonPickerBar
            }
            if let lesson = model.activeLesson, let step = model.activeStep {
                lessonHeaderCard(lesson)
                stepStrip(lesson)
                activeStepCard(lesson: lesson, step: step)
            }
        }
    }

    var lessonPickerBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.snapshot.lessons) { lesson in
                    let isSelected = lesson.id == model.activeLesson?.id
                    Button {
                        model.selectLesson(lesson.id)
                    } label: {
                        Text(lesson.goal)
                            .font(.caption.weight(isSelected ? .semibold : .regular))
                            .lineLimit(1)
                            .frame(maxWidth: 180)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? DesignTokens.accent.opacity(0.16) : Color.secondary.opacity(0.1),
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? DesignTokens.accent : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    func lessonHeaderCard(_ lesson: StudyLesson) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "studyLoop.lesson.goalLabel", defaultValue: "Mục tiêu"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(lesson.goal)
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(role: .destructive) {
                pendingDeleteLesson = lesson
            } label: {
                Image(systemName: "trash")
                    .font(.subheadline)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.red)
            .accessibilityLabel(String(localized: "studyLoop.delete.action", defaultValue: "Xóa lộ trình"))
        }
    }

    func stepStrip(_ lesson: StudyLesson) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(lesson.steps.enumerated()), id: \.element.id) { index, step in
                    let isCurrent = index == lesson.currentStepIndex
                    Button {
                        _ = model.advanceToStep(index, format: format, slug: slug, importId: importId)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: stepStatusIcon(step.status))
                                .font(.caption2)
                                .foregroundStyle(stepStatusColor(step.status))
                            Text(String(localized: "studyLoop.step.short", defaultValue: "Bước \(index + 1)"))
                                .font(.caption.weight(isCurrent ? .semibold : .regular))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            isCurrent ? DesignTokens.accent.opacity(0.16) : Color.secondary.opacity(0.08),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    func activeStepCard(lesson: StudyLesson, step: StudyLessonStep) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing12) {
            StudyQuestionPanel(question: step.checkQuestion) {
                Text(step.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            if model.stepRevealed {
                stepRevealedSection(lesson: lesson, step: step)
            } else {
                StudyRecallActions(
                    onWrite: {
                        answerQuestion = StudyAnswerQuestion(
                            target: .step(lessonId: lesson.id, stepId: step.id),
                            text: step.checkQuestion,
                            placeholder: String(
                                localized: "studyLoop.step.answerPlaceholder",
                                defaultValue: "Dự đoán và giải thích vì sao bạn nghĩ vậy..."
                            )
                        )
                    },
                    onReveal: { model.revealStepWithoutAttempt() }
                )
            }
        }
    }

    func stepRevealedSection(lesson: StudyLesson, step: StudyLessonStep) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing12) {
            if !model.stepRevealedBeforeAttempt, !model.stepDraftText.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "studyLoop.yourReasoning", defaultValue: "Lập luận của bạn"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(model.stepDraftText)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DesignTokens.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            rationaleBlock(rationale: step.rationale, unitIndex: step.unitIndex)

            if model.stepRecordedOutcome == nil {
                outcomeButtons { outcome in
                    _ = model.recordStepOutcome(outcome, format: format, slug: slug, importId: importId)
                }
            } else {
                stepPostOutcomeBar(lesson: lesson)
            }
        }
    }

    func stepPostOutcomeBar(lesson: StudyLesson) -> some View {
        HStack(spacing: 8) {
            if model.stepRecordedOutcome == .needsReview {
                Button {
                    model.startStepRepair()
                } label: {
                    Label(
                        String(localized: "studyLoop.action.repair", defaultValue: "Thử giải thích lại"),
                        systemImage: "arrow.counterclockwise"
                    )
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
            }

            if model.canAdvanceActiveLesson {
                Button {
                    _ = model.advanceToNextStep(format: format, slug: slug, importId: importId)
                } label: {
                    Label(
                        String(localized: "studyLoop.action.nextStep", defaultValue: "Bước tiếp theo"),
                        systemImage: "arrow.right"
                    )
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    model.openTransferPractice(for: lesson.id)
                } label: {
                    Label(
                        String(localized: "studyLoop.action.goPractice", defaultValue: "Làm thẻ vận dụng"),
                        systemImage: "sparkles"
                    )
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(DesignTokens.accent)
            }
        }
    }
}

extension StudyLoopSheet {
    func rationaleBlock(rationale: String, unitIndex: Int?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "studyLoop.rationale", defaultValue: "Giải thích"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(rationale)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if let unitIndex {
                Button {
                    onOpenSourceUnit(unitIndex)
                } label: {
                    Label(
                        String(
                            localized: "studyLoop.viewSource",
                            defaultValue: "Xem nguồn · \(unitTitleProvider(unitIndex))"
                        ),
                        systemImage: "book.pages"
                    )
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    func outcomeButtons(onSelect: @escaping (StudyAttemptOutcome) -> Void) -> some View {
        HStack(spacing: 8) {
            Button {
                onSelect(.needsReview)
            } label: {
                Text(String(localized: "studyLoop.outcome.needsReview", defaultValue: "Cần ôn lại"))
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .tint(.orange)

            Button {
                onSelect(.understood)
            } label: {
                Text(String(localized: "studyLoop.outcome.gotIt", defaultValue: "Đã nắm"))
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)

            Button {
                onSelect(.skipped)
            } label: {
                Text(String(localized: "studyLoop.outcome.skip", defaultValue: "Bỏ qua"))
                    .font(.caption)
            }
            .buttonStyle(.bordered)
        }
    }

    func emptyStateCard(icon: String, title: String, subtitle: String, ctaTitle: String) -> some View {
        VStack(spacing: DesignTokens.spacing12) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundStyle(DesignTokens.accent)
            Text(title)
                .font(.headline)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(ctaTitle) {
                onStartGuidedAI()
            }
            .buttonStyle(.borderedProminent)
            .tint(DesignTokens.accent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }

    func stepStatusIcon(_ status: StudyStepStatus) -> String {
        switch status {
            case .pending: "circle"
            case .needsReview: "exclamationmark.circle.fill"
            case .understood: "checkmark.circle.fill"
            case .skipped: "forward.circle.fill"
        }
    }

    func stepStatusColor(_ status: StudyStepStatus) -> Color {
        switch status {
            case .pending: .secondary
            case .needsReview: .orange
            case .understood: .green
            case .skipped: .secondary
        }
    }

    func practiceStatusLabel(_ status: StudyPracticeStatus) -> String {
        switch status {
            case .due: String(localized: "studyLoop.practice.due", defaultValue: "Chưa ôn")
            case .needsReview: String(localized: "studyLoop.practice.needsReview", defaultValue: "Cần ôn lại")
            case .understood: String(localized: "studyLoop.practice.understood", defaultValue: "Đã nắm")
        }
    }
}

// swiftlint:enable switch_case_alignment
