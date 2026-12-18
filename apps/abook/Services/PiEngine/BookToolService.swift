// swiftlint:disable switch_case_alignment trailing_comma
import Foundation
import PDFKit

nonisolated enum BookToolError: LocalizedError, Equatable {
    case disarmed
    case unauthorizedCapability
    case bookNotFound
    case revisionMismatch
    case invalidArguments(String)
    case unknownMethod(String)

    var errorDescription: String? {
        switch self {
            case .disarmed: "Book tools are disarmed outside an active turn"
            case .unauthorizedCapability: "Book tool call rejected due to invalid or stale capability"
            case .bookNotFound: "Active book could not be opened"
            case .revisionMismatch: "Book revision changed; active turn invalidated"
            case let .invalidArguments(reason): "Invalid book tool arguments: \(reason)"
            case let .unknownMethod(method): "Unknown book tool method: \(method)"
        }
    }
}

nonisolated enum PassageSelectionCheckResult: Equatable, Sendable {
    case allowed
    case spoilerBlocked(maxAllowedUnit: Int)
    case witnessMismatch
    case revisionMismatch
}

/// Native read-only book tool provider (`book_outline`, `book_read`, `book_search`, passage selection validation).
///
/// Enforces Spoiler Guard and `(bookKey, importId, maxAllowedUnit)` revision pinning strictly in Swift
/// so prompt edits or model outputs can never bypass reading bounds.
@MainActor
final class BookToolService {
    private static let maxOutlineItems = 200
    private static let defaultMaxChars = 6000
    private static let hardMaxChars = 12000
    private static let defaultSearchResults = 10
    private static let hardMaxSearchResults = 20

    enum PinnedBookRevision {
        case epub(book: EPUBBook, archive: EPUBArchive, archiveURL: URL)
        case pdf(book: PDFBook, handle: PinnedPDFHandle)
    }

    private struct ArmedBookEntry {
        let alias: String
        let context: TurnBookContext
        let pinned: PinnedBookRevision
    }

    private struct ArmedBookTurn {
        let capability: TurnCapability
        let orderedAliases: [String]
        let entriesByAlias: [String: ArmedBookEntry]
    }

    private let epubRepository: any EPUBBookRepository
    private let pdfRepository: any PDFBookRepository
    private var armedTurn: ArmedBookTurn?

    init(
        epubRepository: any EPUBBookRepository = FileEPUBRepository(),
        pdfRepository: any PDFBookRepository = FilePDFRepository()
    ) {
        self.epubRepository = epubRepository
        self.pdfRepository = pdfRepository
    }

    func arm(capability: TurnCapability, context: TurnBookContext) throws {
        try arm(capability: capability, contexts: [context])
    }

    func arm(capability: TurnCapability, contexts: [TurnBookContext]) throws {
        var orderedAliases: [String] = []
        var entriesByAlias: [String: ArmedBookEntry] = [:]
        for (index, context) in contexts.enumerated() {
            let alias = context.attachmentAlias?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedAlias = (alias?.isEmpty == false ? alias! : "b\(index + 1)")
            guard entriesByAlias[resolvedAlias] == nil else {
                throw BookToolError.invalidArguments("Duplicate book alias: \(resolvedAlias)")
            }
            let pinned = try openPinnedRevision(for: context)
            orderedAliases.append(resolvedAlias)
            entriesByAlias[resolvedAlias] = ArmedBookEntry(alias: resolvedAlias, context: context, pinned: pinned)
        }
        armedTurn = ArmedBookTurn(
            capability: capability,
            orderedAliases: orderedAliases,
            entriesByAlias: entriesByAlias
        )
    }

    func disarm() {
        armedTurn = nil
    }

    private enum ArmedBookLookup {
        case found(ArmedBookEntry)
        case error([String: Any])
    }

    private func resolveArmedEntry(
        armed: ArmedBookTurn,
        rawBookId: String?
    ) -> ArmedBookLookup {
        guard !armed.orderedAliases.isEmpty else {
            return .error(["error": "no_book_attached"])
        }
        let available: [[String: Any]] = armed.orderedAliases.compactMap { alias in
            guard let entry = armed.entriesByAlias[alias] else { return nil }
            return [
                "bookId": alias,
                "title": entry.context.bookTitle,
                "format": entry.context.format.rawValue,
            ]
        }
        guard let rawBookId else {
            if armed.orderedAliases.count == 1, let only = armed.entriesByAlias[armed.orderedAliases[0]] {
                return .found(only)
            }
            return .error(["error": "book_id_required", "availableBooks": available])
        }
        let trimmed = rawBookId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let entry = armed.entriesByAlias[trimmed] else {
            return .error(["error": "unknown_book_id", "bookId": trimmed, "availableBooks": available])
        }
        return .found(entry)
    }

