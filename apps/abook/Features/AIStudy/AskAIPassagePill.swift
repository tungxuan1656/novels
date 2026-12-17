import SwiftUI

struct AskAIPassagePill: View {
    let theme: ReadingTheme
    let onAskAI: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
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
