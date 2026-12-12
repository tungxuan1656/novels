import SwiftUI

struct EPUBContentsSelection: Equatable, Sendable {
    let id = UUID()
    let spineIndex: Int
    let fragment: String?
}

struct EPUBReaderView: View {
    let bookId: String
    let isActive: Bool
    @Binding var selectedTarget: EPUBContentsSelection?
    let onBack: () -> Void
    let onContents: (Int) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(ToastCenter.self) private var toast: ToastCenter?
    @State private var viewModel: EPUBReaderViewModel
    @State private var settingsStore: SettingsStore
    @State private var showSheet = false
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
        onContents: @escaping (Int) -> Void,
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
                    VStack {
                        Spacer()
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
                    viewModel: nil,
                    onClose: { showSheet = false }
                )
                .presentationDetents([.height(460), .large])
                .preferredColorScheme(theme.preferredColorScheme)
            }
            .onAppear {
                viewModel.loadBookIfNeeded()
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
                viewModel.flushProgress()
            }
    }

    @ViewBuilder
    private func contentBody(pagerDriver: VerticalPagerGestureDriver) -> some View {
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
                    scrollToBottomTrigger: viewModel.scrollToBottomTrigger,
                    fragmentRequest: viewModel.scrollToFragmentRequest,
                    onReady: { generation, progress in
                        viewModel.handleBridgeReady(generation: generation, progress: progress)
                    },
                    onScroll: { generation, progress in
                        viewModel.handleBridgeScroll(generation: generation, progress: progress)
                    },
                    onSwipeBlockedChange: { generation, isBlocked in
                        viewModel.handleBridgeSwipeBlocked(generation: generation, isBlocked: isBlocked)
                    },
                    onNavigateInternal: { targetIndex, fragment in
                        viewModel.navigateTo(spineIndex: targetIndex, fragment: fragment)
                    },
                    onLoadFailed: { generation, message in
                        viewModel.handleChapterLoadFailure(generation: generation, message: message)
                    },
                    onSamplerChange: { sampler in
                        viewModel.liveProgressSampler = sampler
                    },
                    pagerDriver: pagerDriver
                )
                if let chapterError = viewModel.chapterLoadError {
                    chapterErrorOverlay(chapterError)
                }
            }
        }
    }

    private func chapterErrorOverlay(_ message: String) -> some View {
        VStack(spacing: DesignTokens.spacing12) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(theme.textMuted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, DesignTokens.sidePadding)
            Button("Thử lại") {
                viewModel.retryCurrentChapter()
            }
            .buttonStyle(.borderedProminent)
            .tint(DesignTokens.accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background)
    }

    private var headerBar: some View {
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
                .accessibilityLabel("Quay lại Thư viện")

                Spacer()

                HStack(spacing: 4) {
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
                        .accessibilityLabel("Chương trước")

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
                        .accessibilityLabel("Chương sau")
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
                    .accessibilityLabel("Mục lục")
                }
            }
            .padding(.horizontal, 8)
        }
    }

    private var bottomFloatingBar: some View {
        HStack {
            Spacer()
            ReaderIconButton(symbol: "arrow.down", theme: theme, size: 24) {
                viewModel.requestScrollToBottom()
            }
            .accessibilityIdentifier("epubToBottomButton")
            .accessibilityLabel("Cuộn xuống cuối")
            #if os(iOS)
                .offset(y: 12)
            #endif
            Spacer()
        }
        .overlay(alignment: .trailing) {
            ReaderIconButton(symbol: "textformat.size", theme: theme, iconSize: 13) {
                showSheet = true
            }
            .accessibilityIdentifier("epubTypographyButton")
            .accessibilityLabel("Cài đặt phông chữ")
        }
        .padding(.horizontal, 16)
        #if os(macOS)
            .padding(.bottom, 12)
        #else
            .padding(.bottom, -6)
        #endif
    }
}

private extension EPUBReaderView {
    func exitReader() {
        guard !isExiting else { return }
        isExiting = true
        Task {
            await viewModel.flushLiveProgress()
            onBack()
        }
    }

    func openContents() {
        guard !isExiting else { return }
        let currentIndex = viewModel.spineIndex
        Task {
            await viewModel.flushLiveProgress()
            guard !isExiting else { return }
            onContents(currentIndex)
        }
    }

    func applyPendingContentsSelection() {
        guard let selection = selectedTarget, viewModel.book != nil else { return }
        selectedTarget = nil
        viewModel.navigateTo(spineIndex: selection.spineIndex, fragment: selection.fragment)
    }

    #if os(iOS)
    func handleEdgeSwipe(value: DragGesture.Value, width: CGFloat) {
        let direction = EdgeSwipeDecision.decision(
            startX: value.startLocation.x,
            width: width,
            dx: value.translation.width,
            dy: value.translation.height
        )
        guard viewModel.book != nil, !viewModel.isHorizontalSwipeBlocked, let direction else { return }
        let now = Date()
        guard EdgeSwipeDecision.isThrottleOk(now: now, lastSwitch: lastEdgeSwitch) else { return }
        lastEdgeSwitch = now
        // swiftlint:disable switch_case_alignment
        switch direction {
            case .prev:
                if viewModel.canGoPrev {
                    hapticTrigger += 1
                    viewModel.goPrev()
                } else {
                    toast?.show("Đã là chương đầu", type: .info)
                }
            case .next:
                if viewModel.canGoNext {
                    hapticTrigger += 1
                    viewModel.goNext()
                } else {
                    toast?.show("Đã là chương cuối", type: .info)
                }
        }
        // swiftlint:enable switch_case_alignment
    }
    #endif
}
