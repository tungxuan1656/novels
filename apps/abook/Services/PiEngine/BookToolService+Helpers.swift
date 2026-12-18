// swiftlint:disable switch_case_alignment trailing_comma
import Foundation
import PDFKit

extension BookToolService {
    struct ExtractedUnitText {
        let unitExists: Bool
        let title: String
        let text: String
        let noExtractableText: Bool
    }

    func extractUnitText(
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

    var armedBookScopes: [StudyArmedBookScope] {
        guard let armed = armedTurn else { return [] }
        return armed.orderedAliases.compactMap { alias -> StudyArmedBookScope? in
            guard let entry = armed.entriesByAlias[alias] else { return nil }
            let totalUnits: Int
            switch entry.pinned {
                case let .epub(book, _, _):
                    totalUnits = book.spine.count
                case let .pdf(book, _):
                    totalUnits = book.pageCount
            }
            return StudyArmedBookScope(
                alias: entry.alias,
                bookKey: entry.context.bookKey,
                importId: entry.context.importId,
                totalUnits: totalUnits,
                maxAllowedUnit: entry.context.maxAllowedUnit,
                spoilerGuardEnabled: entry.context.spoilerGuardEnabled
            )
        }
    }
}

// swiftlint:enable switch_case_alignment trailing_comma
