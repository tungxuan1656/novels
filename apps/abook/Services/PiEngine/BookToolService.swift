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
    private static let maxOutlineItems = 500
    private static let defaultMaxChars = 8000
    private static let hardMaxChars = 16000
    private static let hardMaxSearchResults = 20

    private enum PinnedBookRevision {
        case epub(book: EPUBBook, archive: EPUBArchive, archiveURL: URL)
        case pdf(book: PDFBook, handle: PinnedPDFHandle)
    }

    private struct ArmedBookTurn {
        let capability: TurnCapability
        let context: TurnBookContext
        let pinned: PinnedBookRevision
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
        let pinned = try openPinnedRevision(for: context)
        armedTurn = ArmedBookTurn(capability: capability, context: context, pinned: pinned)
    }

    func disarm() {
        armedTurn = nil
    }

    func handle(method: String, params: [String: Any]) async throws -> Any {
        guard let armed = armedTurn else {
            throw BookToolError.disarmed
        }
        guard let cap = Self.decodeCapability(params["capability"]), cap == armed.capability else {
            throw BookToolError.unauthorizedCapability
        }

        switch method {
            case "book_outline":
                return handleOutline(armed: armed)
            case "book_read":
                guard let unitIndex = params["unitIndex"] as? Int, unitIndex >= 0 else {
                    throw BookToolError.invalidArguments("unitIndex must be a non-negative integer")
                }
                let offsetChars = max(0, params["offsetChars"] as? Int ?? 0)
                let requestedMax = params["maxChars"] as? Int ?? Self.defaultMaxChars
                let maxChars = min(max(1, requestedMax), Self.hardMaxChars)
                return handleRead(armed: armed, unitIndex: unitIndex, offsetChars: offsetChars, maxChars: maxChars)
            case "book_search":
                guard let query = params["query"] as? String,
                      !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else {
                    throw BookToolError.invalidArguments("query must be non-empty")
                }
                let ignoreDiacritics = params["ignoreDiacritics"] as? Bool ?? true
                let maxResults = min(
                    max(1, params["maxResults"] as? Int ?? Self.hardMaxSearchResults),
                    Self.hardMaxSearchResults
                )
                return try await handleSearch(
                    armed: armed,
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

    private func handleOutline(armed: ArmedBookTurn) -> [String: Any] {
        var flatItems: [[String: Any]] = []
        let limit = Self.maxOutlineItems
        let maxAllowed = armed.context.spoilerGuardEnabled ? armed.context.maxAllowedUnit : Int.max

        switch armed.pinned {
            case let .epub(book, _, _):
                Self.flattenEPUBTOC(book.toc, depth: 0, maxAllowedUnit: maxAllowed, limit: limit, out: &flatItems)
            case let .pdf(book, _):
                Self.flattenPDFOutline(
                    book.outline,
                    depth: 0,
                    maxAllowedUnit: maxAllowed,
                    limit: limit,
                    out: &flatItems
                )
        }

        return [
            "bookKey": armed.context.bookKey,
            "spoilerGuardEnabled": armed.context.spoilerGuardEnabled,
            "maxAllowedUnit": armed.context.maxAllowedUnit,
            "items": flatItems,
        ]
    }

    private func handleRead(
        armed: ArmedBookTurn,
        unitIndex: Int,
        offsetChars: Int,
        maxChars: Int
    ) -> [String: Any] {
        if armed.context.spoilerGuardEnabled, unitIndex > armed.context.maxAllowedUnit {
            return [
                "error": "spoiler_blocked",
                "maxAllowedUnit": armed.context.maxAllowedUnit,
            ]
        }

        let extracted = extractUnitText(pinned: armed.pinned, unitIndex: unitIndex)
        guard extracted.unitExists else {
            return [
                "error": "unit_out_of_range",
                "unitIndex": unitIndex,
            ]
        }

        let fullText = extracted.text
        let totalLength = fullText.count
        let clampedOffset = min(offsetChars, totalLength)
        let startIndex = fullText.index(fullText.startIndex, offsetBy: clampedOffset)
        let remaining = totalLength - clampedOffset
        let sliceLength = min(remaining, maxChars)
        let endIndex = fullText.index(startIndex, offsetBy: sliceLength)
        let chunk = String(fullText[startIndex ..< endIndex])
        let nextOffset = clampedOffset + sliceLength
        let hasMore = nextOffset < totalLength

        return [
            "unitIndex": unitIndex,
            "title": extracted.title,
            "text": chunk,
            "hasMore": hasMore,
            "nextOffset": nextOffset,
            "noExtractableText": extracted.noExtractableText,
        ]
    }

    private func handleSearch(
        armed: ArmedBookTurn,
        query: String,
        ignoreDiacritics: Bool,
        maxResults: Int
    ) async throws -> [String: Any] {
        let source: BookSearchSource = switch armed.pinned {
            case let .epub(book, archive, archiveURL):
                .epub(book: book, archiveURL: archiveURL, archive: archive)
            case let .pdf(book, handle):
                .pdf(book: book, handle: handle)
        }

        let maxAllowed: Int? = armed.context.spoilerGuardEnabled ? armed.context.maxAllowedUnit : nil
        var filteredMatches: [[String: Any]] = []
        var hasExtractableText = true

        let stream = BookSearchService.search(
            source: source,
            query: query,
            ignoreDiacritics: ignoreDiacritics,
            maxResults: maxResults,
            maxUnitIndex: maxAllowed
        )
        for await event in stream {
            guard armedTurn?.capability == armed.capability else {
                throw BookToolError.disarmed
            }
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

        guard armedTurn?.capability == armed.capability else {
            throw BookToolError.disarmed
        }
        return [
            "query": query,
            "matches": filteredMatches,
            "noExtractableText": !hasExtractableText,
        ]
    }

    private struct ExtractedUnitText {
        let unitExists: Bool
        let title: String
        let text: String
        let noExtractableText: Bool
    }

    private func extractUnitText(
        pinned: PinnedBookRevision,
        unitIndex: Int
    ) -> ExtractedUnitText {
        switch pinned {
            case let .epub(book, archive, _):
                guard book.spine.indices.contains(unitIndex) else {
                    return ExtractedUnitText(unitExists: false, title: "", text: "", noExtractableText: false)
                }
                let item = book.spine[unitIndex]
                let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = (title?.isEmpty == false ? title! : "Chương \(unitIndex + 1)")
                guard case let .found(entry, _) = archive.lookup(item.href),
                      let data = try? archive.extractData(forEntry: entry)
                else {
                    return ExtractedUnitText(unitExists: true, title: label, text: "", noExtractableText: false)
                }
                let projected = EPUBTextProjection.projectPreparedHTML(data)
                return ExtractedUnitText(unitExists: true, title: label, text: projected, noExtractableText: false)
            case let .pdf(book, handle):
                guard unitIndex >= 0, unitIndex < book.pageCount,
                      let doc = PDFDocument(url: handle.pinnedURL),
                      let page = doc.page(at: unitIndex)
                else {
                    return ExtractedUnitText(unitExists: false, title: "", text: "", noExtractableText: false)
                }
                let rawText = page.string ?? ""
                let hasText = rawText.contains { !$0.isWhitespace }
                return ExtractedUnitText(
                    unitExists: true,
                    title: "Trang \(unitIndex + 1)",
                    text: rawText,
                    noExtractableText: !hasText
                )
        }
    }
}

private extension BookToolService {
    @discardableResult
    static func flattenEPUBTOC(
        _ items: [EPUBTOCItem],
        depth: Int,
        maxAllowedUnit: Int,
        limit: Int,
        out: inout [[String: Any]]
    ) -> Bool {
        var addedAny = false
        for item in items {
            if out.count >= limit {
                break
            }
            if let unit = item.spineIndex {
                guard unit <= maxAllowedUnit else { continue }
                let entryIndex = out.count
                out.append([
                    "index": entryIndex,
                    "title": item.title,
                    "depth": depth,
                    "unitIndex": unit,
                ])
                addedAny = true
                _ = flattenEPUBTOC(
                    item.children,
                    depth: depth + 1,
                    maxAllowedUnit: maxAllowedUnit,
                    limit: limit,
                    out: &out
                )
            } else {
                // Omit untargeted container nodes unless at least one descendant is within Spoiler Guard bounds.
                var childOut: [[String: Any]] = []
                let childAdded = flattenEPUBTOC(
                    item.children,
                    depth: depth + 1,
                    maxAllowedUnit: maxAllowedUnit,
                    limit: max(0, limit - out.count - 1),
                    out: &childOut
                )
                if childAdded, out.count < limit {
                    let firstChildUnit = childOut.first?["unitIndex"] as? Int ?? 0
                    out.append([
                        "index": out.count,
                        "title": item.title,
                        "depth": depth,
                        "unitIndex": firstChildUnit,
                    ])
                    for var child in childOut where out.count < limit {
                        child["index"] = out.count
                        out.append(child)
                    }
                    addedAny = true
                }
            }
        }
        return addedAny
    }

    @discardableResult
    static func flattenPDFOutline(
        _ items: [PDFOutlineItem],
        depth: Int,
        maxAllowedUnit: Int,
        limit: Int,
        out: inout [[String: Any]]
    ) -> Bool {
        var addedAny = false
        for item in items {
            if out.count >= limit {
                break
            }
            if let page = item.pageIndex {
                guard page <= maxAllowedUnit else { continue }
                out.append([
                    "index": out.count,
                    "title": item.title,
                    "depth": depth,
                    "unitIndex": page,
                ])
                addedAny = true
                _ = flattenPDFOutline(
                    item.children,
                    depth: depth + 1,
                    maxAllowedUnit: maxAllowedUnit,
                    limit: limit,
                    out: &out
                )
            } else {
                var childOut: [[String: Any]] = []
                let childAdded = flattenPDFOutline(
                    item.children,
                    depth: depth + 1,
                    maxAllowedUnit: maxAllowedUnit,
                    limit: max(0, limit - out.count - 1),
                    out: &childOut
                )
                if childAdded, out.count < limit {
                    let firstChildUnit = childOut.first?["unitIndex"] as? Int ?? 0
                    out.append([
                        "index": out.count,
                        "title": item.title,
                        "depth": depth,
                        "unitIndex": firstChildUnit,
                    ])
                    for var child in childOut where out.count < limit {
                        child["index"] = out.count
                        out.append(child)
                    }
                    addedAny = true
                }
            }
        }
        return addedAny
    }

    static func decodeCapability(_ raw: Any?) -> TurnCapability? {
        guard let dict = raw as? [String: Any],
              let generation = dict["generation"] as? Int,
              let turnId = dict["turnId"] as? String,
              let providerId = dict["providerId"] as? String,
              let capabilityToken = dict["capabilityToken"] as? String
        else { return nil }
        return TurnCapability(
            generation: generation,
            turnId: turnId,
            providerId: providerId,
            capabilityToken: capabilityToken
        )
    }

    static func collapseWhitespace(_ input: String) -> String {
        input.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

// swiftlint:enable switch_case_alignment trailing_comma
