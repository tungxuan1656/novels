import Observation
import SwiftUI

@MainActor
@Observable
final class Router {
    var path: [Route] = []
    var toast = ToastCenter()
    let epubRepository: any EPUBBookRepository
    let epubProgressStore: EPUBProgressStore
    let sceneOwnerId: UUID
    var epubContentsSelection: EPUBContentsSelection?
    private var pinnedEPUBBooks: [UUID: EPUBBook] = [:]
    private var isPushing = false
    private(set) var handledExternalOpenOnLaunch = false

    init(
        epubRepository: (any EPUBBookRepository)? = nil,
        epubProgressStore: EPUBProgressStore? = nil,
        sceneOwnerId: UUID = UUID()
    ) {
        self.epubRepository = epubRepository ?? FileEPUBRepository()
        self.epubProgressStore = epubProgressStore ?? .shared
        self.sceneOwnerId = sceneOwnerId
    }

    enum Route: Hashable {
        case epubReading(bookId: String)
        case epubContents(bookId: String, importId: UUID, currentSpineIndex: Int)

        var hasCustomBack: Bool {
            if case .epubReading = self {
                return true
            }
            return false
        }
    }

    func pinnedEPUBBook(importId: UUID) -> EPUBBook? {
        pinnedEPUBBooks[importId]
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

    func restoreInitialRoute() {
        if CommandLine.arguments.contains("--reset-session") {
            epubProgressStore.setActiveSession(nil)
            return
        }
        guard !handledExternalOpenOnLaunch, !epubProgressStore.hasLiveInProcessOwner else { return }
        if let epubSession = epubProgressStore.activeSession(), epubSession.onScreen {
            guard (try? epubRepository.book(slug: epubSession.bookId)) != nil else {
                toast.show(
                    String(localized: "common.bookNotFound", defaultValue: "Không tìm thấy sách"),
                    type: .error
                )
                epubProgressStore.setActiveSession(nil)
                return
            }
            push(.epubReading(bookId: epubSession.bookId))
        }
    }

    /// Coordinates cold and warm external `.epub` opens without popping active modals.
    @discardableResult
    func handleExternalEPUBOpen(isLibraryBusy: Bool, busyMessage: String) -> Bool {
        if isLibraryBusy {
            toast.show(busyMessage, type: .info)
            return false
        }
        let hadOpenReader = path.contains { route in
            if case .epubReading = route {
                return true
            }
            return false
        }
        handledExternalOpenOnLaunch = true
        path.removeAll()
        pinnedEPUBBooks.removeAll()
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
        if case let .epubReading(bookId) = route {
            epubContentsSelection = nil
            epubProgressStore.setActiveSession(
                EPUBReadingSession(bookId: bookId, onScreen: true, ownerId: sceneOwnerId)
            )
        }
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
        if let removed = path.popLast(), case let .epubContents(_, importId, _) = removed {
            pinnedEPUBBooks.removeValue(forKey: importId)
        }
        isPushing = false
    }

    func popEPUBReading(bookId: String) {
        let readingRoute = Route.epubReading(bookId: bookId)
        guard path.last == readingRoute else { return }
        epubProgressStore.clearOnScreen(ownerId: sceneOwnerId)
        pop(ifTop: readingRoute)
    }
}
