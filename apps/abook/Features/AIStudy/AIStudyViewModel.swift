import Foundation
import Observation

enum PendingAISendAction: Equatable {
    case draft
    case continueInterrupted
    case learnAnswer(LearnAnswer)
}

struct LearnDraftSubmission {
    let sessionId: Int
    let requestId: String
    let text: String
    let passage: PassageSelection?
}

@MainActor
@Observable
final class AIStudyViewModel {
    static let transcriptPageSize = 200

    let ownerId = UUID()
    let isStandaloneMode: Bool
    let pinnedSessionId: Int?
    let sessionKind: StudySessionKind
    let format: BookFormat
    let slug: String
    let bookTitle: String
    var currentImportId: String

    let committedSpoilerUnitProvider: () -> Int
    let coordinator: any StudyEngineControlling
    let settingsStore: SettingsStore
    let keyStore: any APIKeyStore
    let bookToolService: BookToolService
    let epubRepository: any EPUBBookRepository
    let pdfRepository: any PDFBookRepository
    let studyLoopStore: StudyLoopStore
    let progressStore: EPUBProgressStore
    let notificationCenter: NotificationCenter
    @ObservationIgnored var libraryObserver: NSObjectProtocol?
    @ObservationIgnored var sessionsObserver: NSObjectProtocol?
    @ObservationIgnored var studyLoopObserver: NSObjectProtocol?
    @ObservationIgnored var activeSendGeneration = 0
    @ObservationIgnored var cancelledSendGeneration = 0
    @ObservationIgnored var transcriptLoadGeneration = 0
    @ObservationIgnored var sessionListGeneration = 0
    @ObservationIgnored var pendingSessionRefresh = false

    var sessions: [StudySessionSummary] = []
    var selectedSessionId: Int?
    var loadedTranscriptSessionId: Int?
    var transcriptItems: [StudyTranscriptItem] = []
    var hasMoreOlderTranscript = false
    var oldestTranscriptEntryId: Int?
    var isLoadingOlderTranscript = false
    var quizzes: [StudyQuizPresentation] = []
    var pendingLiveQuizzes: [StudyQuizPresentation] = []
    var lessonProposals: [StudyLessonProposal] = []
    var savedProposalKeys: Set<String> = []
    var proposalSaveErrors: [String: String] = [:]
    var isSessionInterrupted = false
    var attachmentStatuses: [StudyAttachmentStatus] = []
    var pendingAttachmentMutation: PendingAttachmentMutation?
    var isUpdatingAttachment = false
    var showAttachBookSheet = false
    var didDeletePinnedSession = false

    var spoilerGuardEnabled = true
    var draftText = ""
    var unresolvedLearnDraftAdmission: LearnDraftSubmission?
    var attachedPassage: PassageSelection?
    var pendingSpoilerPassage: PassageSelection?
    var quizSelections: [String: Int] = [:]

    var isBooting = false
    var isLoadingTranscript = false
    var isCreatingSession = false
    var isStreaming = false
    var pendingChatMessage: (text: String, sources: [StudySourceReference])?
    var streamingText = ""
    var streamingThinking = ""
    var errorMessage: String?
    var showSettingsSheet = false
    var showOutboundConsentAlert = false
    var outboundConsentProvider: AIProviderConfig?
    var pendingConsentAction: PendingAISendAction?
    var pendingConsentAttachmentSignature: String?
    var showDeleteSessionConfirm = false
    var isBookDeleted = false
    var isBookRevisionStale = false
    var hasOpenedPanel = false
    var configurationVersion = 0
    var libraryVersion = 0

    init(
        format: BookFormat,
        slug: String,
        importId: String,
        bookTitle: String,
        committedSpoilerUnitProvider: @escaping () -> Int,
        coordinator: (any StudyEngineControlling)? = nil,
        settingsStore: SettingsStore? = nil,
        keyStore: (any APIKeyStore)? = nil,
        bookToolService: BookToolService? = nil,
        epubRepository: (any EPUBBookRepository)? = nil,
        pdfRepository: (any PDFBookRepository)? = nil,
        studyLoopStore: StudyLoopStore = StudyLoopStore(),
        progressStore: EPUBProgressStore? = nil,
        notificationCenter: NotificationCenter = .default
    ) {
        isStandaloneMode = false
        pinnedSessionId = nil
        sessionKind = .chat
        self.format = format
        self.slug = slug
        currentImportId = importId
        self.bookTitle = bookTitle
        self.committedSpoilerUnitProvider = committedSpoilerUnitProvider
        self.coordinator = coordinator ?? PiEngineCoordinator.shared
        self.settingsStore = settingsStore ?? .shared
        self.keyStore = keyStore ?? KeychainService()
        self.epubRepository = epubRepository ?? FileEPUBRepository()
        self.pdfRepository = pdfRepository ?? FilePDFRepository()
        self.studyLoopStore = studyLoopStore
        self.progressStore = progressStore ?? .shared
        self.bookToolService = bookToolService ?? BookToolService(
            epubRepository: self.epubRepository,
            pdfRepository: self.pdfRepository
        )
        self.notificationCenter = notificationCenter

        bindCoordinatorHandlers()
        observeLibraryChanges()
        observeSessionChanges()
        observeStudyLoopChanges()
    }

