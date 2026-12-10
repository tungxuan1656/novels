// swiftlint:disable trailing_comma
import Foundation
import SwiftSoup

/// Prepares raw EPUB chapter XHTML/HTML for offline script-disabled WebKit rendering.
/// Normalizes self-closing non-void XHTML tags, strips `<base>`, `<meta http-equiv="refresh">`,
/// and network-hint/remote `<link>` tags, and injects only viewport + theme `<style>` (never `<script>`).
nonisolated enum EPUBHTMLPreparer {
    private static let nonVoidSelfClosingPattern =
        "<(a|div|span|p|section|article|blockquote|li|td|th|pre|code|b|i|em|strong|h[1-6])(\\b[^<>]*?)\\s*/>"

    private static let forbiddenLinkRelTokens: Set<String> = [
        "dns-prefetch",
        "preconnect",
        "prefetch",
        "preload",
        "prerender",
        "modulepreload",
        "pingback",
    ]

    private static let remoteSchemes = ["http:", "https:", "//", "ws:", "wss:", "ftp:", "data:"]

    static func prepareChapterHTML(_ rawData: Data, css: String) -> Data {
        let decoded = EPUBParser.decodeText(rawData) ?? ""
        var html = normalizeSelfClosingNonVoidTags(decoded)
        html = stripUnsafeHeadTags(html)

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

    /// Scans HTML tags quote-safely and strips `<base>`, `<meta http-equiv="refresh">`,
    /// and `<link>` elements carrying network hints (`dns-prefetch`, `preconnect`, etc.) or remote `href`s.
    static func stripUnsafeHeadTags(_ input: String) -> String {
        var output = ""
        output.reserveCapacity(input.count)

        var index = input.startIndex
        while index < input.endIndex {
            guard let lt = input[index...].firstIndex(of: "<") else {
                output.append(contentsOf: input[index...])
                break
            }
            output.append(contentsOf: input[index ..< lt])

            guard let tagEnd = findTagEnd(in: input, from: lt) else {
                output.append(contentsOf: input[lt...])
                break
            }
            let afterEnd = input.index(after: tagEnd)
            let rawTag = String(input[lt ..< afterEnd])
            if !shouldStripTag(rawTag) {
                output.append(rawTag)
            }
            index = afterEnd
        }
        return output
    }

    private static func findTagEnd(in text: String, from start: String.Index) -> String.Index? {
        var cursor = text.index(after: start)
        var quote: Character?
        while cursor < text.endIndex {
            let ch = text[cursor]
            if let activeQuote = quote {
                if ch == activeQuote {
                    quote = nil
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == ">" {
                return cursor
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }

    private static func shouldStripTag(_ rawTag: String) -> Bool {
        guard let name = leadingTagName(rawTag) else { return false }
        if name == "base" {
            return true
        }
        if name == "meta" {
            guard let element = parseSingleElement(rawTag, expectedTag: "meta") else {
                return rawTag.lowercased().contains("refresh")
            }
            let httpEquiv = ((try? element.attr("http-equiv")) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return httpEquiv == "refresh"
        }
        if name == "link" {
            guard let element = parseSingleElement(rawTag, expectedTag: "link") else {
                return true
            }
            let rel = ((try? element.attr("rel")) ?? "").lowercased()
            let relTokens = rel.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if relTokens.contains(where: { forbiddenLinkRelTokens.contains($0) }) {
                return true
            }
            let href = ((try? element.attr("href")) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if remoteSchemes.contains(where: { href.hasPrefix($0) }) {
                return true
            }
            return false
        }
        return false
    }

    private static func leadingTagName(_ rawTag: String) -> String? {
        var cursor = rawTag.index(after: rawTag.startIndex)
        guard cursor < rawTag.endIndex else { return nil }
        let first = rawTag[cursor]
        if first == "/" || first == "!" || first == "?" {
            return nil
        }
        let start = cursor
        while cursor < rawTag.endIndex {
            let ch = rawTag[cursor]
            if ch.isASCII, ch.isLetter || ch.isNumber || ch == "-" || ch == ":" {
                cursor = rawTag.index(after: cursor)
            } else {
                break
            }
        }
        guard cursor > start else { return nil }
        return rawTag[start ..< cursor].lowercased()
    }

    private static func parseSingleElement(_ rawTag: String, expectedTag: String) -> Element? {
        guard let doc = try? SwiftSoup.parse("<html><head>\(rawTag)</head></html>"),
              let element = try? doc.select(expectedTag).first()
        else {
            return nil
        }
        return element
    }
}

// swiftlint:enable trailing_comma
