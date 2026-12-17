import Foundation

nonisolated enum BookSearchSource: Sendable {
    case zip(book: Book, repository: any BookRepository)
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
