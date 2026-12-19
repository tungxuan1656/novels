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
        let pdfRepo: FilePDFRepository
        let book: PDFBook
    }

    private func makeTestFixture() async throws -> E2EFixture {
        try await server.start()
        let bundleDir = try XCTUnwrap(PiEngine.defaultBundleDirectory(), "Missing pi-mobile bundle")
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
            maxAllowedUnit: 0,
            attachmentAlias: "b1"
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
        return E2EFixture(
            engine: created,
            provider: provider,
            model: model,
            context: context,
            keyStore: keyStore,
            pdfRepo: pdfRepo,
            book: staged.book
        )
    }

    func testRealWebViewToolCallingStreamingAndSecretIsolation() async throws {
        let fixture = try await makeTestFixture()
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.engine.sqliteService.databaseURL.path))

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
        let quizArgs = try String(bytes: JSONSerialization.data(withJSONObject: quizObject), encoding: .utf8) ?? "{}"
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
            context: fixture.context, title: "Ôn tập", presetId: .mcqQuiz, model: fixture.model
        )
        let result = try await fixture.engine.sendTurn(
            sessionId: session.id, context: fixture.context, text: "Đọc trang 1 và tạo câu trắc nghiệm",
            presetId: .mcqQuiz, presetPrompt: StudyPromptPresetID.mcqQuiz.defaultPrompt,
            model: fixture.model, provider: fixture.provider
        )
        XCTAssertEqual(result.status, "done")
        XCTAssertEqual(presentedQuizzes.count, 1)
        let requests = server.requests()
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].headers["authorization"], "Bearer \(Self.testSecret)")
        XCTAssertTrue(requests[1].body.contains("Merge Sort"))
        let savedTranscript = try await fixture.engine.transcript(sessionId: session.id)
        XCTAssertEqual(savedTranscript.quizzes.count, 1)

        let secretBytes = Data(Self.testSecret.utf8)
        let files = (try? FileManager.default.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil)) ??
            []
        for fileURL in files where !fileURL.hasDirectoryPath {
            XCTAssertNil(try Data(contentsOf: fileURL).range(of: secretBytes))
        }

        try await assertCorruptQuizPreflightAndLibraryDeletePreserveConversation(
            fixture: fixture,
            sessionId: session.id
        )
    }

    private func assertCorruptQuizPreflightAndLibraryDeletePreserveConversation(
        fixture: E2EFixture,
        sessionId: Int
    ) async throws {
        // 1) Corrupt quiz sidecar preflight must fail deletion before touching SQLite or corrupt bytes
        let quizStoreURL = sessionsDir.appendingPathComponent("presented_quizzes.json")
        let corruptBytes = Data("{corrupt-quiz-sidecar".utf8)
        try corruptBytes.write(to: quizStoreURL)
        do {
            try await fixture.engine.deleteSession(sessionId: sessionId)
            XCTFail("Expected deleteSession to fail when quiz sidecar is unreadable")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: quizStoreURL), corruptBytes)
        let transcriptAfterFailedDelete = try await fixture.engine.transcript(sessionId: sessionId)
        XCTAssertFalse(transcriptAfterFailedDelete.items.isEmpty)

        // 2) Deleting the attached book through LibraryViewModel removes the book but keeps the conversation
        let suiteName = "e2e-lib-delete-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let libraryVM = LibraryViewModel(
            epubRepository: FileEPUBRepository(root: epubsRoot),
            pdfRepository: fixture.pdfRepo,
            epubProgressStore: EPUBProgressStore(defaults: defaults),
            sessionCleanup: NoOpSessionCleanup(),
            notificationCenter: NotificationCenter()
        )
        await libraryVM.deletePDFConfirmed(fixture.book)
        XCTAssertNil(try fixture.pdfRepo.book(slug: fixture.book.id))
        let survivingSessions = try await fixture.engine.listSessions(bookKey: nil)
        XCTAssertTrue(survivingSessions.contains { $0.id == sessionId })
        let survivingTranscript = try await fixture.engine.transcript(sessionId: sessionId)
        XCTAssertFalse(survivingTranscript.items.isEmpty)
    }
}

@MainActor
private final class NoOpSessionCleanup: StudySessionCleanup {
    func reserveBookMutation(bookKey: String) -> Bool {
        true
    }

    func releaseBookMutation(bookKey: String) {}
    func invalidateActiveTurn(forBookKey bookKey: String) async {}
}

