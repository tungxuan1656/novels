import Foundation

/// App-owned lazy singleton coordinating the single embedded `PiEngine` across multiwindow scenes.
///
/// Guarantees:
/// - Never boots `WKWebView` during Library startup; boots lazily on first AI open or when deleting existing study
/// data.
@MainActor
final class PiEngineCoordinator: StudyEngineControlling, StudySessionCleanup {
    static let shared = PiEngineCoordinator()

    private let bundleDirectoryProvider: @MainActor () -> URL?
    private let sessionsDirectory: URL
    private let epubRepository: any EPUBBookRepository
    private let pdfRepository: any PDFBookRepository
    private let keyStore: any APIKeyStore
    let notificationCenter: NotificationCenter

    private var engine: PiEngine?
    private var activeTurnOwnerId: UUID?
    private var activeTurnBookKeys: Set<String> = []
    private var activeTurnSessionId: Int?
    private var activeAttemptId: UUID?
    private var cancelledAttemptIds: Set<UUID> = []
    private var mutatingBookKeys: Set<String> = []
    private var inFlightSessionCreations: [String: Int] = [:]
    private var inFlightZeroBookCreations = 0
    private var isUpdatingAttachment = false
    private var inFlightAttachmentBookKeys: [String: Int] = [:]
    private var isDeletingStudyData = false
    private var hasPendingPurgesToFlush = false
    private var pendingProvidersToSync: [AIProviderConfig]?
    private var eventHandlers: [UUID: (PiEngineStreamEvent) -> Void] = [:]
    private var terminationHandlers: [UUID: (PiOpenSnapshot?) -> Void] = [:]
    private var libraryObserver: NSObjectProtocol?

    init(
        bundleDirectoryProvider: (@MainActor () -> URL?)? = nil,
        sessionsDirectory: URL? = nil,
        epubRepository: any EPUBBookRepository = FileEPUBRepository(),
        pdfRepository: any PDFBookRepository = FilePDFRepository(),
        keyStore: any APIKeyStore = KeychainService(),
        notificationCenter: NotificationCenter = .default
    ) {
        self.bundleDirectoryProvider = bundleDirectoryProvider ?? { PiEngine.defaultBundleDirectory() }
        self.sessionsDirectory = sessionsDirectory ?? AppPaths.sessionsRoot()
        self.epubRepository = epubRepository
        self.pdfRepository = pdfRepository
        self.keyStore = keyStore
        self.notificationCenter = notificationCenter

        libraryObserver = notificationCenter.addObserver(
            forName: .abookLibraryDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let bookKey = notification.userInfo?["bookKey"] as? String
            let action = notification.userInfo?["action"] as? String
            guard action == "deleted" || action == "overwritten" else { return }
            MainActor.assumeIsolated {
                guard let self, let bookKey else { return }
                Task { await self.invalidateActiveTurn(forBookKey: bookKey) }
            }
        }
    }

    var isTurnActive: Bool {
        activeTurnOwnerId != nil
    }

    func registerEventHandler(ownerId: UUID, handler: @escaping (PiEngineStreamEvent) -> Void) {
        eventHandlers[ownerId] = handler
    }

    func unregisterEventHandler(ownerId: UUID) {
        eventHandlers.removeValue(forKey: ownerId)
    }

    func registerTerminationHandler(ownerId: UUID, handler: @escaping (PiOpenSnapshot?) -> Void) {
        terminationHandlers[ownerId] = handler
    }

    func unregisterTerminationHandler(ownerId: UUID) {
        terminationHandlers.removeValue(forKey: ownerId)
    }

    func reserveBookMutation(bookKey: String) -> Bool {
        guard inFlightSessionCreations[bookKey, default: 0] == 0,
              inFlightAttachmentBookKeys[bookKey, default: 0] == 0
        else { return false }
        return mutatingBookKeys.insert(bookKey).inserted
    }

    func releaseBookMutation(bookKey: String) {
        mutatingBookKeys.remove(bookKey)
    }

    func ensureStarted(providers: [AIProviderConfig]) async throws -> PiOpenSnapshot {
        let activeEngine = try resolveOrCreateEngine()
        let snapshot: PiOpenSnapshot
        if isTurnActive {
            pendingProvidersToSync = providers
            snapshot = try await activeEngine.startIfNeeded(
                providers: providers,
                syncProvidersIfAlreadyOpen: false
            )
        } else {
            snapshot = try await activeEngine.startIfNeeded(
                providers: providers,
                syncProvidersIfAlreadyOpen: true
            )
        }
        if !snapshot.pendingPurgeIds.isEmpty {
            hasPendingPurgesToFlush = true
        }
        if hasPendingPurgesToFlush {
            try? await flushPendingPurgesIfIdle()
        }
        return snapshot
    }

