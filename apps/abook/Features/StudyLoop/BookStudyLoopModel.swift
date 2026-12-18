import Foundation
import Observation

enum StudyLoopTab: String, CaseIterable, Identifiable {
    case lessons
    case practice

    var id: String {
        rawValue
    }

    var title: String {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .lessons:
                String(localized: "studyLoop.tab.lessons", defaultValue: "Lộ trình")
            case .practice:
                String(localized: "studyLoop.tab.practice", defaultValue: "Ôn luyện")
        }
        // swiftlint:enable switch_case_alignment
    }
}

@MainActor
@Observable
final class BookStudyLoopModel {
    private let store: StudyLoopStore
    private let notificationCenter: NotificationCenter

    var snapshot: StudyLoopSnapshot = .empty
    var selectedTab: StudyLoopTab = .lessons
    var selectedLessonId: UUID?
    var selectedPracticeCardId: UUID?
    var errorMessage: String?

    // Active lesson-step interaction state (offline)
    private(set) var stepDraftText = ""
    var stepRevealed = false
    var stepRevealedBeforeAttempt = false
    var stepRecordedOutcome: StudyAttemptOutcome?

    // Active practice-card interaction state (offline)
    private(set) var practiceDraftText = ""
    var practiceRevealed = false
    var practiceRevealedBeforeAttempt = false
    var practiceRecordedOutcome: StudyAttemptOutcome?

    init(
        store: StudyLoopStore = StudyLoopStore(),
        notificationCenter: NotificationCenter = .default
    ) {
        self.store = store
        self.notificationCenter = notificationCenter
    }

    var activeLesson: StudyLesson? {
        if let selectedLessonId, let found = snapshot.lessons.first(where: { $0.id == selectedLessonId }) {
            return found
        }
        return snapshot.lessons.first
    }

    var activeStep: StudyLessonStep? {
        guard let lesson = activeLesson, lesson.steps.indices.contains(lesson.currentStepIndex) else {
            return nil
        }
        return lesson.steps[lesson.currentStepIndex]
    }

    var canAdvanceActiveLesson: Bool {
        guard let lesson = activeLesson else { return false }
        return lesson.currentStepIndex + 1 < lesson.steps.count
    }

