import SwiftUI

struct SearchReturnBar: View {
    let originLabel: String
    let theme: ReadingTheme
    var isSourcePeekOnly = false
    let onReturn: () -> Void
    let onResults: () -> Void
    let onStay: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            barButton(
                symbol: "arrow.uturn.backward",
                title: originLabel,
                tint: theme.accentColor,
                identifier: "searchReturnBackButton",
                accessibilityLabel: String(
                    localized: "search.return.backLabel",
                    defaultValue: "Quay lại \(originLabel)"
                ),
                action: onReturn
            )

            if !isSourcePeekOnly {
                barDivider

                barButton(
                    symbol: "magnifyingglass",
                    title: String(localized: "search.return.results", defaultValue: "Kết quả"),
                    tint: theme.textPrimary,
                    identifier: "searchReturnResultsButton",
                    accessibilityLabel: String(
                        localized: "search.return.resultsLabel",
                        defaultValue: "Mở lại kết quả tìm kiếm"
                    ),
                    action: onResults
                )

                barDivider

                barButton(
                    symbol: "checkmark",
                    title: String(localized: "search.return.stay", defaultValue: "Ở lại đây"),
                    tint: theme.textPrimary,
                    identifier: "searchReturnStayButton",
                    accessibilityLabel: String(
                        localized: "search.return.stayLabel",
                        defaultValue: "Ở lại vị trí hiện tại"
                    ),
                    action: onStay
                )
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(theme.chipBackground, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(theme.borderColor, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(theme.isDark ? 0.35 : 0.12), radius: 8, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("searchReturnBar")
    }

    private var barDivider: some View {
        Rectangle()
            .fill(theme.borderColor)
            .frame(width: 1, height: 18)
            .accessibilityHidden(true)
    }

    // swiftlint:disable:next function_parameter_count
    private func barButton(
        symbol: String,
        title: String,
        tint: Color,
        identifier: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(accessibilityLabel)
    }
}
