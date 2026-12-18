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
            HStack {
                Text(practiceStatusLabel(card.status))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(card.status == .understood ? .green : .orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        (card.status == .understood ? Color.green : Color.orange).opacity(0.14),
                        in: Capsule()
                    )
                Spacer()
            }

            Text(card.prompt)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)

            if !model.practiceRevealed {
                practiceInputGate
            } else {
                practiceRevealedSection(card)
            }
        }
        .padding(DesignTokens.spacing16)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private var practiceInputGate: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
            TextField(
                String(
                    localized: "studyLoop.practice.placeholder",
                    defaultValue: "Tự nhớ lại và giải thích câu trả lời của bạn..."
                ),
                text: $model.practiceDraftText,
                axis: .vertical
            )
            .lineLimit(3 ... 6)
            .textFieldStyle(.roundedBorder)

            HStack(spacing: 8) {
                Button {
                    _ = model.submitPracticeReasoning()
                } label: {
                    Text(
                        String(
                            localized: "studyLoop.action.checkAnswer",
                            defaultValue: "Kiểm tra & Xem giải thích"
                        )
                    )
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(DesignTokens.accent)
                .disabled(model.practiceDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    model.revealPracticeWithoutAttempt()
                } label: {
                    Text(
                        String(
                            localized: "studyLoop.action.notSureReveal",
                            defaultValue: "Chưa chắc · Xem giải thích"
                        )
                    )
                    .font(.caption)
                }
                .buttonStyle(.bordered)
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
