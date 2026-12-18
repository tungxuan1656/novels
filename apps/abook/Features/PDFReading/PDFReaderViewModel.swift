import Foundation
import Observation
import PDFKit

struct PDFOutlineSelection: Equatable, Sendable {
    let id = UUID()
    let importId: UUID
    let pageIndex: Int
}

struct PDFSearchOrigin: Equatable, Sendable {
    let pageIndex: Int
    let verticalOffset: Double
    let label: String
}

struct PDFNavigationCommand: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case anchor(pageIndex: Int, verticalOffset: Double)
        case searchMatch(pageIndex: Int, utf16Start: Int, utf16Length: Int)
    }

    let id = UUID()
    let action: Action
}

/// Pure page-space viewport anchor conversion respecting cropBox origins and page rotations (0/90/180/270).
nonisolated enum PDFPageAnchorMath {
    static func normalizedRotation(_ degrees: Int) -> Int {
        let mod = degrees % 360
        return mod < 0 ? mod + 360 : mod
    }

    static func destinationPoint(in cropBox: CGRect, rotation: Int, verticalFraction: Double) -> CGPoint {
        let fraction = min(max(0, verticalFraction), 1)
        // swiftlint:disable switch_case_alignment
        switch normalizedRotation(rotation) {
            case 90:
                // 90° CW: visual top -> bottom runs minX -> maxX; visual left edge is minY.
                return CGPoint(x: cropBox.minX + fraction * cropBox.width, y: cropBox.minY)
            case 180:
                // 180°: visual top -> bottom runs minY -> maxY; visual left edge is maxX.
                return CGPoint(x: cropBox.maxX, y: cropBox.minY + fraction * cropBox.height)
            case 270:
                // 270° CW: visual top -> bottom runs maxX -> minX; visual left edge is maxY.
                return CGPoint(x: cropBox.maxX - fraction * cropBox.width, y: cropBox.maxY)
            default:
                // 0°: visual top -> bottom runs maxY -> minY; visual left edge is minX.
                return CGPoint(x: cropBox.minX, y: cropBox.maxY - fraction * cropBox.height)
        }
        // swiftlint:enable switch_case_alignment
    }

    static func verticalFraction(for point: CGPoint, in cropBox: CGRect, rotation: Int) -> Double {
        let raw: Double
        // swiftlint:disable switch_case_alignment
        switch normalizedRotation(rotation) {
            case 90:
                guard cropBox.width > 0 else { return 0 }
                raw = Double((point.x - cropBox.minX) / cropBox.width)
            case 180:
                guard cropBox.height > 0 else { return 0 }
                raw = Double((point.y - cropBox.minY) / cropBox.height)
            case 270:
                guard cropBox.width > 0 else { return 0 }
                raw = Double((cropBox.maxX - point.x) / cropBox.width)
            default:
                guard cropBox.height > 0 else { return 0 }
                raw = Double((cropBox.maxY - point.y) / cropBox.height)
        }
        // swiftlint:enable switch_case_alignment
        guard raw.isFinite else { return 0 }
        return min(max(0, raw), 1)
    }
}

@MainActor
@Observable
final class PDFReaderViewModel {
    let bookId: String
    let isPreviewOnly: Bool
    let previewImportId: UUID?
    let previewPageIndex: Int?
    private let repository: any PDFBookRepository
    let progressStore: EPUBProgressStore

    var book: PDFBook?
    var pinnedHandle: PinnedPDFHandle?
    var document: PDFDocument?
    var currentPageIndex = 0
    private(set) var lastCommittedPageIndex = 0
    var currentVerticalOffset: Double = 0
    var isLoading = true
    var isRestoring = true
    var initialRestoreAnchor: (pageIndex: Int, verticalOffset: Double)?
    var navigationCommand: PDFNavigationCommand?
    var searchOrigin: PDFSearchOrigin?
    var isSourcePeek = false
    var pendingSourceReturnCommandId: UUID?
    var errorMessage: String?

    @ObservationIgnored var liveAnchorSampler: (() -> (pageIndex: Int, verticalOffset: Double)?)?
    @ObservationIgnored private var lastSavedAnchor: (pageIndex: Int, verticalOffset: Double)?
    @ObservationIgnored private var hasUnsavedAnchor = false
    @ObservationIgnored private var debounceTask: Task<Void, Never>?

    var isSearchPeeking: Bool {
        searchOrigin != nil || isPreviewOnly || pendingSourceReturnCommandId != nil
    }

    /// Committed reading page for Spoiler Guard. Tracked independently from transient loads and search peeks.
    var committedSpoilerUnit: Int {
        max(0, lastCommittedPageIndex)
    }

    init(
        bookId: String,
        repository: (any PDFBookRepository)? = nil,
        progressStore: EPUBProgressStore? = nil,
        isPreviewOnly: Bool = false,
        previewImportId: UUID? = nil,
        previewPageIndex: Int? = nil
    ) {
        self.bookId = bookId
        self.isPreviewOnly = isPreviewOnly
        self.previewImportId = previewImportId
        self.previewPageIndex = previewPageIndex
        self.repository = repository ?? FilePDFRepository()
        self.progressStore = progressStore ?? .shared
    }

