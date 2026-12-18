import Foundation

nonisolated enum StudyCoordinatorError: LocalizedError, Equatable {
    case missingEngineBundle
    case bookMutationInProgress
    case anotherTurnActive

    var errorDescription: String? {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .missingEngineBundle:
                return String(
                    localized: "ai.error.missingEngine",
                    defaultValue: "Không tìm thấy gói AI pi-mobile trong ứng dụng."
                )
            case .bookMutationInProgress:
                return String(
                    localized: "ai.error.bookBusy",
                    defaultValue: "Sách đang được cập nhật hoặc xóa, vui lòng đợi hoàn tất."
                )
            case .anotherTurnActive:
                return String(
                    localized: "ai.error.anotherTurnActive",
                    defaultValue: "Đang có một phiên AI khác chạy. Vui lòng đợi hoặc dừng phiên đó trước."
                )
        }
        // swiftlint:enable switch_case_alignment
    }
}

/// Clean boundary for `LibraryViewModel` book-delete session cleanup and per-book mutation reservations.
@MainActor
protocol StudySessionCleanup: AnyObject {
    func reserveBookMutation(bookKey: String) -> Bool
    func releaseBookMutation(bookKey: String)
    func deleteAllStudyData(forBookKey bookKey: String) async throws
    func invalidateActiveTurn(forBookKey bookKey: String) async
}