    init(
        pinnedSessionId: Int,
        sessionKind: StudySessionKind = .chat,
        coordinator: (any StudyEngineControlling)? = nil,
        settingsStore: SettingsStore? = nil,
        keyStore: (any APIKeyStore)? = nil,
        epubRepository: (any EPUBBookRepository)? = nil,
        pdfRepository: (any PDFBookRepository)? = nil,
        studyLoopStore: StudyLoopStore = StudyLoopStore(),
        progressStore: EPUBProgressStore? = nil,
        notificationCenter: NotificationCenter = .default
    ) {
        isStandaloneMode = true
        self.pinnedSessionId = pinnedSessionId
        self.sessionKind = sessionKind
        selectedSessionId = pinnedSessionId
        format = .epub
        slug = ""
        currentImportId = ""
        bookTitle = ""
        committedSpoilerUnitProvider = { 0 }
        self.coordinator = coordinator ?? PiEngineCoordinator.shared
        self.settingsStore = settingsStore ?? .shared
        self.keyStore = keyStore ?? KeychainService()
        self.epubRepository = epubRepository ?? FileEPUBRepository()
        self.pdfRepository = pdfRepository ?? FilePDFRepository()
        self.studyLoopStore = studyLoopStore
        self.progressStore = progressStore ?? .shared
        bookToolService = BookToolService(
            epubRepository: self.epubRepository,
            pdfRepository: self.pdfRepository
        )
        self.notificationCenter = notificationCenter

        bindCoordinatorHandlers()
        observeLibraryChanges()
        observeSessionChanges()
        observeStudyLoopChanges()
    }

    var bookKey: String {
        isStandaloneMode ? (selectedSession?.primaryAttachment?.bookKey ?? "") : format.bookKey(slug: slug)
    }

    var selectedSession: StudySessionSummary? {
        sessions.first { $0.id == selectedSessionId }
    }

    var activeAttachmentStatus: StudyAttachmentStatus {
        attachmentStatuses.first ?? .none
    }

    var hasActiveBookAttachment: Bool {
        if isStandaloneMode {
            return !(selectedSession?.attachments.isEmpty ?? true)
        }
        return selectedSession == nil ? true : !(selectedSession?.attachments.isEmpty ?? true)
    }

    var isSelectedSessionReadOnly: Bool {
        if isStandaloneMode {
            guard selectedSession != nil else { return true }
            return attachmentStatuses.contains(where: \.isReadOnly)
        }
        guard let session = selectedSession else {
            return isBookDeleted || isBookRevisionStale
        }
        if attachmentStatuses.contains(where: \.isReadOnly) {
            return true
        }
        if let readerAttachment = session.attachments.first(where: { $0.bookKey == bookKey }) {
            return isBookDeleted || isBookRevisionStale || readerAttachment.importId != currentImportId
        }
        return false
    }

    func refreshAttachmentStatus() {
        guard let session = selectedSession, !session.attachments.isEmpty else {
            attachmentStatuses = []
            return
        }
        attachmentStatuses = session.attachments.map { resolveAttachmentStatus(for: $0) }
    }

    var committedSpoilerUnit: Int {
        max(0, committedSpoilerUnitProvider())
    }

    var activeModelSelection: ActiveModelSelection? {
        _ = configurationVersion
        if let configured = settingsStore.aiActiveModel,
           let provider = settingsStore.provider(withId: configured.providerId),
           provider.models.contains(where: { $0.id == configured.modelId })
        { // swiftlint:disable:this opening_brace
            return configured
        }
        for provider in settingsStore.allProviders() where isProviderReady(provider) {
            if let first = provider.models.first {
                return ActiveModelSelection(providerId: provider.id, modelId: first.id)
            }
        }
        return nil
    }

    var activeProvider: AIProviderConfig? {
        guard let selection = activeModelSelection else { return nil }
        return settingsStore.provider(withId: selection.providerId)
    }

    var isProviderConfigured: Bool {
        _ = configurationVersion
        guard let provider = activeProvider else { return false }
        return isProviderReady(provider)
    }

    func refreshConfigurationState() {
        configurationVersion += 1
    }

    var isSelectedSessionTranscriptReady: Bool {
        guard let selectedSessionId else { return true }
        return !isLoadingTranscript && loadedTranscriptSessionId == selectedSessionId
    }

    var isBusyForTurn: Bool {
        isStreaming || isBooting || isCreatingSession || isUpdatingAttachment || isLoadingTranscript
    }

    var canSendDraft: Bool {
        guard !isStreaming,
              !isBooting,
              !isCreatingSession,
              !isUpdatingAttachment,
              isSelectedSessionTranscriptReady,
              !isSelectedSessionReadOnly,
              isProviderConfigured
        else {
            return false
        }
        let hasText = !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasText || attachedPassage != nil
    }

