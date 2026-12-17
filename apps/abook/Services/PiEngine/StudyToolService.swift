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
    private let storeURL: URL
    private var armedCapability: TurnCapability?
    private var records: [String: StudyQuizPresentation] = [:]

    init(sessionsDirectory: URL? = nil) {
        let dir = sessionsDirectory ?? AppPaths.sessionsRoot()
        storeURL = dir.appendingPathComponent("presented_quizzes.json")
        loadFromDisk()
    }

    func arm(capability: TurnCapability) {
        armedCapability = capability
    }

    func disarm() {
        armedCapability = nil
    }

    func quizzes(forSessionId sessionId: Int) -> [StudyQuizPresentation] {
        records.values
            .filter { $0.sessionId == sessionId }
            .sorted { $0.quizId < $1.quizId }
    }

    func deleteQuizzes(forSessionIds sessionIds: Set<Int>) throws {
        guard !sessionIds.isEmpty else { return }
        let before = records.count
        records = records.filter { !sessionIds.contains($0.value.sessionId) }
        if records.count != before {
            try persistToDisk()
        }
    }

    func handle(method: String, params: [String: Any]) throws -> [String: Any] {
        guard let armed = armedCapability else {
            throw StudyToolError.disarmed
        }
        guard let cap = Self.decodeCapability(params["capability"]), cap == armed else {
            throw StudyToolError.unauthorizedCapability
        }
        guard method == "study_present_quiz" else {
            throw StudyToolError.unknownMethod(method)
        }
        return presentQuiz(params: params)
    }

    private func presentQuiz(params: [String: Any]) -> [String: Any] {
        guard let sessionId = params["sessionId"] as? Int,
              let rawQuizId = params["quizId"] as? String
        else {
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
                return ["presented": false, "count": 0, "error": "invalid_question_payload"]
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

        let presentation = StudyQuizPresentation(sessionId: sessionId, quizId: quizId, questions: parsed)
        let key = presentation.id

        if let existing = records[key] {
            if existing == presentation {
                return ["presented": true, "count": parsed.count, "duplicate": true]
            }
            return ["presented": false, "count": 0, "error": "conflicting_quiz_id"]
        }

        records[key] = presentation
        do {
            try persistToDisk()
        } catch {
            records.removeValue(forKey: key)
            return ["presented": false, "count": 0, "error": "persistence_failed"]
        }
        return ["presented": true, "count": parsed.count, "duplicate": false]
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode([String: StudyQuizPresentation].self, from: data)
        else { return }
        records = decoded
    }

    private func persistToDisk() throws {
        let dir = storeURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(records)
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
