@testable import abook
import Foundation
import XCTest

@MainActor
final class ChatTranscriptTests: XCTestCase {
    func testSentMessageIsVisibleBeforeReplyAndReplacedBySavedRow() async throws {
        let suite = "chat-transcript-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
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
            context: nil, bookTitle: "", title: "Chat", presetId: .qaTutor, model: model, kind: .chat, followUp: nil
        )
        let vm = AIStudyViewModel(
            pinnedSessionId: session.id, coordinator: coordinator,
            settingsStore: settings, keyStore: keys, notificationCenter: center
        )
        await vm.onPanelOpened()
        let sent = item(1, .user, text: "Explain this")
        vm.draftText = sent.text
        coordinator.onSend = { [unowned vm, unowned coordinator] _ in
            XCTAssertTrue(vm.isStreaming)
            XCTAssertEqual(vm.pendingChatMessage?.text, sent.text)
            XCTAssertTrue(vm.transcriptItems.isEmpty)
            coordinator.transcriptItems = [sent]
        }
        await vm.sendDraft()
        XCTAssertEqual(vm.transcriptItems, [sent])
        XCTAssertNil(vm.pendingChatMessage)

        vm.draftText = "Try again"
        coordinator.turnResult = PiTurnResult(
            status: "unanswered",
            text: "",
            error: nil,
            reason: "pre_admission_aborted"
        )
        coordinator.onSend = { [unowned vm] _ in
            XCTAssertEqual(vm.pendingChatMessage?.text, "Try again")
        }
        await vm.sendDraft()
        XCTAssertEqual(vm.draftText, "Try again")
        XCTAssertNil(vm.pendingChatMessage)
        XCTAssertEqual(vm.transcriptItems, [sent])
    }

    func testToolGroupKeepsLegacyCardsAndVisibleMessagesSeparate() throws {
        let entries = [
            item(1, .user, text: "Question"),
            item(2, .assistant),
            item(3, .tool, tool: "book_search"),
            item(4, .assistant),
            item(5, .tool, tool: "codemode"),
            item(6, .tool, tool: "study_present_quiz"),
            item(7, .assistant, text: "Reply"),
            item(8, .tool, tool: "book_read"), // swiftlint:disable:this trailing_comma
        ]
        let rows = StudyTranscriptRow.build(items: entries, groupTools: true)
        XCTAssertEqual(rows.map(\.id), [1, 3, 6, 7, 8])
        guard case let .tools(_, tools) = try XCTUnwrap(rows.first(where: { $0.containsItem(id: 5) })) else {
            return XCTFail("Expected a collapsed tool group")
        }
        XCTAssertEqual(tools.map(\.toolName), ["book_search", "codemode"])
        XCTAssertEqual(StudyTranscriptRow.build(items: entries, groupTools: false).map(\.id), entries.map(\.id))
    }

    private func item(
        _ id: Int, _ kind: StudyTranscriptItemKind, text: String = "", tool: String? = nil
    ) -> StudyTranscriptItem {
        StudyTranscriptItem(
            id: id,
            kind: kind,
            text: text,
            thinking: "",
            toolName: tool,
            isError: false,
            errorMessage: nil
        )
    }
}