    func handle(method: String, params: [String: Any]) async throws -> Any {
        guard let armed = armedTurn else {
            throw BookToolError.disarmed
        }
        guard let cap = Self.decodeCapability(params["capability"]), cap == armed.capability else {
            throw BookToolError.unauthorizedCapability
        }
        let target: ArmedBookEntry
        switch resolveArmedEntry(armed: armed, rawBookId: params["bookId"] as? String) {
            case let .found(entry):
                target = entry
            case let .error(errorPayload):
                return errorPayload
        }

        switch method {
            case "book_outline":
                return handleOutline(entry: target)
            case "book_read":
                guard let unitIndex = params["unitIndex"] as? Int, unitIndex >= 0 else {
                    throw BookToolError.invalidArguments("unitIndex must be a non-negative integer")
                }
                let offsetChars = max(0, params["offsetChars"] as? Int ?? 0)
                let requestedMax = params["maxChars"] as? Int ?? Self.defaultMaxChars
                let maxChars = min(max(1, requestedMax), Self.hardMaxChars)
                return handleRead(entry: target, unitIndex: unitIndex, offsetChars: offsetChars, maxChars: maxChars)
            case "book_search":
                guard let query = params["query"] as? String,
                      !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else {
                    throw BookToolError.invalidArguments("query must be non-empty")
                }
                let ignoreDiacritics = params["ignoreDiacritics"] as? Bool ?? true
                let maxResults = min(
                    max(1, params["maxResults"] as? Int ?? Self.defaultSearchResults),
                    Self.hardMaxSearchResults
                )
                return try await handleSearch(
                    capability: armed.capability,
                    entry: target,
                    query: query,
                    ignoreDiacritics: ignoreDiacritics,
                    maxResults: maxResults
                )
            default:
                throw BookToolError.unknownMethod(method)
        }
    }

    /// Validates an `"Hỏi AI"` passage selection natively against Spoiler Guard and pinned book text.
    func validatePassageSelection(
        context: TurnBookContext,
        unitIndex: Int,
        selectedText: String
    ) -> PassageSelectionCheckResult {
        if context.spoilerGuardEnabled, unitIndex > context.maxAllowedUnit {
            return .spoilerBlocked(maxAllowedUnit: context.maxAllowedUnit)
        }
        guard let pinned = try? openPinnedRevision(for: context) else {
            return .revisionMismatch
        }
        let unitText = extractUnitText(pinned: pinned, unitIndex: unitIndex).text
        let needle = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return .witnessMismatch }
        let normalizedNeedle = Self.collapseWhitespace(needle)
        let normalizedUnit = Self.collapseWhitespace(unitText)
        let matched = normalizedUnit
            .range(of: normalizedNeedle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        return matched ? .allowed : .witnessMismatch
    }

    private func openPinnedRevision(for context: TurnBookContext) throws -> PinnedBookRevision {
        switch context.format {
            case .epub:
                guard let book = try epubRepository.book(slug: context.slug) else {
                    throw BookToolError.bookNotFound
                }
                guard book.importId.uuidString == context.importId else {
                    throw BookToolError.revisionMismatch
                }
                let archiveURL = try epubRepository.archiveURL(slug: context.slug)
                let archive = try EPUBArchive(url: archiveURL)
                // Re-verify revision after opening archive to close concurrent overwrite window.
                guard try (epubRepository.book(slug: context.slug))?.importId == book.importId else {
                    throw BookToolError.revisionMismatch
                }
                return .epub(book: book, archive: archive, archiveURL: archiveURL)
            case .pdf:
                let handle = try pdfRepository.openPinnedHandle(slug: context.slug)
                guard handle.book.importId.uuidString == context.importId else {
                    throw BookToolError.revisionMismatch
                }
                return .pdf(book: handle.book, handle: handle)
        }
    }

