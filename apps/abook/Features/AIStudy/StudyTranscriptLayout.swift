import Foundation

// swiftlint:disable switch_case_alignment
nonisolated enum StudyTranscriptRow: Identifiable {
    case item(StudyTranscriptItem)
    case tools(id: Int, items: [StudyTranscriptItem])

    var id: Int {
        switch self {
            case let .item(item): item.id
            case let .tools(id, _): id
        }
    }

    func containsItem(id: Int) -> Bool {
        switch self {
            case let .item(item): item.id == id
            case let .tools(_, items): items.contains { $0.id == id }
        }
    }

    // swiftlint:enable switch_case_alignment

    static func build(items: [StudyTranscriptItem], groupTools: Bool) -> [Self] {
        guard groupTools else { return items.map(item) }
        var rows: [Self] = []
        var tools: [StudyTranscriptItem] = []
        for item in items {
            if item.kind == .assistant, item.text.isEmpty, item.thinking.isEmpty, item.errorMessage == nil {
                continue
            }
            if item.kind == .tool, item.toolName != "study_present_quiz", item.toolName != "study_propose_lesson" {
                tools.append(item)
            } else {
                if let first = tools.first {
                    rows.append(.tools(id: first.id, items: tools))
                    tools = []
                }
                rows.append(.item(item))
            }
        }
        if let first = tools.first {
            rows.append(.tools(id: first.id, items: tools))
        }
        return rows
    }
}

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

/// Anchors guided lesson proposals strictly to committed successful `study_propose_lesson` tool-result rows.
/// Never emits live unanchored cards or unmatched bottom fallbacks; deduplicates by `(sessionId, proposalId)`,
/// preferring the non-duplicate row when both are present in the loaded transcript slice.
nonisolated struct StudyTranscriptLessonPlacement: Equatable, Sendable {
    let anchoredByItemId: [Int: StudyLessonProposal]

    static func build(
        items: [StudyTranscriptItem],
        durableProposals: [StudyLessonProposal]
    ) -> StudyTranscriptLessonPlacement {
        var durableById: [String: StudyLessonProposal] = [:]
        for proposal in durableProposals where durableById[proposal.proposalId] == nil {
            durableById[proposal.proposalId] = proposal
        }

        var anchoredByItemId: [Int: StudyLessonProposal] = [:]
        var anchoredProposalIds = Set<String>()

        // Pass 1: prefer the original non-duplicate committed success row.
        for item in items {
            guard item.kind == .tool,
                  item.toolName == "study_propose_lesson",
                  !item.isError,
                  item.lessonPresented,
                  !item.lessonDuplicate,
                  let proposalId = item.lessonProposalId,
                  !proposalId.isEmpty,
                  let proposal = durableById[proposalId],
                  anchoredProposalIds.insert(proposalId).inserted
            else { continue }
            anchoredByItemId[item.id] = proposal
        }

        // Pass 2: if only a duplicate committed success row is loaded in this slice, anchor it there.
        for item in items {
            guard item.kind == .tool,
                  item.toolName == "study_propose_lesson",
                  !item.isError,
                  item.lessonPresented,
                  item.lessonDuplicate,
                  let proposalId = item.lessonProposalId,
                  !proposalId.isEmpty,
                  let proposal = durableById[proposalId],
                  anchoredProposalIds.insert(proposalId).inserted
            else { continue }
            anchoredByItemId[item.id] = proposal
        }

        return StudyTranscriptLessonPlacement(anchoredByItemId: anchoredByItemId)
    }
}
