import Foundation
import Observation

enum PendingAISendAction: Equatable {
    case draft
    case continueInterrupted
}

@MainActor
@Observable
final class AIStudyViewModel {
    let ownerId = UUID()
    let format: BookFormat
    let slug: String
    let bookTitle: String
    var currentImportId: String

    let committedSpoilerUnitProvider: () -> Int
    let coordinator: any StudyEngineControlling
    let settingsStore: SettingsStore
    let keyStore: any APIKeyStore
    let bookToolService: BookToolService
    let notificationCenter: NotificationCenter
    @ObservationIgnored var libraryObserver: NSObjectProtocol?
    @ObservationIgnored var activeSendGeneration = 0
    @ObservationIgnored var cancelledSendGeneration = 0
    @ObservationIgnored var transcriptLoadGeneration = 0
    @ObservationIgnored var sessionListGeneration = 0

    var sessions: [StudySessionSummary] = []
    var selectedSessionId: Int?
    var loadedTranscriptSessionId: Int?
    var transcriptItems: [StudyTranscriptItem] = []
    var quizzes: [StudyQuizPresentation] = []
    var isSessionInterrupted = false

    var spoilerGuardEnabled = true
    var selectedPreset: StudyPromptPresetID = .qaTutor
    var draftText = ""
    var attachedPassage: PassageSelection?
    var pendingSpoilerPassage: PassageSelection?
    var quizSelections: [String: Int] = [:]

