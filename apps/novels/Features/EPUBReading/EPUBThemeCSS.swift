// swiftlint:disable trailing_comma
import Foundation

nonisolated struct EPUBThemePalette: Equatable, Sendable {
    let background: String
    let textPrimary: String
    let textMuted: String
    let border: String
    let chipBackground: String
    let accent: String
    let isDark: Bool
}

nonisolated enum EPUBThemeCSS {
    static let contentSecurityPolicy = [
        "default-src 'none'",
        "script-src 'none'",
        "style-src novels-epub: 'unsafe-inline'",
        "img-src novels-epub: data:",
        "font-src novels-epub: data:",
        "connect-src 'none'",
        "media-src 'none'",
        "object-src 'none'",
        "frame-src 'none'",
        "base-uri 'none'",
        "form-action 'none'",
    ].joined(separator: "; ") + ";"

    static let bundledFontFiles: [String: String] = [
        "Arial": "Arial.ttf",
        "Be Vietnam Pro": "BeVietnamPro.ttf",
        "Georgia": "Georgia.ttf",
        "Google Sans": "GoogleSans.ttf",
        "Inter": "Inter.ttf",
        "Lato": "Lato.ttf",
        "Lora": "Lora.ttf",
        "Merriweather": "Merriweather.ttf",
        "Montserrat": "Montserrat.ttf",
        "Montserrat Alternates": "MontserratAlternates.ttf",
        "Noto Sans": "NotoSans.ttf",
        "Noto Serif": "NotoSerif.ttf",
        "Open Sans": "OpenSans.ttf",
        "PT Sans": "PTSans.ttf",
        "PT Serif": "PTSerif.ttf",
        "Raleway": "Raleway.ttf",
        "Roboto": "Roboto.ttf",
        "Space Mono": "SpaceMono.ttf",
        "Times New Roman": "TimesNewRoman.ttf",
        "Verdana": "Verdana.ttf",
        "Work Sans": "WorkSans.ttf",
    ]

    static let allowedFontFileNames = Set(bundledFontFiles.values)

    static func palette(for theme: ReadingTheme) -> EPUBThemePalette {
        // swiftlint:disable switch_case_alignment
        switch theme {
            case .sach:
                return EPUBThemePalette(
                    background: "#F7F1E3",
                    textPrimary: "#38342E",
                    textMuted: "#655C4E",
                    border: "#D8CCAC",
                    chipBackground: "#E7DEC7",
                    accent: "#2563EB",
                    isDark: false
                )
            case .xanhDiu:
                return EPUBThemePalette(
                    background: "#EEF3F0",
                    textPrimary: "#29332F",
                    textMuted: "#55645D",
                    border: "#C2CFC8",
                    chipBackground: "#DCE5DF",
                    accent: "#2563EB",
                    isDark: false
                )
            case .xanhLam:
                return EPUBThemePalette(
                    background: "#EEF4F8",
                    textPrimary: "#29343B",
                    textMuted: "#55636E",
                    border: "#BFD0DC",
                    chipBackground: "#DCE6EE",
                    accent: "#2563EB",
                    isDark: false
                )
            case .dem:
                return EPUBThemePalette(
                    background: "#1C1C1E",
                    textPrimary: "#D2D2D2",
                    textMuted: "#A8A8A8",
                    border: "#3A3A3C",
                    chipBackground: "#2C2C2E",
                    accent: "#7AB8FF",
                    isDark: true
                )
            case .amoled:
                return EPUBThemePalette(
                    background: "#000000",
                    textPrimary: "#C8C8C8",
                    textMuted: "#A0A0A0",
                    border: "#2E2E30",
                    chipBackground: "#1C1C1E",
                    accent: "#7AB8FF",
                    isDark: true
                )
        }
        // swiftlint:enable switch_case_alignment
    }

    static func build(
        theme: ReadingTheme,
        typography: TypographySetting,
        isMac: Bool
    ) -> String {
        let colors = palette(for: theme)
        let fontRule = fontDeclaration(for: typography.font)
        let fontSize = String(format: "%.1f", min(max(12, typography.fontSize), 40))
        let lineSpacing = String(format: "%.1f", min(max(1, typography.lineHeight), 50))
        let maxWidthRule = isMac ? "max-width: 800px; margin: 0 auto !important;" : ""

        return """
        \(fontRule.fontFace)
        :root {
          --novels-bg: \(colors.background);
          --novels-fg: \(colors.textPrimary);
          --novels-muted: \(colors.textMuted);
          --novels-border: \(colors.border);
          --novels-chip: \(colors.chipBackground);
          --novels-accent: \(colors.accent);
          color-scheme: \(colors.isDark ? "dark" : "light");
        }
        html {
          background-color: var(--novels-bg) !important;
          color: var(--novels-fg) !important;
          -webkit-text-size-adjust: 100%;
        }
        body {
          background-color: var(--novels-bg) !important;
          color: var(--novels-fg) !important;
          font-family: \(fontRule.family) !important;
          font-size: \(fontSize)px !important;
          line-height: calc(1em + \(lineSpacing)px) !important;
          padding: 64px 16px 120px 16px !important;
          \(maxWidthRule)
          overflow-wrap: break-word;
          word-wrap: break-word;
        }
        p, li, blockquote, dd {
          line-height: calc(1em + \(lineSpacing)px) !important;
        }
        \(Self.sharedElementRules)
        """
    }

    private static let sharedElementRules = """
    p, div, span, li, dd, dt, blockquote, figcaption, td, th, h1, h2, h3, h4, h5, h6 {
      color: var(--novels-fg) !important;
      font-family: inherit !important;
    }
    p, div, section, article, main, li {
      background-color: transparent !important;
    }
    a, a * {
      color: var(--novels-accent) !important;
    }
    h1, h2, h3, h4, h5, h6 {
      line-height: 1.3 !important;
      margin-top: 1.2em;
      margin-bottom: 0.6em;
    }
    b, strong { font-weight: 700; }
    i, em { font-style: italic; }
    blockquote {
      margin: 1em 0;
      padding: 0.6em 1em;
      border-left: 3px solid var(--novels-border);
      background-color: var(--novels-chip) !important;
      color: var(--novels-muted) !important;
    }
    pre, code {
      font-family: ui-monospace, Menlo, monospace !important;
      background-color: var(--novels-chip) !important;
      border-radius: 6px;
    }
    pre {
      padding: 12px;
      overflow-x: auto;
      -webkit-overflow-scrolling: touch;
    }
    code { padding: 0.1em 0.3em; }
    pre code { padding: 0; background-color: transparent !important; }
    hr {
      border: 0;
      border-top: 1px solid var(--novels-border);
      margin: 1.5em 0;
    }
    img, svg, figure, video {
      max-width: 100% !important;
      height: auto !important;
    }
    .novels-table-wrap {
      width: 100%;
      overflow-x: auto;
      -webkit-overflow-scrolling: touch;
      margin: 16px 0;
    }
    table {
      border-collapse: collapse !important;
      min-width: 100%;
      font-size: 0.92em;
    }
    th, td {
      border: 1px solid var(--novels-border) !important;
      padding: 8px 10px !important;
      text-align: left;
      vertical-align: top;
    }
    th {
      background-color: var(--novels-chip) !important;
      font-weight: 600;
    }
    """

    private static func fontDeclaration(for fontName: String) -> (fontFace: String, family: String) {
        if let fileName = bundledFontFiles[fontName] {
            let face = """
            @font-face {
              font-family: 'NovelsReadingFont';
              src: url('novels-epub://fonts/\(fileName)') format('truetype');
            }
            """
            return (face, "'NovelsReadingFont', -apple-system, BlinkMacSystemFont, sans-serif")
        }
        // swiftlint:disable switch_case_alignment
        switch fontName {
            case "Serif":
                return ("", "ui-serif, Georgia, serif")
            case "Mono":
                return ("", "ui-monospace, Menlo, monospace")
            default:
                return ("", "-apple-system, BlinkMacSystemFont, sans-serif")
        }
        // swiftlint:enable switch_case_alignment
    }
}

// swiftlint:enable trailing_comma
