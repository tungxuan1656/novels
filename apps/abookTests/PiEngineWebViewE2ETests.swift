// swiftlint:disable trailing_comma
@testable import abook
import Foundation
import XCTest

@MainActor
final class PiEngineWebViewE2ETests: XCTestCase {
    private var tempDir: URL!
    private var epubsRoot: URL!
    private var pdfsRoot: URL!
    private var sessionsDir: URL!
    private var server: MockOpenAILoopbackServer!
    private var redirectTargetServer: MockOpenAILoopbackServer!
    private var engine: PiEngine?

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pi-e2e-\(UUID().uuidString)")
        epubsRoot = tempDir.appendingPathComponent("epubs", isDirectory: true)
        pdfsRoot = tempDir.appendingPathComponent("pdfs", isDirectory: true)
        sessionsDir = tempDir.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        server = MockOpenAILoopbackServer()
        redirectTargetServer = MockOpenAILoopbackServer()
    }

    override func tearDown() async throws {
        await engine?.shutdown()
        engine = nil
        server?.stop()
        redirectTargetServer?.stop()
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private struct E2EFixture {
        let engine: PiEngine
        let provider: AIProviderConfig
        let model: ActiveModelSelection
        let context: TurnBookContext
        let keyStore: InMemoryAPIKeyStore
    }

    private func makeTestFixture() async throws -> E2EFixture {
        try await server.start()
        let bundleDir = try XCTUnwrap(
            PiEngine.defaultBundleDirectory(),
            "Prebuilt pi-mobile bundle must be copied into abook.app/pi-mobile/"
        )

        let pdfURL = tempDir.appendingPathComponent("study-sample.pdf")
        try PDFTestBuilder.writePDF(
            to: pdfURL,
            title: "Giáo Trình Thuật Toán",
            pages: [
                "Trang 1: Định lý cơ bản về độ phức tạp O(n log n) của Merge Sort.",
                "Trang 2: Nội dung chương sau cần ẩn bởi Spoiler Guard.",
            ],
            outlineTitles: [("Chương 1: Merge Sort", 0), ("Chương 2: Đồ thị", 1)]
        )
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let staged = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(staged)

        let keyStore = InMemoryAPIKeyStore()
        try keyStore.saveKey("sk-top-secret-keychain-only-987654", forProvider: "mock-local")

        let provider = AIProviderConfig(
            id: "mock-local",
            name: "Mock OpenAI",
            baseUrl: server.baseURLString,
            protocolType: .openAICompletions,
            models: [AIModelConfig(id: "mock-model", name: "Mock Model")],
            isBuiltIn: false,
            requiresAPIKey: true,
            authHeaderStyle: .bearer
        )
        let model = ActiveModelSelection(providerId: provider.id, modelId: "mock-model")
        let context = TurnBookContext(
            format: .pdf,
            slug: staged.book.id,
            importId: staged.book.importId.uuidString,
            spoilerGuardEnabled: true,
            maxAllowedUnit: 0
        )

        let created = PiEngine(
            bundleDirectory: bundleDir,
            sessionsDirectory: sessionsDir,
            epubRepository: FileEPUBRepository(root: epubsRoot),
            pdfRepository: pdfRepo,
            keyStore: keyStore
        )
        engine = created
        _ = try await created.startIfNeeded(providers: [provider])
        return E2EFixture(engine: created, provider: provider, model: model, context: context, keyStore: keyStore)
    }

    func testRealWebViewStreamingInjectsNativeKeychainAuthWithoutLeakingSecretToSQLite() async throws {
        let fixture = try await makeTestFixture()
        server.enqueue(.streamChunks(["Xin chào ", "từ ABook!"], delayMs: 80))

        var streamedDeltas: [String] = []
        fixture.engine.onEvent = { event in
            if case let .textDelta(_, _, _, delta) = event {
                streamedDeltas.append(delta)
            }
        }

        let session = try await fixture.engine.createSession(
            context: fixture.context,
            title: "Phiên Học 1",
            presetId: .qaTutor,
            model: fixture.model
        )
        let result = try await fixture.engine.sendTurn(
            sessionId: session.id,
            context: fixture.context,
            text: "Chào bạn",
            presetId: .qaTutor,
            presetPrompt: StudyPromptPresetID.qaTutor.defaultPrompt,
            model: fixture.model,
            provider: fixture.provider
        )

        XCTAssertEqual(result.status, "done")
        XCTAssertEqual(result.text, "Xin chào từ ABook!")
        XCTAssertFalse(streamedDeltas.isEmpty, "Expected incremental streaming deltas over WKWebView bridge")

        // Verify real Keychain secret was injected natively by NetProxy and NEVER written into SQLite
        let requests = server.requests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].headers["authorization"], "Bearer sk-top-secret-keychain-only-987654")
        XCTAssertFalse(requests[0].body.contains("sk-top-secret-keychain-only-987654"))

        let dbBytes = try Data(contentsOf: fixture.engine.sqliteService.databaseURL)
        let dbString = String(bytes: dbBytes, encoding: .utf8) ?? ""
        XCTAssertFalse(dbString.contains("sk-top-secret-keychain-only-987654"))
    }

    func testRealWebViewToolCallingRoundtripReadsBookAndPresentsReplayIdempotentQuiz() async throws {
        let fixture = try await makeTestFixture()
        let quizObject: [String: Any] = [
            "quizId": "quiz-merge-1",
            "questions": [
                [
                    "id": "q1",
                    "question": "Độ phức tạp của Merge Sort là gì?",
                    "options": ["O(n log n)", "O(n^2)"],
                    "correctIndex": 0,
                    "explanation": "Theo Trang 1, Merge Sort có độ phức tạp O(n log n).",
                    "citation": "Trang 1",
                ],
            ],
        ]
        let quizArgsData = try JSONSerialization.data(withJSONObject: quizObject)
        let quizArgs = String(bytes: quizArgsData, encoding: .utf8) ?? "{}"
        server.enqueue(.toolCallThenAnswer(
            toolName: "study_present_quiz",
            argumentsJSON: quizArgs,
            finalText: "Tôi đã tạo câu hỏi trắc nghiệm cho bạn!"
        ))

        var presentedQuizzes: [StudyQuizPresentation] = []
        fixture.engine.onEvent = { event in
            if case let .quizPresented(_, _, _, quiz) = event {
                presentedQuizzes.append(quiz)
            }
        }

        let session = try await fixture.engine.createSession(
            context: fixture.context,
            title: "Ôn tập",
            presetId: .mcqQuiz,
            model: fixture.model
        )
        let result = try await fixture.engine.sendTurn(
            sessionId: session.id,
            context: fixture.context,
            text: "Tạo 1 câu trắc nghiệm",
            presetId: .mcqQuiz,
            presetPrompt: StudyPromptPresetID.mcqQuiz.defaultPrompt,
            model: fixture.model,
            provider: fixture.provider
        )

        XCTAssertEqual(result.status, "done")
        XCTAssertEqual(result.text, "Tôi đã tạo câu hỏi trắc nghiệm cho bạn!")
        XCTAssertEqual(presentedQuizzes.count, 1)
        XCTAssertEqual(presentedQuizzes[0].quizId, "quiz-merge-1")

        let transcript = try await fixture.engine.transcript(sessionId: session.id)
        XCTAssertEqual(transcript.quizzes.count, 1)
        XCTAssertTrue(transcript.items.contains { $0.kind == .assistant && $0.text.contains("trắc nghiệm") })
    }

    func testRealWebViewMidStreamStopCancelsNativeRequest() async throws {
        let fixture = try await makeTestFixture()
        server.enqueue(.hangAfterFirstChunk("Đoạn đầu đang stream..."))

        let session = try await fixture.engine.createSession(
            context: fixture.context,
            title: "Phiên Stop",
            presetId: .qaTutor,
            model: fixture.model
        )

        let turnTask = Task {
            try await fixture.engine.sendTurn(
                sessionId: session.id,
                context: fixture.context,
                text: "Hãy viết thật dài",
                presetId: .qaTutor,
                presetPrompt: "",
                model: fixture.model,
                provider: fixture.provider
            )
        }

        await server.waitForFirstChunkDelivered()
        await fixture.engine.stopActiveTurn(sessionId: session.id)
        _ = try? await turnTask.value

        // Give TCP close a brief moment to propagate to the loopback server
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(server.requests().count, 1)
        XCTAssertGreaterThanOrEqual(server.cancelledConnectionCount(), 1)
    }

    func testRealWebViewKillAndReopenReadOnlyNeverReplaysOldTurnOnFreshSend() async throws {
        let fixture = try await makeTestFixture()
        server.enqueue(.hangAfterFirstChunk("Đoạn dở dang trước khi tắt app"))

        let session = try await fixture.engine.createSession(
            context: fixture.context,
            title: "Phiên Recovery",
            presetId: .qaTutor,
            model: fixture.model
        )

        let dyingTurn = Task {
            try await fixture.engine.sendTurn(
                sessionId: session.id,
                context: fixture.context,
                text: "OLD_REQUEST_MUST_NEVER_REPLAY",
                presetId: .qaTutor,
                presetPrompt: "",
                model: fixture.model,
                provider: fixture.provider
            )
        }

        await server.waitForFirstChunkDelivered()
        XCTAssertEqual(server.requests().count, 1)

        // Simulate abrupt WebContent process loss and read-only reopen
        let reopened = try await fixture.engine.simulateProcessLossAndReopenReadOnly()
        _ = try? await dyingTurn.value

        XCTAssertTrue(reopened.interruptedIds.contains(session.id), "Interrupted session must be surfaced read-only")
        XCTAssertEqual(server.requests().count, 1, "Reopening read-only MUST NOT issue any provider request")

        // Enqueue response ONLY for the fresh user prompt; if old turn replayed, server would see 2+ new requests!
        server.enqueue(.streamChunks(["Câu trả lời mới sau khôi phục."], delayMs: 0))
        let freshResult = try await fixture.engine.sendTurn(
            sessionId: session.id,
            context: fixture.context,
            text: "FRESH_PROMPT_AFTER_KILL",
            presetId: .qaTutor,
            presetPrompt: "",
            model: fixture.model,
            provider: fixture.provider
        )

        XCTAssertEqual(freshResult.status, "done")
        XCTAssertEqual(freshResult.text, "Câu trả lời mới sau khôi phục.")
        let allRequests = server.requests()
        XCTAssertEqual(allRequests.count, 2, "Only 1 old request + 1 fresh request allowed; zero replay")
        XCTAssertTrue(allRequests[1].body.contains("FRESH_PROMPT_AFTER_KILL"))
    }

    func testRealWebViewRedirectToUnrelatedHostIsBlockedByNetProxy() async throws {
        try await redirectTargetServer.start()
        let fixture = try await makeTestFixture()
        server.enqueue(.redirect(location: "\(redirectTargetServer.baseURLString)/chat/completions"))

        let session = try await fixture.engine.createSession(
            context: fixture.context,
            title: "Phiên Redirect",
            presetId: .qaTutor,
            model: fixture.model
        )
        let result = try await fixture.engine.sendTurn(
            sessionId: session.id,
            context: fixture.context,
            text: "Kiểm tra redirect",
            presetId: .qaTutor,
            presetPrompt: "",
            model: fixture.model,
            provider: fixture.provider
        )

        XCTAssertNotEqual(result.status, "done")
        XCTAssertTrue(
            redirectTargetServer.requests().isEmpty,
            "NetProxy must block redirects before contacting target host"
        )
    }
}

// swiftlint:enable trailing_comma
