// swiftlint:disable switch_case_alignment
import Foundation

nonisolated enum StudyToolError: LocalizedError, Equatable {
    case disarmed
    case unauthorizedCapability
    case unknownMethod(String)

    var errorDescription: String? {
        switch self {
            case .disarmed: "Study tools are disarmed outside an active turn"
            case .unauthorizedCapability: "Study tool call rejected due to invalid or stale capability"
            case let .unknownMethod(method): "Unknown study tool method: \(method)"
        }
    }
}

/// Manages replay-idempotent MCQ quiz presentations (`study_present_quiz`) persisted alongside
/// `pi_sessions.sqlite` so transcript reloads and recovery never duplicate cards or accept conflicting reuse.
@MainActor
final class StudyToolService {
    nonisolated struct ArmedTurn: Sendable {
        let capability: TurnCapability
        let sessionId: Int
        let bookKey: String
        let armedBooks: [StudyArmedBookScope]
    }

    private let storeURL: URL
    let lessonStoreURL: URL
    private var armedTurn: ArmedTurn?
    private var records: [String: StudyQuizPresentation] = [:]
    var lessonRecords: [String: StudyLessonProposal] = [:]

    init(sessionsDirectory: URL? = nil) {
        let dir = sessionsDirectory ?? AppPaths.sessionsRoot()
        storeURL = dir.appendingPathComponent("presented_quizzes.json")
        lessonStoreURL = dir.appendingPathComponent("presented_lessons.json")
        loadFromDisk()
    }

    nonisolated deinit {}

    func arm(
        capability: TurnCapability,
        sessionId: Int,
        bookKey: String,
        armedBooks: [StudyArmedBookScope] = []
    ) {
        armedTurn = ArmedTurn(
            capability: capability,
            sessionId: sessionId,
            bookKey: bookKey,
            armedBooks: armedBooks
        )
    }

    func disarm() {
        armedTurn = nil
    }

    func quizzes(forSessionId sessionId: Int) -> [StudyQuizPresentation] {
        // Best-effort refresh if disk is valid; preserve in-memory snapshot if readable, or empty if absent.
        try? reloadAndValidateFromDiskIfPresent()
        return records.values
            .filter { $0.sessionId == sessionId }
            .sorted { $0.quizId < $1.quizId }
    }

    /// Preflights both `presented_quizzes.json` and `presented_lessons.json` before destructive SQLite purges
    /// so corrupt/unreadable presentation state aborts cleanly without first erasing session chat history.
    func validateStoreForDeletion() throws {
        try reloadAndValidateFromDiskIfPresent()
        try validateLessonStoreForDeletion()
    }

    func deletePresentations(forSessionIds sessionIds: Set<Int>) throws {
        guard !sessionIds.isEmpty else { return }
        try validateStoreForDeletion()
        try deleteQuizzesOnly(forSessionIds: sessionIds)
        try deleteLessons(forSessionIds: sessionIds)
    }

    func deleteQuizzes(forSessionIds sessionIds: Set<Int>) throws {
        try deletePresentations(forSessionIds: sessionIds)
    }

    private func deleteQuizzesOnly(forSessionIds sessionIds: Set<Int>) throws {
        try reloadAndValidateFromDiskIfPresent()
        let updated = records.filter { !sessionIds.contains($0.value.sessionId) }
        guard updated.count != records.count else { return }
        try persistToDisk(updated)
        records = updated
    }

    func handle(method: String, params: [String: Any]) throws -> [String: Any] {
        guard let armed = armedTurn else {
            throw StudyToolError.disarmed
        }
        guard let cap = Self.decodeCapability(params["capability"]), cap == armed.capability else {
            throw StudyToolError.unauthorizedCapability
        }
        switch method {
            case "study_present_quiz":
                return presentQuiz(params: params, armed: armed)
            case "study_propose_lesson":
                return proposeLesson(params: params, armed: armed)
            default:
                throw StudyToolError.unknownMethod(method)
        }
    }

