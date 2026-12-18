import Foundation
import PDFKit
import SwiftSoup

nonisolated enum BookSearchSource: Sendable {
    case epub(book: EPUBBook, archiveURL: URL, archive: EPUBArchive? = nil)
    case pdf(book: PDFBook, handle: PinnedPDFHandle)
}

/// EPUB body text projection. The flat output matches the WebKit bridge.
nonisolated enum EPUBTextProjection {
    static let skipTags: [String] = ["SCRIPT", "STYLE", "NOSCRIPT", "TEMPLATE"]

    // swiftlint:disable trailing_comma
    static let blockTags: [String] = [
        "ADDRESS", "ARTICLE", "ASIDE", "BLOCKQUOTE", "BR", "CAPTION", "DD", "DETAILS",
        "DIALOG", "DIV", "DL", "DT", "FIELDSET", "FIGCAPTION", "FIGURE", "FOOTER",
        "FORM", "H1", "H2", "H3", "H4", "H5", "H6", "HEADER", "HR", "LI", "MAIN",
        "NAV", "OL", "P", "PRE", "SECTION", "SUMMARY", "TABLE", "TBODY", "TD",
        "TFOOT", "TH", "THEAD", "TR", "UL",
    ]
    // swiftlint:enable trailing_comma

    private static let skipTagSet = Set(skipTags)
    private static let blockTagSet = Set(blockTags)

    /// Exact ECMAScript whitespace code units so Swift and JS collapse spaces identically
    /// (including NBSP and BOM, excluding NEL).
    static func isWhitespace(_ unit: UInt16) -> Bool {
        switch unit {
            // swiftlint:disable switch_case_alignment
            case 0x0009 ... 0x000D, 0x0020, 0x00A0, 0x1680, 0x2000 ... 0x200A,
                 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
                return true
            default:
                return false
                // swiftlint:enable switch_case_alignment
        }
    }

    static func projectPreparedHTML(_ rawData: Data, preserveBlocks: Bool = false) -> String {
        let preparedData = EPUBHTMLPreparer.prepareChapterHTML(rawData, css: "")
        guard let html = String(data: preparedData, encoding: .utf8), !html.isEmpty else { return "" }
        return projectHTMLString(html, preserveBlocks: preserveBlocks)
    }

    static func projectHTMLString(_ html: String, preserveBlocks: Bool = false) -> String {
        guard !html.isEmpty, let doc = try? SwiftSoup.parse(html) else { return "" }
        let root: Node = doc.body() ?? doc
        var units: [UInt16] = []
        var separator: UInt16?

        func walk(_ node: Node) {
            if let textNode = node as? TextNode {
                for unit in textNode.getWholeText().utf16 {
                    if isWhitespace(unit) {
                        if !units.isEmpty, separator == nil {
                            separator = 0x0020
                        }
                    } else {
                        if let pending = separator {
                            units.append(pending)
                            separator = nil
                        }
                        units.append(unit)
                    }
                }
                return
            }
            guard let element = node as? Element else { return }
            let tag = element.tagName().uppercased()
            if skipTagSet.contains(tag) {
                return
            }
            let isBlock = blockTagSet.contains(tag)
            if isBlock, !units.isEmpty {
                separator = preserveBlocks ? 0x000A : 0x0020
            }
            for child in element.getChildNodes() {
                walk(child)
            }
            if isBlock, !units.isEmpty {
                separator = preserveBlocks ? 0x000A : 0x0020
            }
        }

        walk(root)
        return String(utf16CodeUnits: units, count: units.count)
    }
}

