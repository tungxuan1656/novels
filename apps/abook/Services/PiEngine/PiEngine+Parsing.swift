// swiftlint:disable switch_case_alignment
import Foundation

extension PiEngine {
    static func parseSessions(_ raw: Any?) -> [StudySessionSummary] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.compactMap(parseSession)
    }

    static func parseSession(_ dict: [String: Any]) -> StudySessionSummary? {
        guard let id = dict["id"] as? Int,
              let title = dict["title"] as? String,
              let createdAt = (dict["createdAt"] as? NSNumber)?.doubleValue,
              let model = dict["model"] as? [String: Any],
              let provider = model["provider"] as? String,
              let modelId = model["modelId"] as? String
        else { return nil }

        let legacyBookKey = dict["bookKey"] as? String ?? ""
        let legacyImportId = dict["importId"] as? String ?? ""
        let legacySpoilerGuard = dict["spoilerGuardEnabled"] as? Bool ?? true

        let parsedAttachments: [BookAttachment]?
        if let rawAttachments = dict["attachments"] as? [[String: Any]] {
            parsedAttachments = rawAttachments.compactMap { raw -> BookAttachment? in
                guard let alias = raw["alias"] as? String,
                      let bookKey = raw["bookKey"] as? String,
                      let importId = raw["importId"] as? String
                else { return nil }
                return BookAttachment(
                    alias: alias,
                    bookKey: bookKey,
                    importId: importId,
                    title: raw["title"] as? String ?? "",
                    spoilerGuardEnabled: raw["spoilerGuardEnabled"] as? Bool ?? true
                )
            }
        } else {
            parsedAttachments = nil
        }

        let interrupted: StudyInterruptedTurn?
        if let rawInterrupted = dict["interruptedTurn"] as? [String: Any],
           let requestId = rawInterrupted["requestId"] as? String,
           let timestamp = (rawInterrupted["timestamp"] as? NSNumber)?.doubleValue,
           let reason = rawInterrupted["reason"] as? String
        { // swiftlint:disable:this opening_brace
            interrupted = StudyInterruptedTurn(requestId: requestId, timestamp: timestamp, reason: reason)
        } else {
            interrupted = nil
        }

        return StudySessionSummary(
            id: id,
            bookKey: legacyBookKey,
            importId: legacyImportId,
            attachments: parsedAttachments,
            nextAttachmentAliasIndex: dict["nextAttachmentAliasIndex"] as? Int,
            title: title,
            createdAt: createdAt,
            lastActiveAt: (dict["lastActiveAt"] as? NSNumber)?.doubleValue,
            spoilerGuardEnabled: legacySpoilerGuard,
            presetId: dict["presetId"] as? String ?? StudyPromptPresetID.qaTutor.rawValue,
            modelProvider: provider,
            modelId: modelId,
            interruptedTurn: interrupted,
            kind: StudySessionKind(rawValue: dict["kind"] as? String ?? "") ?? .chat,
            learning: decodeMetadata(dict["learning"], as: LearningState.self),
            learnSubmissionId: dict["learnSubmissionId"] as? Int,
            followUp: decodeMetadata(dict["followUp"], as: LearnFollowUpReference.self)
        )
    }

    private static func decodeMetadata<T: Decodable>(_ raw: Any?, as type: T.Type) -> T? {
        guard let payload = raw as? [String: Any],
              let encoded = try? JSONSerialization.data(withJSONObject: payload)
        else { return nil }
        return try? JSONDecoder().decode(type, from: encoded)
    }

    static func parseTranscriptItems(_ raw: Any?) -> [StudyTranscriptItem] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.compactMap { dict in
            guard let kindRaw = dict["kind"] as? String,
                  let kind = StudyTranscriptItemKind(rawValue: kindRaw),
                  let entryId = dict["entryId"] as? Int
            else { return nil }

            let text = (dict["text"] as? String)
                ?? (dict["output"] as? String)
                ?? (dict["summary"] as? String)
                ?? ""
            return StudyTranscriptItem(
                id: entryId,
                kind: kind,
                text: text,
                thinking: dict["thinking"] as? String ?? "",
                toolName: dict["toolName"] as? String,
                isError: dict["isError"] as? Bool ?? false,
                errorMessage: dict["error"] as? String,
                quizId: dict["quizId"] as? String,
                quizPresented: dict["quizPresented"] as? Bool ?? false,
                quizDuplicate: dict["quizDuplicate"] as? Bool ?? false,
                lessonProposalId: dict["lessonProposalId"] as? String,
                lessonPresented: dict["lessonPresented"] as? Bool ?? false,
                lessonDuplicate: dict["lessonDuplicate"] as? Bool ?? false,
                learnAnswerId: dict["toolName"] as? String == "learn_answer" ? dict["toolCallId"] as? String : nil,
                sources: parseSources(dict["sources"])
            )
        }
    }

    static func parseStreamEvent(
        type: String,
        generation: Int,
        sessionId: Int,
        turnId: String,
        dict: [String: Any]
    ) -> PiEngineStreamEvent? {
        switch type {
            case "text_delta":
                guard let delta = dict["delta"] as? String else { return nil }
                return .textDelta(generation: generation, sessionId: sessionId, turnId: turnId, delta: delta)
            case "thinking_delta":
                guard let delta = dict["delta"] as? String else { return nil }
                return .thinkingDelta(generation: generation, sessionId: sessionId, turnId: turnId, delta: delta)
            case "quiz_presented":
                guard let quizId = dict["quizId"] as? String,
                      let rawQuestions = dict["questions"] as? [[String: Any]]
                else { return nil }
                let questions = rawQuestions.compactMap(parseQuizQuestion)
                guard !questions.isEmpty else { return nil }
                let quiz = StudyQuizPresentation(sessionId: sessionId, quizId: quizId, questions: questions)
                return .quizPresented(generation: generation, sessionId: sessionId, turnId: turnId, quiz: quiz)
            case "turn_done":
                return .turnDone(
                    generation: generation,
                    sessionId: sessionId,
                    turnId: turnId,
                    text: dict["text"] as? String ?? "",
                    error: dict["error"] as? String
                )
            case "turn_aborted":
                return .turnAborted(generation: generation, sessionId: sessionId, turnId: turnId)
            case "turn_error":
                return .turnError(
                    generation: generation,
                    sessionId: sessionId,
                    turnId: turnId,
                    error: dict["error"] as? String ?? "Unknown error"
                )
            default:
                return nil
        }
    }

    private static func parseQuizQuestion(_ dict: [String: Any]) -> StudyQuizQuestion? {
        guard let id = dict["id"] as? String,
              let question = dict["question"] as? String,
              let options = dict["options"] as? [String],
              let correctIndex = dict["correctIndex"] as? Int,
              let explanation = dict["explanation"] as? String
        else { return nil }
        return StudyQuizQuestion(
            id: id,
            question: question,
            options: options,
            correctIndex: correctIndex,
            explanation: explanation,
            citation: dict["citation"] as? String
        )
    }

    private static func parseSources(_ raw: Any?) -> [StudySourceReference] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.compactMap { dict in
            guard let bookKey = dict["bookKey"] as? String, !bookKey.isEmpty,
                  let importId = dict["importId"] as? String, !importId.isEmpty,
                  let unitIndex = dict["unitIndex"] as? Int, unitIndex >= 0
            else { return nil }
            let format = (dict["format"] as? String).flatMap(BookFormat.init(rawValue:))
            return StudySourceReference(
                bookKey: bookKey,
                importId: importId,
                unitIndex: unitIndex,
                title: dict["title"] as? String,
                bookTitle: dict["bookTitle"] as? String,
                format: format
            )
        }
    }
}

// swiftlint:enable switch_case_alignment
