import PDFKit
import SwiftUI

struct PDFReaderView: View {
    let bookId: String
    let isActive: Bool
    @Binding var selectedTarget: PDFOutlineSelection?
    let onBack: () -> Void
    let onOutline: (PDFBook, Int) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openStudySource) private var openStudySource
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var viewModel: PDFReaderViewModel
    @State private var settingsStore: SettingsStore
    @State private var showThemeSheet = false
    @State private var showSearch = false
    @State private var showAIPanel = false
    @State private var studyViewModel: AIStudyViewModel?
    @State private var selectedPassage: PassageSelection?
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

            if viewModel.book != nil, viewModel.searchOrigin != nil || selectedPassage != nil {
                VStack(spacing: DesignTokens.spacing8) {
                    Spacer()
                    if let passage = selectedPassage {
                        AskAIPassagePill(
                            theme: theme,
                            onAskAI: { handleAskAI(passage: passage) },
                            onDismiss: { selectedPassage = nil }
                        )
                        .padding(.horizontal, DesignTokens.spacing16)
                    }
                    if let origin = viewModel.searchOrigin {
                        SearchReturnBar(
                            originLabel: origin.label,
                            theme: theme,
                            isSourcePeekOnly: viewModel.isSourcePeek,
                            onReturn: { viewModel.returnToSearchOrigin() },
                            onResults: { showSearch = true },
                            onStay: { viewModel.confirmStayAtCurrentLocation() }
                        )
                        .padding(.horizontal, DesignTokens.spacing16)
                    }
                }
                .padding(.bottom, DesignTokens.spacing16)
            }
        }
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
            .onChange(of: viewModel.book?.importId) { _, newImportId in
                if let newImportId {
                    studyViewModel?.updateCurrentImportId(newImportId.uuidString)
                }
            }
            .onAppear {
                viewModel.loadBookIfNeeded()
                studyViewModel?.ensureBound()
                applyPendingOutlineSelection()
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
                studyViewModel?.teardown()
                searchSession.cancelActiveSearch()
                viewModel.flushProgress()
            }
    }
}

private extension PDFReaderView {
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
                onRestoreCompleted: { viewModel.markRestoreCompleted() },
                onViewportChanged: { pageIndex, verticalOffset in
                    viewModel.handleViewportChanged(pageIndex: pageIndex, verticalOffset: verticalOffset)
                },
                onSamplerChange: { viewModel.liveAnchorSampler = $0 },
                onSelectionChange: { pageIndex, text in
                    guard pageIndex >= 0, !text.isEmpty, let book = viewModel.book else {
                        selectedPassage = nil
                        return
                    }
                    selectedPassage = PassageSelection(
                        bookKey: BookFormat.pdf.bookKey(slug: book.id),
                        importId: book.importId.uuidString,
                        unitIndex: pageIndex,
                        text: text
                    )
                },
                onNavigationCommandApplied: { viewModel.markSourceReturnCommandApplied($0) }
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

            HStack {
                ReaderIconButton(symbol: "chevron.left", theme: theme, iconSize: 13) {
                    viewModel.flushProgress()
                    onBack()
                }
                .keyboardShortcut(isActive ? KeyboardShortcut("[") : nil)
                .accessibilityIdentifier("pdfBackButton")
                .accessibilityLabel(String(localized: "reader.backToLibrary", defaultValue: "Quay lại Thư viện"))

                Spacer()

                HStack(spacing: 4) {
                    ReaderIconButton(symbol: "magnifyingglass", theme: theme) {
                        showSearch = true
                    }
                    .disabled(viewModel.book == nil)
                    .keyboardShortcut(isActive ? KeyboardShortcut("f", modifiers: .command) : nil)
                    .accessibilityIdentifier("pdfSearchButton")
                    .accessibilityLabel(String(localized: "reader.search", defaultValue: "Tìm kiếm"))

                    HStack(spacing: 2) {
                        Button {
                            viewModel.goPrevPage()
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
                        .accessibilityIdentifier("pdfPrevPageButton")
                        .accessibilityLabel(String(localized: "pdf.previousPage", defaultValue: "Trang trước"))

                        Button {
                            viewModel.goNextPage()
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
                        .accessibilityIdentifier("pdfNextPageButton")
                        .accessibilityLabel(String(localized: "pdf.nextPage", defaultValue: "Trang sau"))
                    }
                    .padding(.horizontal, 2)
                    .frame(height: 28)
                    .background(theme.chipBackground)
                    .clipShape(Capsule())

                    ReaderIconButton(symbol: "list.bullet", theme: theme) {
                        guard let pinnedBook = viewModel.book else { return }
                        viewModel.flushProgress()
                        onOutline(pinnedBook, viewModel.currentPageIndex)
                    }
                    .disabled(viewModel.book == nil)
                    .accessibilityIdentifier("pdfOutlineButton")
                    .accessibilityLabel(String(localized: "reader.contents", defaultValue: "Mục lục"))

                    ReaderIconButton(symbol: "textformat.size", theme: theme) {
                        showThemeSheet = true
                    }
                    .disabled(viewModel.book == nil)
                    .accessibilityIdentifier("pdfAppearanceButton")
                    .accessibilityLabel(String(localized: "reader.appearance", defaultValue: "Cài đặt phông chữ"))

                    ReaderIconButton(symbol: "sparkles", theme: theme) {
                        toggleAIPanel()
                    }
                    .disabled(viewModel.book == nil)
                    .keyboardShortcut(isActive ? KeyboardShortcut("\\", modifiers: .command) : nil)
                    .accessibilityIdentifier("pdfAIStudyButton")
                    .accessibilityLabel(String(localized: "ai.panel.toggle", defaultValue: "Trợ lý học tập AI"))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(theme.headerBackground)
        }
    }

    func ensureStudyViewModel() -> AIStudyViewModel? {
        if let existing = studyViewModel {
            return existing
        }
        guard let book = viewModel.book else { return nil }
        let vm = AIStudyViewModel(
            format: .pdf,
            slug: book.id,
            importId: book.importId.uuidString,
            bookTitle: book.title,
            committedSpoilerUnitProvider: { [weak viewModel] in
                viewModel?.committedSpoilerUnit ?? 0
            },
            settingsStore: settingsStore
        )
        studyViewModel = vm
        return vm
    }

    func toggleAIPanel() {
        if showAIPanel {
            showAIPanel = false
        } else if ensureStudyViewModel() != nil {
            showAIPanel = true
        }
    }

    func handleAskAI(passage: PassageSelection) {
        selectedPassage = nil
        guard let vm = ensureStudyViewModel() else { return }
        vm.requestAskAI(passage: passage)
        showAIPanel = true
    }

    func handleOpenStudySource(_ request: StudySourcePeekRequest) {
        if request.format == .pdf,
           request.slug == bookId,
           let book = viewModel.book,
           book.importId == request.importId
        { // swiftlint:disable:this opening_brace
            viewModel.peekSourceUnit(pageIndex: request.unitIndex, expectedImportId: request.importId)
            #if os(iOS)
            if horizontalSizeClass == .compact {
                showAIPanel = false
            }
            #endif
        } else {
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
