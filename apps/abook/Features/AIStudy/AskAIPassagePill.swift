import SwiftUI

struct AskAIPassagePill: View {
    let theme: ReadingTheme
    var onHighlight: (() -> Void)?
    var onAddNote: (() -> Void)?
    let onAskAI: () -> Void
    var onLearn: (() -> Void)?
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let onHighlight {
                Button(action: onHighlight) {
                    Label(
                        String(localized: "annotations.action.highlight", defaultValue: "Đánh dấu"),
                        systemImage: "highlighter"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(theme.chipBackground, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("highlightSelectionButton")
            }

            if let onAddNote {
                Button(action: onAddNote) {
                    Label(
                        String(localized: "annotations.action.note", defaultValue: "Ghi chú"),
                        systemImage: "square.and.pencil"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(theme.chipBackground, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("noteSelectionButton")
            }

            Button(action: onAskAI) {
                Label(
                    String(localized: "ai.askSelection.button", defaultValue: "Hỏi AI"),
                    systemImage: "sparkles"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(DesignTokens.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("askAIPassageButton")

            if let onLearn {
                Button(action: onLearn) {
                    Label(
                        String(localized: "learn.selection", defaultValue: "Học đoạn này"),
                        systemImage: "graduationcap"
                    )
                    .labelStyle(.iconOnly)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .frame(width: 38, height: 38)
                    .background(theme.chipBackground, in: Circle())
                }
                .buttonStyle(.plain)
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(theme.iconTint)
                    .frame(width: 24, height: 24)
                    .background(theme.chipBackground, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "common.close", defaultValue: "Đóng"))
        }
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}

struct SelectionHintPill: View {
    let message: String
    let theme: ReadingTheme
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .font(.caption)
                .foregroundStyle(theme.textMuted)
            Text(message)
                .font(.caption)
                .foregroundStyle(theme.textPrimary)
                .lineLimit(2)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(theme.iconTint)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(theme.chipBackground, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}
