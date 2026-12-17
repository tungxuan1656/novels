// swiftlint:disable trailing_comma
@testable import abook
import Foundation
import XCTest

@MainActor
final class PiEngineWebViewE2ETests: XCTestCase {
    private static let testSecret = "sk-top-secret-keychain-only-987654"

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
        try keyStore.saveKey(Self.testSecret, forProvider: "mock-local")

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

    func testRealWebViewIncrementalStreamingInjectsKeychainAuthAndNeverLeaksBytesToDisk() async throws {
        let fixture = try await makeTestFixture()
        // Fresh read-only open must not have created pi_sessions.sqlite yet!
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.engine.sqliteService.databaseURL.path))

        server.enqueue(.gatedStream(firstChunk: "Xin chào ", secondChunk: "từ ABook!"))

        var receivedBeforeRelease = ""
        fixture.engine.onEvent = { event in
            if case let .textDelta(_, _, _, delta) = event {
                receivedBeforeRelease += delta
            }
        }

        let session = try await fixture.engine.createSession(
            context: fixture.context,
            title: "Phiên Học 1",
            presetId: .qaTutor,
            model: fixture.model
        )
        let turnTask = Task {
            try await fixture.engine.sendTurn(
                sessionId: session.id,
                context: fixture.context,
                text: "Chào bạn",
                presetId: .qaTutor,
                presetPrompt: StudyPromptPresetID.qaTutor.defaultPrompt,
                model: fixture.model,
                provider: fixture.provider
            )
        }

        // Wait until chunk 1 arrives in Swift WHILE server is still holding chunk 2!
        let delivered = await server.waitForFirstChunkDelivered()
        XCTAssertTrue(delivered)
        for _ in 0 ..< 40 where receivedBeforeRelease.isEmpty {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(
            receivedBeforeRelease.contains("Xin chào"),
            "Expected incremental textDelta BEFORE server released chunk 2; got '\(receivedBeforeRelease)'"
        )
        server.releaseGatedChunk()

        let result = try await turnTask.value
        XCTAssertEqual(result.status, "done")
        XCTAssertEqual(result.text, "Xin chào từ ABook!")

        // Verify real Keychain secret was injected natively and NEVER appears as raw bytes in SQLite/WAL/SHM/JSON
        let requests = server.requests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].headers["authorization"], "Bearer \(Self.testSecret)")
        XCTAssertFalse(requests[0].body.contains(Self.testSecret))

        let secretBytes = Data(Self.testSecret.utf8)
        let files = (try? FileManager.default.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil)) ??
            []
        XCTAssertFalse(files.isEmpty)
        for fileURL in files {
            let raw = try Data(contentsOf: fileURL)
            XCTAssertNil(raw.range(of: secretBytes), "Secret bytes leaked into \(fileURL.lastPathComponent)")
        }
    }

    func testRealWebViewToolCallingReadsBookAndDeduplicatesRepeatedQuizPresentation() async throws {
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

        // Script a turn calling book_read + study_present_quiz TWICE with identical quizId
        server.enqueue(.toolCallsThenAnswer(
            calls: [
                .init(id: "call_read", name: "book_read", argumentsJSON: "{\"unitIndex\":0}"),
                .init(id: "call_quiz_1", name: "study_present_quiz", argumentsJSON: quizArgs),
                .init(id: "call_quiz_2", name: "study_present_quiz", argumentsJSON: quizArgs),
            ],
            finalText: "Tôi đã đọc Trang 1 và tạo câu hỏi trắc nghiệm!"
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
            text: "Đọc trang 1 và tạo câu trắc nghiệm",
            presetId: .mcqQuiz,
            presetPrompt: StudyPromptPresetID.mcqQuiz.defaultPrompt,
            model: fixture.model,
            provider: fixture.provider
        )

        XCTAssertEqual(result.status, "done")
        XCTAssertEqual(
            presentedQuizzes.count,
            1,
            "Duplicate quiz presentation must suppress redundant quiz_presented event"
        )
        XCTAssertEqual(presentedQuizzes[0].quizId, "quiz-merge-1")

        let requests = server.requests()
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(
            requests[1].body.contains("Merge Sort"),
            "Tool output from book_read must reach second turn request"
        )

        let transcript = try await fixture.engine.transcript(sessionId: session.id)
        XCTAssertEqual(transcript.quizzes.count, 1)
    }

    func testRealWebViewMidStreamStopCancelsNativeRequestAndRevisionFailureDoesNotWedgeSend() async throws {
        let fixture = try await makeTestFixture()

        let session = try await fixture.engine.createSession(
            context: fixture.context,
            title: "Phiên Stop",
            presetId: .qaTutor,
            model: fixture.model
        )

        // Failed arm due to revision mismatch must NOT wedge activeTurnId for subsequent turns
        let staleContext = TurnBookContext(
            format: fixture.context.format,
            slug: fixture.context.slug,
            importId: UUID().uuidString,
            spoilerGuardEnabled: true,
            maxAllowedUnit: 0
        )
        do {
            _ = try await fixture.engine.sendTurn(
                sessionId: session.id,
                context: staleContext,
                text: "Stale revision",
                presetId: .qaTutor,
                presetPrompt: "",
                model: fixture.model,
                provider: fixture.provider
            )
            XCTFail("Expected revisionMismatch")
        } catch let error as BookToolError {
            XCTAssertEqual(error, .revisionMismatch)
        }

        // Now send valid hanging turn and Stop mid-stream
        server.enqueue(.hangAfterFirstChunk("Đoạn đầu đang stream..."))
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

        let delivered = await server.waitForFirstChunkDelivered()
        XCTAssertTrue(delivered)
        await fixture.engine.stopActiveTurn(sessionId: session.id)
        _ = try? await turnTask.value

        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(server.requests().count, 1)
        XCTAssertGreaterThanOrEqual(server.cancelledConnectionCount(), 1)
    }
}