extension PiEngineWebViewE2ETests {
    private func simulateMidStreamTermination(
        fixture: E2EFixture,
        session: StudySessionSummary,
        prompt: String,
        partialText: String
    ) async -> PiOpenSnapshot? {
        server.enqueue(.hangAfterFirstChunk(partialText))
        let dyingTurn = Task {
            try await fixture.engine.sendTurn(
                sessionId: session.id,
                context: fixture.context,
                text: prompt,
                presetId: .qaTutor,
                presetPrompt: "",
                model: fixture.model,
                provider: fixture.provider
            )
        }
        let delivered = await server.waitForFirstChunkDelivered()
        XCTAssertTrue(delivered)
        // Delegate simulation: invokes production WKNavigationDelegate.webViewWebContentProcessDidTerminate.
        let reopened = await fixture.engine.triggerWebContentProcessTerminationForTesting()
        _ = try? await dyingTurn.value
        return reopened
    }

    func testRealWebViewTerminationDelegateSimulationRecoversReadOnlyAndProvesNonReplay() async throws {
        let fixture = try await makeTestFixture()
        let session = try await fixture.engine.createSession(
            context: fixture.context,
            title: "Phiên Recovery",
            presetId: .qaTutor,
            model: fixture.model
        )

        let reopened = await simulateMidStreamTermination(
            fixture: fixture,
            session: session,
            prompt: "OLD_REQUEST_MUST_NEVER_REPLAY",
            partialText: "Đoạn dở dang trước khi simulate termination"
        )
        XCTAssertTrue(reopened?.interruptedIds.contains(session.id) == true)
        XCTAssertEqual(server.requests().count, 1, "Termination recovery MUST NOT issue any provider request")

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

        // 2) Second simulated termination -> immediate Fresh Send (without prior Retry) sends ONLY its own request
        let reopened2 = await simulateMidStreamTermination(
            fixture: fixture,
            session: session,
            prompt: "SECOND_INTERRUPTED_PROMPT",
            partialText: "Đoạn dở dang lần 2"
        )
        XCTAssertTrue(reopened2?.interruptedIds.contains(session.id) == true)
        XCTAssertEqual(server.requests().count, 3)

        server.enqueue(.streamChunks(["Câu trả lời Fresh Send mới."], delayMs: 0))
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
        XCTAssertEqual(freshResult.text, "Câu trả lời Fresh Send mới.")
        XCTAssertEqual(server.requests().count, 4)
        XCTAssertTrue(server.requests()[3].body.contains("FRESH_FOLLOWUP_PROMPT"))
    }

