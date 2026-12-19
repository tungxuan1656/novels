import SwiftUI

struct SelectionActionBar: View {
    let theme: ReadingTheme
    let onHighlight: () -> Void
    let onAddNote: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onHighlight) {
                Label(
                    String(localized: "annotations.action.highlight", defaultValue: "Đánh dấu"),
                    systemImage: "highlighter"
                )
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .foregroundStyle(.white)
                .background(DesignTokens.accent, in: Capsule())
            }
            .accessibilityIdentifier("highlightSelectionButton")

            Button(action: onAddNote) {
                Label(
                    String(localized: "annotations.action.note", defaultValue: "Ghi chú"),
                    systemImage: "square.and.pencil"
                )
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .foregroundStyle(theme.background)
                .background(theme.textPrimary, in: Capsule())
            }
            .accessibilityIdentifier("noteSelectionButton")

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(theme.iconTint)
                    .frame(width: 44, height: 44)
                    .background(theme.chipBackground, in: Circle())
            }
            .accessibilityLabel(String(localized: "common.close", defaultValue: "Đóng"))
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.plain)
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