    private func presentQuiz(params: [String: Any], armed: ArmedTurn) -> [String: Any] {
        if let requestedSessionId = params["sessionId"] as? Int, requestedSessionId != armed.sessionId {
            return ["presented": false, "count": 0, "error": "session_mismatch"]
        }
        guard let rawQuizId = params["quizId"] as? String else {
            return ["presented": false, "count": 0, "error": "invalid_quiz_header"]
        }
        let quizId = rawQuizId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quizId.isEmpty else {
            return ["presented": false, "count": 0, "error": "empty_quiz_id"]
        }
        guard let rawQuestions = params["questions"] as? [[String: Any]],
              (1 ... 5).contains(rawQuestions.count)
        else {
            return ["presented": false, "count": 0, "error": "question_count_out_of_range"]
        }

        guard let parsed = Self.parseQuestions(rawQuestions) else {
            return ["presented": false, "count": 0, "error": "invalid_question_payload"]
        }

        // Reload & validate disk state BEFORE duplicate detection and writing so a corrupt/unreadable
        // `presented_quizzes.json` is NEVER overwritten and wiped by a subsequent quiz presentation.
        do {
            try reloadAndValidateFromDiskIfPresent()
        } catch {
            return ["presented": false, "count": 0, "error": "store_unreadable"]
        }

        let presentation = StudyQuizPresentation(
            sessionId: armed.sessionId,
            bookKey: armed.bookKey,
            quizId: quizId,
            questions: parsed
        )
        let key = presentation.id

        if let existing = records[key] {
            if existing.matchesReplay(presentation) {
                return ["presented": true, "count": parsed.count, "duplicate": true, "quizId": quizId]
            }
            return ["presented": false, "count": 0, "error": "conflicting_quiz_id"]
        }

        var updated = records
        updated[key] = presentation
        do {
            try persistToDisk(updated)
        } catch {
            return ["presented": false, "count": 0, "error": "persistence_failed"]
        }
        records = updated
        return ["presented": true, "count": parsed.count, "duplicate": false, "quizId": quizId]
    }

    private static func parseQuestions(_ rawQuestions: [[String: Any]]) -> [StudyQuizQuestion]? {
        var parsed: [StudyQuizQuestion] = []
        var seenQuestionIds = Set<String>()
        for raw in rawQuestions {
            guard let id = (raw["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty,
                  seenQuestionIds.insert(id).inserted,
                  let question = (raw["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !question.isEmpty,
                  let options = raw["options"] as? [String],
                  options.count >= 2,
                  options.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  let correctIndex = raw["correctIndex"] as? Int,
                  options.indices.contains(correctIndex),
                  let explanation = (raw["explanation"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !explanation.isEmpty
            else {
                return nil
            }
            let citation = (raw["citation"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            parsed.append(StudyQuizQuestion(
                id: id,
                question: question,
                options: options,
                correctIndex: correctIndex,
                explanation: explanation,
                citation: citation?.isEmpty == false ? citation : nil
            ))
        }
        return parsed
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode([String: StudyQuizPresentation].self, from: data)
        else { return }
        records = decoded
    }

    /// Reads and validates `presented_quizzes.json` if present on disk so reads, writes, and deletion
    /// never silently overwrite a corrupt file or retain stale cache when the file is absent.
    private func reloadAndValidateFromDiskIfPresent() throws {
        let data: Data
        do {
            data = try Data(contentsOf: storeURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            records = [:]
            return
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            records = [:]
            return
        }
        records = try JSONDecoder().decode([String: StudyQuizPresentation].self, from: data)
    }

    private func persistToDisk(_ snapshot: [String: StudyQuizPresentation]) throws {
        let dir = storeURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: storeURL, options: .atomic)
    }

    private static func decodeCapability(_ raw: Any?) -> TurnCapability? {
        guard let dict = raw as? [String: Any],
              let generation = dict["generation"] as? Int,
              let turnId = dict["turnId"] as? String,
              let providerId = dict["providerId"] as? String,
              let capabilityToken = dict["capabilityToken"] as? String
        else { return nil }
        return TurnCapability(
            generation: generation,
            turnId: turnId,
            providerId: providerId,
            capabilityToken: capabilityToken
        )
    }
}

// swiftlint:enable switch_case_alignment
