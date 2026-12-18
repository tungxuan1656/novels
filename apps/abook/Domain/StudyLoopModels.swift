// swiftlint:disable switch_case_alignment
import Foundation

nonisolated struct StudyQuizQuestion: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let question: String
    let options: [String]
    let correctIndex: Int
    let explanation: String
    let citation: String?
}

nonisolated struct StudyQuizPresentation: Codable, Equatable, Identifiable, Sendable {
    let sessionId: Int
    let bookKey: String
    let quizId: String
    let questions: [StudyQuizQuestion]

    init(sessionId: Int, bookKey: String = "", quizId: String, questions: [StudyQuizQuestion]) {
        self.sessionId = sessionId
        self.bookKey = bookKey
        self.quizId = quizId
        self.questions = questions
    }

    var id: String {
        "\(sessionId)::\(quizId)"
    }

    func matchesReplay(_ other: StudyQuizPresentation) -> Bool {
        sessionId == other.sessionId && quizId == other.quizId && questions == other.questions
    }
}

nonisolated struct StudyLessonProposalStep: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let checkQuestion: String
    let rationale: String
    let unitIndex: Int?
}

nonisolated struct StudyLessonProposalPractice: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let prompt: String
    let rationale: String
    let unitIndex: Int?
}

/// Replay-idempotent guided study proposal emitted by `study_propose_lesson` and owned by `sessionId`.
nonisolated struct StudyLessonProposal: Codable, Equatable, Identifiable, Sendable {
    let sessionId: Int
    let proposalId: String
    let bookKey: String
    let importId: String
    let goal: String
    let steps: [StudyLessonProposalStep]
    let practicePrompt: StudyLessonProposalPractice

    var id: String {
        "\(sessionId)::\(proposalId)"
    }

    func matchesReplay(_ other: StudyLessonProposal) -> Bool {
        sessionId == other.sessionId
            && proposalId == other.proposalId
            && bookKey == other.bookKey
            && importId == other.importId
            && goal == other.goal
            && steps == other.steps
            && practicePrompt == other.practicePrompt
    }
}

nonisolated enum StudyStepStatus: String, Codable, Equatable, Sendable {
    case pending
    case needsReview
    case understood
    case skipped
}

nonisolated enum StudyPracticeStatus: String, Codable, Equatable, Sendable {
    case due
    case needsReview
    case understood
}

nonisolated enum StudyAttemptTargetKind: String, Codable, Equatable, Sendable {
    case lessonStep
    case practiceCard
}

nonisolated enum StudyAttemptOutcome: String, Codable, Equatable, Sendable {
    case needsReview
    case understood
    case skipped
}

nonisolated struct StudyLessonStep: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let title: String
    let checkQuestion: String
    let rationale: String
    let unitIndex: Int?
    var status: StudyStepStatus
}

nonisolated struct StudyLesson: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let sourceProposalKey: String?
    let goal: String
    var steps: [StudyLessonStep]
    var currentStepIndex: Int
    let createdAt: Date
    var updatedAt: Date
}

nonisolated struct StudyPracticeCard: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let lessonId: UUID?
    let prompt: String
    let rationale: String
    let unitIndex: Int?
    var status: StudyPracticeStatus
    let createdAt: Date
    var updatedAt: Date
}

nonisolated struct StudyAttempt: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let targetKind: StudyAttemptTargetKind
    let targetId: UUID
    let learnerAnswer: String?
    let revealedBeforeAttempt: Bool
    let outcome: StudyAttemptOutcome
    let createdAt: Date
}

nonisolated struct StudyLoopSnapshot: Equatable, Sendable {
    var lessons: [StudyLesson]
    var practiceCards: [StudyPracticeCard]
    var attempts: [StudyAttempt]

    static let empty = StudyLoopSnapshot(lessons: [], practiceCards: [], attempts: [])
}

nonisolated struct StudyLoopFile: Codable, Equatable, Sendable {
    static let currentVersion = 1

    let version: Int
    let importId: UUID
    var lessons: [StudyLesson]
    var practiceCards: [StudyPracticeCard]
    var attempts: [StudyAttempt]
}

nonisolated enum StudyLessonSaveResult: Equatable, Sendable {
    case created(StudyLesson, card: StudyPracticeCard, snapshot: StudyLoopSnapshot)
    case existing(StudyLesson, snapshot: StudyLoopSnapshot)

    var lesson: StudyLesson {
        switch self {
            case let .created(lesson, _, _), let .existing(lesson, _):
                lesson
        }
    }

    var snapshot: StudyLoopSnapshot {
        switch self {
            case let .created(_, _, snapshot), let .existing(_, snapshot):
                snapshot
        }
    }
}

