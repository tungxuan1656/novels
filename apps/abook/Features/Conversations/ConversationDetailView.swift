import SwiftUI

struct ConversationDetailView: View {
    let sessionId: Int
    let epubRepository: any EPUBBookRepository
    let pdfRepository: any PDFBookRepository
    let progressStore: EPUBProgressStore
    let settingsStore: SettingsStore
    let onDeleted: () -> Void

    @Environment(\.openStudySource) private var openStudySource
    @State private var studyViewModel: AIStudyViewModel

    init(
        sessionId: Int,
        epubRepository: any EPUBBookRepository,
        pdfRepository: any PDFBookRepository,
        progressStore: EPUBProgressStore,
        settingsStore: SettingsStore,
        onDeleted: @escaping () -> Void
    ) {
        self.sessionId = sessionId
        self.epubRepository = epubRepository
        self.pdfRepository = pdfRepository
        self.progressStore = progressStore
        self.settingsStore = settingsStore
        self.onDeleted = onDeleted
        _studyViewModel = State(wrappedValue: AIStudyViewModel(
            pinnedSessionId: sessionId,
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
            showsCloseButton: false,
            onOpenSource: openStudySource,
            onClose: onDeleted
        )
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onChange(of: studyViewModel.didDeletePinnedSession) { _, deleted in
            if deleted {
                onDeleted()
            }
        }
        .onDisappear {
            studyViewModel.teardown()
        }
    }
}