    func syncProvidersIfIdle(_ providers: [AIProviderConfig]) async {
        if isTurnActive {
            pendingProvidersToSync = providers
            return
        }
        pendingProvidersToSync = nil
        guard let engine, engine.isOpened else { return }
        try? await engine.syncProviders(providers)
    }

    func listSessions(bookKey: String? = nil) async throws -> [StudySessionSummary] {
        let activeEngine = try resolveOrCreateEngine()
        return try await activeEngine.listSessions(bookKey: bookKey)
    }

    func transcript(
        sessionId: Int,
        limit: Int? = nil,
        beforeEntryId: Int? = nil,
        learnRequestId: String? = nil
    ) async throws -> PiTranscriptSnapshot {
        let activeEngine = try resolveOrCreateEngine()
        return try await activeEngine.transcript(
            sessionId: sessionId, limit: limit, beforeEntryId: beforeEntryId, learnRequestId: learnRequestId
        )
    }

    func createSession(
        context: TurnBookContext?,
        bookTitle: String = "",
        title: String,
        presetId: StudyPromptPresetID,
        model: ActiveModelSelection,
        kind: StudySessionKind = .chat,
        followUp: LearnFollowUpReference? = nil
    ) async throws -> StudySessionSummary {
        guard !isDeletingStudyData, !isUpdatingAttachment else {
            throw StudyCoordinatorError.bookMutationInProgress
        }
        if let context {
            guard !mutatingBookKeys.contains(context.bookKey) else {
                throw StudyCoordinatorError.bookMutationInProgress
            }
            try verifyLiveBookRevision(for: context)
            inFlightSessionCreations[context.bookKey, default: 0] += 1
        } else {
            inFlightZeroBookCreations += 1
        }
        defer {
            if let context {
                let remaining = inFlightSessionCreations[context.bookKey, default: 1] - 1
                if remaining <= 0 {
                    inFlightSessionCreations.removeValue(forKey: context.bookKey)
                } else {
                    inFlightSessionCreations[context.bookKey] = remaining
                }
            } else {
                inFlightZeroBookCreations = max(0, inFlightZeroBookCreations - 1)
            }
        }
        let activeEngine = try resolveOrCreateEngine()
        let created = try await activeEngine.createSession(
            context: context,
            bookTitle: bookTitle,
            title: title,
            presetId: presetId,
            model: model,
            kind: kind,
            followUp: followUp
        )
        postSessionsDidChange(sessionId: created.id)
        return created
    }

    func updateAttachments(
        sessionId: Int,
        expectedAliases: [String],
        expectedNextAliasIndex: Int,
        fencedBookKeys: Set<String>,
        action: StudyAttachmentMutationAction
    ) async throws -> StudySessionSummary {
        guard !isDeletingStudyData, !isUpdatingAttachment else {
            throw StudyCoordinatorError.bookMutationInProgress
        }
        guard activeTurnOwnerId == nil else {
            throw StudyCoordinatorError.anotherTurnActive
        }
        let nonEmptyKeys = fencedBookKeys.filter { !$0.isEmpty }
        for key in nonEmptyKeys where mutatingBookKeys.contains(key) {
            throw StudyCoordinatorError.bookMutationInProgress
        }
        if case let .attach(context, _) = action {
            try verifyLiveBookRevision(for: context)
        } else if case let .upgradeRevision(_, newImportId, _, _) = action,
                  let targetKey = nonEmptyKeys.first
        { // swiftlint:disable:this opening_brace
            try verifyLiveBookRevision(bookKey: targetKey, expectedImportId: newImportId)
        }

        isUpdatingAttachment = true
        for key in nonEmptyKeys {
            inFlightAttachmentBookKeys[key, default: 0] += 1
        }
        defer {
            isUpdatingAttachment = false
            for key in nonEmptyKeys {
                let remaining = inFlightAttachmentBookKeys[key, default: 1] - 1
                if remaining <= 0 {
                    inFlightAttachmentBookKeys.removeValue(forKey: key)
                } else {
                    inFlightAttachmentBookKeys[key] = remaining
                }
            }
        }

        let activeEngine = try resolveOrCreateEngine()
        let updated = try await activeEngine.updateAttachments(
            sessionId: sessionId,
            expectedAliases: expectedAliases,
            expectedNextAliasIndex: expectedNextAliasIndex,
            action: action
        )
        postSessionsDidChange(sessionId: updated.id)
        return updated
    }

