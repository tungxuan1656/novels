// swiftlint:disable trailing_comma
@testable import abook
import Foundation
import XCTest

private final class GatedProbeService: AIProviderProbing, @unchecked Sendable {
    var modelsToReturn: [String] = []
    private var continuation: CheckedContinuation<[String], any Error>?
    private var waitingReady: CheckedContinuation<Void, Never>?
    private var didStart = false

    func waitUntilStarted() async {
        if didStart {
            return
        }
        await withCheckedContinuation { continuation in
            waitingReady = continuation
        }
    }

    func releaseFetch() {
        let cont = continuation
        continuation = nil
        cont?.resume(returning: modelsToReturn)
    }

    func fetchModels(baseUrl: String, useExactRequestURL: Bool, apiKey: String?) async throws -> [String] {
        didStart = true
        waitingReady?.resume()
        waitingReady = nil
        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
        }
    }

    func testConnection(
        baseUrl: String,
        useExactRequestURL: Bool,
        apiKey: String?,
        modelId: String?
    ) async throws -> AIProviderTestResult {
        AIProviderTestResult(modelId: modelId ?? "stub", latencyMs: 10, statusCode: 200)
    }
}

@MainActor
final class Phase4aCoreFixesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var center: NotificationCenter!
    private var settingsStore: SettingsStore!
    private var keyStore: InMemoryAPIKeyStore!

    override func setUpWithError() throws {
        suiteName = "phase4a-core-fixes-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        center = NotificationCenter()
        settingsStore = SettingsStore(userDefaults: defaults, notificationCenter: center)
        keyStore = InMemoryAPIKeyStore()
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: suiteName)
    }

    func testInlineQuizPlacementDeduplicatesAndDefersFallbackUntilOlderPagesLoaded() {
        let quiz1 = StudyQuizPresentation(sessionId: 7, quizId: "q-1", questions: [])
        let quizOld = StudyQuizPresentation(sessionId: 7, quizId: "q-older", questions: [])
        let quizLive = StudyQuizPresentation(sessionId: 7, quizId: "q-live", questions: [])

        let items: [StudyTranscriptItem] = [
            StudyTranscriptItem(
                id: 10,
                kind: .tool,
                text: "{}",
                thinking: "",
                toolName: "study_present_quiz",
                isError: true,
                errorMessage: "err",
                quizId: "q-1",
                quizPresented: false,
                quizDuplicate: false
            ),
            StudyTranscriptItem(
                id: 11,
                kind: .tool,
                text: "{}",
                thinking: "",
                toolName: "study_present_quiz",
                isError: false,
                errorMessage: nil,
                quizId: "q-1",
                quizPresented: true,
                quizDuplicate: false
            ),
            StudyTranscriptItem(
                id: 12,
                kind: .tool,
                text: "{}",
                thinking: "",
                toolName: "study_present_quiz",
                isError: false,
                errorMessage: nil,
                quizId: "q-1",
                quizPresented: true,
                quizDuplicate: true
            ),
        ]

        // While older pages remain unloaded, q-older must NOT render as a bottom fallback
        let paginated = StudyTranscriptQuizPlacement.build(
            items: items,
            durableQuizzes: [quiz1, quizOld],
            liveQuizzes: [quiz1, quizLive],
            hasMoreOlderTranscript: true
        )
        XCTAssertEqual(paginated.anchoredByItemId.keys.sorted(), [11])
        XCTAssertEqual(paginated.anchoredByItemId[11]?.quizId, "q-1")
        XCTAssertTrue(paginated.fallbackQuizzes.isEmpty)
        XCTAssertEqual(paginated.liveQuizzes.map(\.quizId), ["q-live"])

        // Once all older pages are loaded, truly unmatched legacy quizzes render as fallbacks
        let exhausted = StudyTranscriptQuizPlacement.build(
            items: items,
            durableQuizzes: [quiz1, quizOld],
            liveQuizzes: [],
            hasMoreOlderTranscript: false
        )
        XCTAssertEqual(exhausted.anchoredByItemId[11]?.quizId, "q-1")
        XCTAssertEqual(exhausted.fallbackQuizzes.map(\.quizId), ["q-older"])
    }

    func testSettledMarkdownBlockParserHandlesHeadingsListsFencesAndQuotes() {
        let source = """
        # Chương 1
        Đoạn mở đầu có **chữ đậm**.
        Dòng thứ hai cùng đoạn.

        ## Ý chính
        - Điểm một
        * Điểm hai

        1. Bước đầu
        2) Bước sau

        > Trích dẫn quan trọng
        > Dòng trích dẫn tiếp

        ```swift
        let x = 1
        ```
        """

        let blocks = StudyMarkdownParser.parse(source)
        XCTAssertEqual(blocks, [
            .heading(level: 1, text: "Chương 1"),
            .paragraph("Đoạn mở đầu có **chữ đậm**.\nDòng thứ hai cùng đoạn."),
            .heading(level: 2, text: "Ý chính"),
            .bulletList(["Điểm một", "Điểm hai"]),
            .numberedList([
                StudyMarkdownNumberedItem(number: "1", text: "Bước đầu"),
                StudyMarkdownNumberedItem(number: "2", text: "Bước sau"),
            ]),
            .blockquote(["Trích dẫn quan trọng", "Dòng trích dẫn tiếp"]),
            .codeBlock(language: "swift", code: "let x = 1"),
        ])

        // Unclosed code fence still parses safely without dropping content
        let unclosed = StudyMarkdownParser.parse("```\nline1\nline2")
        XCTAssertEqual(unclosed, [.codeBlock(language: nil, code: "line1\nline2")])
    }

    func testMultiWindowSettingsDirtyPatchPreservesSiblingEditsAndPreventsRevival() {
        let winA = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore)
        let winB = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore)

        winA.selectProvider(id: "openai")
        winB.selectProvider(id: "openai")

        // Window A only edits provider name; Window B changes URL, adds a model, and adds a second provider
        winA.draftName = "OpenAI Work"
        winB.draftBaseURL = "https://proxy.example.com"
        XCTAssertTrue(winB.commitSelectedProviderEdits())
        winB.draftManualModelId = "gpt-4.1"
        XCTAssertTrue(winB.addManualModelToSelectedProvider())
        let addedByB = winB.addProvider(from: .custom)

        // Window A commits its name edit: must preserve Window B's URL, model, and newly added provider
        winA.flushCurrentDrafts()
        let openAI = settingsStore.provider(withId: "openai")
        XCTAssertEqual(openAI?.name, "OpenAI Work")
        XCTAssertEqual(openAI?.baseUrl, "https://proxy.example.com")
        XCTAssertEqual(openAI?.models.map(\.id), ["gpt-4.1"])
        XCTAssertNotNil(settingsStore.provider(withId: addedByB.id))

        // Toggling requiresAPIKey = false patches authHeaderStyle to AIAuthHeaderStyle.none
        winA.draftRequiresAPIKey = false
        XCTAssertTrue(winA.commitSelectedProviderEdits())
        XCTAssertEqual(settingsStore.provider(withId: "openai")?.authHeaderStyle, AIAuthHeaderStyle.none)

        // Window B deletes openai; Window A flushing must NOT revive it
        winA.draftName = "Should Not Revive"
        winB.deleteProvider(id: "openai")
        winA.flushCurrentDrafts()
        XCTAssertNil(settingsStore.provider(withId: "openai"))
    }

    func testMultiWindowSettingsBlocksStaleKeyBindingAndClearsKeyOnOriginChange() {
        let winA = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore)
        let winB = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore)

        winA.selectProvider(id: "openai")
        winB.selectProvider(id: "openai")

        // Saved key on origin A is cleared when Window B repoints to origin B
        winA.saveAPIKey("sk-origin-A", forProviderId: "openai")
        XCTAssertEqual(try? keyStore.readKey(forProvider: "openai"), "sk-origin-A")
        winB.draftBaseURL = "https://other.example.com"
        XCTAssertTrue(winB.commitSelectedProviderEdits())
        XCTAssertNil(try? keyStore.readKey(forProvider: "openai"))
        XCTAssertEqual(winA.draftAPIKey, "")

        // User in Window A types a key for other.example.com; Window B repoints to third.example.com
        winA.draftAPIKey = "sk-other-only"
        winB.draftBaseURL = "https://third.example.com"
        XCTAssertTrue(winB.commitSelectedProviderEdits())

        // Window A attempts to commit its pending key: refused so key never binds to third.example.com
        XCTAssertFalse(winA.commitDraftAPIKey(forProviderId: "openai"))
        XCTAssertNil(try? keyStore.readKey(forProvider: "openai"))
        XCTAssertNotNil(winA.errorMessage)
    }

    func testMultiWindowStaleFetchModelsDoesNotMergeAfterEndpointOrKeyChange() async {
        let probe = GatedProbeService()
        probe.modelsToReturn = ["stale-openai-model"]
        let winA = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore, probeService: probe)
        let winB = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore, probeService: probe)

        winA.selectProvider(id: "openai")
        winB.selectProvider(id: "openai")
        winA.saveAPIKey("sk-key-A", forProviderId: "openai")

        // While Window A's fetch is in flight, Window B replaces the API key (same URL)
        let fetchTask = Task {
            await winA.fetchModelsForSelectedProvider()
        }
        await probe.waitUntilStarted()
        winB.saveAPIKey("sk-key-B", forProviderId: "openai")

        probe.releaseFetch()
        await fetchTask.value

        XCTAssertEqual(settingsStore.provider(withId: "openai")?.models, [])
        XCTAssertNil(winA.probeStatusMessage)
    }

    func testLibrarySearchMatcherHandlesVietnameseDiacriticsAndDStroke() {
        let book = LibraryItem.pdf(PDFBook(
            id: "dac-nhan-tam",
            importId: UUID(),
            title: "Đắc Nhân Tâm",
            author: "Nguyễn Văn An",
            pageCount: 10,
            coverFileName: nil,
            outline: [],
            importedAt: Date()
        ))
        XCTAssertTrue(LibrarySearchMatcher.matches(
            item: book,
            normalizedQuery: LibrarySearchMatcher.normalize("dac nhan")
        ))
        XCTAssertTrue(LibrarySearchMatcher.matches(
            item: book,
            normalizedQuery: LibrarySearchMatcher.normalize("NGUYEN VAN AN")
        ))
        XCTAssertFalse(LibrarySearchMatcher.matches(
            item: book,
            normalizedQuery: LibrarySearchMatcher.normalize("khong co")
        ))
    }
}

// swiftlint:enable trailing_comma
