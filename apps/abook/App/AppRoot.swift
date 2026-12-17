import SwiftUI

struct AppRoot: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var router: Router
    @State private var libraryViewModel: LibraryViewModel
    @State private var settingsStore: SettingsStore

    init() {
        let router = Router()
        _router = State(initialValue: router)
        _libraryViewModel = State(initialValue: LibraryViewModel(
            epubRepository: router.epubRepository,
            epubProgressStore: router.epubProgressStore,
            toastCenter: router.toast
        ))
        _settingsStore = State(initialValue: SettingsStore.shared)
    }

    var body: some View {
        NavigationStack(path: $router.path) {
            LibraryView(router: router, viewModel: libraryViewModel)
                .navigationDestination(for: Router.Route.self) { route in
                    #if os(macOS)
                    if route.hasCustomBack {
                        destination(for: route)
                    } else {
                        destination(for: route)
                            .navigationBarBackButtonHidden(true)
                            .toolbar {
                                MacBackToolbarItem { router.pop(ifTop: route) }
                            }
                    }
                    #else
                    destination(for: route)
                    #endif
                }
        }
        .environment(router)
        .environment(router.toast)
        .environment(settingsStore)
        .toast(center: router.toast)
        .onOpenURL { url in
            handleOpenURL(url)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background || newPhase == .inactive {
                settingsStore.save()
            } else if newPhase == .active, router.path.isEmpty {
                Task { await libraryViewModel.load(force: true) }
            }
        }
        .task {
            let repo = router.epubRepository
            Task.detached(priority: .utility) {
                repo.cleanupAbandonedStagingDirectories()
            }
            router.restoreInitialRoute()
        }
    }

    @ViewBuilder
    private func destination(for route: Router.Route) -> some View {
        // swiftlint:disable switch_case_alignment
        switch route {
            case let .epubReading(bookId):
                EPUBReaderView(
                    bookId: bookId,
                    isActive: router.path.last == .epubReading(bookId: bookId),
                    selectedTarget: $router.epubContentsSelection,
                    onBack: { router.popEPUBReading(bookId: bookId) },
                    onContents: { pinnedBook, currentIndex in
                        router.pushEPUBContents(book: pinnedBook, currentSpineIndex: currentIndex)
                    },
                    repository: router.epubRepository,
                    progressStore: router.epubProgressStore,
                    settingsStore: settingsStore
                )
            case let .epubContents(bookId, importId, currentSpineIndex):
                epubContentsDestination(bookId: bookId, importId: importId, currentSpineIndex: currentSpineIndex)
        }
        // swiftlint:enable switch_case_alignment
    }

    @ViewBuilder
    private func epubContentsDestination(bookId: String, importId: UUID, currentSpineIndex: Int) -> some View {
        let route = Router.Route.epubContents(bookId: bookId, importId: importId, currentSpineIndex: currentSpineIndex)
        let resolvedBook: EPUBBook? = {
            if let pinned = router.pinnedEPUBBook(importId: importId) {
                return pinned
            }
            if let diskBook = try? router.epubRepository.book(slug: bookId), diskBook.importId == importId {
                return diskBook
            }
            return nil
        }()
        if let book = resolvedBook {
            EPUBContentsView(
                book: book,
                currentSpineIndex: currentSpineIndex,
                onSelect: { targetIndex, fragment in
                    router.epubContentsSelection = EPUBContentsSelection(
                        importId: book.importId,
                        spineIndex: targetIndex,
                        fragment: fragment
                    )
                },
                onDismiss: { router.pop(ifTop: route) }
            )
        } else {
            Text(String(localized: "common.bookNotFound", defaultValue: "Không tìm thấy sách"))
                .font(.subheadline)
                .foregroundStyle(DesignTokens.muted)
        }
    }

    private func handleOpenURL(_ url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "epub" else { return }
        let busy = libraryViewModel.isImportBusy || libraryViewModel.hasActiveModal
        guard router.handleExternalEPUBOpen(
            isLibraryBusy: busy,
            busyMessage: libraryViewModel.externalOpenBusyMessage
        ) else { return }
        Task {
            await libraryViewModel.importEPUB(from: url)
        }
    }
}
