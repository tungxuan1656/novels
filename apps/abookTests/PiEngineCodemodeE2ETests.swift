// swiftlint:disable trailing_comma
@testable import abook
import Foundation
import XCTest

@MainActor
final class PiEngineCodemodeE2ETests: XCTestCase {
    private struct Fixture {
        let engine: PiEngine
        let provider: AIProviderConfig
        let model: ActiveModelSelection
        let context: TurnBookContext
    }

    private var tempDir: URL!
    private var epubsRoot: URL!
    private var pdfsRoot: URL!
    private var sessionsDir: URL!
    private var server: MockOpenAILoopbackServer!
    private var engine: PiEngine?

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pi-cm-e2e-\(UUID().uuidString)")
        epubsRoot = tempDir.appendingPathComponent("epubs", isDirectory: true)
        pdfsRoot = tempDir.appendingPathComponent("pdfs", isDirectory: true)
        sessionsDir = tempDir.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        server = MockOpenAILoopbackServer()
    }

    override func tearDown() async throws {
        await engine?.shutdown()
        engine = nil
        server?.stop()
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeFixture() async throws -> Fixture {
        try await server.start()
        let bundleDir = try XCTUnwrap(PiEngine.defaultBundleDirectory(), "Missing pi-mobile bundle")
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundleDir.appendingPathComponent("quickjs.wasm").path))

        let pdfURL = tempDir.appendingPathComponent("codemode-study.pdf")
        try PDFTestBuilder.writePDF(
            to: pdfURL,
            title: "Giáo Trình Thuật Toán",
            pages: [
                "Trang 1: Định lý cơ bản về độ phức tạp O(n log n) của Merge Sort.",
                "Trang 2: SECRET_FUTURE_CHAPTER_SPOILER_TEXT cần ẩn bởi Spoiler Guard.",
            ],
            outlineTitles: [("Chương 1: Merge Sort", 0), ("Chương 2: Đồ thị", 1)]
        )
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let staged = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(staged)

        let keyStore = InMemoryAPIKeyStore()
        try keyStore.saveKey("sk-cm-e2e-secret", forProvider: "mock-local")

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
        return Fixture(engine: created, provider: provider, model: model, context: context)
    }

    private func extractToolMessagesText(from body: String) throws -> String {
        let bodyData = try XCTUnwrap(body.data(using: .utf8))
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let messages = try XCTUnwrap(payload["messages"] as? [[String: Any]])
        return messages
            .filter { ($0["role"] as? String) == "tool" }
            .compactMap { msg -> String? in
                if let str = msg["content"] as? String {
                    return str
                }
                if let arr = msg["content"] as? [[String: Any]] {
                    return arr.compactMap { $0["text"] as? String }.joined(separator: "\n")
                }
                return nil
            }
            .joined(separator: "\n")
    }

    func testRealWebViewCodemodeExecutesParallelBookToolsAndRespectsSpoilerGuard() async throws {
        let fixture = try await makeFixture()
        let script = """
        const [search, p0, p1] = await Promise.all([
          tools.book_search({ query: "Merge Sort" }),
          tools.book_read({ unitIndex: 0 }),
          tools.book_read({ unitIndex: 1 }).catch((err) => ({ blocked: String(err.message || err) })),
        ]);
        const quizExposed = "study_present_quiz" in tools;
        return { search, p0, p1, quizExposed };
        """
        let argsData = try JSONSerialization.data(withJSONObject: ["code": script])
        let argsJSON = String(bytes: argsData, encoding: .utf8) ?? "{}"

        server.enqueue(.toolCallsThenAnswer(
            calls: [.init(id: "call_cm_wk", name: "codemode", argumentsJSON: argsJSON)],
            finalText: "Codemode trong WKWebView đã chạy song song và tuân thủ Spoiler Guard!"
        ))

        let session = try await fixture.engine.createSession(
            context: fixture.context,
            title: "Codemode WKWebView E2E",
            presetId: .qaTutor,
            model: fixture.model
        )
        let result = try await fixture.engine.sendTurn(
            sessionId: session.id,
            context: fixture.context,
            text: "Tìm và đọc trang 1 bằng codemode",
            presetId: .qaTutor,
            presetPrompt: StudyPromptPresetID.qaTutor.defaultPrompt,
            model: fixture.model,
            provider: fixture.provider
        )

        XCTAssertEqual(result.status, "done")
        XCTAssertEqual(result.text, "Codemode trong WKWebView đã chạy song song và tuân thủ Spoiler Guard!")

        let requests = server.requests()
        XCTAssertEqual(requests.count, 2)
        guard requests.count >= 2 else { return }

        // Parse ONLY `role: "tool"` messages so assertions cannot falsely match the assistant's script text.
        let toolText = try extractToolMessagesText(from: requests[1].body)
        XCTAssertTrue(
            toolText.contains("cơ bản về độ phức tạp O(n log n)"),
            "Actual Page 1 book_read text must appear in role:tool message; got: \(toolText)"
        )
        XCTAssertTrue(
            toolText.contains("【1/2】 Trang 1"),
            "Actual book_search match title must appear in role:tool message; got: \(toolText)"
        )
        XCTAssertTrue(
            toolText.contains("spoiler_blocked") && toolText.contains("\\\"maxAllowedUnit\\\":0"),
            "Next-page read inside codemode must report exact spoiler_blocked rejection; got: \(toolText)"
        )
        XCTAssertFalse(
            toolText.contains("SECRET_FUTURE_CHAPTER_SPOILER_TEXT"),
            "Uncommitted next-page text must NEVER leak through codemode"
        )
        XCTAssertTrue(
            toolText.contains("\"quizExposed\": false") || toolText.contains("\"quizExposed\":false"),
            "study_present_quiz must remain model-only outside codemode; got: \(toolText)"
        )
    }
}

// swiftlint:enable trailing_comma