    func deleteSession(sessionId: Int) async throws {
        guard !isDeletingStudyData,
              !isUpdatingAttachment,
              inFlightSessionCreations.isEmpty,
              inFlightZeroBookCreations == 0
        else {
            throw StudyCoordinatorError.bookMutationInProgress
        }
        isDeletingStudyData = true
        defer { isDeletingStudyData = false }
        let activeEngine = try resolveOrCreateEngine()
        if let activeId = activeTurnSessionId {
            if activeId != sessionId {
                let sessions = try await activeEngine.listSessions()
                guard sessions.contains(where: { $0.id == activeId && $0.followUp?.sessionId == sessionId }) else {
                    throw StudyCoordinatorError.anotherTurnActive
                }
            }
            if let attemptId = activeAttemptId {
                cancelledAttemptIds.insert(attemptId)
            }
            await activeEngine.stopActiveTurn(sessionId: activeId)
        }
        do {
            let deletedIds = try await activeEngine.deleteSession(sessionId: sessionId)
            for id in deletedIds {
                postSessionsDidChange(sessionId: id)
            }
        } catch {
            hasPendingPurgesToFlush = true
            throw error
        }
    }

    private func resolveOrCreateEngine() throws -> PiEngine {
        if let engine {
            return engine
        }
        guard let bundleDir = bundleDirectoryProvider() else {
            throw StudyCoordinatorError.missingEngineBundle
        }
        let created = PiEngine(
            bundleDirectory: bundleDir,
            sessionsDirectory: sessionsDirectory,
            epubRepository: epubRepository,
            pdfRepository: pdfRepository,
            keyStore: keyStore
        )
        created.onEvent = { [weak self] event in
            guard let self, let ownerId = self.activeTurnOwnerId else { return }
            self.eventHandlers[ownerId]?(event)
        }
        created.onContentProcessTerminated = { [weak self] snapshot in
            guard let self else { return }
            self.activeTurnOwnerId = nil
            self.activeTurnBookKeys = []
            self.activeTurnSessionId = nil
            self.activeAttemptId = nil
            for handler in self.terminationHandlers.values {
                handler(snapshot)
            }
            if let snapshot, !snapshot.pendingPurgeIds.isEmpty {
                self.hasPendingPurgesToFlush = true
                Task { @MainActor [weak self] in
                    try? await self?.flushPendingPurgesIfIdle()
                }
            }
        }
        engine = created
        return created
    }
}

extension PiEngineCoordinator {
    func flushPendingPurgesIfIdle() async throws {
        guard !isDeletingStudyData,
              !isUpdatingAttachment,
              !isTurnActive,
              inFlightSessionCreations.isEmpty,
              inFlightZeroBookCreations == 0
        else {
            return
        }
        isDeletingStudyData = true
        defer { isDeletingStudyData = false }
        let activeEngine = try resolveOrCreateEngine()
        let flushedIds = try await activeEngine.flushPendingPurges()
        hasPendingPurgesToFlush = false
        flushedIds.forEach { postSessionsDidChange(sessionId: $0) }
    }

    func stopTurn(ownerId: UUID, sessionId: Int?) async {
        guard activeTurnOwnerId == ownerId else { return }
        if let attemptId = activeAttemptId {
            cancelledAttemptIds.insert(attemptId)
        }
        if let targetSessionId = sessionId ?? activeTurnSessionId {
            await engine?.stopActiveTurn(sessionId: targetSessionId)
        }
    }

    func invalidateActiveTurn(forBookKey bookKey: String) async {
        guard activeTurnBookKeys.contains(bookKey) else { return }
        if let attemptId = activeAttemptId {
            cancelledAttemptIds.insert(attemptId)
        }
        await engine?.invalidateActiveTurnForBookChange(bookKey: bookKey)
    }

