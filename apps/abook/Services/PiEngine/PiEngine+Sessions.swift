// swiftlint:disable trailing_comma
import Foundation

extension PiEngine {
    func listSessions(bookKey: String? = nil) async throws -> [StudySessionSummary] {
        var params: [String: Any] = [:]
        if let bookKey {
            params["bookKey"] = bookKey
        }
        let raw = try await sendCommand("session.list", params: params)
        return Self.parseSessions(raw)
    }

    func transcript(
        sessionId: Int,
        limit: Int? = nil,
        beforeEntryId: Int? = nil,
        learnRequestId: String? = nil
    ) async throws -> PiTranscriptSnapshot {
        var params: [String: Any] = ["sessionId": sessionId]
        if let limit {
            params["limit"] = limit
        }
        if let beforeEntryId {
            params["beforeEntryId"] = beforeEntryId
        }
        params["learnRequestId"] = learnRequestId
        let raw = try await sendCommand("session.transcript", params: params)
        let dict = raw as? [String: Any] ?? [:]
        let session = (dict["session"] as? [String: Any]).flatMap(Self.parseSession)
        let items = Self.parseTranscriptItems(dict["items"])
        let interrupted = dict["interrupted"] as? Bool ?? false
        let hasMoreOlder = dict["hasMoreOlder"] as? Bool ?? false
        let oldestEntryId = dict["oldestEntryId"] as? Int
        let quizzes = session != nil ? studyToolService.quizzes(forSessionId: sessionId) : []
        let lessonProposals = session != nil ? studyToolService.lessons(forSessionId: sessionId) : []
        return PiTranscriptSnapshot(
            session: session,
            items: items,
            quizzes: quizzes,
            lessonProposals: lessonProposals,
            interrupted: interrupted,
            admittedLearnRequest: dict["admittedLearnRequest"] as? Bool ?? false,
            hasMoreOlder: hasMoreOlder,
            oldestEntryId: oldestEntryId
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
        var params: [String: Any] = [
            "title": title,
            "kind": kind.rawValue,
            "spoilerGuardEnabled": context?.spoilerGuardEnabled ?? true,
            "presetId": presetId.rawValue,
            "model": ["provider": model.providerId, "modelId": model.modelId],
        ]
        if let context {
            params["bookKey"] = context.bookKey
            params["importId"] = context.importId
            params["bookTitle"] = bookTitle
        } else {
            params["bookKey"] = NSNull()
            params["importId"] = NSNull()
        }
        if let followUp {
            params["followUp"] = ["sessionId": followUp.sessionId, "entryId": followUp.entryId]
        }
        let raw = try await sendCommand("session.create", params: params)
        guard let dict = raw as? [String: Any], let parsed = Self.parseSession(dict) else {
            throw PiEngineError.commandFailed("session.create", "Invalid session response")
        }
        return parsed
    }

    func updateAttachments(
        sessionId: Int,
        expectedAliases: [String],
        expectedNextAliasIndex: Int,
        action: StudyAttachmentMutationAction
    ) async throws -> StudySessionSummary {
        let params: [String: Any] = [
            "sessionId": sessionId,
            "expectedAliases": expectedAliases,
            "expectedNextAliasIndex": expectedNextAliasIndex,
            "action": action.toEngineDictionary(),
        ]
        let raw = try await sendCommand("session.updateAttachments", params: params)
        guard let dict = raw as? [String: Any], let parsed = Self.parseSession(dict) else {
            throw PiEngineError.commandFailed("session.updateAttachments", "Invalid session response")
        }
        return parsed
    }

    func renameSession(sessionId: Int, title: String) async throws {
        _ = try await sendCommand("session.rename", params: ["sessionId": sessionId, "title": title])
    }

    @discardableResult
    func deleteSession(sessionId: Int) async throws -> Set<Int> {
        try studyToolService.validateStoreForDeletion()
        if activeSessionId == sessionId {
            await stopActiveTurn(sessionId: sessionId)
        }
        let raw = try await sendCommand(
            "session.delete",
            params: ["sessionId": sessionId, "deferClearPending": true]
        )
        let dict = raw as? [String: Any] ?? [:]
        let purgedIds = dict["purgedSessionIds"] as? [Int] ?? [sessionId]
        let idSet = Set(purgedIds).union([sessionId])
        try studyToolService.deletePresentations(forSessionIds: idSet)
        try await sqliteService.purgeReadOnlySnapshots()
        if !purgedIds.isEmpty {
            _ = try await sendCommand("session.confirmPurged", params: ["sessionIds": purgedIds])
        }
        return idSet
    }

    func flushPendingPurges() async throws -> [Int] {
        try studyToolService.validateStoreForDeletion()
        let raw = try await sendCommand("session.flushPendingPurges", params: ["deferClearPending": true])
        let dict = raw as? [String: Any] ?? [:]
        let purgedIds = dict["purgedSessionIds"] as? [Int] ?? []
        guard !purgedIds.isEmpty else { return [] }
        try studyToolService.deletePresentations(forSessionIds: Set(purgedIds))
        try await sqliteService.purgeReadOnlySnapshots()
        _ = try await sendCommand("session.confirmPurged", params: ["sessionIds": purgedIds])
        return purgedIds
    }

    func deleteSessionsForBook(bookKey: String) async throws -> Int {
        try studyToolService.validateStoreForDeletion()
        let existing = try await listSessions(bookKey: bookKey)
        let ids = Set(existing.map(\.id))
        if let activeSessionId {
            let active = try await listSessions().first { $0.id == activeSessionId }
            if ids.contains(activeSessionId) || active?.followUp.map({ ids.contains($0.sessionId) }) == true {
                await stopActiveTurn(sessionId: activeSessionId)
            }
        }
        let raw = try await sendCommand(
            "session.deleteForBook",
            params: ["bookKey": bookKey, "deferClearPending": true]
        )
        let dict = raw as? [String: Any] ?? [:]
        let deletedIds = dict["deletedSessionIds"] as? [Int] ?? Array(ids)
        let idSet = Set(deletedIds).union(ids)
        try studyToolService.deletePresentations(forSessionIds: idSet)
        try await sqliteService.purgeReadOnlySnapshots()
        if !deletedIds.isEmpty {
            _ = try await sendCommand("session.confirmPurged", params: ["sessionIds": deletedIds])
        }
        return dict["deletedCount"] as? Int ?? deletedIds.count
    }
}

// swiftlint:enable trailing_comma
