import SwiftUI

enum AppTab: Hashable {
    case library
    case conversations
    case learn
}

struct AppRoot: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: AppTab = .library
    @State private var conversationsPath: [Int] = []
    @State private var learnPath: [Int] = []
    @State private var learnReaderGoals: [Int: LearnReaderGoal] = [:]
    @State private var readerLesson: ReaderLesson?
    @State private var readerWindowEpoch = UUID()
    @State private var isStartingReaderLesson = false
    @State private var showsLearnSettings = false
    @State private var router: Router
    @State private var libraryViewModel: LibraryViewModel
    @State private var settingsStore: SettingsStore
    @State private var activeSourcePeek: StudySourcePeekRequest?

    private struct ReaderLesson: Identifiable {
        let id: Int
    }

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
                conversationsTabContent(path: $conversationsPath, kind: .chat)
            }

            Tab(
                String(localized: "learn.title", defaultValue: "Học cùng sách"),
                systemImage: "graduationcap",
                value: AppTab.learn
            ) {
                conversationsTabContent(path: $learnPath, kind: .learn)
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
        .sheet(item: $readerLesson) { lesson in
            conversationDetail(sessionId: lesson.id, kind: .learn, showsCloseButton: true) {
                readerLesson = nil
            }
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 560)
            #endif
        }
        .sheet(isPresented: $showsLearnSettings) { SettingsView(settingsStore: settingsStore) }
        .sheet(item: $activeSourcePeek) { request in
            StudySourcePreviewSheet(
                request: request,
                epubRepository: router.epubRepository,
                pdfRepository: router.pdfRepository,
                settingsStore: settingsStore,
                onClose: { activeSourcePeek = nil }
            )
        }
        .onDisappear { readerWindowEpoch = UUID() }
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
                    #endif
                }
        }
        #if os(iOS)
        .toolbarVisibility(router.path.isEmpty ? .visible : .hidden, for: .tabBar)
        #endif
    }

    private func conversationsTabContent(path: Binding<[Int]>, kind: StudySessionKind) -> some View {
        NavigationStack(path: path) {
            ConversationsListView(
                navigationPath: path,
                kind: kind,
                epubRepository: router.epubRepository,
                pdfRepository: router.pdfRepository,
                progressStore: router.epubProgressStore,
                settingsStore: settingsStore
            )
            .navigationDestination(for: Int.self) { sessionId in
                conversationDetail(sessionId: sessionId, kind: kind) {
                    path.wrappedValue.removeAll { $0 == sessionId }
                }
                .id(sessionId)
            }
        }
        #if os(iOS)
        .toolbarVisibility(path.wrappedValue.isEmpty ? .visible : .hidden, for: .tabBar)
        #endif
    }

    @ViewBuilder
    private func destination(for route: Router.Route) -> some View {
        // swiftlint:disable switch_case_alignment
        switch route {
            case let .epubReading(bookId, _):
                EPUBReaderView(
                    bookId: bookId,
                    isActive: selectedTab == .library && router.path.last == route,
                    selectedTarget: $router.epubContentsSelection,
                    onBack: { router.popReading(route) },
                    onContents: { pinnedBook, currentIndex in
                        router.pushEPUBContents(book: pinnedBook, currentSpineIndex: currentIndex)
                    },
                    repository: router.epubRepository,
                    progressStore: router.epubProgressStore,
                    settingsStore: settingsStore
                )
                .environment(\.startLearningFromReader) { item, goal in
                    await startLearningFromReader(item, goal: goal, route: route)
                }
            case let .epubContents(bookId, importId, currentSpineIndex):
                epubContentsDestination(bookId: bookId, importId: importId, currentSpineIndex: currentSpineIndex)
            case let .pdfReading(bookId, _):
                PDFReaderView(
                    bookId: bookId,
                    isActive: selectedTab == .library && router.path.last == route,
                    selectedTarget: $router.pdfOutlineSelection,
                    onBack: { router.popReading(route) },
                    onOutline: { pinnedBook, currentPage in
                        router.pushPDFOutline(book: pinnedBook, currentPageIndex: currentPage)
                    },
                    repository: router.pdfRepository,
                    progressStore: router.epubProgressStore,
                    settingsStore: settingsStore
                )
                .environment(\.startLearningFromReader) { item, goal in
                    await startLearningFromReader(item, goal: goal, route: route)
                }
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

private extension AppRoot {
    func startLearningFromReader(
        _ item: LibraryItem, goal: LearnReaderGoal?, route: Router.Route
    ) async -> Bool {
        let windowEpoch = readerWindowEpoch
        let isCurrent = {
            readerWindowEpoch == windowEpoch && selectedTab == .library && router.path.last == route
        }
        guard isCurrent(), !isStartingReaderLesson, readerLesson == nil else { return false }
        isStartingReaderLesson = true
        defer { isStartingReaderLesson = false }
        let model = ConversationsListViewModel(
            sessionKind: .learn,
            settingsStore: settingsStore,
            epubRepository: router.epubRepository,
            pdfRepository: router.pdfRepository,
            progressStore: router.epubProgressStore
        )
        let result = if goal != nil {
            await model.createReaderLearn(attachedTo: item, while: isCurrent)
        } else {
            await model.openReaderLearn(attachedTo: item, while: isCurrent).value
        }
        guard isCurrent() else { return false }
        // swiftlint:disable switch_case_alignment
        switch result {
            case .cancelled:
                return false
            case let .opened(sessionId):
                if let goal {
                    learnReaderGoals[sessionId] = goal
                }
                readerLesson = ReaderLesson(id: sessionId)
                return true
            case .needsSettings:
                showsLearnSettings = true
                return false
            case let .failed(message):
                router.toast.show(
                    message ?? String(
                        localized: "learn.startError",
                        defaultValue: "Không thể tạo bài học. Kiểm tra cấu hình AI."
                    ),
                    type: .error
                )
                return false
        }
        // swiftlint:enable switch_case_alignment
    }

    func conversationDetail(
        sessionId: Int,
        kind: StudySessionKind,
        showsCloseButton: Bool = false,
        onDeleted: @escaping () -> Void
    ) -> some View {
        ConversationDetailView(
            sessionId: sessionId,
            kind: kind,
            readerGoal: learnReaderGoals[sessionId],
            onDiscardReaderGoal: { learnReaderGoals.removeValue(forKey: sessionId) },
            epubRepository: router.epubRepository,
            pdfRepository: router.pdfRepository,
            progressStore: router.epubProgressStore,
            settingsStore: settingsStore,
            showsCloseButton: showsCloseButton,
            onDeleted: {
                learnReaderGoals.removeValue(forKey: sessionId)
                onDeleted()
            }
        )
    }
}
