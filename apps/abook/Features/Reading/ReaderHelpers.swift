import Foundation
import SwiftUI

enum EdgeSwipeDirection: Equatable {
    case prev
    case next
}

enum EdgeSwipeDecision {
    static let minimumDistance: CGFloat = 60
    static let directionRatio: CGFloat = 2
    static let throttleInterval: TimeInterval = 0.6

    static func decision(startX: CGFloat, width: CGFloat, dx: CGFloat, dy: CGFloat) -> EdgeSwipeDirection? {
        guard width > 0 else { return nil }
        guard abs(dx) >= minimumDistance, abs(dx) > directionRatio * abs(dy) else { return nil }
        if startX <= width * 4 / 5, dx > 0 {
            return .prev
        }
        if startX >= width / 5, dx < 0 {
            return .next
        }
        return nil
    }

    static func isThrottleOk(
        now: Date,
        lastSwitch: Date,
        interval: TimeInterval = throttleInterval
    ) -> Bool {
        now.timeIntervalSince(lastSwitch) >= interval
    }
}

enum ReaderFontMapper {
    // swiftlint:disable trailing_comma
    static let fonts = [
        "System",
        "Serif",
        "Mono",
        "Be Vietnam Pro",
        "Google Sans",
        "Inter",
        "Lora",
        "Merriweather",
        "Noto Sans",
        "Noto Serif",
    ]
    // swiftlint:enable trailing_comma

    static func normalizedFontName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if fonts.contains(trimmed) {
            return trimmed
        }
        let compacted = trimmed.lowercased().filter { !$0.isWhitespace }
        guard !compacted.isEmpty else { return "System" }
        for canonical in fonts {
            let canonicalCompacted = canonical.lowercased().filter { !$0.isWhitespace }
            if canonicalCompacted == compacted {
                return canonical
            }
        }
        return "System"
    }
}

struct ReaderIconButton: View {
    let symbol: String
    let theme: ReadingTheme
    var size: CGFloat = 28
    var iconSize: CGFloat = 12
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(theme.iconTint)
                .frame(width: size, height: size)
                .background(theme.chipBackground, in: Circle())
                .contentShape(Circle())
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #else
        .a11yHitTarget()
        #endif
    }
}

struct ReaderBottomFloatingBar: View {
    let theme: ReadingTheme
    let toBottomIdentifier: String
    let typographyIdentifier: String
    let onScrollToBottom: () -> Void
    let onTypography: () -> Void

    var body: some View {
        HStack {
            Spacer()
            ReaderIconButton(symbol: "arrow.down", theme: theme, size: 24, action: onScrollToBottom)
                .accessibilityIdentifier(toBottomIdentifier)
                .accessibilityLabel(String(localized: "reader.scrollToBottom", defaultValue: "Cuộn xuống cuối"))
            #if os(iOS)
                .offset(y: 12)
            #endif
            Spacer()
        }
        .overlay(alignment: .trailing) {
            ReaderIconButton(symbol: "textformat.size", theme: theme, iconSize: 13, action: onTypography)
                .accessibilityIdentifier(typographyIdentifier)
                .accessibilityLabel(String(localized: "reader.appearance", defaultValue: "Cài đặt phông chữ"))
        }
        .padding(.horizontal, 16)
        #if os(macOS)
            .padding(.bottom, 12)
        #else
            .padding(.bottom, -6)
        #endif
    }
}
