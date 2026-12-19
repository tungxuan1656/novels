import Foundation
import NaturalLanguage

nonisolated struct ReadAloudInput: Sendable {
    let bookTitle: String
    let sectionTitle: String
    let plainText: String
}

nonisolated enum ReadAloudText {
    // Provisional limits are verified against the deployed server before release.
    static let maxChapterBytes: UInt64 = 2 * 1024 * 1024
    static let maxTextBytes = 256 * 1024
    static let maxClipBytes = 720

    enum PreparationError: Error {
        case tooLarge
        case missingChapter
    }

    @concurrent
    static func prepareEPUB(
        archive: EPUBArchive,
        href: String,
        bookTitle: String,
        sectionTitle: String
    ) async throws -> ReadAloudInput {
        try Task.checkCancellation()
        guard case let .found(entry, _) = archive.lookup(href) else { throw PreparationError.missingChapter }
        let html = try archive.extractData(forEntry: entry, maxBytes: maxChapterBytes)
        try Task.checkCancellation()
        let text = EPUBTextProjection.projectPreparedHTML(html, preserveBlocks: true)
        return ReadAloudInput(bookTitle: bookTitle, sectionTitle: sectionTitle, plainText: text)
    }

    @concurrent
    static func prepareRows(from input: ReadAloudInput) async throws -> [String] {
        try rows(from: input.plainText)
    }

    static func rows(from text: String) throws -> [String] {
        guard text.utf8.count <= maxTextBytes else { throw PreparationError.tooLarge }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.setLanguage(.vietnamese)
        var rows: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            try Task.checkCancellation()
            let block = String(line)
            var blockRows: [String] = []
            tokenizer.string = block
            var start = block.startIndex
            tokenizer.enumerateTokens(in: start ..< block.endIndex) { range, _ in
                appendClips(block[start ..< range.upperBound], to: &blockRows)
                start = range.upperBound
                return true
            }
            if start != block.endIndex {
                appendClips(block[start...], to: &blockRows)
            }
            rows.append(contentsOf: mergeShortClips(blockRows))
        }
        guard rows.allSatisfy({ $0.utf8.count <= maxClipBytes }) else { throw PreparationError.tooLarge }
        return rows
    }

    private static func mergeShortClips(_ clips: [String]) -> [String] {
        var merged: [String] = []
        for clip in clips {
            if let previous = merged.last, min(previous.utf8.count, clip.utf8.count) <= 50,
               previous.utf8.count + clip.utf8.count + 1 <= 180
            { // swiftlint:disable:this opening_brace
                merged[merged.count - 1] = previous + " " + clip
            } else {
                merged.append(clip)
            }
        }
        return merged
    }

    private static func appendClips(_ sentence: Substring, to rows: inout [String]) {
        var rest = sentence
        while !rest.isEmpty {
            var bytes = 0
            var end = rest.startIndex
            var clause: String.Index?
            var space: String.Index?
            while end < rest.endIndex {
                let character = rest[end]
                let next = rest.index(after: end)
                bytes += rest[end ..< next].utf8.count
                // Advance at least one grapheme; the caller rejects an unrepresentable clip.
                if bytes > maxClipBytes, end != rest.startIndex {
                    break
                }
                end = next
                if ",;:\u{2014}\u{2013}".contains(character) {
                    clause = end
                }
                if character.isWhitespace {
                    space = end
                }
            }
            let split = end == rest.endIndex ? end : (clause ?? space ?? end)
            let clip = rest[..<split].trimmingCharacters(in: .whitespacesAndNewlines)
            if clip.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) {
                rows.append(clip)
            }
            rest = rest[split...]
        }
    }
}
