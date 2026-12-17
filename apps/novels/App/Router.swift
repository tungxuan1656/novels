import Observation
import SwiftUI

@MainActor
@Observable
final class Router {
    var path: [Route] = []
    var toast = ToastCenter()
    private let settingsStore: SettingsStore
    let repository: BookRepository
    var chapterSelectedInContents = false
    var isBlockingZIPImport = false
    private var isPushing = false

    init(
        settingsStore: SettingsStore? = nil,
        repository: BookRepository? = nil
    ) {
        self.settingsStore = settingsStore ?? .shared
        if let repository {
            self.repository = repository
        } else {
            self.repository = FileBookRepository(root: AppPaths.booksRoot(), fileManager: .default)
        }
    }

    enum Route: Hashable {
        case reading(bookId: String)
        case references(bookId: String, current: Int)
        case addBook(UUID)
        case settings
        case cacheManager
        case settingEditor(settingKey: String)
        case apiLog(bookId: String?, initialFilter: LogKindFilter)

        var hasCustomBack: Bool {
            if case .reading = self {
                return true
            }
            if case .addBook = self {
                return true
            }
            return false
        }
    }

    func restoreInitialRoute() {
        if CommandLine.arguments.contains("--reset-session") {
            settingsStore.session = nil
            settingsStore.save()
            return
        }
        settingsStore.load()
        settingsStore.sanitize()
        if let session = settingsStore.session, session.onScreen {
            guard (try? repository.book(slug: session.bookId)) != nil else {
                toast.show("Không tìm thấy sách", type: .error)
                settingsStore.session = nil
                settingsStore.save()
                return
            }
            push(.reading(bookId: session.bookId))
        }
    }

    /// Rejected pushes must not change the caller's processing lifecycle.
    @discardableResult
    func push(_ route: Route) -> Bool {
        guard !isPushing else {
            toast.show("Vui lòng chờ", type: .info)
            return false
        }
        isPushing = true
        path.append(route)
        if case let .reading(bookId) = route {
            chapterSelectedInContents = false
            let isSameBook = settingsStore.session?.bookId == bookId
            let offset = isSameBook ? (settingsStore.session?.offset ?? 0) : 0
            let chapter = isSameBook ? (settingsStore.session?.chapterNumber ?? 1) : 1
            settingsStore.session = ReadingSession(
                bookId: bookId,
                onScreen: true,
                offset: offset,
                chapterNumber: chapter
            )
            settingsStore.save()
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

    func popReading(bookId: String) {
        let readingRoute = Route.reading(bookId: bookId)
        guard path.last == readingRoute else { return }
        didPopFromReading()
        pop(ifTop: readingRoute)
    }

    func didPopFromReading() {
        settingsStore.session?.onScreen = false
        settingsStore.save()
    }
}
