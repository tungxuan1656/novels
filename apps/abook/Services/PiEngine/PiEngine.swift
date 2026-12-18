// swiftlint:disable switch_case_alignment trailing_comma
import Foundation
import os
import WebKit

nonisolated enum PiEngineError: LocalizedError, Equatable {
    case missingEngineBundle(String)
    case contentProcessTerminated
    case bootTimedOut
    case notStarted
    case missingAPIKey(String)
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
            case let .invalidProviderURL(url): "Invalid provider URL: \(url)"
            case let .commandFailed(method, msg): "Engine command '\(method)' failed: \(msg)"
            case .turnAlreadyActive: "Another AI turn is already running"
        }
    }
}

nonisolated struct PiOpenSnapshot: Equatable, Sendable {
    let sessions: [StudySessionSummary]
    let interruptedIds: [Int]
}

nonisolated struct PiTranscriptSnapshot: Equatable, Sendable {
    let session: StudySessionSummary?
    let items: [StudyTranscriptItem]
    let quizzes: [StudyQuizPresentation]
    let interrupted: Bool
}

nonisolated struct ResolvedTurnCredentials: Sendable {
    let baseURL: URL
    let apiKey: String?
    let useExactRequestURL: Bool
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
    var activeBookKey: String?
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

    static func defaultBundleDirectory() -> URL? {
        guard let resourceURL = Bundle.main.resourceURL else { return nil }
        let dir = resourceURL.appendingPathComponent("pi-mobile", isDirectory: true)
        let engineJS = dir.appendingPathComponent("engine.js")
        return FileManager.default.fileExists(atPath: engineJS.path) ? dir : nil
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

    func listSessions(bookKey: String? = nil) async throws -> [StudySessionSummary] {
        var params: [String: Any] = [:]
        if let bookKey {
            params["bookKey"] = bookKey
        }
        let raw = try await sendCommand("session.list", params: params)
        return Self.parseSessions(raw)
    }

    func transcript(sessionId: Int) async throws -> PiTranscriptSnapshot {
        let raw = try await sendCommand("session.transcript", params: ["sessionId": sessionId])
        let dict = raw as? [String: Any] ?? [:]
        let session = (dict["session"] as? [String: Any]).flatMap(Self.parseSession)
        let items = Self.parseTranscriptItems(dict["items"])
        let interrupted = dict["interrupted"] as? Bool ?? false
        let quizzes = session != nil ? studyToolService.quizzes(forSessionId: sessionId) : []
        return PiTranscriptSnapshot(session: session, items: items, quizzes: quizzes, interrupted: interrupted)
    }

    func createSession(
        context: TurnBookContext,
        title: String,
        presetId: StudyPromptPresetID,
        model: ActiveModelSelection
    ) async throws -> StudySessionSummary {
        let raw = try await sendCommand("session.create", params: [
            "bookKey": context.bookKey,
            "importId": context.importId,
            "title": title,
            "spoilerGuardEnabled": context.spoilerGuardEnabled,
            "presetId": presetId.rawValue,
            "model": ["provider": model.providerId, "modelId": model.modelId],
        ])
        guard let dict = raw as? [String: Any], let parsed = Self.parseSession(dict) else {
            throw PiEngineError.commandFailed("session.create", "Invalid session response")
        }
        return parsed
    }

    // swiftlint:disable:next function_parameter_count
    func sendTurn(
        sessionId: Int,
        context: TurnBookContext,
        text: String?,
        continueInterrupted: Bool = false,
        presetId: StudyPromptPresetID,
        presetPrompt: String,
        model: ActiveModelSelection,
        provider: AIProviderConfig,
        thinkingLevel: AIThinkingLevel = .off,
        resolvedCredentials: ResolvedTurnCredentials? = nil,
        shouldAbortBeforeAdmission: (@MainActor () -> Bool)? = nil
    ) async throws -> PiTurnResult {
        if let stoppingTurnTask {
            await stoppingTurnTask.value
        }
        if shouldAbortBeforeAdmission?() == true {
            return PiTurnResult(status: "done", text: "", error: nil, reason: "pre_admission_aborted")
        }
        guard activeTurnId == nil else { throw PiEngineError.turnAlreadyActive }
        let credentials = try resolvedCredentials ?? resolveTransportCredentials(provider: provider)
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
        activeBookKey = context.bookKey
        defer {
            if activeTurnId == turnId {
                activeTurnId = nil
                activeSessionId = nil
                activeBookKey = nil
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
            context: context,
            credentials: credentials,
            authHeaderStyle: provider.authHeaderStyle
        )
        let params = buildTurnParams(
            sessionId: sessionId,
            turnId: turnId,
            capabilityToken: capability.capabilityToken,
            context: context,
            text: text,
            continueInterrupted: continueInterrupted,
            presetId: presetId,
            presetPrompt: presetPrompt,
            model: model,
            thinkingLevel: thinkingLevel
        )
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
        if let bookKey, let activeBookKey, activeBookKey != bookKey {
            return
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
        activeBookKey = nil
        releaseAllTurnWaiters()
        isOpened = false
        disarmAllServices()
        netProxy.invalidate()
        teardownWebView()
        await sqliteService.close()
    }
}

// swiftlint:enable switch_case_alignment trailing_comma

extension PiEngine {
    func deleteSession(sessionId: Int) async throws {
        try studyToolService.validateStoreForDeletion()
        if activeSessionId == sessionId {
            await stopActiveTurn(sessionId: sessionId)
        }
        _ = try await sendCommand("session.delete", params: ["sessionId": sessionId])
        try studyToolService.deleteQuizzes(forSessionIds: [sessionId])
        try await sqliteService.purgeReadOnlySnapshots()
    }

    func deleteSessionsForBook(bookKey: String) async throws -> Int {
        try studyToolService.validateStoreForDeletion()
        let existing = try await listSessions(bookKey: bookKey)
        let ids = Set(existing.map(\.id))
        if let activeSessionId, ids.contains(activeSessionId) {
            await stopActiveTurn(sessionId: activeSessionId)
        }
        let raw = try await sendCommand("session.deleteForBook", params: ["bookKey": bookKey])
        try studyToolService.deleteQuizzes(forSessionIds: ids)
        try studyToolService.deleteQuizzes(forBookKey: bookKey)
        try await sqliteService.purgeReadOnlySnapshots()
        return (raw as? [String: Any])?["deletedCount"] as? Int ?? ids.count
    }
}