    // swiftlint:disable:next function_parameter_count
    func sendTurn(
        ownerId: UUID,
        sessionId: Int,
        contexts: [TurnBookContext],
        userSources: [StudySourceReference] = [],
        text: String?,
        continueInterrupted: Bool,
        presetId: StudyPromptPresetID,
        presetPrompt: String,
        model: ActiveModelSelection,
        provider: AIProviderConfig,
        providers: [AIProviderConfig],
        thinkingLevel: AIThinkingLevel = .off,
        mode: StudyTurnMode? = nil
    ) async throws -> PiTurnResult {
        guard !isDeletingStudyData, !isUpdatingAttachment else {
            throw StudyCoordinatorError.bookMutationInProgress
        }
        let bookKeys = Set(contexts.map(\.bookKey))
        guard mutatingBookKeys.isDisjoint(with: bookKeys) else {
            throw StudyCoordinatorError.bookMutationInProgress
        }
        for context in contexts {
            try verifyLiveBookRevision(for: context)
        }
        guard activeTurnOwnerId == nil else {
            throw StudyCoordinatorError.anotherTurnActive
        }

        let activeEngine = try resolveOrCreateEngine()
        let expectedAPIKey: String? = if !provider.requiresAPIKey, provider.authHeaderStyle == .none {
            nil
        } else {
            try keyStore.readKey(forProvider: provider.id)
        }
        let attemptId = UUID()
        activeTurnOwnerId = ownerId
        activeTurnBookKeys = bookKeys
        activeTurnSessionId = sessionId
        activeAttemptId = attemptId
        defer { finishTurnAttempt(attemptId: attemptId, ownerId: ownerId) }

        try await activeEngine.syncProviders(resolveProvidersForTurn(provider: provider, providers: providers))

        if cancelledAttemptIds.contains(attemptId) {
            return PiTurnResult(status: "done", text: "", error: nil, reason: "pre_admission_aborted")
        }
        try validatePostSyncAdmission(provider: provider, bookKeys: bookKeys, ownerId: ownerId)

        let result = try await activeEngine.sendTurn(
            sessionId: sessionId,
            contexts: contexts,
            userSources: userSources,
            text: text,
            continueInterrupted: continueInterrupted,
            presetId: presetId,
            presetPrompt: presetPrompt,
            model: model,
            provider: provider,
            thinkingLevel: thinkingLevel,
            expectedAPIKey: .some(expectedAPIKey),
            mode: mode,
            shouldAbortBeforeAdmission: { [weak self] in
                guard let self else { return true }
                return self.cancelledAttemptIds.contains(attemptId)
                    || !self.mutatingBookKeys.isDisjoint(with: bookKeys)
                    || self.activeTurnOwnerId != ownerId
            }
        )
        postSessionsDidChange(sessionId: sessionId)
        return result
    }
}

private extension PiEngineCoordinator {
    func validatePostSyncAdmission(
        provider: AIProviderConfig,
        bookKeys: Set<String>,
        ownerId: UUID
    ) throws {
        if let pending = pendingProvidersToSync {
            let currentLive = pending.first(where: { $0.id == provider.id })
            if currentLive == nil
                || currentLive?.baseUrl != provider.baseUrl
                || currentLive?.useExactRequestURL != provider.useExactRequestURL
            { // swiftlint:disable:this opening_brace
                throw PiEngineError.credentialChanged
            }
        }
        guard mutatingBookKeys.isDisjoint(with: bookKeys), activeTurnOwnerId == ownerId else {
            throw StudyCoordinatorError.bookMutationInProgress
        }
    }

    func resolveProvidersForTurn(
        provider: AIProviderConfig,
        providers: [AIProviderConfig]
    ) -> [AIProviderConfig] {
        var providersForTurn = pendingProvidersToSync ?? providers
        var keepPendingForAfterTurn = false
        if let existingIdx = providersForTurn.firstIndex(where: { $0.id == provider.id }) {
            if providersForTurn[existingIdx] != provider {
                keepPendingForAfterTurn = pendingProvidersToSync != nil
            }
            providersForTurn[existingIdx] = provider
        } else {
            providersForTurn.append(provider)
        }
        if !keepPendingForAfterTurn {
            pendingProvidersToSync = nil
        }
        return providersForTurn
    }

    func finishTurnAttempt(attemptId: UUID, ownerId: UUID) {
        cancelledAttemptIds.remove(attemptId)
        guard activeAttemptId == attemptId, activeTurnOwnerId == ownerId else { return }
        activeTurnOwnerId = nil
        activeTurnBookKeys = []
        activeTurnSessionId = nil
        activeAttemptId = nil
        if let deferred = pendingProvidersToSync {
            pendingProvidersToSync = nil
            Task { @MainActor [weak self] in await self?.syncProvidersIfIdle(deferred) }
        }
        if hasPendingPurgesToFlush {
            Task { @MainActor [weak self] in try? await self?.flushPendingPurgesIfIdle() }
        }
    }

    func verifyLiveBookRevision(for context: TurnBookContext) throws {
        try verifyLiveBookRevision(bookKey: context.bookKey, expectedImportId: context.importId)
    }

    func verifyLiveBookRevision(bookKey: String, expectedImportId: String) throws {
        let parts = bookKey.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let format = BookFormat(rawValue: parts[0]) else { throw BookToolError.bookNotFound }
        let liveId = format == .epub ? try epubRepository.book(slug: parts[1])?.importId
            : try pdfRepository.book(slug: parts[1])?.importId
        guard let liveId else { throw BookToolError.bookNotFound }
        guard liveId.uuidString == expectedImportId else { throw BookToolError.revisionMismatch }
    }
}