    var isBooting = false
    var isLoadingTranscript = false
    var isCreatingSession = false
    var isStreaming = false
    var streamingText = ""
    var streamingThinking = ""
    var errorMessage: String?
    var showSettingsSheet = false
    var showOutboundConsentAlert = false
    var outboundConsentProvider: AIProviderConfig?
    var pendingConsentAction: PendingAISendAction?
    var showDeleteSessionConfirm = false
    var isBookDeleted = false
    var isBookRevisionStale = false
    var configurationVersion = 0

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
        notificationCenter: NotificationCenter = .default
    ) {
        self.format = format
        self.slug = slug
        currentImportId = importId
        self.bookTitle = bookTitle
        self.committedSpoilerUnitProvider = committedSpoilerUnitProvider
        self.coordinator = coordinator ?? PiEngineCoordinator.shared
        self.settingsStore = settingsStore ?? .shared
        self.keyStore = keyStore ?? KeychainService()
        self.bookToolService = bookToolService ?? BookToolService()
        self.notificationCenter = notificationCenter

        bindCoordinatorHandlers()
        observeLibraryChanges()
    }

    var bookKey: String {
        format.bookKey(slug: slug)
    }

    var selectedSession: StudySessionSummary? {
        sessions.first { $0.id == selectedSessionId }
    }

    var isSelectedSessionReadOnly: Bool {
        if isBookDeleted || isBookRevisionStale {
            return true
        }
        guard let session = selectedSession else { return false }
        return session.importId != currentImportId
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

    var canSendDraft: Bool {
        guard !isStreaming,
              !isBooting,
              !isCreatingSession,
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
    }

    func ensureBound() {
        bindCoordinatorHandlers()
        if libraryObserver == nil {
            observeLibraryChanges()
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
    }

    func onPanelOpened() async {
        guard !isBooting, !isCreatingSession else { return }
        isBooting = true
        errorMessage = nil
        defer { isBooting = false }

        do {
            _ = try await coordinator.ensureStarted(providers: settingsStore.allProviders())
            guard !isCreatingSession else { return }
            try await refreshSessions(selectFirstIfNeeded: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshSessions(selectFirstIfNeeded: Bool) async throws {
        guard !isCreatingSession else { return }
        sessionListGeneration += 1
        let listGen = sessionListGeneration
        let hadSelectedSession = selectedSessionId != nil
        let loaded = try await coordinator.listSessions(bookKey: bookKey)
        guard sessionListGeneration == listGen, !isCreatingSession else { return }
        sessions = loaded.sorted { ($0.lastActiveAt ?? $0.createdAt) > ($1.lastActiveAt ?? $1.createdAt) }
        if let currentId = selectedSessionId, sessions.contains(where: { $0.id == currentId }) {
            await loadTranscript(sessionId: currentId)
        } else if selectFirstIfNeeded, let first = sessions.first {
            selectedSessionId = first.id
            loadedTranscriptSessionId = nil
            spoilerGuardEnabled = true
            await loadTranscript(sessionId: first.id)
        } else {
            selectedSessionId = nil
            loadedTranscriptSessionId = nil
            transcriptItems = []
            quizzes = []
            isSessionInterrupted = false
            if hadSelectedSession {
                spoilerGuardEnabled = true
            }
        }
    }

    func selectSession(_ sessionId: Int) async {
        guard !isStreaming, !isCreatingSession else { return }
        selectedSessionId = sessionId
        loadedTranscriptSessionId = nil
        // Fail closed until the selected session's saved Spoiler Guard finishes loading.
        spoilerGuardEnabled = true
        errorMessage = nil
        await loadTranscript(sessionId: sessionId)
    }

    func loadTranscript(sessionId: Int) async {
        transcriptLoadGeneration += 1
        let gen = transcriptLoadGeneration
        isLoadingTranscript = true
        defer {
            if transcriptLoadGeneration == gen {
                isLoadingTranscript = false
            }
        }
        do {
            let snap = try await coordinator.transcript(sessionId: sessionId)
            guard transcriptLoadGeneration == gen, selectedSessionId == sessionId else { return }
            transcriptItems = snap.items
            quizzes = snap.quizzes
            isSessionInterrupted = snap.interrupted || (snap.session?.interruptedTurn != nil)
            if !isStreaming, let session = snap.session {
                spoilerGuardEnabled = session.spoilerGuardEnabled
                if let preset = StudyPromptPresetID(rawValue: session.presetId) {
                    selectedPreset = preset
                }
            }
            loadedTranscriptSessionId = sessionId
        } catch {
            guard transcriptLoadGeneration == gen else { return }
            loadedTranscriptSessionId = nil
            spoilerGuardEnabled = true
            errorMessage = error.localizedDescription
        }
    }

    func createNewSession() async {
        guard !isStreaming,
              !isBooting,
              !isLoadingTranscript,
              !isCreatingSession,
              !isBookDeleted,
              !isBookRevisionStale
        else {
            return
        }
        guard let model = activeModelSelection ?? fallbackModelForSessionCreation() else {
            showSettingsSheet = true
            return
        }
        isCreatingSession = true
        defer { isCreatingSession = false }
        errorMessage = nil
        do {
            _ = try await coordinator.ensureStarted(providers: settingsStore.allProviders())
            guard !isBookDeleted, !isBookRevisionStale else {
                errorMessage = BookToolError.revisionMismatch.localizedDescription
                return
            }
            // Per spec, every new study session starts with Spoiler Guard ON by default.
            spoilerGuardEnabled = true
            let created = try await coordinator.createSession(
                context: makeTurnContext(),
                title: String(localized: "ai.session.defaultTitle", defaultValue: "Phiên học \(sessions.count + 1)"),
                presetId: selectedPreset,
                model: model
            )
            // Invalidate any older refresh/transcript load and publish the new session atomically.
            sessionListGeneration += 1
            transcriptLoadGeneration += 1
            isLoadingTranscript = false
            sessions.insert(created, at: 0)
            selectedSessionId = created.id
            loadedTranscriptSessionId = created.id
            spoilerGuardEnabled = created.spoilerGuardEnabled
            if let preset = StudyPromptPresetID(rawValue: created.presetId) {
                selectedPreset = preset
            }
            transcriptItems = []
            quizzes = []
            isSessionInterrupted = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteSelectedSession() async {
        guard let sessionId = selectedSessionId, !isStreaming, !isCreatingSession else { return }
        errorMessage = nil
        do {
            try await coordinator.deleteSession(sessionId: sessionId)
            sessionListGeneration += 1
            sessions.removeAll { $0.id == sessionId }
            selectedSessionId = sessions.first?.id
            loadedTranscriptSessionId = nil
            // Fail closed & restore default Spoiler Guard ON when switching or returning to empty composer.
            spoilerGuardEnabled = true
            if let nextId = selectedSessionId {
                await loadTranscript(sessionId: nextId)
            } else {
                transcriptItems = []
                quizzes = []
                isSessionInterrupted = false
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
