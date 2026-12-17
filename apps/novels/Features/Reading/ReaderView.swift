import SwiftUI

// swiftlint:disable:next type_body_length
struct ReaderView: View {
    let bookId: String
    private let repository: any BookRepository
    @Bindable var router: Router
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewModel: ReaderViewModel
    @State private var settingsStore: SettingsStore
    @State private var pendingOffset: Double?
    @State private var scrollPhase: ScrollPhase = .idle
    @State private var lastEdgeSwitch = Date.distantPast
    @State private var showSheet = false
    @State private var scrollProxy: ScrollViewProxy?
    @State private var debounceTask: Task<Void, Never>?
    @State private var scrollPosition = ScrollPosition(idType: Int.self)
    @State private var visibleParagraph: Int?
    @State private var hasOpened = false
    @State private var readyChapter: Int?
    @State private var pendingRestore: ReaderScrollRestore?
    @State private var isJumpingToBottom = false
    @State private var hapticTrigger = 0
    @State private var learningParagraph: BilingualParagraph?
    @State private var speech = ReaderSpeech()
    @State private var searchSession = BookSearchSession()
    @State private var showSearch = false
    @State private var currentScrollOffset: Double = 0

    init(
        bookId: String,
        router: Router,
        repository: BookRepository? = nil,
        settingsStore: SettingsStore? = nil
    ) {
        self.bookId = bookId
        self.router = router
        let store = settingsStore ?? SettingsStore.shared
        let repo: BookRepository = repository ?? FileBookRepository(
            root: AppPaths.booksRoot(),
            fileManager: .default
        )
        self.repository = repo
        _viewModel = State(initialValue: ReaderViewModel(
            bookId: bookId,
            repository: repo,
            settingsStore: store,
            toastCenter: router.toast,
            prefetchManager: .shared
        ))
        _settingsStore = State(initialValue: store)
    }

    private var theme: ReadingTheme {
        settingsStore.readingTheme
    }

    private var isReaderReady: Bool {
        readyChapter != nil
    }

    private var renderIdentity: String {
        "\(viewModel.chapterNumber)-\(viewModel.aiMode.rawValue)-"
            + "\(viewModel.currentBilingualParagraphs != nil)-\(viewModel.currentProcessedContent != nil)"
    }

