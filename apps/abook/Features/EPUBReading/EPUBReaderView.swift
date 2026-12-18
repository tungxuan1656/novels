import SwiftUI

struct EPUBReaderView: View {
    let bookId: String
    let isActive: Bool
    @Binding var selectedTarget: EPUBContentsSelection?
    let onBack: () -> Void
    let onContents: (EPUBBook, Int) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openStudySource) var openStudySource
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @Environment(ToastCenter.self) var toast: ToastCenter?
    @State var viewModel: EPUBReaderViewModel
    @State var showAnnotations = false
    @State var showStudyLoop = false
    @State var showAIPanel = false
    @State var studyViewModel: AIStudyViewModel?
    @State var settingsStore: SettingsStore
    @State private var showSheet = false
    @State private var showSearch = false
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

    private var theme: ReadingTheme {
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

                headerBar

                if viewModel.book != nil {
                    VStack(spacing: DesignTokens.spacing8) {
                        Spacer()
                        if let passage = selectedPassage {
                            AskAIPassagePill(
                                theme: theme,
                                onHighlight: selectedLocator != nil ? { highlightSelectedEPUBPassage() } : nil,
                                onAddNote: selectedLocator != nil ? { beginNoteForSelectedEPUBPassage() } : nil,
                                onAskAI: { handleAskAI(passage: passage) },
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
                        ReaderBottomFloatingBar(
                            theme: theme,
                            toBottomIdentifier: "epubToBottomButton",
                            typographyIdentifier: "epubTypographyButton",
                            onScrollToBottom: { viewModel.requestScrollToBottom() },
                            onTypography: { showSheet = true }
                        )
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
            .sheet(isPresented: $showAnnotations) {
                epubAnnotationsSheet
            }
            .sheet(isPresented: $showStudyLoop) {
                epubStudyLoopSheet
            }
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
                    .presentationDetents([.medium, .large])
                }
            }
            .onChange(of: viewModel.loadGeneration) { _, _ in
                selectedPassage = nil
                selectedLocator = nil
            }
            .onChange(of: viewModel.book?.importId) { _, newImportId in
                if let newImportId {
                    studyViewModel?.updateCurrentImportId(newImportId.uuidString)
                    loadAnnotationsIfReady()
                }
            }
            .onAppear {
                viewModel.loadBookIfNeeded()
                loadAnnotationsIfReady()
                studyViewModel?.ensureBound()
                applyPendingContentsSelection()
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
                isExiting = false
                selectedPassage = nil
                studyViewModel?.teardown()
                searchSession.cancelActiveSearch()
                viewModel.flushProgress()
            }
    }
}

private extension EPUBReaderView {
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

    var headerBar: some View {
        VStack(spacing: 0) {
            HStack {
                Text("【\(viewModel.displayChapterCounter)】 \(viewModel.currentChapterTitle)")
                    .font(DesignTokens.Typography.caption2)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .accessibilityIdentifier("epubChapterText")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
            .background(theme.headerBackground)

            HStack {
                ReaderIconButton(symbol: "chevron.left", theme: theme, iconSize: 13) {
                    exitReader()
                }
                .keyboardShortcut(isActive ? KeyboardShortcut("[") : nil)
                .accessibilityIdentifier("epubBackButton")
                .accessibilityLabel(String(localized: "reader.backToLibrary", defaultValue: "Quay lại Thư viện"))

                Spacer()

                HStack(spacing: 4) {
                    ReaderIconButton(symbol: "magnifyingglass", theme: theme) {
                        showSearch = true
                    }
                    .disabled(viewModel.book == nil)
                    .keyboardShortcut(isActive ? KeyboardShortcut("f", modifiers: .command) : nil)
                    .accessibilityIdentifier("epubSearchButton")
                    .accessibilityLabel(String(localized: "reader.search", defaultValue: "Tìm kiếm"))

                    HStack(spacing: 2) {
                        Button {
                            viewModel.goPrev()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(
                                    viewModel.canGoPrev
                                        ? theme.iconTint
                                        : theme.iconTint.opacity(theme.disabledIconOpacity)
                                )
                                .frame(width: 22, height: 28)
                                .contentShape(Rectangle())
                        }
                        .disabled(!viewModel.canGoPrev)
                        .accessibilityIdentifier("epubPrevButton")
                        .accessibilityLabel(String(localized: "reader.previousChapter", defaultValue: "Chương trước"))

                        Button {
                            viewModel.goNext()
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(
                                    viewModel.canGoNext
                                        ? theme.iconTint
                                        : theme.iconTint.opacity(theme.disabledIconOpacity)
                                )
                                .frame(width: 22, height: 28)
                                .contentShape(Rectangle())
                        }
                        .disabled(!viewModel.canGoNext)
                        .accessibilityIdentifier("epubNextButton")
                        .accessibilityLabel(String(localized: "reader.nextChapter", defaultValue: "Chương sau"))
                    }
                    .padding(.horizontal, 2)
                    .frame(height: 28)
                    .background(theme.chipBackground)
                    .clipShape(Capsule())

                    ReaderIconButton(symbol: "list.bullet", theme: theme) {
                        openContents()
                    }
                    .disabled(viewModel.book == nil)
                    .accessibilityIdentifier("epubTocButton")
                    .accessibilityLabel(String(localized: "reader.contents", defaultValue: "Mục lục"))

                    ReaderIconButton(symbol: "note.text", theme: theme) {
                        loadAnnotationsIfReady()
                        showAnnotations = true
                    }
                    .disabled(viewModel.book == nil)
                    .accessibilityIdentifier("epubAnnotationsButton")
                    .accessibilityLabel(String(localized: "annotations.title", defaultValue: "Ghi chú & Đánh dấu"))

                    ReaderIconButton(symbol: "graduationcap", theme: theme) {
                        loadStudyLoopIfReady()
                        showStudyLoop = true
                    }
                    .disabled(viewModel.book == nil)
                    .accessibilityIdentifier("epubStudyLoopButton")
                    .accessibilityLabel(String(localized: "studyLoop.title", defaultValue: "Học tập & Ôn luyện"))

                    ReaderIconButton(symbol: "sparkles", theme: theme) {
                        toggleAIPanel()
                    }
                    .disabled(viewModel.book == nil)
                    .keyboardShortcut(isActive ? KeyboardShortcut("\\", modifiers: .command) : nil)
                    .accessibilityIdentifier("epubAIStudyButton")
                    .accessibilityLabel(String(localized: "ai.panel.toggle", defaultValue: "Trợ lý học tập AI"))
                }
            }
            .padding(.horizontal, 8)
        }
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
