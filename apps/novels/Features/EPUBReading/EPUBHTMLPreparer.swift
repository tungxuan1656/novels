import Foundation

/// Prepares raw EPUB chapter XHTML/HTML for offline script-disabled WebKit rendering.
/// Normalizes self-closing non-void XHTML tags (including HTML5 RCDATA/RAWTEXT tags like `<title/>`),
/// strips `<base>`, `<meta http-equiv="refresh">`, and `<link>` network hints (`dns-prefetch`, `preconnect`,
/// `prefetch`, `prerender`), and injects only viewport + theme `<style>` (never `<script>`).
nonisolated enum EPUBHTMLPreparer {
    private static let nonVoidSelfClosingPattern =
        "<(a|div|span|p|section|article|blockquote|li|td|th|pre|code|b|i|em|strong|h[1-6]"
            + "|title|style|script|textarea|iframe)(\\b[^<>]*?)\\s*/>"

    private static let quotedAttrs = "(?:\"[^\"]*\"|'[^']*'|[^>\"'])*"

    private static let metaRefreshPattern =
        "<meta\\b\(quotedAttrs)http-equiv\\s*=\\s*[\"']?refresh[\"']?\(quotedAttrs)>"

    private static let baseTagPattern =
        "<base\\b\(quotedAttrs)>"

    private static let networkHintLinkPattern =
        "<link\\b\(quotedAttrs)rel\\s*=\\s*[\"']?[^\"'>]*(?:dns-prefetch|preconnect|prefetch|prerender)"
            + "[^\"'>]*[\"']?\(quotedAttrs)>"

    static func prepareChapterHTML(_ rawData: Data, css: String) -> Data {
        let decoded = EPUBParser.decodeText(rawData) ?? ""
        var html = normalizeSelfClosingNonVoidTags(decoded)
        html = stripPattern(metaRefreshPattern, from: html)
        html = stripPattern(baseTagPattern, from: html)
        html = stripPattern(networkHintLinkPattern, from: html)

        let headInjection = """
        <meta name="viewport" content="width=device-width, initial-scale=1.0, viewport-fit=cover">
        <style id="novels-epub-theme">
        \(css)
        </style>
        """

        if let headClose = html.range(of: "</head>", options: .caseInsensitive) {
            html.insert(contentsOf: "\n\(headInjection)\n", at: headClose.lowerBound)
        } else if let bodyOpen = html.range(of: "<body", options: .caseInsensitive) {
            html.insert(contentsOf: "<head>\(headInjection)</head>\n", at: bodyOpen.lowerBound)
        } else {
            html = "<!DOCTYPE html><html><head>\(headInjection)</head><body>\(html)</body></html>"
        }
        return Data(html.utf8)
    }

    static func normalizeSelfClosingNonVoidTags(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: nonVoidSelfClosingPattern,
            options: [.caseInsensitive]
        ) else { return input }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "<$1$2></$1>")
    }

    private static func stripPattern(_ pattern: String, from input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return input
        }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "")
    }
}
