import SwiftUI

extension StudyLoopSheet {
    @ViewBuilder var practiceContent: some View {
        if model.sortedPracticeCards.isEmpty {
            emptyStateCard(
                icon: "brain.head.profile",
                title: String(localized: "studyLoop.practice.emptyTitle", defaultValue: "Chưa có thẻ ôn luyện"),
                subtitle: String(
                    localized: "studyLoop.practice.emptySubtitle",
                    defaultValue: "Mỗi lộ trình học bạn lưu sẽ kèm sẵn 1 câu hỏi vận dụng để ôn luyện ngoại tuyến."
                ),
                ctaTitle: String(localized: "studyLoop.empty.openAI", defaultValue: "Mở AI Học chủ động")
            )
        } else {
            if let active = model.activePracticeCard {
                practiceCardDetail(active)
            }
            if model.sortedPracticeCards.count > 1 {
                practiceCardsList
            }
        }
    }

    private func practiceCardDetail(_ card: StudyPracticeCard) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing12) {
            StudyQuestionPanel(question: card.prompt) {
                Text(practiceStatusLabel(card.status))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(card.status == .understood ? .green : .orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        (card.status == .understood ? Color.green : Color.orange).opacity(0.14),
                        in: Capsule()
                    )
            }

            if model.practiceRevealed {
                practiceRevealedSection(card)
            } else {
                StudyRecallActions(
                    question: card.prompt,
                    placeholder: String(
                        localized: "studyLoop.practice.placeholder",
                        defaultValue: "Tự nhớ lại và giải thích câu trả lời của bạn..."
                    ),
                    onSubmit: { answer in
                        guard model.activePracticeCard?.id == card.id, !model.practiceRevealed else { return false }
                        model.practiceDraftText = answer
                        return model.submitPracticeReasoning()
                    },
                    onReveal: { model.revealPracticeWithoutAttempt() }
                )
            }
        }
    }

    private func practiceRevealedSection(_ card: StudyPracticeCard) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing12) {
            if !model.practiceRevealedBeforeAttempt, !model.practiceDraftText.isEmpty {
                Text(model.practiceDraftText)
                    .font(.callout)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DesignTokens.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            rationaleBlock(rationale: card.rationale, unitIndex: card.unitIndex)
            HStack(spacing: 8) {
                Button {
                    _ = model.recordPracticeOutcome(.needsReview, format: format, slug: slug, importId: importId)
                } label: {
                    Text(String(localized: "studyLoop.outcome.again", defaultValue: "Ôn lại"))
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(.orange)

                Button {
                    _ = model.recordPracticeOutcome(.understood, format: format, slug: slug, importId: importId)
                } label: {
                    Text(String(localized: "studyLoop.outcome.gotIt", defaultValue: "Đã nắm"))
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)

                if model.practiceRecordedOutcome == .needsReview {
                    Button {
                        model.startPracticeRepair()
                    } label: {
                        Text(String(localized: "studyLoop.action.retry", defaultValue: "Thử lại"))
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private var practiceCardsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "studyLoop.practice.allCards", defaultValue: "Tất cả thẻ ôn"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(model.sortedPracticeCards) { card in
                let isSelected = card.id == model.activePracticeCard?.id
                Button {
                    model.selectPracticeCard(card.id)
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(card.status == .understood ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(card.prompt)
                            .font(.caption)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer()
                    }
                    .padding(10)
                    .background(
                        isSelected ? DesignTokens.accent.opacity(0.12) : Color.secondary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }
}
