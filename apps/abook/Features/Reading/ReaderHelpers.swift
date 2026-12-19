import CoreText
import Foundation
import SwiftUI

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

    private static let nativeFontNames = EPUBThemeCSS.bundledFontFaces.compactMapValues { faces -> String? in
        guard let fileName = faces.first?.fileName,
              let url = Bundle.main.url(forResource: fileName, withExtension: nil),
              let provider = CGDataProvider(url: url as CFURL),
              let name = CGFont(provider)?.postScriptName else { return nil }
        #if os(macOS)
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        #endif
        return name as String
    }

    static func readAloudFont(_ typography: TypographySetting) -> Font {
        let size = min(max(12, typography.fontSize), 40)
        let name = normalizedFontName(typography.font)
        if let nativeName = nativeFontNames[name] {
            return .custom(nativeName, size: size, relativeTo: .body)
        }
        let designs: [String: Font.Design] = ["Serif": .serif, "Mono": .monospaced]
        let design = designs[name] ?? .default
        return .system(size: size, design: design)
    }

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
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(isEnabled ? theme.iconTint : theme.iconTint.opacity(theme.disabledIconOpacity))
                .frame(width: size, height: size)
                .background(theme.chipBackground, in: Circle())
            #if os(iOS)
                .a11yHitTarget()
            #else
                .contentShape(Circle())
            #endif
        }
        .buttonStyle(.plain)
    }
}

struct ReaderPillButton: View {
    @Environment(\.isEnabled) private var isEnabled

    let symbol: String
    let theme: ReadingTheme
    var isNavigation = false
    var axis: Axis = .horizontal
    var glyphShift: CGFloat = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(
                    size: axis == .vertical ? 16 : isNavigation ? 10 : 12,
                    weight: isNavigation ? .bold : .semibold
                ))
                .foregroundStyle(isEnabled ? theme.iconTint : theme.iconTint.opacity(theme.disabledIconOpacity))
            #if os(iOS)
                .offset(x: axis == .horizontal ? glyphShift : 0, y: axis == .vertical ? glyphShift : 0)
                .a11yHitTarget()
            #else
                .frame(width: axis == .vertical ? 38 : 20, height: axis == .vertical ? 26 : 28)
                .contentShape(Rectangle())
            #endif
        }
        .buttonStyle(.plain)
    }
}

enum ReaderHeaderLayout {
    #if os(iOS)
    // Seven 44-point targets plus gaps must fit the 320-point zoomed width.
    static let spacing: CGFloat = 0
    static let actionSpacing: CGFloat = 0
    static let pairSpacing: CGFloat = 0
    static let sidePadding: CGFloat = 3
    #else
    static let spacing: CGFloat? = nil
    static let actionSpacing: CGFloat = 2
    static let pairSpacing: CGFloat = 0
    static let sidePadding: CGFloat = 8
    #endif
}

extension View {
    func readerHeaderPill(theme: ReadingTheme) -> some View {
        #if os(iOS)
        background {
            Capsule()
                .fill(theme.chipBackground)
                .frame(height: 28)
                .padding(.horizontal, 7)
        }
        #else
        padding(.horizontal, 2)
            .background {
                Capsule()
                    .fill(theme.chipBackground)
                    .frame(height: 28)
            }
        #endif
    }
}

struct ReaderBottomFloatingBar: View {
    let theme: ReadingTheme
    let format: BookFormat
    let isActive: Bool
    let hasSavedStudy: Bool
    let onLearn: () -> Void
    let onSavedStudy: () -> Void
    let onAI: () -> Void
    var onScrollToBottom: (() -> Void)?

    var body: some View {
        ZStack(alignment: .bottom) {
            if let onScrollToBottom {
                ReaderIconButton(symbol: "arrow.down", theme: theme, size: 24, iconSize: 12, action: onScrollToBottom)
                    .accessibilityIdentifier("epubToBottomButton")
                    .accessibilityLabel(String(localized: "reader.scrollToBottom", defaultValue: "Cuộn xuống cuối"))
                #if os(iOS)
                    .offset(y: 12)
                #endif
            }

            VStack(spacing: 0) {
                ReaderPillButton(symbol: "graduationcap", theme: theme, axis: .vertical, glyphShift: 5, action: onLearn)
                    .accessibilityIdentifier("\(format.rawValue)LearnButton")
                    .accessibilityLabel(String(localized: "learn.title", defaultValue: "Học cùng sách"))
                    .contextMenu { savedStudyAction }
                    .accessibilityActions { savedStudyAction }

                ReaderPillButton(symbol: "sparkles", theme: theme, axis: .vertical, glyphShift: -5, action: onAI)
                    .keyboardShortcut(isActive ? KeyboardShortcut("\\", modifiers: .command) : nil)
                    .accessibilityIdentifier("\(format.rawValue)AIStudyButton")
                    .accessibilityLabel(String(localized: "ai.panel.toggle", defaultValue: "Trợ lý học tập AI"))
            }
            #if os(macOS)
            .padding(.vertical, 2)
            #endif
            .background {
                Capsule()
                    .fill(theme.chipBackground)
                    .frame(width: 38)
                #if os(iOS)
                    .padding(.vertical, 4)
                #endif
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        #if os(macOS)
            .padding(.bottom, 12)
        #else
            .padding(.bottom, 0)
        #endif
    }

    @ViewBuilder private var savedStudyAction: some View {
        if hasSavedStudy {
            Button(action: onSavedStudy) {
                Label(
                    String(localized: "studyLoop.title", defaultValue: "Học tập & Ôn luyện"),
                    systemImage: "tray.full"
                )
            }
            .accessibilityIdentifier("\(format.rawValue)StudyLoopButton")
        }
    }
}

extension BookStudyLoopModel {
    var hasSavedStudyLoop: Bool {
        errorMessage == nil && (!snapshot.lessons.isEmpty || !snapshot.practiceCards.isEmpty)
    }
}