    private func handleOutline(entry: ArmedBookEntry) -> [String: Any] {
        var flatItems: [[String: Any]] = []
        let limit = Self.maxOutlineItems
        let maxAllowed = entry.context.spoilerGuardEnabled ? entry.context.maxAllowedUnit : Int.max

        switch entry.pinned {
            case let .epub(book, _, _):
                Self.flattenEPUBTOC(book.toc, depth: 0, maxAllowedUnit: maxAllowed, limit: limit, out: &flatItems)
            case let .pdf(book, _):
                Self.flattenPDFOutline(
                    book.outline, depth: 0, maxAllowedUnit: maxAllowed, limit: limit, out: &flatItems
                )
        }

        return [
            "bookId": entry.alias,
            "bookKey": entry.context.bookKey,
            "spoilerGuardEnabled": entry.context.spoilerGuardEnabled,
            "maxAllowedUnit": entry.context.maxAllowedUnit,
            "items": flatItems,
        ]
    }

    private func handleRead(
        entry: ArmedBookEntry,
        unitIndex: Int,
        offsetChars: Int,
        maxChars: Int
    ) -> [String: Any] {
        if entry.context.spoilerGuardEnabled, unitIndex > entry.context.maxAllowedUnit {
            return [
                "error": "spoiler_blocked",
                "bookId": entry.alias,
                "maxAllowedUnit": entry.context.maxAllowedUnit,
            ]
        }

        let extracted = extractUnitText(pinned: entry.pinned, unitIndex: unitIndex)
        guard extracted.unitExists else {
            return ["error": "unit_out_of_range", "bookId": entry.alias, "unitIndex": unitIndex]
        }

        let fullText = extracted.text
        let totalLength = fullText.count
        let clampedOffset = min(offsetChars, totalLength)
        let startIndex = fullText.index(fullText.startIndex, offsetBy: clampedOffset)
        let sliceLength = min(totalLength - clampedOffset, maxChars)
        let endIndex = fullText.index(startIndex, offsetBy: sliceLength)
        let nextOffset = clampedOffset + sliceLength

        return [
            "bookId": entry.alias,
            "bookKey": entry.context.bookKey,
            "unitIndex": unitIndex,
            "title": extracted.title,
            "text": String(fullText[startIndex ..< endIndex]),
            "hasMore": nextOffset < totalLength,
            "nextOffset": nextOffset,
            "noExtractableText": extracted.noExtractableText,
        ]
    }

    private func handleSearch(
        capability: TurnCapability,
        entry: ArmedBookEntry,
        query: String,
        ignoreDiacritics: Bool,
        maxResults: Int
    ) async throws -> [String: Any] {
        let source: BookSearchSource = switch entry.pinned {
            case let .epub(book, archive, archiveURL):
                .epub(book: book, archiveURL: archiveURL, archive: archive)
            case let .pdf(book, handle):
                .pdf(book: book, handle: handle)
        }

        let maxAllowed: Int? = entry.context.spoilerGuardEnabled ? entry.context.maxAllowedUnit : nil
        var filteredMatches: [[String: Any]] = []
        var hasExtractableText = true

        let stream = BookSearchService.search(
            source: source, query: query, ignoreDiacritics: ignoreDiacritics,
            maxResults: maxResults, maxUnitIndex: maxAllowed
        )
        for await event in stream {
            guard armedTurn?.capability == capability else { throw BookToolError.disarmed }
            switch event {
                case let .batch(_, _, matches):
                    for match in matches {
                        let unitIndex: Int = switch match.target {
                            case let .epub(spineIndex, _, _, _): spineIndex
                            case let .pdf(pageIndex, _, _, _): pageIndex
                        }
                        if maxAllowed.map({ unitIndex <= $0 }) ?? true, filteredMatches.count < maxResults {
                            filteredMatches.append([
                                "unitIndex": unitIndex,
                                "title": match.sectionTitle,
                                "snippet": match.snippet,
                            ])
                        }
                    }
                case let .completed(_, _, _, extractable):
                    hasExtractableText = extractable
            }
            if filteredMatches.count >= maxResults {
                break
            }
        }

        guard armedTurn?.capability == capability else { throw BookToolError.disarmed }
        return [
            "bookId": entry.alias,
            "bookKey": entry.context.bookKey,
            "query": query,
            "matches": filteredMatches,
            "noExtractableText": !hasExtractableText,
        ]
    }
}

// swiftlint:enable switch_case_alignment trailing_comma