nonisolated enum BookSearchService {
    static let defaultMaxResults = 500

    static func search(
        source: BookSearchSource,
        query: String,
        ignoreDiacritics: Bool,
        maxResults: Int = defaultMaxResults,
        maxUnitIndex: Int? = nil
    ) -> AsyncStream<BookSearchEvent> {
        let normalizedQuery = BookSearchMatcher.normalizeQuery(query)
        let cap = max(1, maxResults)
        return AsyncStream { continuation in
            let worker = Task.detached(priority: .userInitiated) {
                guard !normalizedQuery.isEmpty else {
                    continuation.yield(.completed(scanned: 0, total: 0, reachedLimit: false))
                    continuation.finish()
                    return
                }
                // swiftlint:disable switch_case_alignment
                switch source {
                    case let .epub(book, archiveURL, pinnedArchive):
                        scanEPUB(
                            book: book,
                            archiveURL: archiveURL,
                            pinnedArchive: pinnedArchive,
                            query: normalizedQuery,
                            ignoreDiacritics: ignoreDiacritics,
                            maxResults: cap,
                            maxUnitIndex: maxUnitIndex,
                            continuation: continuation
                        )
                    case let .pdf(book, handle):
                        scanPDF(
                            book: book,
                            handle: handle,
                            query: normalizedQuery,
                            ignoreDiacritics: ignoreDiacritics,
                            maxResults: cap,
                            maxUnitIndex: maxUnitIndex,
                            continuation: continuation
                        )
                }
                // swiftlint:enable switch_case_alignment
                continuation.finish()
            }
            continuation.onTermination = { _ in
                worker.cancel()
            }
        }
    }

    // swiftlint:disable:next function_parameter_count
    private static func scanEPUB(
        book: EPUBBook,
        archiveURL: URL,
        pinnedArchive: EPUBArchive?,
        query: String,
        ignoreDiacritics: Bool,
        maxResults: Int,
        maxUnitIndex: Int?,
        continuation: AsyncStream<BookSearchEvent>.Continuation
    ) {
        let readableIndices = book.spine.indices.filter { index in
            if let maxUnitIndex, index > maxUnitIndex {
                return false
            }
            return EPUBSchemeHandler.isHTMLResource(
                path: book.spine[index].href,
                mediaType: book.spine[index].mediaType
            )
        }
        let total = readableIndices.count
        guard total > 0 else {
            continuation.yield(.completed(scanned: 0, total: 0, reachedLimit: false))
            return
        }
        guard let archive = pinnedArchive ?? (try? EPUBArchive(url: archiveURL)) else {
            continuation.yield(.completed(scanned: 0, total: total, reachedLimit: false))
            return
        }

        let linearOrder = Dictionary(uniqueKeysWithValues: book.linearSpineIndices.enumerated().map { ($1, $0) })
        let linearCount = book.linearSpineIndices.count
        var totalFound = 0
        var lastScanned = 0

        for (scanOffset, spineIndex) in readableIndices.enumerated() {
            if Task.isCancelled {
                return
            }
            lastScanned = scanOffset + 1
            let remaining = maxResults - totalFound
            guard remaining > 0 else { break }

            let matches = searchEPUBSpineItem(
                book: book,
                archive: archive,
                spineIndex: spineIndex,
                linearPosition: linearOrder[spineIndex],
                linearCount: linearCount,
                query: query,
                ignoreDiacritics: ignoreDiacritics,
                remainingLimit: remaining
            )
            if Task.isCancelled {
                return
            }

            totalFound += matches.count
            continuation.yield(.batch(scanned: lastScanned, total: total, matches: matches))
            if totalFound >= maxResults {
                break
            }
        }

        if !Task.isCancelled {
            continuation.yield(.completed(scanned: lastScanned, total: total, reachedLimit: totalFound >= maxResults))
        }
    }

    // swiftlint:disable:next function_parameter_count
    private static func searchEPUBSpineItem(
        book: EPUBBook,
        archive: EPUBArchive,
        spineIndex: Int,
        linearPosition: Int?,
        linearCount: Int,
        query: String,
        ignoreDiacritics: Bool,
        remainingLimit: Int
    ) -> [BookSearchMatch] {
        guard remainingLimit > 0, book.spine.indices.contains(spineIndex) else { return [] }
        let spineItem = book.spine[spineIndex]
        guard case let .found(entry, _) = archive.lookup(spineItem.href),
              let rawData = try? archive.extractData(forEntry: entry)
        else { return [] }

        let projected = EPUBTextProjection.projectPreparedHTML(rawData)
        guard !projected.isEmpty else { return [] }

        let ranges = BookSearchMatcher.matchRanges(
            in: projected, query: query, ignoreDiacritics: ignoreDiacritics, limit: remainingLimit
        )
        guard !ranges.isEmpty else { return [] }

        let sectionTitle = epubSectionTitle(
            spineItem: spineItem, spineIndex: spineIndex, linearPosition: linearPosition, linearCount: linearCount
        )

        return ranges.enumerated().map { occurrenceIndex, range in
            let snippet = BookSearchMatcher.makeSnippet(in: projected, matchRange: range)
            let nsRange = NSRange(range, in: projected)
            let witness = BookSearchMatcher.literalWitness(in: projected, matchRange: range)
            return BookSearchMatch(
                id: "epub-\(spineIndex)-\(occurrenceIndex)",
                sectionTitle: sectionTitle,
                snippet: snippet.text,
                matchUTF16Location: snippet.matchUTF16Location,
                matchUTF16Length: snippet.matchUTF16Length,
                target: .epub(
                    spineIndex: spineIndex,
                    utf16Start: nsRange.location,
                    utf16Length: nsRange.length,
                    witness: witness
                )
            )
        }
    }

    private static func epubSectionTitle(
        spineItem: EPUBSpineItem,
        spineIndex: Int,
        linearPosition: Int?,
        linearCount: Int
    ) -> String {
        let trimmed = spineItem.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let customTitle = trimmed?.isEmpty == false ? trimmed : nil
        if let linearPosition {
            let title = customTitle ?? "Chương \(linearPosition + 1)"
            return "【\(linearPosition + 1)/\(linearCount)】 \(title)"
        }
        let title = customTitle ?? "Mục \(spineIndex + 1)"
        return "【Phụ lục】 \(title)"
    }
}

