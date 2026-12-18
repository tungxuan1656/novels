// swiftlint:disable trailing_comma
@testable import abook
import Foundation

@MainActor
final class MockStudyEngineController: StudyEngineControlling {
    struct RecordedSend {
        let sessionId: Int
        let text: String?
        let continueInterrupted: Bool
        let providerId: String
        let thinkingLevel: AIThinkingLevel
    }

    var isTurnActive = false
    var eventHandlers: [UUID: (PiEngineStreamEvent) -> Void] = [:]
    var terminationHandlers: [UUID: (PiOpenSnapshot?) -> Void] = [:]
    var sessions: [StudySessionSummary] = []
    var transcriptsBySessionId: [Int: PiTranscriptSnapshot] = [:]
    var nextSessionId = 1
    var recordedSends: [RecordedSend] = []
    var stoppedOwners: [(ownerId: UUID, sessionId: Int?)] = []
    var syncedProviderCounts: [Int] = []
    var nextSendResult = PiTurnResult(status: "done", text: "Câu trả lời mẫu", error: nil, reason: nil)
    var onSendHook: ((UUID, Int) -> Void)?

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

    func ensureStarted(providers: [AIProviderConfig]) async throws -> PiOpenSnapshot {
        let interrupted = sessions.filter { $0.interruptedTurn != nil }.map(\.id)
        return PiOpenSnapshot(sessions: sessions, interruptedIds: interrupted)
    }

    func syncProvidersIfIdle(_ providers: [AIProviderConfig]) async {
        syncedProviderCounts.append(providers.count)
    }

    func listSessions(bookKey: String?) async throws -> [StudySessionSummary] {
        guard let bookKey else { return sessions }
        return sessions.filter { $0.attachments.contains(where: { $0.bookKey == bookKey }) }
    }

    func transcript(sessionId: Int, limit: Int?, beforeEntryId: Int?) async throws -> PiTranscriptSnapshot {
        if let snap = transcriptsBySessionId[sessionId] {
            return snap
        }
        let session = sessions.first { $0.id == sessionId }
        return PiTranscriptSnapshot(
            session: session,
            items: [],
            quizzes: [],
            interrupted: session?.interruptedTurn != nil
        )
    }

    func createSession(
        context: TurnBookContext?,
        bookTitle: String,
        title: String,
        presetId: StudyPromptPresetID,
        model: ActiveModelSelection
    ) async throws -> StudySessionSummary {
        let attachments: [BookAttachment] = if let context {
            [
                BookAttachment(
                    alias: "b1",
                    bookKey: context.bookKey,
                    importId: context.importId,
                    title: bookTitle,
                    spoilerGuardEnabled: context.spoilerGuardEnabled
                ),
            ]
        } else {
            []
        }
        let created = StudySessionSummary(
            id: nextSessionId,
            bookKey: context?.bookKey ?? "",
            importId: context?.importId ?? "",
            attachments: attachments,
            nextAttachmentAliasIndex: attachments.isEmpty ? 1 : 2,
            title: title,
            createdAt: Date().timeIntervalSince1970,
            lastActiveAt: Date().timeIntervalSince1970,
            spoilerGuardEnabled: context?.spoilerGuardEnabled ?? true,
            presetId: presetId.rawValue,
            modelProvider: model.providerId,
            modelId: model.modelId,
            interruptedTurn: nil
        )
        nextSessionId += 1
        sessions.insert(created, at: 0)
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
        guard let idx = sessions.firstIndex(where: { $0.id == sessionId }) else {
            throw PiEngineError.commandFailed("session.updateAttachment", "Not found")
        }
        let existing = sessions[idx]
        guard existing.primaryAttachment?.alias == expectedAlias,
              existing.nextAttachmentAliasIndex == expectedNextAliasIndex
        else {
            throw PiEngineError.commandFailed("session.updateAttachment", "Concurrent modification")
        }
        let nextAttachments: [BookAttachment]
        let nextIndex: Int
        if let newContext {
            let alias = "b\(existing.nextAttachmentAliasIndex)"
            nextAttachments = [
                BookAttachment(
                    alias: alias,
                    bookKey: newContext.bookKey,
                    importId: newContext.importId,
                    title: newBookTitle,
                    spoilerGuardEnabled: newContext.spoilerGuardEnabled
                ),
            ]
            nextIndex = existing.nextAttachmentAliasIndex + 1
        } else {
            nextAttachments = []
            nextIndex = existing.nextAttachmentAliasIndex
        }
        let updated = StudySessionSummary(
            id: existing.id,
            bookKey: nextAttachments.first?.bookKey ?? "",
            importId: nextAttachments.first?.importId ?? "",
            attachments: nextAttachments,
            nextAttachmentAliasIndex: nextIndex,
            title: existing.title,
            createdAt: existing.createdAt,
            lastActiveAt: existing.lastActiveAt,
            spoilerGuardEnabled: nextAttachments.first?.spoilerGuardEnabled ?? existing.spoilerGuardEnabled,
            presetId: existing.presetId,
            modelProvider: existing.modelProvider,
            modelId: existing.modelId,
            interruptedTurn: nil
        )
        sessions[idx] = updated
        return updated
    }

