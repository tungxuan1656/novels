import PDFKit
import SwiftUI

struct PDFReaderView: View {
    let bookId: String
    let isActive: Bool
    @Binding var selectedTarget: PDFOutlineSelection?
    let onBack: () -> Void
    let onOutline: (PDFBook, Int) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openStudySource) var openStudySource
    @Environment(\.startLearningFromReader) var startLearningFromReader
    @Environment(ToastCenter.self) var toast: ToastCenter?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State var viewModel: PDFReaderViewModel
    @State var settingsStore: SettingsStore
    @State private var showThemeSheet = false
    @State private var showSearch = false
    @State var showAnnotations = false
    @State var showStudyLoop = false
    @State var startsGuidedLearnOnDismiss = false
    @State var showAIPanel = false
    @State var studyViewModel: AIStudyViewModel?
    @State var annotationsModel = BookAnnotationsModel()
    @State var studyLoopModel = BookStudyLoopModel()
    @State var selectedPassage: PassageSelection?
    @State var selectedLocator: AnnotationLocator?
    @State var selectionHint: String?
    @State var clearSelectionTrigger = 0
    @State private var searchSession = BookSearchSession()

    init(
        bookId: String,
        isActive: Bool,
        selectedTarget: Binding<PDFOutlineSelection?>,
        onBack: @escaping () -> Void,
        onOutline: @escaping (PDFBook, Int) -> Void,
        repository: (any PDFBookRepository)? = nil,
        progressStore: EPUBProgressStore? = nil,
        settingsStore: SettingsStore? = nil
    ) {
        self.bookId = bookId
        self.isActive = isActive
        _selectedTarget = selectedTarget
        self.onBack = onBack
        self.onOutline = onOutline
        let store = settingsStore ?? .shared
        _settingsStore = State(initialValue: store)
        _viewModel = State(initialValue: PDFReaderViewModel(
            bookId: bookId,
            repository: repository,
            progressStore: progressStore
        ))
    }

    private var theme: ReadingTheme {
        settingsStore.readingTheme
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                headerBar
                contentBody
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if viewModel.book != nil,
               viewModel.searchOrigin != nil || selectedPassage != nil || selectionHint != nil
            { // swiftlint:disable:this opening_brace
                VStack(spacing: DesignTokens.spacing8) {
                    Spacer()
                    if let hint = selectionHint {
                        SelectionHintPill(message: hint, theme: theme) {
                            selectionHint = nil
                        }
                        .padding(.horizontal, DesignTokens.spacing16)
                    }
                    if let passage = selectedPassage {
                        AskAIPassagePill(
                            theme: theme,
                            onHighlight: selectedLocator != nil ? { highlightSelectedPDFPassage() } : nil,
                            onAddNote: selectedLocator != nil ? { beginNoteForSelectedPDFPassage() } : nil,
                            onAskAI: { handleAskAI(passage: passage) },
                            onLearn: { openPDFGuidedAI(passage: passage) },
                            onDismiss: { clearPDFSelection() }
                        )
                        .padding(.horizontal, DesignTokens.spacing16)
                    }
                    if let origin = viewModel.searchOrigin {
                        SearchReturnBar(
                            originLabel: origin.label,
                            theme: theme,
                            onReturn: { viewModel.returnToSearchOrigin() },
                            onResults: { showSearch = true },
                            onStay: { viewModel.confirmStayAtCurrentLocation() }
                        )
                        .padding(.horizontal, DesignTokens.spacing16)
                    }
                }
                .padding(.bottom, DesignTokens.spacing8)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomFloatingBar }
        .background(theme.background)
        .environment(\.colorScheme, theme.preferredColorScheme)
        .navigationBarBackButtonHidden(true)
        #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
        #endif
            .interactiveDismissDisabled(true)
            .sheet(isPresented: $showThemeSheet) {
                ReaderBottomSheet(
                    settingsStore: settingsStore,
                    onClose: { showThemeSheet = false }
                )
                .presentationDetents([.height(460), .large])
                .preferredColorScheme(theme.preferredColorScheme)
            }
            .sheet(isPresented: $showSearch, onDismiss: { searchSession.cancelActiveSearch() }, content: {
                BookSearchScreen(
                    session: searchSession,
                    source: pdfSearchSource,
                    bookTitle: viewModel.book?.title ?? "",
                    theme: theme,
                    onSelect: { match in
                        showSearch = false
                        viewModel.jumpToSearchMatch(match)
                    },
                    onDismiss: { showSearch = false }
                )
            })
            .sheet(isPresented: $showAnnotations) {
                pdfAnnotationsSheet
            }
            .sheet(
                isPresented: $showStudyLoop,
                onDismiss: {
                    guard startsGuidedLearnOnDismiss else { return }
                    startsGuidedLearnOnDismiss = false
                    openPDFGuidedAI()
                },
                content: { pdfStudyLoopSheet }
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
                pdfNoteEditorSheet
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
                applyPendingOutlineSelection()
            }
            .onReceive(NotificationCenter.default.publisher(for: .abookStudyLoopDidChange)) { notification in
                guard let book = viewModel.book,
                      notification.userInfo?["bookKey"] as? String == BookFormat.pdf.bookKey(slug: book.id),
                      notification.userInfo?["importId"] as? String == book.importId.uuidString
                else { return }
                loadStudyLoopIfReady()
            }
            .onReceive(NotificationCenter.default.publisher(for: .abookLibraryDidChange)) { _ in
                loadStudyLoopIfReady()
            }
            .onChange(of: selectedTarget) { _, _ in
                applyPendingOutlineSelection()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase != .active {
                    viewModel.flushProgress()
                }
            }
            .onDisappear {
                selectedPassage = nil
                selectedLocator = nil
                selectionHint = nil
                studyViewModel?.teardown()
                searchSession.cancelActiveSearch()
                viewModel.flushProgress()
            }
    }
}

