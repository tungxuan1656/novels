import Foundation

nonisolated enum BookSearchTarget: Equatable, Sendable {
    case epub(spineIndex: Int, utf16Start: Int, utf16Length: Int, witness: String)
    case pdf(pageIndex: Int, utf16Start: Int, utf16Length: Int, witness: String)
}

nonisolated struct BookSearchMatch: Identifiable, Equatable, Sendable {
    let id: String
    let sectionTitle: String
    let snippet: String
    let matchUTF16Location: Int
    let matchUTF16Length: Int
    let target: BookSearchTarget

    var matchRangeInSnippet: Range<String.Index>? {
        let nsRange = NSRange(location: matchUTF16Location, length: matchUTF16Length)
        return Range(nsRange, in: snippet)
    }
}

nonisolated enum BookSearchEvent: Sendable {
    case batch(scanned: Int, total: Int, matches: [BookSearchMatch])
    case completed(scanned: Int, total: Int, reachedLimit: Bool, hasExtractableText: Bool = true)
}

nonisolated struct BookSearchSnippet: Equatable, Sendable {
    let text: String
    let matchUTF16Location: Int
    let matchUTF16Length: Int
}

nonisolated enum BookSearchMatcher {
    static let defaultSnippetRadius = 55
    static let maxWitnessUTF16Length = 64

    static func normalizeQuery(_ raw: String) -> String {
        collapseWhitespace(raw)
    }

    static func collapseWhitespace(_ input: String) -> String {
        var result = ""
        result.reserveCapacity(input.count)
        var pendingSpace = false
        for character in input {
            if character.isWhitespace {
                if !result.isEmpty {
                    pendingSpace = true
                }
            } else {
                if pendingSpace {
                    result.append(" ")
                    pendingSpace = false
                }
                result.append(character)
            }
        }
        return result
    }

    /// Maps Vietnamese `đ`/`Đ` (and PDF ToUnicode Eth `Ð` U+00D0 fallback) to `d`/`D`
    /// while preserving 1:1 UTF-16 code-unit offsets.
    static func replaceVietnameseD(_ input: String) -> String {
        guard input.contains("đ") || input.contains("Đ") || input.contains("\u{00D0}") else { return input }
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(input.unicodeScalars.count)
        for scalar in input.unicodeScalars {
            if scalar.value == 0x0111 {
                scalars.append("d")
            } else if scalar.value == 0x0110 || scalar.value == 0x00D0 {
                scalars.append("D")
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    static func matchRanges(
        in text: String,
        query: String,
        ignoreDiacritics: Bool,
        limit: Int? = nil
    ) -> [Range<String.Index>] {
        let normalizedQuery = normalizeQuery(query)
        guard !text.isEmpty, !normalizedQuery.isEmpty else { return [] }
        if let limit, limit <= 0 {
            return []
        }

        let originalNS = text as NSString
        let totalLength = originalNS.length
        guard totalLength > 0 else { return [] }

        let haystackNS: NSString
        let needle: String
        let options: NSString.CompareOptions
        if ignoreDiacritics {
            haystackNS = replaceVietnameseD(text) as NSString
            needle = replaceVietnameseD(normalizedQuery)
            options = [.caseInsensitive, .diacriticInsensitive]
        } else {
            haystackNS = originalNS
            needle = normalizedQuery
            options = [.caseInsensitive]
        }

        var ranges: [Range<String.Index>] = []
        var location = 0
        while location < totalLength {
            let searchRange = NSRange(location: location, length: totalLength - location)
            let found = haystackNS.range(of: needle, options: options, range: searchRange)
            guard found.location != NSNotFound, found.length > 0 else { break }

            var upper = found.location + found.length
            if ignoreDiacritics {
                while upper < totalLength, isCombiningMark(originalNS.character(at: upper)) {
                    upper += 1
                }
            }
            let adjusted = NSRange(location: found.location, length: upper - found.location)
            if let swiftRange = Range(adjusted, in: text) {
                ranges.append(swiftRange)
                if let limit, ranges.count >= limit {
                    break
                }
            }
            location = max(found.location + 1, upper)
        }
        return ranges
    }

    static func makeSnippet(
        in text: String,
        matchRange: Range<String.Index>,
        contextRadius: Int = defaultSnippetRadius
    ) -> BookSearchSnippet {
        let windowStart = snippetStartIndex(in: text, before: matchRange.lowerBound, radius: contextRadius)
        let windowEnd = snippetEndIndex(in: text, after: matchRange.upperBound, radius: contextRadius)

        let needsLeadingEllipsis = windowStart > text.startIndex
        let needsTrailingEllipsis = windowEnd < text.endIndex

        let leading = sanitizeLineBreaks(String(text[windowStart ..< matchRange.lowerBound]))
        let matched = sanitizeLineBreaks(String(text[matchRange]))
        let trailing = sanitizeLineBreaks(String(text[matchRange.upperBound ..< windowEnd]))

        let prefix = (needsLeadingEllipsis ? "…" : "") + leading
        let snippet = prefix + matched + trailing + (needsTrailingEllipsis ? "…" : "")

        return BookSearchSnippet(
            text: snippet,
            matchUTF16Location: prefix.utf16.count,
            matchUTF16Length: matched.utf16.count
        )
    }

    /// Exact literal projected substring starting at the match UTF-16 offset
    /// (extended forward to at least 24 UTF-16 units when available to detect in-bounds drift).
    static func literalWitness(in text: String, matchRange: Range<String.Index>) -> String {
        let nsRange = NSRange(matchRange, in: text)
        let nsText = text as NSString
        let available = nsText.length - nsRange.location
        guard available > 0 else { return "" }
        var length = min(available, max(nsRange.length, 24), maxWitnessUTF16Length)
        if length > 1, (0xD800 ... 0xDBFF).contains(nsText.character(at: nsRange.location + length - 1)) {
            length -= 1
        }
        return nsText.substring(with: NSRange(location: nsRange.location, length: length))
    }

    private static func snippetStartIndex(
        in text: String,
        before lowerBound: String.Index,
        radius: Int
    ) -> String.Index {
        guard let candidate = text.index(lowerBound, offsetBy: -radius, limitedBy: text.startIndex) else {
            return text.startIndex
        }
        guard candidate > text.startIndex else { return text.startIndex }
        let snapLimit = text.index(candidate, offsetBy: 16, limitedBy: lowerBound) ?? lowerBound
        if let space = text[candidate ..< snapLimit].firstIndex(where: \.isWhitespace) {
            let afterSpace = text.index(after: space)
            if afterSpace <= lowerBound {
                return afterSpace
            }
        }
        return candidate
    }

    private static func snippetEndIndex(
        in text: String,
        after upperBound: String.Index,
        radius: Int
    ) -> String.Index {
        guard let candidate = text.index(upperBound, offsetBy: radius, limitedBy: text.endIndex) else {
            return text.endIndex
        }
        guard candidate < text.endIndex else { return text.endIndex }
        let snapLimit = text.index(candidate, offsetBy: -16, limitedBy: upperBound) ?? upperBound
        if let space = text[snapLimit ..< candidate].lastIndex(where: \.isWhitespace) {
            if space >= upperBound {
                return space
            }
        }
        return candidate
    }

    private static func sanitizeLineBreaks(_ input: String) -> String {
        guard input.contains("\n") || input.contains("\r") else { return input }
        return input
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static func isCombiningMark(_ unit: unichar) -> Bool {
        (0x0300 ... 0x036F).contains(unit)
            || (0x1AB0 ... 0x1AFF).contains(unit)
            || (0x1DC0 ... 0x1DFF).contains(unit)
            || (0xFE20 ... 0xFE2F).contains(unit)
    }
}