    func testRealWebViewRedirectBlockedAndSplitReflectedSecretRedactedAcrossErrorAndStream() async throws {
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

        // 2) Upstream 401 reflecting Authorization header SPLIT across TCP chunks must produce a non-empty redacted
        // error
        server.enqueue(.splitErrorEchoingAuth(status: 401))
        let errRes = try await fixture.engine.sendTurn(
            sessionId: session.id,
            context: fixture.context,
            text: "Kiểm tra 401 split",
            presetId: .qaTutor,
            presetPrompt: "",
            model: fixture.model,
            provider: fixture.provider
        )
        XCTAssertNotEqual(errRes.status, "done")
        let errorText = try XCTUnwrap(errRes.error)
        XCTAssertFalse(errorText.isEmpty, "Expected non-empty error detail for 401")
        XCTAssertFalse(errorText.contains(Self.testSecret), "Split reflected secret must be redacted in JS error")

        // 3) Upstream 200 SSE stream reflecting Authorization header SPLIT across TCP chunks must be redacted before
        // JS/SQLite
        server.enqueue(.splitStreamEchoingAuth)
        let streamRes = try await fixture.engine.sendTurn(
            sessionId: session.id,
            context: fixture.context,
            text: "Kiểm tra 200 stream split",
            presetId: .qaTutor,
            presetPrompt: "",
            model: fixture.model,
            provider: fixture.provider
        )
        XCTAssertEqual(streamRes.status, "done")
        XCTAssertTrue(streamRes.text.contains("[REDACTED]"), "Expected [REDACTED] in reply, got: \(streamRes.text)")
        XCTAssertFalse(streamRes.text.contains(Self.testSecret), "Reflected secret must never appear in reply text")

        let secretBytes = Data(Self.testSecret.utf8)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: sessionsDir,
            includingPropertiesForKeys: nil
        )) ?? []
        for file in files {
            if let data = try? Data(contentsOf: file) {
                XCTAssertNil(data.range(of: secretBytes), "Secret bytes leaked into \(file.lastPathComponent)")
            }
        }
    }

    func testSessionDeletionPreflightsLessonStorePurgesBothSidecarsAndPreservesBookStudyLoop() async throws {
        let fixture = try await makeTestFixture()
        let session = try await fixture.engine.createSession(
            context: fixture.context, title: "Phiên Học Chủ Động", presetId: .guidedStudy, model: fixture.model
        )
        try await fixture.engine.renameSession(sessionId: session.id, title: "  Tên mới  ")
        let renamed = try await fixture.engine.listSessions()
        XCTAssertEqual(renamed.map(\.title), ["Tên mới"])
        enqueueQuizAndLessonTurn()
        let res = try await fixture.engine.sendTurn(
            sessionId: session.id, context: fixture.context, text: "Tạo quiz và lộ trình",
            presetId: .guidedStudy, presetPrompt: "", model: fixture.model, provider: fixture.provider
        )
        XCTAssertEqual(res.status, "done")
        let snap = try await fixture.engine.transcript(sessionId: session.id)
        XCTAssertEqual(snap.quizzes.count, 1)
        let proposal = try XCTUnwrap(snap.lessonProposals.first)

        let loopStore = StudyLoopStore(epubsRoot: epubsRoot, pdfsRoot: pdfsRoot)
        _ = try loopStore.saveProposal(
            proposal, format: .pdf, slug: fixture.book.id, expectedImportId: fixture.book.importId
        )

        let lessonsURL = sessionsDir.appendingPathComponent("presented_lessons.json")
        let validLessonsBytes = try Data(contentsOf: lessonsURL)
        try Data("{corrupt".utf8).write(to: lessonsURL, options: .atomic)
        do {
            try await fixture.engine.deleteSession(sessionId: session.id)
            XCTFail("Expected deleteSession to fail preflight on corrupt presented_lessons.json")
        } catch {}
        let remainingBeforeRestore = try await fixture.engine.listSessions().map(\.id)
        XCTAssertEqual(remainingBeforeRestore, [session.id])

        try validLessonsBytes.write(to: lessonsURL, options: .atomic)
        try await fixture.engine.deleteSession(sessionId: session.id)
        let remainingAfterDelete = try await fixture.engine.listSessions()
        XCTAssertTrue(remainingAfterDelete.isEmpty)
        XCTAssertTrue(fixture.engine.studyToolService.quizzes(forSessionId: session.id).isEmpty)
        XCTAssertTrue(fixture.engine.studyToolService.lessons(forSessionId: session.id).isEmpty)
        let survived = try loopStore.load(format: .pdf, slug: fixture.book.id, expectedImportId: fixture.book.importId)
        XCTAssertEqual(survived.lessons.count, 1)
        XCTAssertEqual(survived.practiceCards.count, 1)
    }

    private func enqueueQuizAndLessonTurn() {
        let quizJSON = """
        {"quizId":"q-purge-1","questions":[{"id":"q1","question":"Độ phức tạp?",\
        "options":["O(n)","O(n log n)"],"correctIndex":1,"explanation":"Merge Sort là O(n log n)."}]}
        """
        let lessonJSON = """
        {"proposalId":"prop-purge-1","goal":"Nắm độ phức tạp Merge Sort","steps":[\
        {"id":"s1","title":"Chia đôi","checkQuestion":"Chia mấy phần?","rationale":"2 phần.","unitIndex":0},\
        {"id":"s2","title":"Trộn","checkQuestion":"Chi phí trộn?","rationale":"O(n).","unitIndex":0}],\
        "practicePrompt":{"id":"p1","prompt":"Nếu chia 3 phần?","rationale":"Vẫn O(n log n).","unitIndex":0}}
        """
        server.enqueue(.toolCallsThenAnswer(
            calls: [
                .init(id: "call_q", name: "study_present_quiz", argumentsJSON: quizJSON),
                .init(id: "call_l", name: "study_propose_lesson", argumentsJSON: lessonJSON),
            ],
            finalText: "Đã tạo quiz và lộ trình học."
        ))
    }
}

// swiftlint:enable trailing_comma
