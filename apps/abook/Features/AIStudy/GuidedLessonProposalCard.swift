import SwiftUI

struct GuidedLessonProposalCard: View {
    let proposal: StudyLessonProposal
    let isSaved: Bool
    let canSave: Bool
    let errorMessage: String?
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing12) {
            HStack {
                Label(
                    String(localized: "studyLoop.proposal.title", defaultValue: "Lộ trình học chủ động"),
                    systemImage: "graduationcap.fill"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignTokens.accent)

                Spacer()

                Text(
                    String(
                        localized: "studyLoop.proposal.stepCount",
                        defaultValue: "\(proposal.steps.count) bước"
                    )
                )
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.12), in: Capsule())
            }

            Text(proposal.goal)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(proposal.steps.enumerated()), id: \.element.id) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1).")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DesignTokens.accent)
                            .frame(width: 18, alignment: .trailing)
                        Text(step.title)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if isSaved {
                Label(
                    String(localized: "studyLoop.proposal.saved", defaultValue: "Đã lưu vào lộ trình học"),
                    systemImage: "checkmark.circle.fill"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)
            } else if canSave {
                Button(action: onSave) {
                    Label(
                        String(localized: "studyLoop.proposal.save", defaultValue: "Lưu lộ trình học"),
                        systemImage: "tray.and.arrow.down.fill"
                    )
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(DesignTokens.accent)
                .controlSize(.small)
                .accessibilityIdentifier("lessonProposalSave-\(proposal.proposalId)")
            } else {
                Label(
                    String(
                        localized: "studyLoop.proposal.unavailable",
                        defaultValue: "Sách đã đổi phiên bản hoặc bị xóa — chỉ xem lịch sử"
                    ),
                    systemImage: "lock"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(DesignTokens.spacing12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(DesignTokens.accent.opacity(0.25), lineWidth: 1)
        )
        .accessibilityIdentifier("lessonProposalCard-\(proposal.proposalId)")
    }
}