/// Clean boundary for `AIStudyViewModel` to drive the shared embedded `PiEngine` with owner-scoped turns & events.
@MainActor
protocol StudyEngineControlling: AnyObject {
    var isTurnActive: Bool { get }
    func registerEventHandler(ownerId: UUID, handler: @escaping (PiEngineStreamEvent) -> Void)
    func unregisterEventHandler(ownerId: UUID)
    func registerTerminationHandler(ownerId: UUID, handler: @escaping (PiOpenSnapshot?) -> Void)
    func unregisterTerminationHandler(ownerId: UUID)
    func ensureStarted(providers: [AIProviderConfig]) async throws -> PiOpenSnapshot
    func syncProvidersIfIdle(_ providers: [AIProviderConfig]) async
    func listSessions(bookKey: String) async throws -> [StudySessionSummary]
    func transcript(sessionId: Int) async throws -> PiTranscriptSnapshot
    func createSession(
        context: TurnBookContext,
        title: String,
        presetId: StudyPromptPresetID,
        model: ActiveModelSelection
    ) async throws -> StudySessionSummary
    func deleteSession(sessionId: Int) async throws
    // swiftlint:disable:next function_parameter_count
    func sendTurn(
        ownerId: UUID,
        sessionId: Int,
        context: TurnBookContext,
        text: String?,
        continueInterrupted: Bool,
        presetId: StudyPromptPresetID,
        presetPrompt: String,
        model: ActiveModelSelection,
        provider: AIProviderConfig,
        providers: [AIProviderConfig],
        thinkingLevel: AIThinkingLevel
    ) async throws -> PiTurnResult
    func stopTurn(ownerId: UUID, sessionId: Int?) async
}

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
    private var isDeletingStudyData = false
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
        guard inFlightSessionCreations[bookKey, default: 0] == 0 else { return false }
        return mutatingBookKeys.insert(bookKey).inserted
    }

    func releaseBookMutation(bookKey: String) {
        mutatingBookKeys.remove(bookKey)
    }

    func ensureStarted(providers: [AIProviderConfig]) async throws -> PiOpenSnapshot {
        let activeEngine = try resolveOrCreateEngine()
        if isTurnActive {
            pendingProvidersToSync = providers
            return try await activeEngine.startIfNeeded(
                providers: providers,
                syncProvidersIfAlreadyOpen: false
            )
        }
        return try await activeEngine.startIfNeeded(
            providers: providers,
            syncProvidersIfAlreadyOpen: true
        )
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

    func listSessions(bookKey: String) async throws -> [StudySessionSummary] {
        let activeEngine = try resolveOrCreateEngine()
        return try await activeEngine.listSessions(bookKey: bookKey)
    }

    func transcript(sessionId: Int) async throws -> PiTranscriptSnapshot {
        let activeEngine = try resolveOrCreateEngine()
        return try await activeEngine.transcript(sessionId: sessionId)
    }

    func createSession(
        context: TurnBookContext,
        title: String,
        presetId: StudyPromptPresetID,
        model: ActiveModelSelection
    ) async throws -> StudySessionSummary {
        guard !isDeletingStudyData, !mutatingBookKeys.contains(context.bookKey) else {
            throw StudyCoordinatorError.bookMutationInProgress
        }
        try verifyLiveBookRevision(for: context)
        inFlightSessionCreations[context.bookKey, default: 0] += 1
        defer {
            let remaining = inFlightSessionCreations[context.bookKey, default: 1] - 1
            if remaining <= 0 {
                inFlightSessionCreations.removeValue(forKey: context.bookKey)
            } else {
                inFlightSessionCreations[context.bookKey] = remaining
            }
        }
        let activeEngine = try resolveOrCreateEngine()
        return try await activeEngine.createSession(
            context: context,
            title: title,
            presetId: presetId,
            model: model
        )
    }

    func deleteSession(sessionId: Int) async throws {
        guard !isDeletingStudyData, inFlightSessionCreations.isEmpty else {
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
        try await activeEngine.deleteSession(sessionId: sessionId)
    }

    // swiftlint:disable:next function_parameter_count
    func sendTurn(
        ownerId: UUID,
        sessionId: Int,
        context: TurnBookContext,
        text: String?,
        continueInterrupted: Bool,
        presetId: StudyPromptPresetID,
        presetPrompt: String,
        model: ActiveModelSelection,
        provider: AIProviderConfig,
        providers: [AIProviderConfig],
        thinkingLevel: AIThinkingLevel = .off
    ) async throws -> PiTurnResult {
        guard !isDeletingStudyData, !mutatingBookKeys.contains(context.bookKey) else {
            throw StudyCoordinatorError.bookMutationInProgress
        }
        guard activeTurnOwnerId == nil else {
            throw StudyCoordinatorError.anotherTurnActive
        }

        let activeEngine = try resolveOrCreateEngine()
        // Capture the consented provider URL and its Keychain credential atomically BEFORE any await
        // so concurrent Settings origin/key edits in another window can never cross-pair them.
        let capturedCredentials = try activeEngine.resolveTransportCredentials(provider: provider)

        let attemptId = UUID()
        activeTurnOwnerId = ownerId
        activeTurnBookKey = context.bookKey
        activeTurnSessionId = sessionId
        activeAttemptId = attemptId
        defer { finishTurnAttempt(attemptId: attemptId, ownerId: ownerId) }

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
        try await activeEngine.syncProviders(providersForTurn)

        if cancelledAttemptIds.contains(attemptId) {
            return PiTurnResult(status: "done", text: "", error: nil, reason: "pre_admission_aborted")
        }
        guard !mutatingBookKeys.contains(context.bookKey), activeTurnOwnerId == ownerId else {
            throw StudyCoordinatorError.bookMutationInProgress
        }

        return try await activeEngine.sendTurn(
            sessionId: sessionId,
            context: context,
            text: text,
            continueInterrupted: continueInterrupted,
            presetId: presetId,
            presetPrompt: presetPrompt,
            model: model,
            provider: provider,
            thinkingLevel: thinkingLevel,
            resolvedCredentials: capturedCredentials,
            shouldAbortBeforeAdmission: { [weak self] in
                guard let self else { return true }
                return self.cancelledAttemptIds.contains(attemptId)
                    || self.mutatingBookKeys.contains(context.bookKey)
                    || self.activeTurnOwnerId != ownerId
            }
        )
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

    func deleteAllStudyData(forBookKey bookKey: String) async throws {
        guard !isDeletingStudyData, inFlightSessionCreations.isEmpty else {
            throw StudyCoordinatorError.bookMutationInProgress
        }
        // Durable SQLite purge closes the shared harness, so refuse deletion while an unrelated book's turn is active.
        if isTurnActive, activeTurnBookKey != bookKey {
            throw StudyCoordinatorError.anotherTurnActive
        }
        isDeletingStudyData = true
        defer { isDeletingStudyData = false }

        await invalidateActiveTurn(forBookKey: bookKey)

        // Skip booting WKWebView only when sessions directory is absent or provably empty.
        if engine == nil, try !hasPersistedStudyArtifacts() {
            return
        }

        let activeEngine = try resolveOrCreateEngine()
        let providers = SettingsStore.shared.allProviders()
        _ = try await activeEngine.startIfNeeded(
            providers: providers,
            syncProvidersIfAlreadyOpen: !isTurnActive
        )
        _ = try await activeEngine.deleteSessionsForBook(bookKey: bookKey)
    }

    private func hasPersistedStudyArtifacts() throws -> Bool {
        do {
            let entries = try FileManager.default.contentsOfDirectory(atPath: sessionsDirectory.path)
            return !entries.isEmpty
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return false
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return false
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
            self.activeTurnBookKey = nil
            self.activeTurnSessionId = nil
            self.activeAttemptId = nil
            for handler in self.terminationHandlers.values {
                handler(snapshot)
            }
        }
        engine = created
        return created
    }
}

private extension PiEngineCoordinator {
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
    }

    func verifyLiveBookRevision(for context: TurnBookContext) throws {
        // swiftlint:disable switch_case_alignment
        switch context.format {
            case .epub:
                guard let live = try epubRepository.book(slug: context.slug) else {
                    throw BookToolError.bookNotFound
                }
                guard live.importId.uuidString == context.importId else {
                    throw BookToolError.revisionMismatch
                }
            case .pdf:
                guard let live = try pdfRepository.book(slug: context.slug) else {
                    throw BookToolError.bookNotFound
                }
                guard live.importId.uuidString == context.importId else {
                    throw BookToolError.revisionMismatch
                }
        }
        // swiftlint:enable switch_case_alignment
    }
}