    var body: some View {
        GeometryReader { outer in
            ScrollViewReader { proxy in
                ZStack(alignment: .top) {
                    VerticalChapterPager(
                        height: outer.size.height,
                        theme: theme,
                        isEnabled: isReaderReady && !viewModel.isLoading && !viewModel.isAIProcessing,
                        isExternalIdle: !isJumpingToBottom,
                        contentKey: viewModel.chapterNumber,
                        isContentReady: readyChapter == viewModel.chapterNumber && !viewModel.isLoading,
                        prevPage: viewModel.prevPageInfo,
                        nextPage: viewModel.nextPageInfo,
                        onHorizontalSwipe: { value in
                            handleEdgeSwipe(value: value, width: outer.size.width)
                        },
                        onCommit: { direction in
                            hapticTrigger += 1
                            changeChapter(forward: direction == .next)
                        },
                        content: { pagerDriver in
                            ScrollView {
                                VStack(alignment: .leading, spacing: DesignTokens.spacing16) {
                                    if !isReaderReady || viewModel.isLoading || viewModel.isAIProcessing {
                                        ProgressView().frame(maxWidth: .infinity)
                                    } else {
                                        chapterContent
                                            .onGeometryChange(for: String.self) { [renderIdentity] proxy in
                                                proxy.size.height > 0 ? renderIdentity : ""
                                            } action: { identity in
                                                if !identity.isEmpty {
                                                    restoreScroll()
                                                }
                                            }
                                    }
                                    Color.clear
                                        .frame(height: 120)
                                        .id("bottom")
                                }
                                .padding(DesignTokens.spacing16)
                                #if os(macOS)
                                    .frame(maxWidth: 800)
                                    .frame(maxWidth: .infinity)
                                #else
                                    .background(VerticalPagerScrollAnchor(driver: pagerDriver))
                                #endif
                                    .id("top")
                            }
                            .safeAreaPadding(.top, 54)
                            .scrollBounceBehavior(.always, axes: .vertical)
                            .scrollPosition($scrollPosition)
                            .id(viewModel.chapterNumber)
                            .onChange(of: viewModel.chapterNumber) { _, chapter in
                                dismissLearning()
                                if isReaderReady, readyChapter != chapter {
                                    readyChapter = chapter
                                    if pendingRestore?.chapter != chapter {
                                        pendingRestore = nil
                                        scrollToTop()
                                        saveChapterStart()
                                    }
                                }
                            }
                            .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.01) { ids in
                                visibleParagraph = ids.min()
                            }
                            .onScrollGeometryChange(for: Double.self) { geometry in
                                max(0, geometry.contentOffset.y + geometry.contentInsets.top)
                            } action: { _, scrolled in
                                currentScrollOffset = scrolled
                                let shouldSave = !viewModel.isSearchPeeking
                                    &&
                                    (isJumpingToBottom || scrollPhase == .interacting || scrollPhase ==
                                        .decelerating)
                                if shouldSave {
                                    pendingRestore = nil
                                    debouncedSave(scrolled)
                                }
                            }
                            .onScrollPhaseChange { _, phase in
                                scrollPhase = phase
                                if phase == .idle {
                                    isJumpingToBottom = false
                                }
                            }
                            #if os(macOS)
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 10)
                                    .onEnded { value in
                                        handleEdgeSwipe(value: value, width: outer.size.width)
                                    }
                            )
                            #endif
                        }
                    )

                    ReaderHeader(
                        viewModel: viewModel,
                        theme: theme,
                        isReaderReady: isReaderReady,
                        isActive: router.path.last == .reading(bookId: bookId),
                        onBack: { router.popReading(bookId: bookId) },
                        onPrevious: { changeChapter(forward: false) },
                        onNext: { changeChapter(forward: true) },
                        onSearch: { showSearch = true },
                        onContents: { router.push(.references(bookId: bookId, current: viewModel.chapterNumber)) }
                    )

                    if isReaderReady {
                        VStack(spacing: DesignTokens.spacing8) {
                            Spacer()
                            if let origin = viewModel.searchOrigin {
                                SearchReturnBar(
                                    originLabel: origin.returnLabel,
                                    theme: theme,
                                    onReturn: { Task { await returnToSearchOrigin() } },
                                    onResults: { showSearch = true },
                                    onStay: { stayAtCurrentLocation() }
                                )
                                .padding(.horizontal, DesignTokens.spacing16)
                            }
                            ReaderBottomFloatingBar(
                                theme: theme,
                                toBottomIdentifier: "toBottomButton",
                                typographyIdentifier: "typographyButton",
                                onScrollToBottom: scrollToBottom,
                                onTypography: { showSheet = true }
                            )
                        }
                    }
                }
                .sensoryFeedback(.impact(weight: .light), trigger: hapticTrigger)
                // A covered reader can stay mounted when the contents closes.
                .task(id: router.chapterSelectedInContents) {
                    scrollProxy = proxy
                    guard router.chapterSelectedInContents || !isReaderReady else { return }
                    await openReader()
                }
                .onDisappear {
                    dismissLearning()
                    searchSession.cancelActiveSearch()
                    flushPendingOffset()
                    readyChapter = nil
                    viewModel.onDisappear()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase != .active {
                        dismissLearning()
                        flushPendingOffset()
                    }
                }
            }
        }
        .background(theme.background)
        .environment(\.colorScheme, theme.preferredColorScheme)
        .navigationBarBackButtonHidden(true)
        #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
        #endif
            .interactiveDismissDisabled(true)
            .sheet(isPresented: $showSheet) {
                ReaderBottomSheet(settingsStore: settingsStore, viewModel: viewModel, onClose: { showSheet = false })
                    .presentationDetents([.height(560), .large])
                    .preferredColorScheme(theme.preferredColorScheme)
            }
            .sheet(item: $learningParagraph, onDismiss: { speech.stop() }, content: { paragraph in
                EnglishLearningSheet(paragraph: paragraph, theme: theme, speech: speech, settings: settingsStore)
                    .presentationDetents([.medium, .large])
            })
            .sheet(isPresented: $showSearch, onDismiss: { searchSession.cancelActiveSearch() }, content: {
                BookSearchScreen(
                    session: searchSession,
                    source: viewModel.book.map { .zip(book: $0, repository: repository) },
                    bookTitle: viewModel.book?.name ?? "",
                    theme: theme,
                    showsRawSourceNote: (viewModel.searchOrigin?.aiMode ?? viewModel.aiMode) != .none,
                    onSelect: { match in
                        showSearch = false
                        Task { await jumpToSearchMatch(match) }
                    },
                    onDismiss: { showSearch = false }
                )
            })
            .onChange(of: viewModel.aiMode) { _, _ in
                if pendingRestore?.isSearchNavigation != true {
                    pendingRestore = nil
                }
                cancelOffsetSave()
                visibleParagraph = nil
                dismissLearning()
            }
            .onChange(of: viewModel.isAIProcessing) { _, processing in
                if processing {
                    cancelOffsetSave()
                    visibleParagraph = nil
                    dismissLearning()
                }
            }
    }

    private var chapterContent: some View {
        ReaderChapterContentView(
            viewModel: viewModel,
            settingsStore: settingsStore,
            theme: theme,
            onSelectParagraph: { learningParagraph = $0 }
        )
    }

    private func dismissLearning() {
        speech.stop()
        learningParagraph = nil
    }

    private func handleEdgeSwipe(value: DragGesture.Value, width: CGFloat) {
        let direction = EdgeSwipeDecision.decision(
            startX: value.startLocation.x,
            width: width,
            dx: value.translation.width,
            dy: value.translation.height
        )
        guard isReaderReady, let direction else { return }
        let now = Date()
        guard EdgeSwipeDecision.isThrottleOk(now: now, lastSwitch: lastEdgeSwitch) else { return }
        edgeStep(forward: direction == .next, now: now)
    }

    private func edgeStep(forward: Bool, now: Date) {
        let canMove = forward ? viewModel.canGoNext : viewModel.canGoPrev
        guard canMove else {
            router.toast.show(forward ? "Đã là chương cuối" : "Đã là chương đầu", type: .info)
            return
        }
        hapticTrigger += 1
        changeChapter(forward: forward, now: now)
    }

    private func changeChapter(forward: Bool, now: Date = .now) {
        lastEdgeSwitch = now
        cancelOffsetSave()
        Task {
            if forward {
                await viewModel.goNext()
            } else {
                await viewModel.goPrev()
            }
        }
    }

    private func openReader() async {
        let selectedChapter = router.chapterSelectedInContents
        if selectedChapter {
            cancelOffsetSave()
            viewModel.clearSearchOriginOnTOCSelection()
        }
        var savedChapter: Int?
        if !hasOpened, !selectedChapter {
            let saved = await ReadingProgressStore.shared.progressOnOpen(bookId: bookId)
            guard !Task.isCancelled, router.path.contains(.reading(bookId: bookId)) else { return }
            if let saved {
                savedChapter = prepareSavedProgress(saved.progress, isLocal: saved.isLocal)
            }
        }
        let chapterOverride = hasOpened && !selectedChapter ? viewModel.chapterNumber : savedChapter
        hasOpened = true
        let disappearingChapter = viewModel.lastVisibleChapter
        let disappearingMode = viewModel.lastVisibleMode
        viewModel.onAppear(
            chapterOverride: chapterOverride,
            isRouteActive: router.path.contains(.reading(bookId: bookId))
        )
        let source: LoadSource = disappearingChapter == viewModel.chapterNumber && disappearingMode == viewModel.aiMode
            ? .returnFromLog : .chapterChange
        await viewModel.load(source: source)
        guard !Task.isCancelled else { return }
        if pendingRestore == nil, !selectedChapter, savedChapter == nil {
            pendingRestore = ReaderScrollRestore.local(
                session: settingsStore.session, bookId: bookId, chapter: viewModel.chapterNumber
            )
        }
        readyChapter = viewModel.chapterNumber
        if selectedChapter {
            pendingRestore = nil
            scrollToTop()
            router.chapterSelectedInContents = false
        }
    }

    private func prepareSavedProgress(_ progress: ReadingProgress, isLocal: Bool) -> Int? {
        guard let count = (try? repository.book(slug: bookId))?.count,
              progress.fits(chapterCount: count) else { return nil }
        let local = ReaderScrollRestore.local(session: settingsStore.session, bookId: bookId, chapter: progress.chapter)
        guard !isLocal || local == nil else { return nil }
        pendingRestore = progress.anchor.map { .paragraph(chapter: progress.chapter, $0) }
        return progress.chapter
    }

    private func restoreScroll() {
        guard readyChapter == viewModel.chapterNumber, !viewModel.isLoading, !viewModel.isAIProcessing,
              let restore = pendingRestore else { return }
        if case let .searchTarget(_, _, expectedMode) = restore, viewModel.aiMode != expectedMode {
            return
        }
        pendingRestore = nil
        guard restore.chapter == viewModel.chapterNumber, viewModel.errorMessage == nil else { return }
        // swiftlint:disable switch_case_alignment
        switch restore {
            case let .offset(_, offset):
                scrollPosition.scrollTo(y: offset)
            case let .paragraph(_, anchor):
                if let layout = viewModel.currentReadingLayout(),
                   let index = anchor.index(in: layout.rendition, count: layout.count)
                { // swiftlint:disable:this opening_brace
                    scrollPosition.scrollTo(id: index, anchor: .top)
                }
            case let .searchTarget(_, target, _):
                switch target {
                    case let .offset(offset) where offset > 0:
                        scrollPosition.scrollTo(y: offset)
                    case .offset, .paragraph(nil):
                        scrollProxy?.scrollTo("top", anchor: .top)
                    case let .paragraph(paragraphIndex?):
                        scrollPosition.scrollTo(id: paragraphIndex, anchor: .center)
                }
        }
        // swiftlint:enable switch_case_alignment
    }

    private func saveReadingPosition(_ offset: Double) {
        guard !viewModel.isSearchPeeking,
              readyChapter == viewModel.chapterNumber,
              let layout = viewModel.currentReadingLayout()
        else { return }
        viewModel.saveOffset(offset)
        if offset <= 1 {
            ReadingProgressStore.shared.save(bookId: bookId, chapter: viewModel.chapterNumber, anchor: nil)
        } else if let index = visibleParagraph, (0 ..< layout.count).contains(index) {
            let anchor = ReadingProgress.Anchor(rendition: layout.rendition, paragraph: index)
            ReadingProgressStore.shared.save(bookId: bookId, chapter: viewModel.chapterNumber, anchor: anchor)
        }
    }

    private func saveChapterStart() {
        guard !viewModel.isSearchPeeking, viewModel.errorMessage == nil else { return }
        ReadingProgressStore.shared.save(bookId: bookId, chapter: viewModel.chapterNumber, anchor: nil)
    }

    private func jumpToSearchMatch(_ match: BookSearchMatch) async {
        guard case let .zip(targetChapter, paragraphIndex) = match.target else { return }
        dismissLearning()
        if viewModel.searchOrigin == nil {
            flushPendingOffset()
            saveReadingPosition(currentScrollOffset)
        }
        let previousChapter = viewModel.chapterNumber
        let previousMode = viewModel.aiMode
        let origin = ZIPSearchOrigin(
            chapterNumber: previousChapter, offset: max(0, currentScrollOffset), aiMode: previousMode
        )
        // Queue restore before mutating chapter/mode so layout callbacks never precede it.
        pendingRestore = .searchTarget(chapter: targetChapter, target: .paragraph(paragraphIndex), expectedMode: .none)
        await viewModel.jumpToSearchResult(chapterNumber: targetChapter, origin: origin)
        readyChapter = viewModel.chapterNumber
        if previousChapter == viewModel.chapterNumber, previousMode == .none {
            restoreScroll()
        }
    }

    private func returnToSearchOrigin() async {
        guard let origin = viewModel.searchOrigin else { return }
        dismissLearning()
        let previousChapter = viewModel.chapterNumber
        let previousMode = viewModel.aiMode
        // Queue exact offset (including 0 -> top) before mutating chapter/mode.
        pendingRestore = .searchTarget(
            chapter: origin.chapterNumber, target: .offset(origin.offset), expectedMode: origin.aiMode
        )
        _ = await viewModel.returnToSearchOrigin()
        readyChapter = viewModel.chapterNumber
        if previousChapter == viewModel.chapterNumber, previousMode == viewModel.aiMode {
            restoreScroll()
        }
    }

    private func stayAtCurrentLocation() {
        viewModel.confirmStayAtSearchLocation(offset: currentScrollOffset)
        saveReadingPosition(currentScrollOffset)
    }

    private func debouncedSave(_ offset: Double) {
        guard isReaderReady, !viewModel.isLoading, !viewModel.isAIProcessing else { return }
        debounceTask?.cancel()
        pendingOffset = offset
        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            flushPendingOffset()
        }
    }

    private func flushPendingOffset() {
        if let pendingOffset {
            saveReadingPosition(pendingOffset)
        }
        cancelOffsetSave()
    }

    private func cancelOffsetSave() {
        debounceTask?.cancel()
        debounceTask = nil
        pendingOffset = nil
    }

    private func scrollToTop() {
        cancelOffsetSave()
        isJumpingToBottom = false
        visibleParagraph = nil
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            scrollPosition = ScrollPosition(idType: Int.self)
            scrollProxy?.scrollTo("top", anchor: .top)
        }
    }

    private func scrollToBottom() {
        cancelOffsetSave()
        pendingRestore = nil
        isJumpingToBottom = true
        withAnimation(.easeOut(duration: 0.35)) {
            scrollPosition.scrollTo(edge: .bottom)
        }
    }
}
