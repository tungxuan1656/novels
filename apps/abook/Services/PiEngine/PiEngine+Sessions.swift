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
        beforeEntryId: Int? = nil
    ) async throws -> PiTranscriptSnapshot {
        var params: [String: Any] = ["sessionId": sessionId]
        if let limit {
            params["limit"] = limit
        }
        if let beforeEntryId {
            params["beforeEntryId"] = beforeEntryId
        }
        let raw = try await sendCommand("session.transcript", params: params)
        let dict = raw as? [String: Any] ?? [:]
        let session = (dict["session"] as? [String: Any]).flatMap(Self.parseSession)
        let items = Self.parseTranscriptItems(dict["items"])
        let interrupted = dict["interrupted"] as? Bool ?? false
        let hasMoreOlder = dict["hasMoreOlder"] as? Bool ?? false
        let oldestEntryId = dict["oldestEntryId"] as? Int
        let quizzes = session != nil ? studyToolService.quizzes(forSessionId: sessionId) : []
        return PiTranscriptSnapshot(
            session: session,
            items: items,
            quizzes: quizzes,
            interrupted: interrupted,
            hasMoreOlder: hasMoreOlder,
            oldestEntryId: oldestEntryId
        )
    }

    func createSession(
        context: TurnBookContext?,
        bookTitle: String = "",
        title: String,
        presetId: StudyPromptPresetID,
        model: ActiveModelSelection
    ) async throws -> StudySessionSummary {
        var params: [String: Any] = [
            "title": title,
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

    func updateAttachment(
        sessionId: Int,
        expectedAlias: String?,
        expectedNextAliasIndex: Int,
        context: TurnBookContext?,
        bookTitle: String = ""
    ) async throws -> StudySessionSummary {
        var params: [String: Any] = [
            "sessionId": sessionId,
            "expectedAlias": expectedAlias ?? NSNull(),
            "expectedNextAliasIndex": expectedNextAliasIndex,
        ]
        if let context {
            params["attachment"] = [
                "bookKey": context.bookKey,
                "importId": context.importId,
                "title": bookTitle,
                "spoilerGuardEnabled": context.spoilerGuardEnabled,
            ]
        } else {
            params["attachment"] = NSNull()
        }
        let raw = try await sendCommand("session.updateAttachment", params: params)
        guard let dict = raw as? [String: Any], let parsed = Self.parseSession(dict) else {
            throw PiEngineError.commandFailed("session.updateAttachment", "Invalid session response")
        }
        return parsed
    }

    func deleteSession(sessionId: Int) async throws {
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
        try studyToolService.deleteQuizzes(forSessionIds: idSet)
        try await sqliteService.purgeReadOnlySnapshots()
        if !purgedIds.isEmpty {
            _ = try await sendCommand("session.confirmPurged", params: ["sessionIds": purgedIds])
        }
    }

    func flushPendingPurges() async throws -> [Int] {
        try studyToolService.validateStoreForDeletion()
        let raw = try await sendCommand("session.flushPendingPurges", params: ["deferClearPending": true])
        let dict = raw as? [String: Any] ?? [:]
        let purgedIds = dict["purgedSessionIds"] as? [Int] ?? []
        guard !purgedIds.isEmpty else { return [] }
        try studyToolService.deleteQuizzes(forSessionIds: Set(purgedIds))
        try await sqliteService.purgeReadOnlySnapshots()
        _ = try await sendCommand("session.confirmPurged", params: ["sessionIds": purgedIds])
        return purgedIds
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
        try await sqliteService.purgeReadOnlySnapshots()
        return (raw as? [String: Any])?["deletedCount"] as? Int ?? ids.count
    }
}

// swiftlint:enable trailing_comma
