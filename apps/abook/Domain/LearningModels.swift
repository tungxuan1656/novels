import Foundation

nonisolated enum StudySessionKind: String, Codable, Sendable {
    case chat
    case learn
    case followUp
}

nonisolated struct LearnAnswer: Codable, Equatable, Sendable {
    let questionId: String
    let option: Int?
    let confidence: Int
    let reasoning: String

    var enginePayload: [String: Any] {
        [
            "questionId": questionId,
            "option": option.map { $0 as Any } ?? NSNull(),
            "confidence": confidence,
            "reasoning": reasoning, // swiftlint:disable:this trailing_comma
        ]
    }
}

nonisolated struct LearningState: Codable, Equatable, Sendable {
    struct Plan: Codable, Equatable, Sendable {
        let topics: [String]
        let current: Int
    }

    struct Answer: Codable, Equatable, Sendable {
        let option: Int?
        let confidence: Int
        let reasoning: String
    }

    enum Stage: String, Codable, Sendable {
        case probe, prediction, check
    }

    struct Question: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let stage: Stage?
        let prompt: String
        let options: [String]
        let answer: Answer?
        let correctOption: Int?
        let explanation: String?
    }

    let started: Bool
    let plan: Plan?
    let questions: [Question]

    var pendingQuestion: Question? {
        guard let question = questions.last, question.answer == nil else { return nil }
        return question
    }
}

nonisolated struct LearnFollowUpReference: Codable, Equatable, Sendable {
    let sessionId: Int
    let entryId: Int
}

nonisolated enum StudyTurnMode: Sendable {
    case chat
    case learn(LearnAnswer?, requestId: String)
    case followUp

    var kind: StudySessionKind {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .chat: .chat
            case .learn: .learn
            case .followUp: .followUp
        }
        // swiftlint:enable switch_case_alignment
    }

    func apply(to params: inout [String: Any]) {
        params["kind"] = kind.rawValue
        if case let .learn(answer, requestId) = self {
            params["requestId"] = requestId
            params["learnAnswer"] = answer?.enginePayload
        }
    }
}