nonisolated extension BookSearchService {
    // swiftlint:disable:next function_parameter_count
    private static func scanPDF(
        book: PDFBook,
        handle: PinnedPDFHandle,
        query: String,
        ignoreDiacritics: Bool,
        maxResults: Int,
        maxUnitIndex: Int?,
        continuation: AsyncStream<BookSearchEvent>.Continuation
    ) {
        let total = book.pageCount
        guard total > 0 else {
            continuation.yield(.completed(scanned: 0, total: 0, reachedLimit: false, hasExtractableText: false))
            return
        }
        // Open an independent worker-local PDFDocument from the hard-linked pinned URL so
        // PDFKit never races with the main-actor PDFView's PDFDocument and survives overwrites/deletes.
        guard let document = PDFDocument(url: handle.pinnedURL) else {
            continuation.yield(.completed(scanned: 0, total: total, reachedLimit: false, hasExtractableText: false))
            return
        }

        let documentPages = min(total, document.pageCount)
        let pageLimit = maxUnitIndex.map { min(documentPages, max(0, $0 + 1)) } ?? documentPages
        var totalFound = 0
        var lastScanned = 0
        var sawExtractableText = false

        for pageIndex in 0 ..< pageLimit {
            if Task.isCancelled {
                return
            }
            lastScanned = pageIndex + 1
            let remaining = maxResults - totalFound
            guard remaining > 0 else { break }

            let rawText = document.page(at: pageIndex)?.string ?? ""
            if !sawExtractableText, rawText.contains(where: { !$0.isWhitespace }) {
                sawExtractableText = true
            }
            let matches = searchPDFPageText(
                rawText: rawText,
                pageIndex: pageIndex,
                totalPages: documentPages,
                query: query,
                ignoreDiacritics: ignoreDiacritics,
                remainingLimit: remaining
            )
            if Task.isCancelled {
                return
            }

            totalFound += matches.count
            continuation.yield(.batch(scanned: lastScanned, total: pageLimit, matches: matches))
            if totalFound >= maxResults {
                break
            }
        }

        if !Task.isCancelled {
            continuation.yield(.completed(
                scanned: lastScanned,
                total: pageLimit,
                reachedLimit: totalFound >= maxResults,
                hasExtractableText: sawExtractableText
            ))
        }
    }

    /// Maps PDF ToUnicode CMap Eth `Ð` (`U+00D0`) emitted for uppercase Vietnamese `Đ`
    /// to `Đ` (`U+0110`) with 1:1 UTF-16 length preservation, scoped strictly to PDF diacritic-insensitive fallback.
    static func normalizePDFToUnicodeEth(_ input: String) -> String {
        guard input.contains("\u{00D0}") else { return input }
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(input.unicodeScalars.count)
        for scalar in input.unicodeScalars {
            if scalar.value == 0x00D0 {
                scalars.append("\u{0110}")
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// Searches extracted PDF page text preserving native Unicode matching first,
    /// and applies the PDF ToUnicode `U+00D0 -> U+0110` fallback only in diacritic-insensitive mode
    /// without mutating source text for snippets, witnesses, or exact Icelandic Eth matches.
    static func matchPDFPageRanges(
        in rawText: String,
        query: String,
        ignoreDiacritics: Bool,
        limit: Int
    ) -> [Range<String.Index>] {
        guard limit > 0, !rawText.isEmpty else { return [] }
        let nativeRanges = BookSearchMatcher.matchRanges(
            in: rawText,
            query: query,
            ignoreDiacritics: ignoreDiacritics,
            limit: limit
        )
        guard ignoreDiacritics, rawText.contains("\u{00D0}") else {
            return nativeRanges
        }

        let repairedText = normalizePDFToUnicodeEth(rawText)
        let fallbackRanges = BookSearchMatcher.matchRanges(
            in: repairedText,
            query: query,
            ignoreDiacritics: true,
            limit: limit
        )
        guard !fallbackRanges.isEmpty else { return nativeRanges }

        var merged = nativeRanges.map { NSRange($0, in: rawText) }
        for fallbackRange in fallbackRanges {
            let nsRange = NSRange(fallbackRange, in: repairedText)
            let overlaps = merged.contains { existing in
                NSIntersectionRange(existing, nsRange).length > 0
            }
            if !overlaps {
                merged.append(nsRange)
            }
        }
        merged.sort { $0.location < $1.location }
        return merged.prefix(limit).compactMap { Range($0, in: rawText) }
    }

    // swiftlint:disable:next function_parameter_count
    private static func searchPDFPageText(
        rawText: String,
        pageIndex: Int,
        totalPages: Int,
        query: String,
        ignoreDiacritics: Bool,
        remainingLimit: Int
    ) -> [BookSearchMatch] {
        guard remainingLimit > 0, !rawText.isEmpty else { return [] }
        let ranges = matchPDFPageRanges(
            in: rawText,
            query: query,
            ignoreDiacritics: ignoreDiacritics,
            limit: remainingLimit
        )
        guard !ranges.isEmpty else { return [] }

        let pageLabel = String(localized: "pdf.pageNumber", defaultValue: "Trang \(pageIndex + 1)")
        let sectionTitle = "【\(pageIndex + 1)/\(totalPages)】 \(pageLabel)"
        return ranges.enumerated().map { occurrenceIndex, range in
            let snippet = BookSearchMatcher.makeSnippet(in: rawText, matchRange: range)
            let nsRange = NSRange(range, in: rawText)
            let witness = BookSearchMatcher.literalWitness(in: rawText, matchRange: range)
            return BookSearchMatch(
                id: "pdf-\(pageIndex)-\(occurrenceIndex)",
                sectionTitle: sectionTitle,
                snippet: snippet.text,
                matchUTF16Location: snippet.matchUTF16Location,
                matchUTF16Length: snippet.matchUTF16Length,
                target: .pdf(
                    pageIndex: pageIndex,
                    utf16Start: nsRange.location,
                    utf16Length: nsRange.length,
                    witness: witness
                )
            )
        }
    }
}