private extension PDFReaderView {
    @ViewBuilder var bottomFloatingBar: some View {
        if let book = viewModel.book {
            ReaderBottomFloatingBar(
                theme: theme,
                format: .pdf,
                isActive: isActive,
                hasSavedStudy: studyLoopModel.hasSavedStudyLoop,
                onLearn: { Task { _ = await startLearningFromReader?(.pdf(book), nil) } },
                onSavedStudy: openSavedStudyLoop,
                onAI: { toggleAIPanel() }
            )
        }
    }

    @ViewBuilder
    var contentBody: some View {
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
        } else if let document = viewModel.document {
            PDFKitView(
                document: document,
                chromeBackgroundColor: theme.background,
                initialRestoreAnchor: viewModel.initialRestoreAnchor,
                navigationCommand: viewModel.navigationCommand,
                highlights: annotationsModel.pdfPaintItems,
                clearSelectionTrigger: clearSelectionTrigger,
                onRestoreCompleted: { viewModel.markRestoreCompleted() },
                onViewportChanged: { pageIndex, verticalOffset in
                    viewModel.handleViewportChanged(pageIndex: pageIndex, verticalOffset: verticalOffset)
                },
                onSamplerChange: { viewModel.liveAnchorSampler = $0 },
                onSelectionOutcome: { handlePDFSelectionOutcome($0) }
            )
        }
    }

    var headerBar: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(viewModel.pageCounterText) \(viewModel.book?.title ?? "")")
                    .font(DesignTokens.Typography.caption2)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .accessibilityIdentifier("pdfPageText")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
            .background(theme.headerBackground)

            HStack(spacing: ReaderHeaderLayout.spacing) {
                ReaderIconButton(symbol: "chevron.left", theme: theme, iconSize: 13) {
                    viewModel.flushProgress()
                    onBack()
                }
                .keyboardShortcut(isActive ? KeyboardShortcut("[") : nil)
                .accessibilityIdentifier("pdfBackButton")
                .accessibilityLabel(String(localized: "reader.backToLibrary", defaultValue: "Quay lại Thư viện"))

                Spacer(minLength: 0)

                HStack(spacing: ReaderHeaderLayout.actionSpacing) {
                    HStack(spacing: ReaderHeaderLayout.pairSpacing) {
                        ReaderPillButton(symbol: "note.text", theme: theme, glyphShift: 6) {
                            loadAnnotationsIfReady()
                            showAnnotations = true
                        }
                        .disabled(viewModel.book == nil)
                        .accessibilityIdentifier("pdfAnnotationsButton")
                        .accessibilityLabel(String(localized: "annotations.title", defaultValue: "Ghi chú & Đánh dấu"))

                        ReaderPillButton(symbol: "magnifyingglass", theme: theme, glyphShift: -6) {
                            showSearch = true
                        }
                        .disabled(viewModel.book == nil)
                        .keyboardShortcut(isActive ? KeyboardShortcut("f", modifiers: .command) : nil)
                        .accessibilityIdentifier("pdfSearchButton")
                        .accessibilityLabel(String(localized: "reader.search", defaultValue: "Tìm kiếm"))
                    }
                    .readerHeaderPill(theme: theme)

                    ReaderIconButton(symbol: "textformat.size", theme: theme, iconSize: 13) {
                        showThemeSheet = true
                    }
                    .disabled(viewModel.book == nil)
                    .accessibilityIdentifier("pdfAppearanceButton")
                    .accessibilityLabel(String(localized: "reader.appearance", defaultValue: "Cài đặt phông chữ"))

                    HStack(spacing: ReaderHeaderLayout.pairSpacing) {
                        ReaderPillButton(symbol: "chevron.left", theme: theme, isNavigation: true, glyphShift: 6) {
                            viewModel.goPrevPage()
                        }
                        .disabled(!viewModel.canGoPrev)
                        .accessibilityIdentifier("pdfPrevPageButton")
                        .accessibilityLabel(String(localized: "pdf.previousPage", defaultValue: "Trang trước"))

                        ReaderPillButton(symbol: "chevron.right", theme: theme, isNavigation: true, glyphShift: -6) {
                            viewModel.goNextPage()
                        }
                        .disabled(!viewModel.canGoNext)
                        .accessibilityIdentifier("pdfNextPageButton")
                        .accessibilityLabel(String(localized: "pdf.nextPage", defaultValue: "Trang sau"))
                    }
                    .readerHeaderPill(theme: theme)

                    ReaderIconButton(symbol: "list.bullet", theme: theme) {
                        guard let pinnedBook = viewModel.book else { return }
                        viewModel.flushProgress()
                        onOutline(pinnedBook, viewModel.currentPageIndex)
                    }
                    .disabled(viewModel.book == nil)
                    .accessibilityIdentifier("pdfOutlineButton")
                    .accessibilityLabel(String(localized: "reader.contents", defaultValue: "Mục lục"))
                }
            }
            .padding(.horizontal, ReaderHeaderLayout.sidePadding)
            .padding(.vertical, 2)
            .background(theme.headerBackground)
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

    var pdfSearchSource: BookSearchSource? {
        guard let book = viewModel.book, let handle = viewModel.pinnedHandle else { return nil }
        return .pdf(book: book, handle: handle)
    }

    func applyPendingOutlineSelection() {
        guard let selection = selectedTarget, let book = viewModel.book else { return }
        selectedTarget = nil
        guard selection.importId == book.importId else { return }
        viewModel.navigateFromOutline(pageIndex: selection.pageIndex)
    }
}
