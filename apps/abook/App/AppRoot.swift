import SwiftUI

enum AppTab: Hashable {
    case library
    case conversations
}

struct AppRoot: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: AppTab = .library
    @State private var conversationsPath: [Int] = []
    @State private var router: Router
    @State private var libraryViewModel: LibraryViewModel
    @State private var settingsStore: SettingsStore
    @State private var activeSourcePeek: StudySourcePeekRequest?

    init() {
        let router = Router()
        _router = State(initialValue: router)
        _libraryViewModel = State(initialValue: LibraryViewModel(
            epubRepository: router.epubRepository,
            pdfRepository: router.pdfRepository,
            epubProgressStore: router.epubProgressStore,
            toastCenter: router.toast
        ))
        _settingsStore = State(initialValue: SettingsStore.shared)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab(
                String(localized: "library.title", defaultValue: "Thư viện"),
                systemImage: "books.vertical",
                value: AppTab.library
            ) {
                libraryTabContent
            }

            Tab(
                String(localized: "conversations.title", defaultValue: "Hội thoại"),
                systemImage: "bubble.left.and.bubble.right",
                value: AppTab.conversations
            ) {
                conversationsTabContent
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .environment(router)
        .environment(router.toast)
        .environment(settingsStore)
        .environment(\.openStudySource) { request in
            activeSourcePeek = request
        }
        .toast(center: router.toast)
        .sheet(item: $activeSourcePeek) { request in
            StudySourcePreviewSheet(
                request: request,
                epubRepository: router.epubRepository,
                pdfRepository: router.pdfRepository,
                settingsStore: settingsStore,
                onClose: { activeSourcePeek = nil }
            )
        }
        .onOpenURL { url in
            selectedTab = .library
            handleOpenURL(url)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background || newPhase == .inactive {
                settingsStore.save()
            } else if newPhase == .active, selectedTab == .library, router.path.isEmpty {
                Task { await libraryViewModel.load(force: true) }
            }
        }
        .task {
            let epubRepo = router.epubRepository
            let pdfRepo = router.pdfRepository
            Task.detached(priority: .utility) {
                epubRepo.cleanupAbandonedStagingDirectories()
                pdfRepo.cleanupAbandonedTemporaryFiles()
            }
            router.restoreInitialRoute()
        }
    }

    private var libraryTabContent: some View {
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
                        .toolbarVisibility(.hidden, for: .tabBar)
                    #endif
                }
        }
    }

    private var conversationsTabContent: some View {
        NavigationStack(path: $conversationsPath) {
            ConversationsListView(
                navigationPath: $conversationsPath,
                epubRepository: router.epubRepository,
                pdfRepository: router.pdfRepository,
                progressStore: router.epubProgressStore,
                settingsStore: settingsStore
            )
            .navigationDestination(for: Int.self) { sessionId in
                ConversationDetailView(
                    sessionId: sessionId,
                    epubRepository: router.epubRepository,
                    pdfRepository: router.pdfRepository,
                    progressStore: router.epubProgressStore,
                    settingsStore: settingsStore,
                    onDeleted: {
                        conversationsPath.removeAll { $0 == sessionId }
                    }
                )
                #if os(iOS)
                .toolbarVisibility(.hidden, for: .tabBar)
                #endif
            }
        }
    }

    @ViewBuilder
    private func destination(for route: Router.Route) -> some View {
        // swiftlint:disable switch_case_alignment
        switch route {
            case let .epubReading(bookId):
                EPUBReaderView(
                    bookId: bookId,
                    isActive: selectedTab == .library && router.path.last == .epubReading(bookId: bookId),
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
            case let .pdfReading(bookId):
                PDFReaderView(
                    bookId: bookId,
                    isActive: selectedTab == .library && router.path.last == .pdfReading(bookId: bookId),
                    selectedTarget: $router.pdfOutlineSelection,
                    onBack: { router.popPDFReading(bookId: bookId) },
                    onOutline: { pinnedBook, currentPage in
                        router.pushPDFOutline(book: pinnedBook, currentPageIndex: currentPage)
                    },
                    repository: router.pdfRepository,
                    progressStore: router.epubProgressStore,
                    settingsStore: settingsStore
                )
            case let .pdfOutline(bookId, importId, currentPageIndex):
                pdfOutlineDestination(bookId: bookId, importId: importId, currentPageIndex: currentPageIndex)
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

    @ViewBuilder
    private func pdfOutlineDestination(bookId: String, importId: UUID, currentPageIndex: Int) -> some View {
        let route = Router.Route.pdfOutline(bookId: bookId, importId: importId, currentPageIndex: currentPageIndex)
        let resolvedBook: PDFBook? = {
            if let pinned = router.pinnedPDFBook(importId: importId) {
                return pinned
            }
            if let diskBook = try? router.pdfRepository.book(slug: bookId), diskBook.importId == importId {
                return diskBook
            }
            return nil
        }()
        if let book = resolvedBook {
            PDFOutlineView(
                book: book,
                currentPageIndex: currentPageIndex,
                onSelect: { targetPage in
                    router.pdfOutlineSelection = PDFOutlineSelection(
                        importId: book.importId,
                        pageIndex: targetPage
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
        let ext = url.pathExtension.lowercased()
        guard url.isFileURL, ext == "epub" || ext == "pdf" else { return }
        let busy = libraryViewModel.isImportBusy || libraryViewModel.hasActiveModal
        guard router.handleExternalBookOpen(
            isLibraryBusy: busy,
            busyMessage: libraryViewModel.externalOpenBusyMessage
        ) else { return }
        Task {
            await libraryViewModel.importBook(from: url)
        }
    }
}