    func updateCurrentImportId(_ importId: String) {
        currentImportId = importId
        isBookRevisionStale = false
        if let attached = attachedPassage, attached.importId != importId {
            attachedPassage = nil
        }
        refreshAttachmentStatus()
    }

    func ensureBound() {
        bindCoordinatorHandlers()
        if libraryObserver == nil {
            observeLibraryChanges()
        }
        if sessionsObserver == nil {
            observeSessionChanges()
        }
        if studyLoopObserver == nil {
            observeStudyLoopChanges()
        }
    }

    func teardown() {
        cancelledSendGeneration = activeSendGeneration
        if isStreaming {
            let coordinatorRef = coordinator
            let owner = ownerId
            let sessionId = selectedSessionId
            Task { await coordinatorRef.stopTurn(ownerId: owner, sessionId: sessionId) }
        }
        coordinator.unregisterEventHandler(ownerId: ownerId)
        coordinator.unregisterTerminationHandler(ownerId: ownerId)
        if let observer = libraryObserver {
            notificationCenter.removeObserver(observer)
            libraryObserver = nil
        }
        if let observer = sessionsObserver {
            notificationCenter.removeObserver(observer)
            sessionsObserver = nil
        }
        if let observer = studyLoopObserver {
            notificationCenter.removeObserver(observer)
            studyLoopObserver = nil
        }
    }

    func onPanelOpened() async {
        hasOpenedPanel = true
        guard !isBooting, !isCreatingSession else { return }
        isBooting = true
        errorMessage = nil
        await performPanelBoot()
        isBooting = false
        await drainPendingSessionRefreshIfIdle()
    }

    private func performPanelBoot() async {
        do {
            _ = try await coordinator.ensureStarted(providers: settingsStore.allProviders())
            guard !isCreatingSession else { return }
            try await refreshSessions(selectFirstIfNeeded: !isStandaloneMode)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

extension AIStudyViewModel {
    private struct LiveProposalTarget {
        let format: BookFormat
        let slug: String
        let importId: UUID
    }

    func observeStudyLoopChanges() {
        studyLoopObserver = notificationCenter.addObserver(
            forName: .abookStudyLoopDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSavedProposalKeys()
            }
        }
    }

    func canSaveLessonProposal(_ proposal: StudyLessonProposal) -> Bool {
        _ = libraryVersion
        return resolveLiveProposalTarget(for: proposal) != nil
    }

    func refreshSavedProposalKeys() {
        var found = Set<String>()
        var loadedByRevision: [String: StudyLoopSnapshot] = [:]
        for proposal in lessonProposals {
            guard let target = resolveLiveProposalTarget(for: proposal) else { continue }
            let cacheKey = "\(proposal.bookKey)|\(proposal.importId)"
            let snapshot: StudyLoopSnapshot?
            if let cached = loadedByRevision[cacheKey] {
                snapshot = cached
            } else if let loaded = try? studyLoopStore.load(
                format: target.format,
                slug: target.slug,
                expectedImportId: target.importId
            ) {
                loadedByRevision[cacheKey] = loaded
                snapshot = loaded
            } else {
                snapshot = nil
            }
            if snapshot?.lessons.contains(where: { $0.sourceProposalKey == proposal.id }) == true {
                found.insert(proposal.id)
            }
        }
        savedProposalKeys = found
    }

    func saveLessonProposal(_ proposal: StudyLessonProposal) {
        proposalSaveErrors[proposal.id] = nil
        guard let target = resolveLiveProposalTarget(for: proposal) else {
            proposalSaveErrors[proposal.id] = StudyLoopStoreError.revisionMismatch.localizedDescription
            return
        }
        do {
            _ = try studyLoopStore.saveProposal(
                proposal,
                format: target.format,
                slug: target.slug,
                expectedImportId: target.importId
            )
            savedProposalKeys.insert(proposal.id)
            notificationCenter.post(
                name: .abookStudyLoopDidChange,
                object: nil,
                userInfo: ["bookKey": proposal.bookKey, "importId": proposal.importId]
            )
        } catch {
            proposalSaveErrors[proposal.id] = error.localizedDescription
        }
    }

    private func resolveLiveProposalTarget(
        for proposal: StudyLessonProposal
    ) -> LiveProposalTarget? {
        guard let importUUID = UUID(uuidString: proposal.importId),
              let colon = proposal.bookKey.firstIndex(of: ":")
        else { return nil }
        let prefix = String(proposal.bookKey[..<colon])
        let slug = String(proposal.bookKey[proposal.bookKey.index(after: colon)...])
        guard !slug.isEmpty else { return nil }
        if prefix == BookFormat.epub.rawValue,
           let book = try? epubRepository.book(slug: slug),
           book.importId == importUUID
        { // swiftlint:disable:this opening_brace
            return LiveProposalTarget(format: .epub, slug: slug, importId: importUUID)
        }
        if prefix == BookFormat.pdf.rawValue,
           let book = try? pdfRepository.book(slug: slug),
           book.importId == importUUID
        { // swiftlint:disable:this opening_brace
            return LiveProposalTarget(format: .pdf, slug: slug, importId: importUUID)
        }
        return nil
    }
}
