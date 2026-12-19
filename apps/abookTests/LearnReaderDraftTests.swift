@testable import abook
import Foundation
import XCTest

@MainActor
final class LearnReaderDraftTests: XCTestCase {
    func testLearnDraftSurvivesPreAdmissionAbortButNotAdmittedFailure() async throws {
        let (viewModel, coordinator) = try await openLesson()
        viewModel.draftText = "Learn about counting"
        coordinator.turnResult = PiTurnResult(
            status: "unanswered",
            text: "",
            error: nil,
            reason: "pre_admission_aborted"
        )
        await viewModel.sendDraft()
        XCTAssertEqual(viewModel.draftText, "Learn about counting")
        XCTAssertEqual(coordinator.sendTurnCalls, 1)

        coordinator.turnResult = PiTurnResult(status: "unanswered", text: "", error: "Provider failed", reason: "error")
        await viewModel.sendDraft()
        XCTAssertEqual(viewModel.draftText, "")
        XCTAssertEqual(coordinator.sendTurnCalls, 2)
        XCTAssertFalse(viewModel.canSendDraft)
    }

    func testReloadReconcilesOnlyThisWindowsRequestAfterSendAndRefreshFail() async throws {
        let (viewModel, coordinator) = try await openLesson()
        let goal = "Learn about counting"
        for (wasAdmitted, editBeforeReload) in [(false, false), (true, false), (true, true)] {
            viewModel.draftText = goal
            coordinator.onSend = { [unowned coordinator] mode in
                guard case let .learn(_, requestId) = mode else { throw URLError(.badServerResponse) }
                coordinator.admittedLearnRequestIds.insert(wasAdmitted ? requestId : "other-window")
                coordinator.listError = URLError(.networkConnectionLost)
                throw URLError(.networkConnectionLost)
            }
            await viewModel.sendDraft()
            XCTAssertFalse(viewModel.isSelectedSessionTranscriptReady)
            XCTAssertFalse(viewModel.canSendDraft)
            XCTAssertEqual(viewModel.draftText, goal)
            coordinator.listError = nil
            let editedGoal = "A new unsent goal"
            if editBeforeReload {
                viewModel.draftText = editedGoal
            }
            await viewModel.reloadLearningTranscript()
            XCTAssertTrue(viewModel.isSelectedSessionTranscriptReady)
            XCTAssertEqual(viewModel.draftText, editBeforeReload ? editedGoal : wasAdmitted ? "" : goal)
        }
    }

    func testTranscriptRefreshBeforeAdmissionDoesNotLeaveAnAlreadySentDraft() async throws {
        let (viewModel, coordinator) = try await openLesson()
        let sessionId = try XCTUnwrap(viewModel.selectedSessionId)
        viewModel.draftText = "Learn about counting"
        coordinator.onSend = { [weak viewModel] _ in
            await viewModel?.loadTranscript(sessionId: sessionId)
        }
        await viewModel.sendDraft()
        XCTAssertEqual(coordinator.sendTurnCalls, 1)
        XCTAssertEqual(viewModel.draftText, "")
    }

