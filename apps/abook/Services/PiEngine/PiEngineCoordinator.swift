import Foundation

/// App-owned lazy singleton coordinating the single embedded `PiEngine` across multiwindow scenes.
///
/// Guarantees:
/// - Never boots `WKWebView` during Library startup; boots lazily on first AI open or when deleting existing study
/// data.
/// - Serializes per-book mutations (book delete, overwrite commit) against AI turn admission.
/// - Routes stream events and Stop strictly to the owning `AIStudyViewModel` (`ownerId`).
/// - Defers `providers.sync` while a turn is active so Settings edits in another window never perturb an active stream.
@MainActor
final class PiEngineCoordinator: StudyEngineControlling, StudySessionCleanup {
    static let shared = PiEngineCoordinator()

    private let bundleDirectoryProvider: @MainActor () -> URL?
    private let sessionsDirectory: URL
    private let epubRepository: any EPUBBookRepository
    private let pdfRepository: any PDFBookRepository
    private let keyStore: any APIKeyStore
    private let notificationCenter: NotificationCenter

    private var engine: PiEngine?
    private var activeTurnOwnerId: UUID?
    private var activeTurnBookKey: String?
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
        beforeEntryId: Int? = nil
    ) async throws -> PiTranscriptSnapshot {
        let activeEngine = try resolveOrCreateEngine()
        return try await activeEngine.transcript(sessionId: sessionId, limit: limit, beforeEntryId: beforeEntryId)
    }

    func createSession(
        context: TurnBookContext?,
        bookTitle: String = "",
        title: String,
        presetId: StudyPromptPresetID,
        model: ActiveModelSelection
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
            model: model
        )
        postSessionsDidChange(sessionId: created.id)
        return created
    }

    // swiftlint:disable:next function_parameter_count
    func updateAttachment(
        sessionId: Int,
        expectedAlias: String?,
        expectedNextAliasIndex: Int,
        oldBookKey: String?,
        newContext: TurnBookContext?,
        newBookTitle: String
    ) async throws -> StudySessionSummary {
        guard !isDeletingStudyData, !isUpdatingAttachment else {
            throw StudyCoordinatorError.bookMutationInProgress
        }
        guard activeTurnOwnerId == nil else {
            throw StudyCoordinatorError.anotherTurnActive
        }
        let fencedKeys = Set([oldBookKey, newContext?.bookKey].compactMap { $0 }.filter { !$0.isEmpty })
        for key in fencedKeys where mutatingBookKeys.contains(key) {
            throw StudyCoordinatorError.bookMutationInProgress
        }
        if let newContext {
            try verifyLiveBookRevision(for: newContext)
        }

        isUpdatingAttachment = true
        for key in fencedKeys {
            inFlightAttachmentBookKeys[key, default: 0] += 1
        }
        defer {
            isUpdatingAttachment = false
            for key in fencedKeys {
                let remaining = inFlightAttachmentBookKeys[key, default: 1] - 1
                if remaining <= 0 {
                    inFlightAttachmentBookKeys.removeValue(forKey: key)
                } else {
                    inFlightAttachmentBookKeys[key] = remaining
                }
            }
        }

        let activeEngine = try resolveOrCreateEngine()
        let updated = try await activeEngine.updateAttachment(
            sessionId: sessionId,
            expectedAlias: expectedAlias,
            expectedNextAliasIndex: expectedNextAliasIndex,
            context: newContext,
            bookTitle: newBookTitle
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
        if isTurnActive, activeTurnSessionId != sessionId {
            throw StudyCoordinatorError.anotherTurnActive
        }
        isDeletingStudyData = true
        defer { isDeletingStudyData = false }
        if activeTurnSessionId == sessionId {
            if let attemptId = activeAttemptId {
                cancelledAttemptIds.insert(attemptId)
            }
            await engine?.stopActiveTurn(sessionId: sessionId)
        }
        let activeEngine = try resolveOrCreateEngine()
        do {
            try await activeEngine.deleteSession(sessionId: sessionId)
        } catch {
            hasPendingPurgesToFlush = true
            throw error
        }
        postSessionsDidChange(sessionId: sessionId)
    }

    private func postSessionsDidChange(sessionId: Int) {
        notificationCenter.post(
            name: .abookStudySessionsDidChange,
            object: self,
            userInfo: ["sessionId": sessionId]
        )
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
            self.activeTurnBookKey = nil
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
        guard activeTurnBookKey == bookKey else { return }
        if let attemptId = activeAttemptId {
            cancelledAttemptIds.insert(attemptId)
        }
        await engine?.invalidateActiveTurnForBookChange(bookKey: bookKey)
    }

    // swiftlint:disable:next function_parameter_count
    func sendTurn(
        ownerId: UUID,
        sessionId: Int,
        context: TurnBookContext?,
        text: String?,
        continueInterrupted: Bool,
        presetId: StudyPromptPresetID,
        presetPrompt: String,
        model: ActiveModelSelection,
        provider: AIProviderConfig,
        providers: [AIProviderConfig],
        thinkingLevel: AIThinkingLevel = .off
    ) async throws -> PiTurnResult {
        guard !isDeletingStudyData, !isUpdatingAttachment else {
            throw StudyCoordinatorError.bookMutationInProgress
        }
        if let context {
            guard !mutatingBookKeys.contains(context.bookKey) else {
                throw StudyCoordinatorError.bookMutationInProgress
            }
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
        activeTurnBookKey = context?.bookKey
        activeTurnSessionId = sessionId
        activeAttemptId = attemptId
        defer { finishTurnAttempt(attemptId: attemptId, ownerId: ownerId) }

        try await activeEngine.syncProviders(resolveProvidersForTurn(provider: provider, providers: providers))

        if cancelledAttemptIds.contains(attemptId) {
            return PiTurnResult(status: "done", text: "", error: nil, reason: "pre_admission_aborted")
        }
        try validatePostSyncAdmission(provider: provider, context: context, ownerId: ownerId)

        let result = try await activeEngine.sendTurn(
            sessionId: sessionId,
            context: context,
            text: text,
            continueInterrupted: continueInterrupted,
            presetId: presetId,
            presetPrompt: presetPrompt,
            model: model,
            provider: provider,
            thinkingLevel: thinkingLevel,
            expectedAPIKey: .some(expectedAPIKey),
            shouldAbortBeforeAdmission: { [weak self] in
                guard let self else { return true }
                let bookMutating = context.map { self.mutatingBookKeys.contains($0.bookKey) } ?? false
                return self.cancelledAttemptIds.contains(attemptId)
                    || bookMutating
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
        context: TurnBookContext?,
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
        if let context, mutatingBookKeys.contains(context.bookKey) {
            throw StudyCoordinatorError.bookMutationInProgress
        }
        guard activeTurnOwnerId == ownerId else {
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
        activeTurnBookKey = nil
        activeTurnSessionId = nil
        activeAttemptId = nil
        if let deferred = pendingProvidersToSync {
            pendingProvidersToSync = nil
            Task { @MainActor [weak self] in
                await self?.syncProvidersIfIdle(deferred)
            }
        }
        if hasPendingPurgesToFlush {
            Task { @MainActor [weak self] in
                try? await self?.flushPendingPurgesIfIdle()
            }
        }
    }

    func verifyLiveBookRevision(for context: TurnBookContext) throws {
        // swiftlint:disable switch_case_alignment
        let liveImportId: UUID? = switch context.format {
            case .epub: try epubRepository.book(slug: context.slug)?.importId
            case .pdf: try pdfRepository.book(slug: context.slug)?.importId
        }
        // swiftlint:enable switch_case_alignment
        guard let liveImportId else { throw BookToolError.bookNotFound }
        guard liveImportId.uuidString == context.importId else { throw BookToolError.revisionMismatch }
    }
}
