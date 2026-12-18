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
        "style-src abook-epub: 'unsafe-inline'",
        "img-src abook-epub: data:",
        "font-src abook-epub: data:",
        "connect-src 'none'",
        "media-src 'none'",
        "object-src 'none'",
        "frame-src 'none'",
        "base-uri 'none'",
        "form-action 'none'",
    ].joined(separator: "; ") + ";"

    struct BundledFontFace: Sendable {
        let fileName: String
        let weight: String
        let style: String
    }

    static let bundledFontFaces: [String: [BundledFontFace]] = [
        "Be Vietnam Pro": [
            BundledFontFace(fileName: "BeVietnamPro-Regular.ttf", weight: "400", style: "normal"),
            BundledFontFace(fileName: "BeVietnamPro-Italic.ttf", weight: "400", style: "italic"),
            BundledFontFace(fileName: "BeVietnamPro-Bold.ttf", weight: "700", style: "normal"),
            BundledFontFace(fileName: "BeVietnamPro-BoldItalic.ttf", weight: "700", style: "italic"),
        ],
        "Google Sans": [
            BundledFontFace(fileName: "GoogleSans-Variable.ttf", weight: "100 900", style: "normal"),
            BundledFontFace(fileName: "GoogleSans-Italic-Variable.ttf", weight: "100 900", style: "italic"),
        ],
        "Inter": [
            BundledFontFace(fileName: "Inter-Variable.ttf", weight: "100 900", style: "normal"),
            BundledFontFace(fileName: "Inter-Italic-Variable.ttf", weight: "100 900", style: "italic"),
        ],
        "Lora": [
            BundledFontFace(fileName: "Lora-Variable.ttf", weight: "100 900", style: "normal"),
            BundledFontFace(fileName: "Lora-Italic-Variable.ttf", weight: "100 900", style: "italic"),
        ],
        "Merriweather": [
            BundledFontFace(fileName: "Merriweather-Variable.ttf", weight: "100 900", style: "normal"),
            BundledFontFace(fileName: "Merriweather-Italic-Variable.ttf", weight: "100 900", style: "italic"),
        ],
        "Noto Sans": [
            BundledFontFace(fileName: "NotoSans-Variable.ttf", weight: "100 900", style: "normal"),
            BundledFontFace(fileName: "NotoSans-Italic-Variable.ttf", weight: "100 900", style: "italic"),
        ],
        "Noto Serif": [
            BundledFontFace(fileName: "NotoSerif-Variable.ttf", weight: "100 900", style: "normal"),
            BundledFontFace(fileName: "NotoSerif-Italic-Variable.ttf", weight: "100 900", style: "italic"),
        ],
    ]

    static let allowedFontFileNames = Set(bundledFontFaces.values.flatMap { $0.map(\.fileName) })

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
        isMac: Bool,
        textAlignment: EPUBTextAlignment = .original
    ) -> String {
        let colors = palette(for: theme)
        let fontRule = fontDeclaration(for: typography.font)
        let fontSize = String(format: "%.1f", min(max(12, typography.fontSize), 40))
        let lineSpacing = String(format: "%.1f", min(max(1, typography.lineHeight), 50))
        let bodyLayoutRule = isMac
            ? "max-width: 800px; margin: 0 auto !important;"
            : "margin: 0 !important;"
        let alignmentRule = textAlignment.cssValue.map { value in
            """

            :root [data-abook-prose] {
              text-align: \(value) !important;
            }
            """
        } ?? ""

        return """
        \(fontRule.fontFace)
        :root {
          --abook-bg: \(colors.background);
          --abook-fg: \(colors.textPrimary);
          --abook-muted: \(colors.textMuted);
          --abook-border: \(colors.border);
          --abook-chip: \(colors.chipBackground);
          --abook-accent: \(colors.accent);
          color-scheme: \(colors.isDark ? "dark" : "light");
        }
        html {
          background-color: var(--abook-bg) !important;
          color: var(--abook-fg) !important;
          font-size: \(fontSize)px !important;
          margin: 0 !important;
          scroll-padding-top: 72px !important;
          -webkit-text-size-adjust: 100%;
        }
        body {
          background-color: var(--abook-bg) !important;
          color: var(--abook-fg) !important;
          font-family: \(fontRule.family) !important;
          font-size: \(fontSize)px !important;
          line-height: calc(1em + \(lineSpacing)px) !important;
          padding: 64px 16px 120px 16px !important;
          \(bodyLayoutRule)
          overflow-wrap: break-word;
          word-wrap: break-word;
        }
        p, li, blockquote, dd {
          line-height: calc(1em + \(lineSpacing)px) !important;
        }\(alignmentRule)
        \(Self.sharedElementRules)
        """
    }

    private static let sharedElementRules = """
    p, div, span, li, dd, dt, blockquote, figcaption, td, th,
    h1, h2, h3, h4, h5, h6,
    font, b, strong, i, em, u, s, small, big, sup, sub, caption, label, pre, code {
      color: var(--abook-fg) !important;
    }
    p, div, span, li, dd, dt, blockquote, figcaption, td, th, h1, h2, h3, h4, h5, h6 {
      font-family: inherit !important;
    }
    p, div, span, section, article, main, li, dd, dt, header, footer, aside, figure, figcaption, nav,
    table, tbody, thead, tfoot, caption, tr, td, font, h1, h2, h3, h4, h5, h6 {
      background: transparent !important;
    }
    a, a * {
      color: var(--abook-accent) !important;
    }
    h1, h2, h3, h4, h5, h6 {
      line-height: 1.3 !important;
      font-weight: 700 !important;
      margin-top: 1.2em;
      margin-bottom: 0.6em;
    }
    h1 { font-size: 1.45em !important; }
    h2 { font-size: 1.3em !important; }
    h3 { font-size: 1.18em !important; }
    h4 { font-size: 1.08em !important; }
    h5 { font-size: 1.02em !important; }
    h6 { font-size: 1em !important; }
    b, strong { font-weight: 700; }
    i, em { font-style: italic; }
    blockquote {
      margin: 1em 0;
      padding: 0.6em 1em;
      border-left: 3px solid var(--abook-border);
      background-color: var(--abook-chip) !important;
      color: var(--abook-muted) !important;
    }
    pre, code {
      font-family: ui-monospace, Menlo, monospace !important;
      background-color: var(--abook-chip) !important;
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
      border-top: 1px solid var(--abook-border);
      margin: 1.5em 0;
    }
    img, svg, figure, video {
      max-width: 100% !important;
      height: auto !important;
    }
    .abook-table-wrap {
      width: 100%;
      overflow-x: auto;
      -webkit-overflow-scrolling: touch;
      margin: 16px 0;
    }
    table {
      border-collapse: collapse !important;
      font-size: 0.92em;
    }
    table:not([border="0"]) {
      min-width: 100%;
    }
    th, td {
      text-align: left;
      vertical-align: top;
    }
    table:not([border="0"]) > tr > :is(th, td),
    table:not([border="0"]) > :is(thead, tbody, tfoot) > tr > :is(th, td) {
      border: 1px solid var(--abook-border) !important;
      padding: 8px 10px !important;
    }
    th {
      font-weight: 600;
    }
    table:not([border="0"]) > tr > th,
    table:not([border="0"]) > :is(thead, tbody, tfoot) > tr > th {
      background-color: var(--abook-chip) !important;
    }
    mark.abook-hl {
      background-color: rgba(255, 212, 59, 0.42) !important;
      color: inherit !important;
      border-radius: 2px;
      padding: 0 1px;
    }
    """

    private static func fontDeclaration(for fontName: String) -> (fontFace: String, family: String) {
        if let faces = bundledFontFaces[fontName] {
            let css = faces.map { face in
                """
                @font-face {
                  font-family: 'ABookReadingFont';
                  src: url('abook-epub://fonts/\(face.fileName)') format('truetype');
                  font-weight: \(face.weight);
                  font-style: \(face.style);
                }
                """
            }.joined(separator: "\n")
            return (css, "'ABookReadingFont', -apple-system, BlinkMacSystemFont, sans-serif")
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