extension PiEngineWebViewE2ETests {
    func testRealWebViewTerminationDelegateRecoversReadOnlyAndProvesNonReplayOnFreshSendAndRetry() async throws {
        let fixture = try await makeTestFixture()
        server.enqueue(.hangAfterFirstChunk("Đoạn dở dang trước khi WebContent terminate"))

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

        let delivered = await server.waitForFirstChunkDelivered()
        XCTAssertTrue(delivered)
        XCTAssertEqual(server.requests().count, 1)

        // Invoke the exact production WKNavigationDelegate.webViewWebContentProcessDidTerminate callback
        let reopened = await fixture.engine.triggerWebContentProcessTerminationForTesting()
        _ = try? await dyingTurn.value

        XCTAssertTrue(reopened?.interruptedIds.contains(session.id) == true)
        XCTAssertEqual(
            server.requests().count,
            1,
            "Production termination recovery MUST NOT issue any provider request"
        )

        // 1) Explicit Retry (continueInterrupted: true) sends ONLY 1 request
        server.enqueue(.streamChunks(["Trả lời sau Retry."], delayMs: 0))
        let retryResult = try await fixture.engine.sendTurn(
            sessionId: session.id,
            context: fixture.context,
            text: nil,
            continueInterrupted: true,
            presetId: .qaTutor,
            presetPrompt: "",
            model: fixture.model,
            provider: fixture.provider
        )
        XCTAssertEqual(retryResult.status, "done")
        XCTAssertEqual(retryResult.text, "Trả lời sau Retry.")
        XCTAssertEqual(server.requests().count, 2)

        // 2) Fresh Send after recovery works cleanly and dispatches only its own request
        server.enqueue(.streamChunks(["Câu trả lời mới."], delayMs: 0))
        let freshResult = try await fixture.engine.sendTurn(
            sessionId: session.id,
            context: fixture.context,
            text: "FRESH_FOLLOWUP_PROMPT",
            presetId: .qaTutor,
            presetPrompt: "",
            model: fixture.model,
            provider: fixture.provider
        )
        XCTAssertEqual(freshResult.status, "done")
        XCTAssertEqual(freshResult.text, "Câu trả lời mới.")
        XCTAssertEqual(server.requests().count, 3)
        XCTAssertTrue(server.requests()[2].body.contains("FRESH_FOLLOWUP_PROMPT"))
    }

    func testRealWebViewRedirectBlockedAndReflectedErrorSecretRedacted() async throws {
        try await redirectTargetServer.start()
        let fixture = try await makeTestFixture()
        let session = try await fixture.engine.createSession(
            context: fixture.context,
            title: "Phiên Bảo Mật",
            presetId: .qaTutor,
            model: fixture.model
        )

        // 1) Redirect to unrelated host must be blocked
        server.enqueue(.redirect(location: "\(redirectTargetServer.baseURLString)/chat/completions"))
        let redirectRes = try await fixture.engine.sendTurn(
            sessionId: session.id,
            context: fixture.context,
            text: "Kiểm tra redirect",
            presetId: .qaTutor,
            presetPrompt: "",
            model: fixture.model,
            provider: fixture.provider
        )
        XCTAssertNotEqual(redirectRes.status, "done")
        XCTAssertTrue(redirectTargetServer.requests().isEmpty)

        // 2) Upstream 401 reflecting Authorization header must be redacted before reaching JS/error text
        server.enqueue(.errorEchoingAuth(status: 401))
        let errRes = try await fixture.engine.sendTurn(
            sessionId: session.id,
            context: fixture.context,
            text: "Kiểm tra 401",
            presetId: .qaTutor,
            presetPrompt: "",
            model: fixture.model,
            provider: fixture.provider
        )
        XCTAssertNotEqual(errRes.status, "done")
        XCTAssertFalse((errRes.error ?? "").contains(Self.testSecret), "Reflected secret must be redacted in JS error")
    }
}

// swiftlint:enable trailing_comma