nonisolated enum StudyLoopStoreError: LocalizedError, Equatable, Sendable {
    case invalidSlug
    case invalidData
    case bookNotFound
    case revisionMismatch
    case itemNotFound
    case corruptSidecar
    case unsupportedVersion
    case writeFailed

    var errorDescription: String? {
        switch self {
            case .invalidSlug:
                String(localized: "studyLoop.error.invalidSlug", defaultValue: "Định danh sách không hợp lệ.")
            case .invalidData:
                String(localized: "studyLoop.error.invalidData", defaultValue: "Dữ liệu lộ trình học không hợp lệ.")
            case .bookNotFound:
                String(localized: "studyLoop.error.bookNotFound", defaultValue: "Sách không còn trên máy.")
            case .revisionMismatch:
                String(
                    localized: "studyLoop.error.revisionMismatch",
                    defaultValue: "Sách đã được thay bằng bản mới. Vui lòng mở lại sách để tiếp tục."
                )
            case .itemNotFound:
                String(localized: "studyLoop.error.itemNotFound", defaultValue: "Mục học tập này không còn tồn tại.")
            case .corruptSidecar:
                String(
                    localized: "studyLoop.error.corruptSidecar",
                    defaultValue: "Tệp dữ liệu học tập đang bị lỗi. Ứng dụng không ghi đè để tránh mất dữ liệu."
                )
            case .unsupportedVersion:
                String(
                    localized: "studyLoop.error.unsupportedVersion",
                    defaultValue: "Định dạng dữ liệu học tập không được hỗ trợ trên phiên bản này."
                )
            case .writeFailed:
                String(localized: "studyLoop.error.writeFailed", defaultValue: "Không thể lưu dữ liệu học tập.")
        }
    }
}

extension Notification.Name {
    static let abookStudyLoopDidChange = Notification.Name("abookStudyLoopDidChange")
}

/// Four structured LearnHarness phases composed into the `guided_study` preset prompt.
/// Each phase has a bounded customization cap (`600` chars) and runs beneath native app guardrails.
nonisolated enum GuidedStudyPhase: String, Codable, CaseIterable, Sendable, Identifiable {
    static let maxCustomChars = 600

    case measure
    case plan
    case teach
    case practice

    var id: String {
        rawValue
    }

    var iconName: String {
        switch self {
            case .measure: "scope"
            case .plan: "list.number"
            case .teach: "bubble.left.and.exclamationmark.bubble.right"
            case .practice: "arrow.triangle.2.circlepath"
        }
    }

    var displayName: String {
        switch self {
            case .measure:
                String(localized: "studyLoop.phase.measure.title", defaultValue: "1. Đo lường")
            case .plan:
                String(localized: "studyLoop.phase.plan.title", defaultValue: "2. Lập lộ trình")
            case .teach:
                String(localized: "studyLoop.phase.teach.title", defaultValue: "3. Giảng & Sửa lỗi")
            case .practice:
                String(localized: "studyLoop.phase.practice.title", defaultValue: "4. Ôn luyện vận dụng")
        }
    }

    var summary: String {
        switch self {
            case .measure:
                String(
                    localized: "studyLoop.phase.measure.summary",
                    defaultValue: """
                    Hỏi dự đoán và “Vì sao bạn nghĩ vậy?” trước khi giải thích; luôn chấp nhận “Chưa chắc”.
                    """
                )
            case .plan:
                String(
                    localized: "studyLoop.phase.plan.summary",
                    defaultValue: "Đề xuất lộ trình 2–4 bước bám sát sách, lược bỏ kiến thức nền bạn đã nắm."
                )
            case .teach:
                String(
                    localized: "studyLoop.phase.teach.summary",
                    defaultValue: "Đi từng mắt xích lập luận, kiểm tra lại và sửa hiểu nhầm trước khi bước tiếp."
                )
            case .practice:
                String(
                    localized: "studyLoop.phase.practice.summary",
                    defaultValue: "Tạo câu hỏi vận dụng bối cảnh mới không gợi tên khái niệm để tự nhớ lại ngoại tuyến."
                )
        }
    }

    var promptHeader: String {
        switch self {
            case .measure: "1. Đo lường (Measure)"
            case .plan: "2. Lập lộ trình (Plan)"
            case .teach: "3. Giảng & Sửa lỗi (Teach)"
            case .practice: "4. Ôn luyện vận dụng (Practice)"
        }
    }

    var defaultsKey: String {
        switch self {
            case .measure: DefaultsKeys.aiGuidedPhaseMeasure
            case .plan: DefaultsKeys.aiGuidedPhasePlan
            case .teach: DefaultsKeys.aiGuidedPhaseTeach
            case .practice: DefaultsKeys.aiGuidedPhasePractice
        }
    }

    var defaultPrompt: String {
        switch self {
            case .measure:
                return """
                KHÔNG tiết lộ lời giải ngay ở lượt đầu. Đặt 1 câu hỏi dự đoán ngắn kèm “Vì sao bạn nghĩ vậy?” \
                để đo hiểu biết hiện tại (chấp nhận “Chưa chắc”).
                """
            case .plan:
                return """
                Sau khi người học trả lời hoặc chủ động xin xem, gọi study_propose_lesson với 2–4 bước kiểm tra \
                trung tính bám sát sách, lược bỏ kiến thức nền đã hiểu.
                """
            case .teach:
                return """
                Giải thích từng mắt xích lập luận một, đặt câu hỏi kiểm tra ngay bước đó và sửa hiểu nhầm trước \
                khi chuyển sang bước tiếp theo.
                """
            case .practice:
                return """
                Tạo 1 câu hỏi vận dụng trong tình huống mới không gọi tên khái niệm mục tiêu, kèm giải thích \
                bám sát nội dung sách để người học tự ôn ngoại tuyến.
                """
        }
    }

    static func composedPrompt(using provider: (GuidedStudyPhase) -> String) -> String {
        allCases
            .map { phase in "[\(phase.promptHeader)] \(provider(phase))" }
            .joined(separator: "\n")
    }
}

// swiftlint:enable switch_case_alignment
