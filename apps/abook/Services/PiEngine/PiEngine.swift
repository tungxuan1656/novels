// swiftlint:disable switch_case_alignment
import Foundation
import os
import WebKit

nonisolated enum PiEngineError: LocalizedError, Equatable {
    case missingEngineBundle(String)
    case contentProcessTerminated
    case bootTimedOut
    case notStarted
    case missingAPIKey(String)
    case credentialChanged
    case invalidProviderURL(String)
    case commandFailed(String, String)
    case turnAlreadyActive

    var errorDescription: String? {
        switch self {
            case let .missingEngineBundle(path): "Missing prebuilt pi-mobile bundle at \(path)"
            case .contentProcessTerminated: "AI engine WebContent process terminated"
            case .bootTimedOut: "AI engine failed to report ready before timeout"
            case .notStarted: "AI engine is not started"
            case let .missingAPIKey(provider): "Missing API key in Keychain for provider '\(provider)'"
            case .credentialChanged:
                String(
                    localized: "ai.error.credentialChanged",
                    defaultValue: "Cấu hình hoặc API key của nhà cung cấp vừa thay đổi. Vui lòng gửi lại."
                )
            case let .invalidProviderURL(url): "Invalid provider URL: \(url)"
            case let .commandFailed(method, msg): "Engine command '\(method)' failed: \(msg)"
            case .turnAlreadyActive: "Another AI turn is already running"
        }
    }
}

nonisolated struct PiOpenSnapshot: Equatable, Sendable {
    let sessions: [StudySessionSummary]
    let interruptedIds: [Int]
    let pendingPurgeIds: [Int]

    init(sessions: [StudySessionSummary], interruptedIds: [Int], pendingPurgeIds: [Int] = []) {
        self.sessions = sessions
        self.interruptedIds = interruptedIds
        self.pendingPurgeIds = pendingPurgeIds
    }
}

nonisolated struct PiTranscriptSnapshot: Equatable, Sendable {
    let session: StudySessionSummary?
    let items: [StudyTranscriptItem]
    let quizzes: [StudyQuizPresentation]
    let lessonProposals: [StudyLessonProposal]
    let admittedLearnRequest: Bool
    let interrupted: Bool
    let hasMoreOlder: Bool
    let oldestEntryId: Int?

    init(
        session: StudySessionSummary?,
        items: [StudyTranscriptItem],
        quizzes: [StudyQuizPresentation],
        lessonProposals: [StudyLessonProposal] = [],
        interrupted: Bool,
        admittedLearnRequest: Bool = false,
        hasMoreOlder: Bool = false,
        oldestEntryId: Int? = nil
    ) {
        self.session = session
        self.items = items
        self.quizzes = quizzes
        self.lessonProposals = lessonProposals
        self.interrupted = interrupted
        self.admittedLearnRequest = admittedLearnRequest
        self.hasMoreOlder = hasMoreOlder
        self.oldestEntryId = oldestEntryId
    }
}

nonisolated struct PiTurnResult: Equatable, Sendable {
    let status: String
    let text: String
    let error: String?
    let reason: String?
}

/// Headless hidden-WebView host for ABook's embedded static `pi-mobile` bundle (`abook-pi://`).
///
/// Strictly isolated from `EPUBWebView` (`abook-epub://`):
/// - Single-flight lazy boot with navigation error & timeout settlement.
/// - Reopens durable SQLite transcripts strictly read-only (zero writes, zero network)
///   and enforces a non-replay recovery barrier before accepting any new Send/Retry.
/// - Owns turn lifecycle atomically across arm, Stop, error, and WebContent process termination.
@MainActor
final class PiEngine: NSObject {
    let logger = Logger(subsystem: "com.tungxuan.abook", category: "PiEngine")
    let bundleDirectory: URL
    let sqliteService: SQLiteService
    let netProxy: NetProxy
    let bookToolService: BookToolService
    let studyToolService: StudyToolService
    let keyStore: any APIKeyStore

    let schemeHandler: EngineSchemeHandler
    let scriptBridge = PiScriptMessageBridge()
    var webView: WKWebView?
    var generation: Int = 0
    var isOpened = false
    var activeTurnId: String?
    var activeEventTurnId: String?
    var activeSessionId: Int?
    var activeBookKeys: Set<String> = []
    var turnQuiesceWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    var stoppingTurnTask: Task<Void, Never>?
    var stoppingTurnToken: UUID?
    var stoppingTurnId: String?
    var bootTask: Task<PiOpenSnapshot, Error>?
    var recoveryTask: Task<PiOpenSnapshot, Error>?
    var activeRecoveryToken: UUID?
    var readyContinuation: CheckedContinuation<Void, Error>?
    var readyGeneration: Int?
    var readyTimeoutTask: Task<Void, Never>?
    var currentProviders: [AIProviderConfig] = []

    var onEvent: ((PiEngineStreamEvent) -> Void)?
    var onContentProcessTerminated: ((PiOpenSnapshot?) -> Void)?

