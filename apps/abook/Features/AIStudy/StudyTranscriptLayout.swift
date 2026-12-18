import Foundation

nonisolated struct StudyTranscriptQuizPlacement: Equatable, Sendable {
    let anchoredByItemId: [Int: StudyQuizPresentation]
    let liveQuizzes: [StudyQuizPresentation]
    let fallbackQuizzes: [StudyQuizPresentation]

    static func build(
        items: [StudyTranscriptItem],
        durableQuizzes: [StudyQuizPresentation],
        liveQuizzes: [StudyQuizPresentation],
        hasMoreOlderTranscript: Bool
    ) -> StudyTranscriptQuizPlacement {
        var durableByQuizId: [String: StudyQuizPresentation] = [:]
        for quiz in durableQuizzes where durableByQuizId[quiz.quizId] == nil {
            durableByQuizId[quiz.quizId] = quiz
        }

        var anchoredByItemId: [Int: StudyQuizPresentation] = [:]
        var anchoredQuizIds = Set<String>()

        for item in items {
            guard item.kind == .tool,
                  item.toolName == "study_present_quiz",
                  !item.isError,
                  item.quizPresented,
                  !item.quizDuplicate,
                  let quizId = item.quizId,
                  !quizId.isEmpty,
                  let quiz = durableByQuizId[quizId],
                  anchoredQuizIds.insert(quizId).inserted
            else {
                continue
            }
            anchoredByItemId[item.id] = quiz
        }

        // Only treat unmatched durable quizzes as bottom fallbacks once every older page is loaded.
        let fallbackQuizzes: [StudyQuizPresentation]
        var renderedQuizIds = anchoredQuizIds
        if hasMoreOlderTranscript {
            fallbackQuizzes = []
        } else {
            var unmatched: [StudyQuizPresentation] = []
            for quiz in durableQuizzes where renderedQuizIds.insert(quiz.quizId).inserted {
                unmatched.append(quiz)
            }
            fallbackQuizzes = unmatched
        }

        var deduplicatedLive: [StudyQuizPresentation] = []
        for quiz in liveQuizzes where renderedQuizIds.insert(quiz.quizId).inserted {
            deduplicatedLive.append(quiz)
        }

        return StudyTranscriptQuizPlacement(
            anchoredByItemId: anchoredByItemId,
            liveQuizzes: deduplicatedLive,
            fallbackQuizzes: fallbackQuizzes
        )
    }
}