    var sortedPracticeCards: [StudyPracticeCard] {
        snapshot.practiceCards.sorted { lhs, rhs in
            let lRank = Self.practiceRank(lhs.status)
            let rRank = Self.practiceRank(rhs.status)
            if lRank != rRank {
                return lRank < rRank
            }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    var duePracticeCount: Int {
        snapshot.practiceCards.filter { $0.status != .understood }.count
    }

    var activePracticeCard: StudyPracticeCard? {
        if let selectedPracticeCardId,
           let found = snapshot.practiceCards.first(where: { $0.id == selectedPracticeCardId })
        { // swiftlint:disable:this opening_brace
            return found
        }
        return sortedPracticeCards.first
    }

    func load(format: BookFormat, slug: String, importId: UUID) {
        errorMessage = nil
        do {
            snapshot = try store.load(format: format, slug: slug, expectedImportId: importId)
            reconcileSelections()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectLesson(_ lessonId: UUID) {
        guard selectedLessonId != lessonId else { return }
        selectedLessonId = lessonId
        resetStepInteraction()
    }

    func selectPracticeCard(_ cardId: UUID) {
        guard selectedPracticeCardId != cardId else { return }
        selectedPracticeCardId = cardId
        resetPracticeInteraction()
    }

    func openTransferPractice(for lessonId: UUID) {
        if let card = snapshot.practiceCards.first(where: { $0.lessonId == lessonId }) {
            selectedPracticeCardId = card.id
            resetPracticeInteraction()
        }
        selectedTab = .practice
    }

    // MARK: - Lesson Step Recall / Reveal / Repair / Advance

    func submitStepReasoning(_ answer: String, lessonId: UUID, stepId: UUID) -> Bool {
        guard !stepRevealed, activeLesson?.id == lessonId, activeStep?.id == stepId else { return false }
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        stepDraftText = trimmed
        stepRevealed = true
        stepRevealedBeforeAttempt = false
        stepRecordedOutcome = nil
        return true
    }

    func revealStepWithoutAttempt() {
        guard !stepRevealed else { return }
        stepRevealed = true
        stepRevealedBeforeAttempt = true
        stepRecordedOutcome = nil
    }

    @discardableResult
    func recordStepOutcome(
        _ outcome: StudyAttemptOutcome,
        format: BookFormat,
        slug: String,
        importId: UUID
    ) -> Bool {
        guard stepRevealed, let lesson = activeLesson, let step = activeStep else { return false }
        errorMessage = nil
        let submittedAnswer = stepRevealedBeforeAttempt ? nil : stepDraftText
        do {
            snapshot = try store.recordStepAttempt(
                format: format,
                slug: slug,
                expectedImportId: importId,
                lessonId: lesson.id,
                stepId: step.id,
                learnerAnswer: submittedAnswer,
                revealedBeforeAttempt: stepRevealedBeforeAttempt,
                outcome: outcome
            )
            stepRecordedOutcome = outcome
            reconcileSelections()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func startStepRepair() {
        resetStepInteraction()
    }

    @discardableResult
    func advanceToStep(
        _ index: Int,
        format: BookFormat,
        slug: String,
        importId: UUID
    ) -> Bool {
        guard let lesson = activeLesson, lesson.steps.indices.contains(index) else { return false }
        errorMessage = nil
        do {
            snapshot = try store.advanceStep(
                format: format,
                slug: slug,
                expectedImportId: importId,
                lessonId: lesson.id,
                toStepIndex: index
            )
            resetStepInteraction()
            reconcileSelections()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func advanceToNextStep(format: BookFormat, slug: String, importId: UUID) -> Bool {
        guard let lesson = activeLesson, lesson.currentStepIndex + 1 < lesson.steps.count else { return false }
        return advanceToStep(lesson.currentStepIndex + 1, format: format, slug: slug, importId: importId)
    }

    @discardableResult
    func deleteLesson(_ lesson: StudyLesson, format: BookFormat, slug: String, importId: UUID) -> Bool {
        errorMessage = nil
        do {
            snapshot = try store.deleteLesson(
                format: format,
                slug: slug,
                expectedImportId: importId,
                lessonId: lesson.id
            )
            if selectedLessonId == lesson.id {
                selectedLessonId = nil
                resetStepInteraction()
            }
            reconcileSelections()
            notificationCenter.post(
                name: .abookStudyLoopDidChange,
                object: nil,
                userInfo: ["bookKey": format.bookKey(slug: slug), "importId": importId.uuidString]
            )
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Practice Card Recall / Reveal / Repair

    func submitPracticeReasoning(_ answer: String, cardId: UUID) -> Bool {
        guard !practiceRevealed, activePracticeCard?.id == cardId else { return false }
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        practiceDraftText = trimmed
        practiceRevealed = true
        practiceRevealedBeforeAttempt = false
        practiceRecordedOutcome = nil
        return true
    }

    func revealPracticeWithoutAttempt() {
        guard !practiceRevealed else { return }
        practiceRevealed = true
        practiceRevealedBeforeAttempt = true
        practiceRecordedOutcome = nil
    }

    @discardableResult
    func recordPracticeOutcome(
        _ outcome: StudyAttemptOutcome,
        format: BookFormat,
        slug: String,
        importId: UUID
    ) -> Bool {
        guard practiceRevealed, let card = activePracticeCard else { return false }
        errorMessage = nil
        let submittedAnswer = practiceRevealedBeforeAttempt ? nil : practiceDraftText
        do {
            snapshot = try store.recordPracticeAttempt(
                format: format,
                slug: slug,
                expectedImportId: importId,
                cardId: card.id,
                learnerAnswer: submittedAnswer,
                revealedBeforeAttempt: practiceRevealedBeforeAttempt,
                outcome: outcome
            )
            practiceRecordedOutcome = outcome
            reconcileSelections()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func startPracticeRepair() {
        resetPracticeInteraction()
    }

    private func resetStepInteraction() {
        stepDraftText = ""
        stepRevealed = false
        stepRevealedBeforeAttempt = false
        stepRecordedOutcome = nil
    }

    private func resetPracticeInteraction() {
        practiceDraftText = ""
        practiceRevealed = false
        practiceRevealedBeforeAttempt = false
        practiceRecordedOutcome = nil
    }

    private func reconcileSelections() {
        if let selectedLessonId, !snapshot.lessons.contains(where: { $0.id == selectedLessonId }) {
            self.selectedLessonId = nil
            resetStepInteraction()
        }
        if selectedLessonId == nil {
            selectedLessonId = snapshot.lessons.first?.id
        }
        if let selectedPracticeCardId, !snapshot.practiceCards.contains(where: { $0.id == selectedPracticeCardId }) {
            self.selectedPracticeCardId = nil
            resetPracticeInteraction()
        }
        if selectedPracticeCardId == nil {
            selectedPracticeCardId = sortedPracticeCards.first?.id
        }
    }

    private static func practiceRank(_ status: StudyPracticeStatus) -> Int {
        // swiftlint:disable switch_case_alignment
        switch status {
            case .needsReview: 0
            case .due: 1
            case .understood: 2
        }
        // swiftlint:enable switch_case_alignment
    }
}