    static let requiredBundleFiles = ["engine.js", "index.html", "quickjs.wasm"]

    static func defaultBundleDirectory() -> URL? {
        guard let resourceURL = Bundle.main.resourceURL else { return nil }
        let dir = resourceURL.appendingPathComponent("pi-mobile", isDirectory: true)
        let allPresent = requiredBundleFiles.allSatisfy { file in
            FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path)
        }
        return allPresent ? dir : nil
    }

    init(
        bundleDirectory: URL,
        sessionsDirectory: URL? = nil,
        epubRepository: any EPUBBookRepository = FileEPUBRepository(),
        pdfRepository: any PDFBookRepository = FilePDFRepository(),
        keyStore: any APIKeyStore = KeychainService()
    ) {
        self.bundleDirectory = bundleDirectory
        let dbURL = sessionsDirectory?.appendingPathComponent("pi_sessions.sqlite") ?? AppPaths.piSessionsSQLiteURL()
        sqliteService = SQLiteService(databaseURL: dbURL)
        netProxy = NetProxy()
        bookToolService = BookToolService(epubRepository: epubRepository, pdfRepository: pdfRepository)
        studyToolService = StudyToolService(sessionsDirectory: sessionsDirectory)
        self.keyStore = keyStore
        schemeHandler = EngineSchemeHandler(bundleDirectory: bundleDirectory, netProxy: netProxy)
        super.init()
        scriptBridge.owner = self
        schemeHandler.isCurrentWebView = { [weak self] candidate in
            candidate === self?.webView
        }
    }

    /// Single-flight lazy start that opens the SQLite store strictly read-only (zero writes, zero outbound traffic).
    func startIfNeeded(
        providers: [AIProviderConfig],
        syncProvidersIfAlreadyOpen: Bool = true
    ) async throws -> PiOpenSnapshot {
        if let recoveryTask {
            return try await recoveryTask.value
        }
        if let bootTask {
            return try await bootTask.value
        }
        if isOpened, webView != nil {
            if syncProvidersIfAlreadyOpen {
                currentProviders = providers
                _ = try await sendCommand(
                    "providers.sync",
                    params: ["providers": providers.map { $0.toEngineDictionary() }]
                )
            }
            let sessions = try await listSessions()
            let interrupted = sessions.filter { $0.interruptedTurn != nil }.map(\.id)
            return PiOpenSnapshot(sessions: sessions, interruptedIds: interrupted)
        }
        currentProviders = providers
        activeRecoveryToken = nil
        let task = Task { @MainActor [weak self] () throws -> PiOpenSnapshot in
            guard let self else { throw PiEngineError.notStarted }
            return try await self.bootFreshGeneration(providers: providers)
        }
        bootTask = task
        defer { bootTask = nil }
        return try await task.value
    }

    func syncProviders(_ providers: [AIProviderConfig]) async throws {
        currentProviders = providers
        guard isOpened, webView != nil else { return }
        _ = try await sendCommand("providers.sync", params: ["providers": providers.map { $0.toEngineDictionary() }])
    }

    // swiftlint:disable:next function_parameter_count
    func sendTurn(
        sessionId: Int,
        context: TurnBookContext?,
        text: String?,
        continueInterrupted: Bool = false,
        presetId: StudyPromptPresetID,
        presetPrompt: String,
        model: ActiveModelSelection,
        provider: AIProviderConfig,
        thinkingLevel: AIThinkingLevel = .off,
        expectedAPIKey: String?? = nil,
        shouldAbortBeforeAdmission: (@MainActor () -> Bool)? = nil
    ) async throws -> PiTurnResult {
        try await sendTurn(
            sessionId: sessionId,
            contexts: context.map { [$0] } ?? [],
            userSources: [],
            text: text,
            continueInterrupted: continueInterrupted,
            presetId: presetId,
            presetPrompt: presetPrompt,
            model: model,
            provider: provider,
            thinkingLevel: thinkingLevel,
            expectedAPIKey: expectedAPIKey,
            shouldAbortBeforeAdmission: shouldAbortBeforeAdmission
        )
    }

    // swiftlint:disable:next function_parameter_count
    func sendTurn(
        sessionId: Int,
        contexts: [TurnBookContext],
        userSources: [StudySourceReference] = [],
        text: String?,
        continueInterrupted: Bool = false,
        presetId: StudyPromptPresetID,
        presetPrompt: String,
        model: ActiveModelSelection,
        provider: AIProviderConfig,
        thinkingLevel: AIThinkingLevel = .off,
        expectedAPIKey: String?? = nil,
        mode: StudyTurnMode? = nil,
        shouldAbortBeforeAdmission: (@MainActor () -> Bool)? = nil
    ) async throws -> PiTurnResult {
        if let stoppingTurnTask {
            await stoppingTurnTask.value
        }
        if shouldAbortBeforeAdmission?() == true {
            return PiTurnResult(status: "done", text: "", error: nil, reason: "pre_admission_aborted")
        }
        guard activeTurnId == nil else { throw PiEngineError.turnAlreadyActive }
        let (baseURL, apiKey) = try resolveTransportCredentials(provider: provider, expectedAPIKey: expectedAPIKey)
        let turnId = UUID().uuidString
        let capability = TurnCapability(
            generation: generation,
            turnId: turnId,
            providerId: provider.id,
            capabilityToken: UUID().uuidString
        )

        activeTurnId = turnId
        activeEventTurnId = turnId
        activeSessionId = sessionId
        activeBookKeys = Set(contexts.map(\.bookKey))
        defer {
            if activeTurnId == turnId {
                activeTurnId = nil
                activeSessionId = nil
                activeBookKeys = []
                disarmAllServices()
            }
            if activeEventTurnId == turnId {
                activeEventTurnId = nil
            }
            notifyTurnQuiesced(turnId)
        }

        try armServicesForTurn(
            capability: capability,
            sessionId: sessionId,
            contexts: contexts,
            baseURL: baseURL,
            apiKey: apiKey,
            provider: provider
        )
        var params = buildTurnParams(
            sessionId: sessionId,
            turnId: turnId,
            capabilityToken: capability.capabilityToken,
            contexts: contexts,
            userSources: userSources,
            text: text,
            continueInterrupted: continueInterrupted,
            presetId: presetId,
            presetPrompt: presetPrompt,
            model: model,
            thinkingLevel: thinkingLevel
        )
        mode?.apply(to: &params)
        return try await sendTurnCommand(params)
    }

    private func sendTurnCommand(_ params: [String: Any]) async throws -> PiTurnResult {
        let raw = try await sendCommand("session.send", params: params)
        let dict = raw as? [String: Any] ?? [:]
        return PiTurnResult(
            status: dict["status"] as? String ?? "error",
            text: dict["text"] as? String ?? "",
            error: dict["error"] as? String,
            reason: dict["reason"] as? String
        )
    }

    func stopActiveTurn(sessionId: Int) async {
        let stoppedTurnId = activeTurnId
        // Immediately invalidate stream events and cancel outbound transport so no late deltas reach the UI.
        activeEventTurnId = nil
        disarmAllServices()

        // Coalesce concurrent Stop invocations targeting the same in-flight turn (or while already stopping).
        if let existingStop = stoppingTurnTask, stoppingTurnId == stoppedTurnId || stoppedTurnId == nil {
            await existingStop.value
            return
        }

        let stopToken = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            if self.isOpened, self.webView != nil {
                var params: [String: Any] = ["sessionId": sessionId]
                if let stoppedTurnId {
                    params["turnId"] = stoppedTurnId
                }
                _ = try? await self.sendCommand("session.stop", params: params)
            }
            if let stoppedTurnId {
                await self.waitForTurnToQuiesce(stoppedTurnId)
            }
        }
        stoppingTurnToken = stopToken
        stoppingTurnId = stoppedTurnId
        stoppingTurnTask = task
        await task.value
        if stoppingTurnToken == stopToken {
            stoppingTurnToken = nil
            stoppingTurnId = nil
            stoppingTurnTask = nil
        }
    }

    func waitForTurnToQuiesce(_ turnId: String) async {
        guard activeTurnId == turnId else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if activeTurnId != turnId {
                continuation.resume()
            } else {
                turnQuiesceWaiters[turnId, default: []].append(continuation)
            }
        }
    }

    func notifyTurnQuiesced(_ turnId: String) {
        let waiters = turnQuiesceWaiters.removeValue(forKey: turnId) ?? []
        for waiter in waiters {
            waiter.resume()
        }
    }

    func releaseAllTurnWaiters() {
        let all = turnQuiesceWaiters.values.flatMap { $0 }
        turnQuiesceWaiters.removeAll()
        for waiter in all {
            waiter.resume()
        }
    }

    func invalidateActiveTurnForBookChange(bookKey: String? = nil) async {
        guard let sessionId = activeSessionId else { return }
        if let bookKey {
            // A 0-book turn (`activeBookKeys.isEmpty`) or a turn without this book must NOT be aborted.
            guard activeBookKeys.contains(bookKey) else { return }
        }
        await stopActiveTurn(sessionId: sessionId)
    }

    func shutdown() async {
        // Advance generation first so any in-flight boot/recovery immediately fails its generation fence.
        generation += 1
        bootTask?.cancel()
        bootTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        activeRecoveryToken = nil
        stoppingTurnTask?.cancel()
        stoppingTurnTask = nil
        stoppingTurnToken = nil
        stoppingTurnId = nil
        activeTurnId = nil
        activeEventTurnId = nil
        activeSessionId = nil
        activeBookKeys = []
        releaseAllTurnWaiters()
        isOpened = false
        disarmAllServices()
        netProxy.invalidate()
        teardownWebView()
        await sqliteService.close()
    }
}

// swiftlint:enable switch_case_alignment
