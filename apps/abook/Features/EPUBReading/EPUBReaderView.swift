import SwiftUI

struct EPUBReaderView: View {
    let bookId: String
    let isActive: Bool
    @Binding var selectedTarget: EPUBContentsSelection?
    let onBack: () -> Void
    let onContents: (EPUBBook, Int) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openStudySource) var openStudySource
    @Environment(\.startLearningFromReader) var startLearningFromReader
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @Environment(ToastCenter.self) var toast: ToastCenter?
    @State var viewModel: EPUBReaderViewModel
    @State var showAnnotations = false
    @State var showStudyLoop = false
    @State var startsGuidedLearnOnDismiss = false
    @State var showAIPanel = false
    @State var studyViewModel: AIStudyViewModel?
    @State var settingsStore: SettingsStore
    @State var showSheet = false
    @State var showSearch = false
    @State var readAloudSource: EPUBReadAloudSource?
    @State var annotationsModel = BookAnnotationsModel()
    @State var studyLoopModel = BookStudyLoopModel()
    @State var selectedPassage: PassageSelection?
    @State var selectedLocator: AnnotationLocator?
    @State var clearSelectionTrigger = 0
    @State private var searchSession = BookSearchSession()
    @State private var isExiting = false
    #if os(iOS)
    @State private var lastEdgeSwitch = Date.distantPast
    @State private var hapticTrigger = 0
    #endif

    init(
        bookId: String,
        isActive: Bool,
        selectedTarget: Binding<EPUBContentsSelection?>,
        onBack: @escaping () -> Void,
        onContents: @escaping (EPUBBook, Int) -> Void,
        repository: (any EPUBBookRepository)? = nil,
        progressStore: EPUBProgressStore? = nil,
        settingsStore: SettingsStore? = nil
    ) {
        self.bookId = bookId
        self.isActive = isActive
        _selectedTarget = selectedTarget
        self.onBack = onBack
        self.onContents = onContents
        let store = settingsStore ?? .shared
        _settingsStore = State(initialValue: store)
        _viewModel = State(initialValue: EPUBReaderViewModel(
            bookId: bookId,
            repository: repository,
            progressStore: progressStore,
            settingsStore: store
        ))
    }

    var theme: ReadingTheme {
        settingsStore.readingTheme
    }

    var body: some View {
        GeometryReader { outer in
            ZStack(alignment: .top) {
                VerticalChapterPager(
                    height: outer.size.height,
                    theme: theme,
                    isEnabled: viewModel.book != nil && viewModel.chapterLoadError == nil && !viewModel.isRestoring,
                    contentKey: viewModel.loadGeneration,
                    isContentReady: !viewModel.isRestoring || viewModel.chapterLoadError != nil,
                    prevPage: viewModel.prevPageInfo,
                    nextPage: viewModel.nextPageInfo,
                    onHorizontalSwipe: { value in
                        #if os(iOS)
                        handleEdgeSwipe(value: value, width: outer.size.width)
                        #endif
                    },
                    onCommit: { direction in
                        #if os(iOS)
                        lastEdgeSwitch = Date()
                        hapticTrigger += 1
                        #endif
                        if direction == .next {
                            viewModel.goNext()
                        } else {
                            viewModel.goPrev()
                        }
                    },
                    content: { pagerDriver in
                        contentBody(pagerDriver: pagerDriver)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                )

                headerBar(width: outer.size.width)

                if viewModel.book != nil {
                    VStack(spacing: DesignTokens.spacing8) {
                        Spacer()
                        if let passage = selectedPassage {
                            AskAIPassagePill(
                                theme: theme,
                                onHighlight: selectedLocator != nil ? { highlightSelectedEPUBPassage() } : nil,
                                onAddNote: selectedLocator != nil ? { beginNoteForSelectedEPUBPassage() } : nil,
                                onAskAI: { handleAskAI(passage: passage) },
                                onLearn: { openEPUBGuidedAI(passage: passage) },
                                onDismiss: { clearEPUBSelection() }
                            )
                            .padding(.horizontal, DesignTokens.spacing16)
                        }
                        if let origin = viewModel.searchOrigin {
                            SearchReturnBar(
                                originLabel: origin.label,
                                theme: theme,
                                onReturn: { viewModel.returnToSearchOrigin() },
                                onResults: { showSearch = true },
                                onStay: { Task { await viewModel.confirmStayAtCurrentLocation() } }
                            )
                            .padding(.horizontal, DesignTokens.spacing16)
                        }
                        bottomFloatingBar
                    }
                }
            }
            #if os(iOS)
            .sensoryFeedback(.impact(weight: .light), trigger: hapticTrigger)
            #endif
        }
        .background(theme.background)
        .environment(\.colorScheme, theme.preferredColorScheme)
        .navigationBarBackButtonHidden(true)
        #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
        #endif
            .interactiveDismissDisabled(true)
            .sheet(isPresented: $showSheet) {
                ReaderBottomSheet(
                    settingsStore: settingsStore,
                    onClose: { showSheet = false }
                )
                .presentationDetents([.height(460), .large])
                .preferredColorScheme(theme.preferredColorScheme)
            }
            .sheet(isPresented: $showSearch, onDismiss: { searchSession.cancelActiveSearch() }, content: {
                BookSearchScreen(
                    session: searchSession,
                    source: epubSearchSource,
                    bookTitle: viewModel.book?.title ?? "",
                    theme: theme,
                    onSelect: { match in
                        showSearch = false
                        Task { await viewModel.jumpToSearchMatch(match) }
                    },
                    onDismiss: { showSearch = false }
                )
            })
            .sheet(item: $readAloudSource) { source in
                ReadAloudPlayerView(theme: theme, load: source.load) {
                    viewModel.isReadAloudSourceCurrent(source)
                }
            }
            .sheet(isPresented: $showAnnotations) {
                epubAnnotationsSheet
            }
            .sheet(
                isPresented: $showStudyLoop,
                onDismiss: {
                    guard startsGuidedLearnOnDismiss else { return }
                    startsGuidedLearnOnDismiss = false
                    openEPUBGuidedAI()
                },
                content: { epubStudyLoopSheet }
            )
            .sheet(
                isPresented: Binding(
                    get: { !showAnnotations && annotationsModel.isNoteEditorPresented },
                    set: {
                        if !$0 {
                            annotationsModel.dismissNoteEditor()
                        }
                    }
                )
            ) {
                epubNoteEditorSheet
            }
            .inspector(isPresented: $showAIPanel) {
                if let studyVM = studyViewModel {
                    AIStudyPanelView(
                        viewModel: studyVM,
                        settingsStore: settingsStore,
                        onOpenSource: { handleOpenStudySource($0) },
                        onClose: { showAIPanel = false }
                    )
                    .inspectorColumnWidth(min: 300, ideal: 360, max: 460)
                }
            }
            .onChange(of: viewModel.loadGeneration) { _, _ in
                selectedPassage = nil
                selectedLocator = nil
                readAloudSource = nil
            }
            .onChange(of: viewModel.book?.importId) { _, newImportId in
                loadStudyLoopIfReady()
                if let newImportId {
                    studyViewModel?.updateCurrentImportId(newImportId.uuidString)
                    loadAnnotationsIfReady()
                }
            }
            .onAppear {
                viewModel.loadBookIfNeeded()
                loadAnnotationsIfReady()
                loadStudyLoopIfReady()
                studyViewModel?.ensureBound()
                applyPendingContentsSelection()
            }
            .onReceive(NotificationCenter.default.publisher(for: .abookStudyLoopDidChange)) { notification in
                guard let book = viewModel.book,
                      notification.userInfo?["bookKey"] as? String == BookFormat.epub.bookKey(slug: book.id),
                      notification.userInfo?["importId"] as? String == book.importId.uuidString
                else { return }
                loadStudyLoopIfReady()
            }
            .onReceive(NotificationCenter.default.publisher(for: .abookLibraryDidChange)) { _ in
                loadStudyLoopIfReady()
            }
            .onChange(of: selectedTarget) { _, _ in
                applyPendingContentsSelection()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase != .active {
                    viewModel.flushProgress()
                    Task { await viewModel.flushLiveProgress() }
                }
            }
            .onDisappear {
                readAloudSource = nil
                isExiting = false
                selectedPassage = nil
                studyViewModel?.teardown()
                searchSession.cancelActiveSearch()
                viewModel.flushProgress()
            }
    }
}

