import Observation
import SwiftUI

@MainActor
@Observable
final class Router {
    var path: [Route] = []
    var toast = ToastCenter()
    let epubRepository: any EPUBBookRepository
    let pdfRepository: any PDFBookRepository
    let epubProgressStore: EPUBProgressStore
    let sceneOwnerId: UUID
    var epubContentsSelection: EPUBContentsSelection?
    var pdfOutlineSelection: PDFOutlineSelection?
    private var pinnedEPUBBooks: [UUID: EPUBBook] = [:]
    private var pinnedPDFBooks: [UUID: PDFBook] = [:]
    private var isPushing = false
    private(set) var handledExternalOpenOnLaunch = false

    init(
        epubRepository: (any EPUBBookRepository)? = nil,
        pdfRepository: (any PDFBookRepository)? = nil,
        epubProgressStore: EPUBProgressStore? = nil,
        sceneOwnerId: UUID = UUID()
    ) {
        self.epubRepository = epubRepository ?? FileEPUBRepository()
        self.pdfRepository = pdfRepository ?? FilePDFRepository()
        self.epubProgressStore = epubProgressStore ?? .shared
        self.sceneOwnerId = sceneOwnerId
    }

    enum Route: Hashable {
        case epubReading(bookId: String)
        case epubContents(bookId: String, importId: UUID, currentSpineIndex: Int)
        case pdfReading(bookId: String)
        case pdfOutline(bookId: String, importId: UUID, currentPageIndex: Int)

        var hasCustomBack: Bool {
            // swiftlint:disable switch_case_alignment
            switch self {
                case .epubReading, .pdfReading:
                    return true
                case .epubContents, .pdfOutline:
                    return false
            }
            // swiftlint:enable switch_case_alignment
        }

        var isReader: Bool {
            hasCustomBack
        }
    }

    func pinnedEPUBBook(importId: UUID) -> EPUBBook? {
        pinnedEPUBBooks[importId]
    }

    func pinnedPDFBook(importId: UUID) -> PDFBook? {
        pinnedPDFBooks[importId]
    }

    @discardableResult
    func pushEPUBContents(book: EPUBBook, currentSpineIndex: Int) -> Bool {
        let hadExistingPin = pinnedEPUBBooks[book.importId] != nil
        pinnedEPUBBooks[book.importId] = book
        let pushed = push(.epubContents(bookId: book.id, importId: book.importId, currentSpineIndex: currentSpineIndex))
        if !pushed, !hadExistingPin {
            pinnedEPUBBooks.removeValue(forKey: book.importId)
        }
        return pushed
    }

    @discardableResult
    func pushPDFOutline(book: PDFBook, currentPageIndex: Int) -> Bool {
        let hadExistingPin = pinnedPDFBooks[book.importId] != nil
        pinnedPDFBooks[book.importId] = book
        let pushed = push(.pdfOutline(bookId: book.id, importId: book.importId, currentPageIndex: currentPageIndex))
        if !pushed, !hadExistingPin {
            pinnedPDFBooks.removeValue(forKey: book.importId)
        }
        return pushed
    }

    func restoreInitialRoute() {
        if CommandLine.arguments.contains("--reset-session") {
            epubProgressStore.setActiveSession(nil)
            return
        }
        guard !handledExternalOpenOnLaunch, !epubProgressStore.hasLiveInProcessOwner else { return }
        guard let session = epubProgressStore.activeSession(), session.onScreen else { return }
        // swiftlint:disable switch_case_alignment
        switch session.format {
            case .epub:
                guard (try? epubRepository.book(slug: session.bookId)) != nil else {
                    showMissingBookAndClearSession()
                    return
                }
                push(.epubReading(bookId: session.bookId))
            case .pdf:
                guard (try? pdfRepository.book(slug: session.bookId)) != nil else {
                    showMissingBookAndClearSession()
                    return
                }
                push(.pdfReading(bookId: session.bookId))
        }
        // swiftlint:enable switch_case_alignment
    }

    /// Coordinates cold and warm external `.epub`/`.pdf` opens without popping active modals.
    @discardableResult
    func handleExternalEPUBOpen(isLibraryBusy: Bool, busyMessage: String) -> Bool {
        handleExternalBookOpen(isLibraryBusy: isLibraryBusy, busyMessage: busyMessage)
    }

    @discardableResult
    func handleExternalBookOpen(isLibraryBusy: Bool, busyMessage: String) -> Bool {
        if isLibraryBusy {
            toast.show(busyMessage, type: .info)
            return false
        }
        let hadOpenReader = path.contains(where: \.isReader)
        handledExternalOpenOnLaunch = true
        path.removeAll()
        pinnedEPUBBooks.removeAll()
        pinnedPDFBooks.removeAll()
        isPushing = false
        epubProgressStore.clearOnScreen(ownerId: sceneOwnerId, allowColdTakeover: !hadOpenReader)
        return true
    }

    @discardableResult
    func push(_ route: Route) -> Bool {
        guard !isPushing else {
            toast.show(
                String(localized: "common.pleaseWait", defaultValue: "Vui lòng chờ"),
                type: .info
            )
            return false
        }
        isPushing = true
        path.append(route)
        // swiftlint:disable switch_case_alignment
        switch route {
            case let .epubReading(bookId):
                epubContentsSelection = nil
                epubProgressStore.setActiveSession(
                    EPUBReadingSession(bookId: bookId, format: .epub, onScreen: true, ownerId: sceneOwnerId)
                )
            case let .pdfReading(bookId):
                pdfOutlineSelection = nil
                epubProgressStore.setActiveSession(
                    EPUBReadingSession(bookId: bookId, format: .pdf, onScreen: true, ownerId: sceneOwnerId)
                )
            case .epubContents, .pdfOutline:
                break
        }
        // swiftlint:enable switch_case_alignment
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            isPushing = false
        }
        return true
    }

    func pop(ifTop route: Route? = nil) {
        if let route, path.last != route {
            return
        }
        if let removed = path.popLast() {
            // swiftlint:disable switch_case_alignment
            switch removed {
                case let .epubContents(_, importId, _):
                    pinnedEPUBBooks.removeValue(forKey: importId)
                case let .pdfOutline(_, importId, _):
                    pinnedPDFBooks.removeValue(forKey: importId)
                case .epubReading, .pdfReading:
                    break
            }
            // swiftlint:enable switch_case_alignment
        }
        isPushing = false
    }

    func popEPUBReading(bookId: String) {
        let readingRoute = Route.epubReading(bookId: bookId)
        guard path.last == readingRoute else { return }
        epubProgressStore.clearOnScreen(ownerId: sceneOwnerId)
        pop(ifTop: readingRoute)
    }

    func popPDFReading(bookId: String) {
        let readingRoute = Route.pdfReading(bookId: bookId)
        guard path.last == readingRoute else { return }
        epubProgressStore.clearOnScreen(ownerId: sceneOwnerId)
        pop(ifTop: readingRoute)
    }

    private func showMissingBookAndClearSession() {
        toast.show(
            String(localized: "common.bookNotFound", defaultValue: "Không tìm thấy sách"),
            type: .error
        )
        epubProgressStore.setActiveSession(nil)
    }
}