    var pageCounterText: String {
        guard let book, book.pageCount > 0 else { return "" }
        return String(
            localized: "pdf.pageCounter",
            defaultValue: "Trang \(currentPageIndex + 1)/\(book.pageCount)"
        )
    }

    var canGoPrev: Bool {
        currentPageIndex > 0
    }

    var canGoNext: Bool {
        guard let book else { return false }
        return currentPageIndex + 1 < book.pageCount
    }

    func loadBookIfNeeded() {
        guard book == nil else { return }
        isLoading = true
        errorMessage = nil
        do {
            let handle = try repository.openPinnedHandle(slug: bookId)
            if isPreviewOnly {
                guard let expectedImportId = previewImportId,
                      handle.book.importId == expectedImportId,
                      let targetPage = previewPageIndex,
                      targetPage >= 0,
                      targetPage < handle.book.pageCount
                else {
                    errorMessage = BookToolError.revisionMismatch.localizedDescription
                    isLoading = false
                    return
                }
            }
            guard let opened = PDFDocument(url: handle.pinnedURL), !opened.isLocked, opened.pageCount > 0 else {
                errorMessage = PDFError.invalidPDF.userMessage
                isLoading = false
                return
            }
            pinnedHandle = handle
            book = handle.book
            document = opened

            if isPreviewOnly, let targetPage = previewPageIndex {
                currentPageIndex = targetPage
                currentVerticalOffset = 0
                initialRestoreAnchor = (targetPage, 0)
                lastSavedAnchor = nil
                lastCommittedPageIndex = 0
            } else {
                if let saved = progressStore.pdfPosition(for: handle.book) {
                    currentPageIndex = min(max(0, saved.pageIndex), handle.book.pageCount - 1)
                    currentVerticalOffset = min(max(0, saved.verticalOffset), 1)
                } else {
                    currentPageIndex = 0
                    currentVerticalOffset = 0
                }
                initialRestoreAnchor = (currentPageIndex, currentVerticalOffset)
                lastSavedAnchor = (currentPageIndex, currentVerticalOffset)
                lastCommittedPageIndex = max(0, currentPageIndex)
            }
            isRestoring = true
            isLoading = false
        } catch let pdfError as PDFError {
            errorMessage = pdfError.userMessage
            isLoading = false
        } catch {
            errorMessage = PDFError.invalidPDF.userMessage
            isLoading = false
        }
    }

    func markRestoreCompleted() {
        isRestoring = false
        initialRestoreAnchor = nil
    }

    func handleViewportChanged(pageIndex: Int, verticalOffset: Double) {
        guard let book, !isRestoring, pendingSourceReturnCommandId == nil else { return }
        let clampedPage = min(max(0, pageIndex), max(0, book.pageCount - 1))
        let clampedOffset = min(max(0, verticalOffset), 1)
        currentPageIndex = clampedPage
        currentVerticalOffset = clampedOffset

        guard !isSearchPeeking else {
            cancelPendingSave()
            return
        }
        if let saved = lastSavedAnchor,
           saved.pageIndex == clampedPage,
           abs(saved.verticalOffset - clampedOffset) < 0.002
        { // swiftlint:disable:this opening_brace
            return
        }
        hasUnsavedAnchor = true
        scheduleDebouncedSave()
    }

    func goPrevPage() {
        guard canGoPrev else { return }
        navigateTo(pageIndex: currentPageIndex - 1)
    }

    func goNextPage() {
        guard canGoNext else { return }
        navigateTo(pageIndex: currentPageIndex + 1)
    }

    func navigateTo(pageIndex target: Int) {
        guard let book, target >= 0, target < book.pageCount else { return }
        pendingSourceReturnCommandId = nil
        if isSearchPeeking {
            cancelPendingSave()
            currentPageIndex = target
            currentVerticalOffset = 0
            navigationCommand = PDFNavigationCommand(action: .anchor(pageIndex: target, verticalOffset: 0))
            return
        }
        flushProgress()
        currentPageIndex = target
        currentVerticalOffset = 0
        navigationCommand = PDFNavigationCommand(action: .anchor(pageIndex: target, verticalOffset: 0))
        persistCurrentAnchor()
    }

    func navigateFromOutline(pageIndex target: Int) {
        navigateTo(pageIndex: target)
    }

    func jumpToSearchMatch(_ match: BookSearchMatch) {
        guard case let .pdf(pageIndex, utf16Start, utf16Length, _) = match.target,
              let book, pageIndex >= 0, pageIndex < book.pageCount
        else { return }
        pendingSourceReturnCommandId = nil

        if searchOrigin == nil {
            if let sampled = liveAnchorSampler?() {
                currentPageIndex = min(max(0, sampled.pageIndex), book.pageCount - 1)
                currentVerticalOffset = min(max(0, sampled.verticalOffset), 1)
            }
            if hasUnsavedAnchor {
                flushProgress()
            }
            let label = String(localized: "pdf.shortPageLabel", defaultValue: "Tr. \(currentPageIndex + 1)")
            searchOrigin = PDFSearchOrigin(
                pageIndex: currentPageIndex,
                verticalOffset: currentVerticalOffset,
                label: label
            )
        }
        cancelPendingSave()
        currentPageIndex = pageIndex
        navigationCommand = PDFNavigationCommand(
            action: .searchMatch(pageIndex: pageIndex, utf16Start: utf16Start, utf16Length: utf16Length)
        )
    }

