import SwiftUI

struct ConversationDetailView: View {
    let sessionId: Int
    let epubRepository: any EPUBBookRepository
    let pdfRepository: any PDFBookRepository
    let progressStore: EPUBProgressStore
    let settingsStore: SettingsStore
    let showsCloseButton: Bool
    let onDeleted: () -> Void
    let readerGoal: LearnReaderGoal?
    let onDiscardReaderGoal: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var activeSource: StudySourcePeekRequest?
    @State private var studyViewModel: AIStudyViewModel

    init(
        sessionId: Int,
        kind: StudySessionKind = .chat,
        readerGoal: LearnReaderGoal? = nil,
        onDiscardReaderGoal: @escaping () -> Void = {},
        epubRepository: any EPUBBookRepository,
        pdfRepository: any PDFBookRepository,
        progressStore: EPUBProgressStore,
        settingsStore: SettingsStore,
        showsCloseButton: Bool = false,
        onDeleted: @escaping () -> Void
    ) {
        self.sessionId = sessionId
        self.readerGoal = readerGoal
        self.onDiscardReaderGoal = onDiscardReaderGoal
        self.epubRepository = epubRepository
        self.pdfRepository = pdfRepository
        self.progressStore = progressStore
        self.settingsStore = settingsStore
        self.showsCloseButton = showsCloseButton
        self.onDeleted = onDeleted
        _studyViewModel = State(wrappedValue: AIStudyViewModel(
            pinnedSessionId: sessionId,
            sessionKind: kind,
            settingsStore: settingsStore,
            epubRepository: epubRepository,
            pdfRepository: pdfRepository,
            progressStore: progressStore
        ))
    }

    var body: some View {
        AIStudyPanelView(
            viewModel: studyViewModel,
            settingsStore: settingsStore,
            showsCloseButton: showsCloseButton,
            readerGoal: readerGoal,
            onDiscardReaderGoal: onDiscardReaderGoal,
            onOpenSource: { activeSource = $0 },
            onClose: { dismiss() }
        )
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onChange(of: studyViewModel.didDeletePinnedSession) { _, deleted in
            if deleted {
                onDeleted()
            }
        }
        .sheet(item: $activeSource) { request in
            StudySourcePreviewSheet(
                request: request,
                epubRepository: epubRepository,
                pdfRepository: pdfRepository,
                settingsStore: settingsStore,
                onClose: { activeSource = nil }
            )
        }
        .onAppear { studyViewModel.ensureBound() }
        .onDisappear {
            studyViewModel.teardown()
        }
    }
}
