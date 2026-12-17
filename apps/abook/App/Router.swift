import Observation
import SwiftUI

@MainActor
@Observable
final class Router {
    var path: [Route] = []
    var toast = ToastCenter()
    let epubRepository: any EPUBBookRepository
    let epubProgressStore: EPUBProgressStore
    var epubContentsSelection: EPUBContentsSelection?
    private var isPushing = false
    private(set) var handledExternalOpenOnLaunch = false

    init(
        epubRepository: (any EPUBBookRepository)? = nil,
        epubProgressStore: EPUBProgressStore? = nil
    ) {
        self.epubRepository = epubRepository ?? FileEPUBRepository()
        self.epubProgressStore = epubProgressStore ?? .shared
    }

    enum Route: Hashable {
        case epubReading(bookId: String)
        case epubContents(bookId: String, currentSpineIndex: Int)

        var hasCustomBack: Bool {
            if case .epubReading = self {
                return true
            }
            return false
        }
    }

    func restoreInitialRoute() {
        if CommandLine.arguments.contains("--reset-session") {
            epubProgressStore.setActiveSession(nil)
            return
        }
        guard !handledExternalOpenOnLaunch else { return }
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
        handledExternalOpenOnLaunch = true
        path.removeAll()
        isPushing = false
        epubProgressStore.clearOnScreen()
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
            epubProgressStore.setActiveSession(EPUBReadingSession(bookId: bookId, onScreen: true))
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
        if !path.isEmpty {
            path.removeLast()
        }
        isPushing = false
    }

    func popEPUBReading(bookId: String) {
        let readingRoute = Route.epubReading(bookId: bookId)
        guard path.last == readingRoute else { return }
        epubProgressStore.clearOnScreen()
        pop(ifTop: readingRoute)
    }
}
