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
    @Environment(\.isEnabled) private var isEnabled

    let symbol: String
    let theme: ReadingTheme
    var size: CGFloat = 28
    var iconSize: CGFloat = 12
    var showsBackground = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(isEnabled ? theme.iconTint : theme.iconTint.opacity(theme.disabledIconOpacity))
                .frame(width: size, height: size)
                .background(showsBackground ? theme.chipBackground : .clear, in: Circle())
                .contentShape(Circle())
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #else
        .a11yHitTarget()
        #endif
    }
}

struct ReaderHeaderPillButton: View {
    @Environment(\.isEnabled) private var isEnabled

    let symbol: String
    let theme: ReadingTheme
    var isNavigation = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: isNavigation ? 10 : 12, weight: isNavigation ? .bold : .semibold))
                .foregroundStyle(isEnabled ? theme.iconTint : theme.iconTint.opacity(theme.disabledIconOpacity))
                .frame(width: 22, height: 28)
            #if os(iOS)
                .frame(minHeight: 44)
            #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension View {
    func readerHeaderPill(theme: ReadingTheme) -> some View {
        padding(.horizontal, 2)
            .background {
                Capsule()
                    .fill(theme.chipBackground)
                    .frame(height: 28)
            }
    }
}

struct ReaderBottomFloatingBar: View {
    let theme: ReadingTheme
    let format: BookFormat
    let isActive: Bool
    let onStudy: () -> Void
    let onAI: () -> Void
    var onScrollToBottom: (() -> Void)?

    var body: some View {
        ZStack(alignment: .bottom) {
            if let onScrollToBottom {
                ReaderIconButton(symbol: "arrow.down", theme: theme, size: 24, iconSize: 12, action: onScrollToBottom)
                    .opacity(0.5)
                    .accessibilityIdentifier("epubToBottomButton")
                    .accessibilityLabel(String(localized: "reader.scrollToBottom", defaultValue: "Cuộn xuống cuối"))
                #if os(iOS)
                    .offset(y: 12)
                #endif
            }

            VStack(spacing: 0) {
                ReaderIconButton(
                    symbol: "graduationcap",
                    theme: theme,
                    size: 34,
                    showsBackground: false,
                    action: onStudy
                )
                .accessibilityIdentifier("\(format.rawValue)StudyLoopButton")
                .accessibilityLabel(String(localized: "studyLoop.title", defaultValue: "Học tập & Ôn luyện"))

                ReaderIconButton(symbol: "sparkles", theme: theme, size: 34, showsBackground: false, action: onAI)
                    .keyboardShortcut(isActive ? KeyboardShortcut("\\", modifiers: .command) : nil)
                    .accessibilityIdentifier("\(format.rawValue)AIStudyButton")
                    .accessibilityLabel(String(localized: "ai.panel.toggle", defaultValue: "Trợ lý học tập AI"))
            }
            .background {
                Capsule()
                    .fill(theme.chipBackground)
                    .frame(width: 34)
                #if os(iOS)
                    .padding(.vertical, 5)
                #endif
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        #if os(macOS)
            .padding(.bottom, 12)
        #else
            .padding(.bottom, -6)
        #endif
    }
}