private extension EPUBReaderView {
    var bottomFloatingBar: some View {
        ReaderBottomFloatingBar(
            theme: theme,
            format: .epub,
            isActive: isActive,
            hasSavedStudy: studyLoopModel.hasSavedStudyLoop,
            onLearn: openBookLearn,
            onSavedStudy: openSavedStudyLoop,
            onAI: { toggleAIPanel() },
            onScrollToBottom: { viewModel.requestScrollToBottom() }
        )
    }

    func openBookLearn() {
        guard let book = viewModel.book else { return }
        Task { _ = await startLearningFromReader?(.epub(book), nil) }
    }

    @ViewBuilder
    func contentBody(pagerDriver: VerticalPagerGestureDriver) -> some View {
        if viewModel.isLoading {
            VStack {
                Spacer()
                ProgressView()
                Spacer()
            }
        } else if let error = viewModel.errorMessage {
            VStack(spacing: DesignTokens.spacing12) {
                Spacer()
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(theme.textMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, DesignTokens.sidePadding)
                Spacer()
            }
        } else if let book = viewModel.book, let archive = viewModel.archive {
            ZStack {
                EPUBWebView(
                    book: book,
                    archive: archive,
                    chapterURL: viewModel.currentChapterURL,
                    spineIndex: viewModel.spineIndex,
                    generation: viewModel.loadGeneration,
                    css: viewModel.currentCSS,
                    restoreProgress: viewModel.pendingRestoreProgress,
                    restoreFragment: viewModel.pendingRestoreFragment,
                    restoreSearchLocator: viewModel.pendingRestoreSearchLocator,
                    scrollToBottomTrigger: viewModel.scrollToBottomTrigger,
                    fragmentRequest: viewModel.scrollToFragmentRequest,
                    liveLandingRequest: viewModel.liveLandingRequest,
                    highlights: annotationsModel.epubPaintItems(forSpineIndex: viewModel.spineIndex),
                    clearSelectionTrigger: clearSelectionTrigger,
                    onReady: { viewModel.handleBridgeReady(generation: $0, progress: $1) },
                    onScroll: { viewModel.handleBridgeScroll(generation: $0, progress: $1) },
                    onSwipeBlockedChange: { viewModel.handleBridgeSwipeBlocked(generation: $0, isBlocked: $1) },
                    onNavigateInternal: { viewModel.navigateTo(spineIndex: $0, fragment: $1) },
                    onLoadFailed: { viewModel.handleChapterLoadFailure(generation: $0, message: $1) },
                    onSamplerChange: { viewModel.liveProgressSampler = $0 },
                    onSearchLocatorFailed: { generation in
                        if generation == viewModel.loadGeneration {
                            toast?.show(
                                String(
                                    localized: "reader.search.locatorFailed",
                                    defaultValue: "Không thể định vị chính xác đoạn này"
                                ),
                                type: .info
                            )
                        }
                    },
                    onSelectionChange: { handleEPUBSelection($0) },
                    onHighlightTap: { handleEPUBHighlightTap(generation: $0, id: $1) },
                    pagerDriver: pagerDriver
                )
                if let chapterError = viewModel.chapterLoadError {
                    chapterErrorOverlay(chapterError)
                }
            }
        }
    }