    /// Non-persisting source peek for exact-revision AI source chips. Never writes progress or offers Stay.
    func peekSourceUnit(pageIndex target: Int, expectedImportId: UUID) {
        guard !isPreviewOnly,
              let book,
              book.importId == expectedImportId,
              target >= 0,
              target < book.pageCount
        else { return }
        if searchOrigin == nil {
            var originPage = currentPageIndex
            var originOffset = currentVerticalOffset
            if let sampled = liveAnchorSampler?() {
                originPage = min(max(0, sampled.pageIndex), book.pageCount - 1)
                originOffset = min(max(0, sampled.verticalOffset), 1)
            }
            let label = String(localized: "pdf.shortPageLabel", defaultValue: "Tr. \(originPage + 1)")
            searchOrigin = PDFSearchOrigin(
                pageIndex: originPage,
                verticalOffset: originOffset,
                label: label
            )
        }
        isSourcePeek = true
        pendingSourceReturnCommandId = nil
        cancelPendingSave()
        hasUnsavedAnchor = false
        currentPageIndex = target
        currentVerticalOffset = 0
        navigationCommand = PDFNavigationCommand(action: .anchor(pageIndex: target, verticalOffset: 0))
    }

    func returnToSearchOrigin() {
        guard let origin = searchOrigin, let book, origin.pageIndex >= 0, origin.pageIndex < book.pageCount else {
            return
        }
        let wasSourcePeek = isSourcePeek
        isSourcePeek = false
        searchOrigin = nil
        cancelPendingSave()
        currentPageIndex = origin.pageIndex
        currentVerticalOffset = origin.verticalOffset
        let command = PDFNavigationCommand(
            action: .anchor(pageIndex: origin.pageIndex, verticalOffset: origin.verticalOffset)
        )
        if wasSourcePeek {
            // Keep write suppression armed until PDFKitView applies the return anchor command.
            pendingSourceReturnCommandId = command.id
            navigationCommand = command
            lastSavedAnchor = (origin.pageIndex, origin.verticalOffset)
            hasUnsavedAnchor = false
        } else {
            navigationCommand = command
            persistCurrentAnchor()
        }
    }

    func markSourceReturnCommandApplied(_ commandId: UUID) {
        guard pendingSourceReturnCommandId == commandId else { return }
        pendingSourceReturnCommandId = nil
        lastSavedAnchor = (currentPageIndex, currentVerticalOffset)
        hasUnsavedAnchor = false
    }

    func confirmStayAtCurrentLocation() {
        guard searchOrigin != nil, !isSourcePeek, !isPreviewOnly, let book else { return }
        searchOrigin = nil
        if let sampled = liveAnchorSampler?() {
            currentPageIndex = min(max(0, sampled.pageIndex), book.pageCount - 1)
            currentVerticalOffset = min(max(0, sampled.verticalOffset), 1)
        }
        hasUnsavedAnchor = true
        flushProgress()
    }

    /// Suppresses all persistence while peeking until the user explicitly confirms Stay or Return.
    func flushProgress() {
        cancelPendingSave()
        guard !isRestoring, !isSearchPeeking else { return }
        if let sampled = liveAnchorSampler?(), let book {
            let clampedPage = min(max(0, sampled.pageIndex), max(0, book.pageCount - 1))
            let clampedOffset = min(max(0, sampled.verticalOffset), 1)
            if clampedPage != currentPageIndex || abs(clampedOffset - currentVerticalOffset) >= 0.002 {
                currentPageIndex = clampedPage
                currentVerticalOffset = clampedOffset
                hasUnsavedAnchor = true
            }
        }
        guard hasUnsavedAnchor else { return }
        persistCurrentAnchor()
    }

    private func persistCurrentAnchor() {
        guard let book, !isPreviewOnly, !isSearchPeeking else { return }
        guard (try? repository.book(slug: book.id)?.importId) == book.importId else { return }
        progressStore.savePDFPosition(
            book: book,
            pageIndex: currentPageIndex,
            verticalOffset: currentVerticalOffset,
            verifiedCurrentRevision: true
        )
        lastSavedAnchor = (currentPageIndex, currentVerticalOffset)
        lastCommittedPageIndex = max(0, currentPageIndex)
        hasUnsavedAnchor = false
    }

    private func cancelPendingSave() {
        debounceTask?.cancel()
        debounceTask = nil
    }

    private func scheduleDebouncedSave() {
        guard !isSearchPeeking else { return }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, !self.isSearchPeeking, self.hasUnsavedAnchor else { return }
            self.persistCurrentAnchor()
        }
    }
}
