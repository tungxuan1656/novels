import PDFKit
import SwiftUI

private struct OpenStudySourceKey: EnvironmentKey {
    static let defaultValue: ((StudySourcePeekRequest) -> Void)? = nil
}

extension EnvironmentValues {
    var openStudySource: ((StudySourcePeekRequest) -> Void)? {
        get { self[OpenStudySourceKey.self] }
        set { self[OpenStudySourceKey.self] = newValue }
    }
}

/// Transient exact-revision source preview sheet (cross-book or from standalone Conversations).
/// Never mutates `Router.path`, `activeSession`, or `ReadingPositionStore`.
struct StudySourcePreviewSheet: View {
    let request: StudySourcePeekRequest
    let epubRepository: any EPUBBookRepository
    let pdfRepository: any PDFBookRepository
    let settingsStore: SettingsStore
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                // swiftlint:disable switch_case_alignment
                switch request.format {
                    case .epub:
                        EPUBSourcePreviewBody(
                            request: request,
                            repository: epubRepository,
                            settingsStore: settingsStore
                        )
                    case .pdf:
                        PDFSourcePreviewBody(
                            request: request,
                            repository: pdfRepository,
                            settingsStore: settingsStore
                        )
                }
                // swiftlint:enable switch_case_alignment
            }
            .navigationTitle(navigationTitleText)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(DesignTokens.surface, for: .navigationBar)
                .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            #endif
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button(role: .close, action: onClose)
                            .accessibilityIdentifier("studySourcePreviewCloseButton")
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 540)
        #endif
    }

    private var navigationTitleText: String {
        let unit = request.format == .pdf
            ? String(localized: "ai.sources.page", defaultValue: "Trang \(request.unitIndex + 1)")
            : String(localized: "ai.sources.chapter", defaultValue: "Chương \(request.unitIndex + 1)")
        if let title = request.source.bookTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return "\(title) · \(unit)"
        }
        return unit
    }
}

private struct EPUBSourcePreviewBody: View {
    let settingsStore: SettingsStore
    @State private var viewModel: EPUBReaderViewModel

    init(
        request: StudySourcePeekRequest,
        repository: any EPUBBookRepository,
        settingsStore: SettingsStore
    ) {
        self.settingsStore = settingsStore
        _viewModel = State(initialValue: EPUBReaderViewModel(
            bookId: request.slug,
            repository: repository,
            progressStore: .shared,
            settingsStore: settingsStore,
            isPreviewOnly: true,
            previewImportId: request.importId,
            previewSpineIndex: request.unitIndex
        ))
    }

    var body: some View {
        let theme = settingsStore.readingTheme
        Group {
            if viewModel.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = viewModel.errorMessage {
                ContentUnavailableView(
                    String(localized: "ai.sources.unavailableTitle", defaultValue: "Không thể mở nguồn"),
                    systemImage: "doc.questionmark",
                    description: Text(error)
                )
            } else if let book = viewModel.book, let archive = viewModel.archive {
                EPUBWebView(
                    book: book,
                    archive: archive,
                    chapterURL: viewModel.currentChapterURL,
                    spineIndex: viewModel.spineIndex,
                    generation: viewModel.loadGeneration,
                    css: viewModel.currentCSS,
                    restoreProgress: 0,
                    restoreFragment: nil,
                    restoreSearchLocator: nil,
                    scrollToBottomTrigger: 0,
                    fragmentRequest: nil,
                    liveLandingRequest: nil,
                    onReady: { viewModel.handleBridgeReady(generation: $0, progress: $1) },
                    onScroll: { _, _ in },
                    onSelectionActivityChange: { _, _ in },
                    onNavigateInternal: { _, _ in },
                    onLoadFailed: { viewModel.handleChapterLoadFailure(generation: $0, message: $1) },
                    pagerDriver: nil
                )
            }
        }
        .background(theme.background)
        .environment(\.colorScheme, theme.preferredColorScheme)
        .onAppear {
            viewModel.loadBookIfNeeded()
        }
    }
}

private struct PDFSourcePreviewBody: View {
    let settingsStore: SettingsStore
    @State private var viewModel: PDFReaderViewModel

    init(
        request: StudySourcePeekRequest,
        repository: any PDFBookRepository,
        settingsStore: SettingsStore
    ) {
        self.settingsStore = settingsStore
        _viewModel = State(initialValue: PDFReaderViewModel(
            bookId: request.slug,
            repository: repository,
            progressStore: .shared,
            isPreviewOnly: true,
            previewImportId: request.importId,
            previewPageIndex: request.unitIndex
        ))
    }

    var body: some View {
        let theme = settingsStore.readingTheme
        Group {
            if viewModel.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = viewModel.errorMessage {
                ContentUnavailableView(
                    String(localized: "ai.sources.unavailableTitle", defaultValue: "Không thể mở nguồn"),
                    systemImage: "doc.questionmark",
                    description: Text(error)
                )
            } else if let document = viewModel.document {
                PDFKitView(
                    document: document,
                    chromeBackgroundColor: theme.background,
                    initialRestoreAnchor: viewModel.initialRestoreAnchor,
                    navigationCommand: viewModel.navigationCommand,
                    onRestoreCompleted: { viewModel.markRestoreCompleted() },
                    onViewportChanged: { _, _ in },
                    onSamplerChange: { _ in }
                )
            }
        }
        .background(theme.background)
        .environment(\.colorScheme, theme.preferredColorScheme)
        .onAppear {
            viewModel.loadBookIfNeeded()
        }
    }
}