    func deleteSession(sessionId: Int) async throws {
        sessions.removeAll { $0.id == sessionId }
        transcriptsBySessionId.removeValue(forKey: sessionId)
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
        thinkingLevel: AIThinkingLevel
    ) async throws -> PiTurnResult {
        recordedSends.append(RecordedSend(
            sessionId: sessionId,
            text: text,
            continueInterrupted: continueInterrupted,
            providerId: provider.id,
            thinkingLevel: thinkingLevel
        ))
        onSendHook?(ownerId, sessionId)
        return nextSendResult
    }

    func stopTurn(ownerId: UUID, sessionId: Int?) async {
        stoppedOwners.append((ownerId, sessionId))
    }
}

@MainActor
final class ConcurrencyProbeController: StudyEngineControlling {
    var isTurnActive = false
    var sessions: [StudySessionSummary] = []
    var transcriptsBySessionId: [Int: PiTranscriptSnapshot] = [:]
    var transcriptErrorsBySessionId: [Int: Error] = [:]
    var nextSessionId = 200
    var sendCallCount = 0
    var recordedSendContexts: [TurnBookContext] = []
    var createdSessionContexts: [TurnBookContext] = []
    var nextSendResult = PiTurnResult(status: "done", text: "OK", error: nil, reason: nil)

    var suspendNextEnsureStarted = false
    var ensureStartedGates: [CheckedContinuation<Void, Never>] = []
    var suspendNextCreateSession = false
    var createSessionGates: [CheckedContinuation<Void, Never>] = []
    var suspendNextSendTurn = false
    var sendTurnGates: [CheckedContinuation<Void, Never>] = []
    var suspendNextStopTurn = false
    var stopTurnGates: [CheckedContinuation<Void, Never>] = []
    var suspendedTranscriptSessionIds: Set<Int> = []
    var transcriptGates: [Int: CheckedContinuation<Void, Never>] = [:]

    func registerEventHandler(ownerId: UUID, handler: @escaping (PiEngineStreamEvent) -> Void) {}
    func unregisterEventHandler(ownerId: UUID) {}
    func registerTerminationHandler(ownerId: UUID, handler: @escaping (PiOpenSnapshot?) -> Void) {}
    func unregisterTerminationHandler(ownerId: UUID) {}

    func ensureStarted(providers: [AIProviderConfig]) async throws -> PiOpenSnapshot {
        if suspendNextEnsureStarted {
            suspendNextEnsureStarted = false
            await withCheckedContinuation { continuation in
                ensureStartedGates.append(continuation)
            }
        }
        return PiOpenSnapshot(sessions: sessions, interruptedIds: [])
    }

    func syncProvidersIfIdle(_ providers: [AIProviderConfig]) async {}

    func listSessions(bookKey: String?) async throws -> [StudySessionSummary] {
        guard let bookKey else { return sessions }
        return sessions.filter { $0.attachments.contains(where: { $0.bookKey == bookKey }) }
    }

    func transcript(sessionId: Int, limit: Int?, beforeEntryId: Int?) async throws -> PiTranscriptSnapshot {
        if suspendedTranscriptSessionIds.contains(sessionId) {
            suspendedTranscriptSessionIds.remove(sessionId)
            await withCheckedContinuation { continuation in
                transcriptGates[sessionId] = continuation
            }
        }
        if let err = transcriptErrorsBySessionId[sessionId] {
            throw err
        }
        if let snap = transcriptsBySessionId[sessionId] {
            return snap
        }
        return PiTranscriptSnapshot(
            session: sessions.first { $0.id == sessionId },
            items: [],
            quizzes: [],
            interrupted: false
        )
    }

    func createSession(
        context: TurnBookContext?,
        bookTitle: String,
        title: String,
        presetId: StudyPromptPresetID,
        model: ActiveModelSelection
    ) async throws -> StudySessionSummary {
        if suspendNextCreateSession {
            suspendNextCreateSession = false
            await withCheckedContinuation { continuation in
                createSessionGates.append(continuation)
            }
        }
        if let context {
            createdSessionContexts.append(context)
        }
        let created = StudySessionSummary(
            id: nextSessionId,
            bookKey: context?.bookKey ?? "",
            importId: context?.importId ?? "",
            title: title,
            createdAt: Date().timeIntervalSince1970,
            lastActiveAt: Date().timeIntervalSince1970,
            spoilerGuardEnabled: context?.spoilerGuardEnabled ?? true,
            presetId: presetId.rawValue,
            modelProvider: model.providerId,
            modelId: model.modelId,
            interruptedTurn: nil
        )
        nextSessionId += 1
        sessions.insert(created, at: 0)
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
        guard let existing = sessions.first(where: { $0.id == sessionId }) else {
            throw PiEngineError.commandFailed("session.updateAttachment", "Not found")
        }
        return existing
    }

    func deleteSession(sessionId: Int) async throws {
        sessions.removeAll { $0.id == sessionId }
        transcriptsBySessionId.removeValue(forKey: sessionId)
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
        thinkingLevel: AIThinkingLevel
    ) async throws -> PiTurnResult {
        sendCallCount += 1
        if let context {
            recordedSendContexts.append(context)
        }
        if suspendNextSendTurn {
            suspendNextSendTurn = false
            await withCheckedContinuation { continuation in
                sendTurnGates.append(continuation)
            }
        }
        return nextSendResult
    }

    func stopTurn(ownerId: UUID, sessionId: Int?) async {
        if suspendNextStopTurn {
            suspendNextStopTurn = false
            await withCheckedContinuation { continuation in
                stopTurnGates.append(continuation)
            }
        }
    }
}

// swiftlint:enable trailing_comma
