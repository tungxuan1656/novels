import Foundation
import SwiftSoup

nonisolated enum BookSearchSource: Sendable {
    case zip(book: Book, repository: any BookRepository)
    case epub(book: EPUBBook, archiveURL: URL)
}

/// Shared EPUB body text projection used identically by Swift search and the WebKit bridge.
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

    static func projectPreparedHTML(_ rawData: Data) -> String {
        let preparedData = EPUBHTMLPreparer.prepareChapterHTML(rawData, css: "")
        guard let html = String(data: preparedData, encoding: .utf8), !html.isEmpty else { return "" }
        return projectHTMLString(html)
    }

    static func projectHTMLString(_ html: String) -> String {
        guard !html.isEmpty, let doc = try? SwiftSoup.parse(html) else { return "" }
        let root: Node = doc.body() ?? doc
        var units: [UInt16] = []
        var pendingSpace = false

        func walk(_ node: Node) {
            if let textNode = node as? TextNode {
                for unit in textNode.getWholeText().utf16 {
                    if isWhitespace(unit) {
                        if !units.isEmpty {
                            pendingSpace = true
                        }
                    } else {
                        if pendingSpace {
                            units.append(0x0020)
                            pendingSpace = false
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
                pendingSpace = true
            }
            for child in element.getChildNodes() {
                walk(child)
            }
            if isBlock, !units.isEmpty {
                pendingSpace = true
            }
        }

        walk(root)
        return String(utf16CodeUnits: units, count: units.count)
    }
}

nonisolated enum BookSearchService {
    static let defaultMaxResults = 500
    private static let zipProgressBatchInterval = 15

    static func search(
        source: BookSearchSource,
        query: String,
        ignoreDiacritics: Bool,
        maxResults: Int = defaultMaxResults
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
                    case let .zip(book, repository):
                        scanZIP(
                            book: book,
                            repository: repository,
                            query: normalizedQuery,
                            ignoreDiacritics: ignoreDiacritics,
                            maxResults: cap,
                            continuation: continuation
                        )
                    case let .epub(book, archiveURL):
                        scanEPUB(
                            book: book,
                            archiveURL: archiveURL,
                            query: normalizedQuery,
                            ignoreDiacritics: ignoreDiacritics,
                            maxResults: cap,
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
    private static func scanZIP(
        book: Book,
        repository: any BookRepository,
        query: String,
        ignoreDiacritics: Bool,
        maxResults: Int,
        continuation: AsyncStream<BookSearchEvent>.Continuation
    ) {
        let total = book.count
        guard total > 0, let readChapter = try? repository.makeChapterReader(slug: book.id) else {
            continuation.yield(.completed(scanned: 0, total: total, reachedLimit: false))
            return
        }

        var totalFound = 0
        var lastScanned = 0

        for chapterNumber in 1 ... total {
            if Task.isCancelled {
                return
            }
            lastScanned = chapterNumber
            let remaining = maxResults - totalFound
            guard remaining > 0 else { break }

            let matches = searchZIPChapter(
                book: book,
                readChapter: readChapter,
                chapterNumber: chapterNumber,
                query: query,
                ignoreDiacritics: ignoreDiacritics,
                remainingLimit: remaining
            )
            if Task.isCancelled {
                return
            }

            totalFound += matches.count
            let shouldYield = !matches.isEmpty
                || chapterNumber % zipProgressBatchInterval == 0
                || chapterNumber == total
            if shouldYield {
                continuation.yield(.batch(scanned: chapterNumber, total: total, matches: matches))
            }
            if totalFound >= maxResults {
                break
            }
        }

        if !Task.isCancelled {
            continuation.yield(.completed(scanned: lastScanned, total: total, reachedLimit: totalFound >= maxResults))
        }
    }

    // swiftlint:disable:next function_parameter_count
    private static func searchZIPChapter(
        book: Book,
        readChapter: (Int) throws -> String,
        chapterNumber: Int,
        query: String,
        ignoreDiacritics: Bool,
        remainingLimit: Int
    ) -> [BookSearchMatch] {
        guard remainingLimit > 0,
              let html = try? readChapter(chapterNumber)
        else { return [] }

        let parsed = HtmlParser.parseChapter(html: html)
        let sectionTitle = zipSectionTitle(book: book, chapterNumber: chapterNumber, parsedTitle: parsed.title)
        var matches: [BookSearchMatch] = []

        if let title = parsed.title {
            let searchableTitle = BookSearchMatcher.collapseWhitespace(title)
            if !searchableTitle.isEmpty {
                let ranges = BookSearchMatcher.matchRanges(
                    in: searchableTitle, query: query, ignoreDiacritics: ignoreDiacritics, limit: remainingLimit
                )
                for (index, range) in ranges.enumerated() {
                    let snippet = BookSearchMatcher.makeSnippet(in: searchableTitle, matchRange: range)
                    matches.append(BookSearchMatch(
                        id: "zip-\(chapterNumber)-title-\(index)",
                        sectionTitle: sectionTitle,
                        snippet: snippet.text,
                        matchUTF16Location: snippet.matchUTF16Location,
                        matchUTF16Length: snippet.matchUTF16Length,
                        target: .zip(chapterNumber: chapterNumber, paragraphIndex: nil)
                    ))
                }
            }
        }

        // shortcut: matches within each ReaderBodySplitter chunk (phrases straddling an artificial 5,000-char hard cut are not matched);
        // upgrade by returning source spans from ReaderBodySplitter if long single-paragraph chapters become common.
        let chunks = ReaderBodySplitter.split(parsed.body)
        for (paragraphIndex, chunk) in chunks.enumerated() {
            let left = remainingLimit - matches.count
            guard left > 0 else { break }
            let searchableChunk = BookSearchMatcher.collapseWhitespace(chunk)
            guard !searchableChunk.isEmpty else { continue }
            let ranges = BookSearchMatcher.matchRanges(
                in: searchableChunk, query: query, ignoreDiacritics: ignoreDiacritics, limit: left
            )
            for (matchIndex, range) in ranges.enumerated() {
                let snippet = BookSearchMatcher.makeSnippet(in: searchableChunk, matchRange: range)
                matches.append(BookSearchMatch(
                    id: "zip-\(chapterNumber)-\(paragraphIndex)-\(matchIndex)",
                    sectionTitle: sectionTitle,
                    snippet: snippet.text,
                    matchUTF16Location: snippet.matchUTF16Location,
                    matchUTF16Length: snippet.matchUTF16Length,
                    target: .zip(chapterNumber: chapterNumber, paragraphIndex: paragraphIndex)
                ))
            }
        }
        return matches
    }

    // swiftlint:disable:next function_parameter_count
    private static func scanEPUB(
        book: EPUBBook,
        archiveURL: URL,
        query: String,
        ignoreDiacritics: Bool,
        maxResults: Int,
        continuation: AsyncStream<BookSearchEvent>.Continuation
    ) {
        let readableIndices = book.spine.indices.filter {
            EPUBSchemeHandler.isHTMLResource(path: book.spine[$0].href, mediaType: book.spine[$0].mediaType)
        }
        let total = readableIndices.count
        guard total > 0 else {
            continuation.yield(.completed(scanned: 0, total: 0, reachedLimit: false))
            return
        }
        guard let archive = try? EPUBArchive(url: archiveURL) else {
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

    private static func zipSectionTitle(book: Book, chapterNumber: Int, parsedTitle: String?) -> String {
        if let parsedTitle, !parsedTitle.isEmpty {
            return "【\(chapterNumber)】 \(parsedTitle)"
        }
        if book.references.indices.contains(chapterNumber - 1) {
            let ref = book.references[chapterNumber - 1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !ref.isEmpty {
                return "【\(chapterNumber)】 \(ref)"
            }
        }
        return "【\(chapterNumber)】 Chương \(chapterNumber)"
    }
}
