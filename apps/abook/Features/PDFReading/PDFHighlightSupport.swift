import Foundation
import PDFKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Compact PDF highlight descriptor excluding `note` text so note-only edits never rebuild annotations.
nonisolated struct PDFHighlightPaintItem: Equatable, Sendable {
    let id: UUID
    let unitIndex: Int
    let utf16Start: Int
    let utf16Length: Int
    let witness: String

    init(annotation: BookAnnotation) {
        id = annotation.id
        unitIndex = annotation.unitIndex
        utf16Start = annotation.utf16Start
        utf16Length = annotation.utf16Length
        witness = annotation.witness
    }
}

nonisolated enum PDFSelectionOutcome: Equatable, Sendable {
    case empty
    case crossPage
    case nonContiguous(pageIndex: Int, text: String)
    case valid(pageIndex: Int, text: String, locator: AnnotationLocator)
}

nonisolated enum PDFHighlightMath {
    static func extractSelection(from selection: PDFSelection?, in document: PDFDocument) -> PDFSelectionOutcome {
        guard let selection else { return .empty }
        let trimmed = (selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        let capped = trimmed.count > AnnotationStore.maxQuoteChars
            ? String(trimmed.prefix(AnnotationStore.maxQuoteChars))
            : trimmed

        if selection.pages.count > 1 {
            return .crossPage
        }
        guard let page = selection.pages.first else { return .empty }
        let pageIndex = document.index(for: page)
        guard pageIndex != NSNotFound else { return .empty }

        let rangeCount = selection.numberOfTextRanges(on: page)
        guard rangeCount > 0, let pageString = page.string as NSString?, pageString.length > 0 else {
            return .nonContiguous(pageIndex: pageIndex, text: capped)
        }

        var ranges: [NSRange] = []
        ranges.reserveCapacity(rangeCount)
        for idx in 0 ..< rangeCount {
            let range = selection.range(at: idx, on: page)
            if range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= pageString.length {
                ranges.append(range)
            }
        }
        guard !ranges.isEmpty else {
            return .nonContiguous(pageIndex: pageIndex, text: capped)
        }
        ranges.sort { $0.location < $1.location }

        // Only merge ranges separated purely by whitespace; reject selections with unselected text gaps.
        var combinedStart = ranges[0].location
        var combinedEnd = NSMaxRange(ranges[0])
        for next in ranges.dropFirst() {
            if next.location > combinedEnd {
                let gap = NSRange(location: combinedEnd, length: next.location - combinedEnd)
                let gapText = pageString.substring(with: gap)
                if gapText.contains(where: { !$0.isWhitespace }) {
                    return .nonContiguous(pageIndex: pageIndex, text: capped)
                }
            }
            combinedStart = min(combinedStart, next.location)
            combinedEnd = max(combinedEnd, NSMaxRange(next))
        }

        let combinedRange = NSRange(location: combinedStart, length: combinedEnd - combinedStart)
        guard combinedRange.length > 0,
              let roundTripped = page.selection(for: combinedRange),
              let roundText = roundTripped.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !roundText.isEmpty
        else {
            return .nonContiguous(pageIndex: pageIndex, text: capped)
        }

        let witness = safeWitness(in: pageString, range: combinedRange)
        let locator = AnnotationLocator(
            unitIndex: pageIndex,
            utf16Start: combinedRange.location,
            utf16Length: combinedRange.length,
            witness: witness,
            quote: capped
        )
        return .valid(pageIndex: pageIndex, text: capped, locator: locator)
    }

    private static func safeWitness(in pageString: NSString, range: NSRange) -> String {
        var witnessLen = min(range.length, 64)
        if witnessLen > 1, UTF16.isLeadSurrogate(pageString.character(at: range.location + witnessLen - 1)) {
            witnessLen -= 1
        }
        return pageString.substring(with: NSRange(location: range.location, length: witnessLen))
    }

    static func matchesProgrammaticSelection(_ candidate: PDFSelection, _ programmatic: PDFSelection) -> Bool {
        if candidate === programmatic {
            return true
        }
        guard candidate.pages.count == programmatic.pages.count,
              candidate.pages.count == 1,
              let page = candidate.pages.first,
              page === programmatic.pages.first,
              candidate.string == programmatic.string
        else {
            return false
        }
        let candCount = candidate.numberOfTextRanges(on: page)
        let progCount = programmatic.numberOfTextRanges(on: page)
        guard candCount == progCount else { return false }
        for idx in 0 ..< candCount where candidate.range(at: idx, on: page) != programmatic.range(at: idx, on: page) {
            return false
        }
        return true
    }
}

extension PDFKitViewCoordinator {
    func syncHighlights(_ items: [PDFHighlightPaintItem], clearSelectionTrigger: Int, in pdfView: PDFView) {
        if clearSelectionTrigger != lastClearSelectionTrigger {
            lastClearSelectionTrigger = clearSelectionTrigger
            suppressNotifications = true
            programmaticSearchSelection = nil
            pdfView.currentSelection = nil
            suppressNotifications = false
        }
        guard let document = pdfView.document else {
            removeAllAppHighlights()
            return
        }
        let docId = ObjectIdentifier(document)
        if appliedHighlightDocumentId == docId, appliedHighlightItems == items {
            return
        }
        removeAllAppHighlights()
        appliedHighlightDocumentId = docId
        appliedHighlightItems = items
        guard !items.isEmpty else { return }

        #if os(iOS)
        let tint = UIColor(red: 1.0, green: 0.83, blue: 0.23, alpha: 0.42)
        #else
        let tint = NSColor(calibratedRed: 1.0, green: 0.83, blue: 0.23, alpha: 0.42)
        #endif

        for item in items {
            guard item.unitIndex >= 0, item.unitIndex < document.pageCount,
                  let page = document.page(at: item.unitIndex),
                  let pageStr = page.string as NSString?
            else { continue }
            let (end, overflow) = item.utf16Start.addingReportingOverflow(item.utf16Length)
            guard !overflow, item.utf16Start >= 0, item.utf16Length > 0, end <= pageStr.length else { continue }
            let witnessLen = min(item.utf16Length, item.witness.utf16.count)
            guard witnessLen > 0,
                  pageStr.substring(with: NSRange(location: item.utf16Start, length: witnessLen)) == item.witness
            else { continue }
            guard let sel = page.selection(for: NSRange(location: item.utf16Start, length: item.utf16Length)) else {
                continue
            }
            for line in sel.selectionsByLine() {
                let bounds = line.bounds(for: page)
                guard bounds.width > 0, bounds.height > 0 else { continue }
                let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
                annotation.color = tint
                page.addAnnotation(annotation)
                appliedHighlightAnnotations.append((page, annotation))
            }
        }
    }

    func removeAllAppHighlights() {
        for (page, annotation) in appliedHighlightAnnotations {
            page.removeAnnotation(annotation)
        }
        appliedHighlightAnnotations.removeAll()
        appliedHighlightDocumentId = nil
        appliedHighlightItems = []
    }
}