    func chapterErrorOverlay(_ message: String) -> some View {
        VStack(spacing: DesignTokens.spacing12) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(theme.textMuted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, DesignTokens.sidePadding)
            Button(String(localized: "common.retry", defaultValue: "Thử lại")) {
                viewModel.retryCurrentChapter()
            }
            .buttonStyle(.borderedProminent)
            .tint(DesignTokens.accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background)
    }

    func toggleAIPanel() {
        if showAIPanel {
            showAIPanel = false
        } else if ensureStudyViewModel() != nil {
            showAIPanel = true
        }
    }

    func handleOpenStudySource(_ request: StudySourcePeekRequest) {
        #if os(iOS)
        if horizontalSizeClass == .compact, showAIPanel {
            showAIPanel = false
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                openStudySource?(request)
            }
            return
        }
        #endif
        openStudySource?(request)
    }

    var epubSearchSource: BookSearchSource? {
        guard let book = viewModel.book, let archive = viewModel.archive else { return nil }
        return .epub(book: book, archiveURL: archive.url, archive: archive)
    }

    func applyPendingContentsSelection() {
        guard let selection = selectedTarget, let book = viewModel.book else { return }
        selectedTarget = nil
        guard selection.importId == book.importId else { return }
        viewModel.navigateFromTOC(spineIndex: selection.spineIndex, fragment: selection.fragment)
    }

    #if os(iOS)
    func handleEdgeSwipe(value: DragGesture.Value, width: CGFloat) {
        let direction = EdgeSwipeDecision.decision(
            startX: value.startLocation.x, width: width, dx: value.translation.width, dy: value.translation.height
        )
        guard viewModel.book != nil, !viewModel.isHorizontalSwipeBlocked, let direction else { return }
        let now = Date()
        guard EdgeSwipeDecision.isThrottleOk(now: now, lastSwitch: lastEdgeSwitch) else { return }
        lastEdgeSwitch = now
        if direction == .prev {
            if viewModel.canGoPrev {
                hapticTrigger += 1
                viewModel.goPrev()
            } else {
                toast?.show(
                    String(localized: "reader.edge.firstChapter", defaultValue: "Đã là chương đầu"),
                    type: .info
                )
            }
        } else if viewModel.canGoNext {
            hapticTrigger += 1
            viewModel.goNext()
        } else {
            toast?.show(String(localized: "reader.edge.lastChapter", defaultValue: "Đã là chương cuối"), type: .info)
        }
    }
    #endif
}

extension EPUBReaderView {
    func exitReader() {
        guard !isExiting else { return }
        isExiting = true
        Task { await viewModel.flushLiveProgress(); onBack() }
    }

    func openContents() {
        guard !isExiting, let pinnedBook = viewModel.book else { return }
        Task {
            await viewModel.flushLiveProgress()
            guard !isExiting else { return }
            onContents(pinnedBook, viewModel.spineIndex)
        }
    }
}