    func testReloadAfterInitialSessionListFailureLoadsThePinnedLesson() async throws {
        let (viewModel, coordinator) = try await openLesson(listError: URLError(.networkConnectionLost))
        XCTAssertNil(viewModel.selectedSession)
        XCTAssertFalse(viewModel.isSelectedSessionTranscriptReady)
        XCTAssertNotNil(viewModel.errorMessage)

        coordinator.listError = nil
        await viewModel.reloadLearningTranscript()
        XCTAssertNotNil(viewModel.selectedSession)
        XCTAssertTrue(viewModel.isSelectedSessionTranscriptReady)
        XCTAssertFalse(viewModel.isSelectedSessionReadOnly)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testAnswerDockHidesDuringSubmissionAndWaitsForFreshTranscript() async throws {
        let (viewModel, coordinator) = try await openLesson()
        let session = try XCTUnwrap(viewModel.selectedSession)
        coordinator.sessions = [lesson(session, answered: false)]
        await viewModel.reloadLearningTranscript()
        let question = try XCTUnwrap(viewModel.visibleLearnQuestion)
        let answer = LearnAnswer(questionId: question.id, option: 0, confidence: 80, reasoning: "I counted")

        coordinator.turnResult = PiTurnResult(
            status: "unanswered",
            text: "",
            error: nil,
            reason: "pre_admission_aborted"
        )
        coordinator.onSend = { [weak viewModel] _ in
            XCTAssertNil(viewModel?.visibleLearnQuestion)
        }
        await viewModel.submitLearnAnswer(answer)
        XCTAssertEqual(viewModel.visibleLearnQuestion, question)

        let accepted = lesson(session, answered: true)
        coordinator.onSend = { [weak coordinator, weak viewModel] _ in
            XCTAssertNil(viewModel?.visibleLearnQuestion)
            coordinator?.sessions = [accepted]
            coordinator?.listError = URLError(.networkConnectionLost)
            throw URLError(.networkConnectionLost)
        }
        await viewModel.submitLearnAnswer(answer)
        XCTAssertNotNil(viewModel.selectedSession?.learning?.pendingQuestion)
        XCTAssertNil(viewModel.visibleLearnQuestion)
        await viewModel.submitLearnAnswer(answer)
        XCTAssertEqual(coordinator.sendTurnCalls, 2)

        coordinator.listError = nil
        await viewModel.reloadLearningTranscript()
        XCTAssertTrue(viewModel.isSelectedSessionTranscriptReady)
        XCTAssertNil(viewModel.visibleLearnQuestion)
        XCTAssertEqual(viewModel.selectedSession?.learning?.questions.first?.answer?.option, 0)
    }

    private func lesson(_ original: StudySessionSummary, answered: Bool) -> StudySessionSummary {
        let question = LearningState.Question(
            id: "counting", stage: .check, prompt: "How many?", options: ["One", "Two"],
            answer: answered ? .init(option: 0, confidence: 80, reasoning: "I counted") : nil,
            correctOption: answered ? 0 : nil, explanation: nil
        )
        return StudySessionSummary(
            id: original.id, bookKey: "", importId: "", title: original.title,
            createdAt: original.createdAt, lastActiveAt: nil, spoilerGuardEnabled: true,
            presetId: original.presetId, modelProvider: original.modelProvider, modelId: original.modelId,
            interruptedTurn: nil, kind: .learn, learning: .init(started: true, plan: nil, questions: [question])
        )
    }

    private func openLesson(listError: (any Error)? = nil) async throws -> (AIStudyViewModel, GatedStudyCoordinator) {
        let suite = "learn-draft-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))

        let center = NotificationCenter()
        let settings = SettingsStore(userDefaults: defaults, notificationCenter: center)
        let keys = InMemoryAPIKeyStore()
        let coordinator = GatedStudyCoordinator()
        let model = ActiveModelSelection(providerId: "openai", modelId: "gpt-test")
        _ = settings.addManualModel(model.modelId, toProviderId: model.providerId)
        settings.setActiveModel(model)
        try keys.saveKey("sk-test", forProvider: model.providerId)
        try settings.recordConsent(forProvider: XCTUnwrap(settings.provider(withId: model.providerId)))
        let session = try await coordinator.createSession(
            context: nil, bookTitle: "", title: "Learn", presetId: .qaTutor, model: model, kind: .learn, followUp: nil
        )
        let viewModel = AIStudyViewModel(
            pinnedSessionId: session.id, sessionKind: .learn, coordinator: coordinator,
            settingsStore: settings, keyStore: keys, notificationCenter: center
        )
        coordinator.listError = listError
        await viewModel.onPanelOpened()
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return (viewModel, coordinator)
    }
}
