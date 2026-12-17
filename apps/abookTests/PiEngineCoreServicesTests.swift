// swiftlint:disable trailing_comma
@testable import abook
import Foundation
import XCTest

@MainActor
final class PiEngineCoreServicesTests: XCTestCase {
    private var tempDir: URL!
    private var epubsRoot: URL!
    private var pdfsRoot: URL!
    private var sessionsDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pi-core-\(UUID().uuidString)")
        epubsRoot = tempDir.appendingPathComponent("epubs", isDirectory: true)
        pdfsRoot = tempDir.appendingPathComponent("pdfs", isDirectory: true)
        sessionsDir = tempDir.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testSQLiteServiceEnforcesFixedPathAuthorizerAndRollbackOnLostEngine() async throws {
        let dbURL = sessionsDir.appendingPathComponent("pi_sessions.sqlite")
        let service = SQLiteService(databaseURL: dbURL)

        // Open ignores any caller-supplied path and opens only the fixed databaseURL
        _ = try await service.handle(method: "open", params: ["generation": 1, "db": "../../escape.sqlite"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path))

        // Authorizer / syntax guard blocks ATTACH DATABASE and VACUUM INTO
        do {
            _ = try await service.handle(
                method: "exec",
                params: ["generation": 1, "sql": "ATTACH DATABASE '/tmp/pwn.sqlite' AS pwn"]
            )
            XCTFail("Expected ATTACH DATABASE to be rejected")
        } catch {
            // Expected
        }

        do {
            _ = try await service.handle(
                method: "exec",
                params: ["generation": 1, "sql": "VACUUM INTO '/tmp/pwn.sqlite'"]
            )
            XCTFail("Expected VACUUM INTO to be rejected")
        } catch {
            // Expected
        }

        // Create table and start an uncommitted transaction on generation 1
        _ = try await service.handle(
            method: "exec",
            params: ["generation": 1, "sql": "CREATE TABLE items (id INTEGER PRIMARY KEY, val TEXT)"]
        )
        let beginRes = try await service.handle(method: "beginTx", params: ["generation": 1]) as? [String: Any]
        let txId = try XCTUnwrap(beginRes?["txId"] as? String)
        _ = try await service.handle(
            method: "run",
            params: [
                "generation": 1,
                "txId": txId,
                "sql": "INSERT INTO items (val) VALUES (?)",
                "params": ["uncommitted"],
            ]
        )
        let hasOpenTx = await service.hasOpenTransactionForTesting()
        XCTAssertTrue(hasOpenTx)

        // Simulate lost engine -> generation 2 reset MUST roll back uncommitted row and reject stale generation
        await service.resetForNewGeneration(2)
        do {
            _ = try await service.handle(method: "commitTx", params: ["generation": 1, "txId": txId])
            XCTFail("Expected stale generation commit to fail")
        } catch let error as SQLiteServiceError {
            XCTAssertEqual(error, .staleGeneration)
        }

        _ = try await service.handle(method: "open", params: ["generation": 2])
        let rows = try await service.handle(
            method: "all",
            params: ["generation": 2, "sql": "SELECT val FROM items"]
        ) as? [[String: Any]]
        XCTAssertEqual(rows?.count, 0, "Uncommitted transaction must have been rolled back on engine loss")
        await service.close()
    }

    private struct SpoilerFixture {
        let pdfRepo: FilePDFRepository
        let pdfURL: URL
        let service: BookToolService
        let capability: TurnCapability
        let context: TurnBookContext
        let capDict: [String: Any]
    }

    private func makeSpoilerFixture() throws -> SpoilerFixture {
        let pdfURL = tempDir.appendingPathComponent("spoiler.pdf")
        try PDFTestBuilder.writePDF(
            to: pdfURL,
            title: "Sách Bí Mật",
            pages: [
                "Trang một giới thiệu nhân vật chính An.",
                "Trang hai kể về hành trình qua khu rừng.",
                "Trang ba tiết lộ bí mật cuối cùng: Kẻ phản diện là Minh.",
            ],
            outlineTitles: [
                ("Phần 1: Khởi đầu", 0),
                ("Phần 2: Khu rừng", 1),
                ("Phần 3: Cú twist cuối", 2),
            ]
        )
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let staged = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(staged)

        let service = BookToolService(epubRepository: FileEPUBRepository(root: epubsRoot), pdfRepository: pdfRepo)
        let capability = TurnCapability(generation: 1, turnId: "t1", providerId: "local", capabilityToken: "tok1")
        let context = TurnBookContext(
            format: .pdf,
            slug: staged.book.id,
            importId: staged.book.importId.uuidString,
            spoilerGuardEnabled: true,
            maxAllowedUnit: 0
        )
        try service.arm(capability: capability, context: context)
        let capDict: [String: Any] = [
            "generation": 1,
            "turnId": "t1",
            "providerId": "local",
            "capabilityToken": "tok1",
        ]
        return SpoilerFixture(
            pdfRepo: pdfRepo,
            pdfURL: pdfURL,
            service: service,
            capability: capability,
            context: context,
            capDict: capDict
        )
    }

    func testBookToolServiceEnforcesSpoilerGuardAcrossOutlineReadAndSearch() async throws {
        let fixture = try makeSpoilerFixture()

        let outline = try await fixture.service
            .handle(method: "book_outline", params: ["capability": fixture.capDict]) as? [String: Any]
        let outlineItems = try XCTUnwrap(outline?["items"] as? [[String: Any]])
        XCTAssertEqual(outlineItems.count, 1)
        XCTAssertEqual(outlineItems[0]["unitIndex"] as? Int, 0)

        let page0 = try await fixture.service.handle(
            method: "book_read",
            params: ["capability": fixture.capDict, "unitIndex": 0]
        ) as? [String: Any]
        XCTAssertTrue((page0?["text"] as? String ?? "").contains("An"))
        XCTAssertEqual(page0?["noExtractableText"] as? Bool, false)

        let page2 = try await fixture.service.handle(
            method: "book_read",
            params: ["capability": fixture.capDict, "unitIndex": 2]
        ) as? [String: Any]
        XCTAssertEqual(page2?["error"] as? String, "spoiler_blocked")
        XCTAssertEqual(page2?["maxAllowedUnit"] as? Int, 0)

        let searchBlocked = try await fixture.service.handle(
            method: "book_search",
            params: ["capability": fixture.capDict, "query": "Minh", "maxResults": 10]
        ) as? [String: Any]
        XCTAssertEqual((searchBlocked?["matches"] as? [[String: Any]])?.count, 0)

        let searchAllowed = try await fixture.service.handle(
            method: "book_search",
            params: ["capability": fixture.capDict, "query": "nhân vật chính", "maxResults": 10]
        ) as? [String: Any]
        XCTAssertEqual((searchAllowed?["matches"] as? [[String: Any]])?.count, 1)
    }

    func testBookToolServiceEnforcesPassageSelectionWitnessAndRevisionPin() throws {
        let fixture = try makeSpoilerFixture()

        XCTAssertEqual(
            fixture.service.validatePassageSelection(
                context: fixture.context,
                unitIndex: 2,
                selectedText: "Kẻ phản diện là Minh"
            ),
            .spoilerBlocked(maxAllowedUnit: 0)
        )
        XCTAssertEqual(
            fixture.service.validatePassageSelection(
                context: fixture.context,
                unitIndex: 0,
                selectedText: "văn bản bịa đặt"
            ),
            .witnessMismatch
        )
        XCTAssertEqual(
            fixture.service.validatePassageSelection(
                context: fixture.context,
                unitIndex: 0,
                selectedText: "nhân vật chính An"
            ),
            .allowed
        )

        let stagedV2 = try fixture.pdfRepo.stageImport(from: fixture.pdfURL)
        try fixture.pdfRepo.commitImport(stagedV2)
        XCTAssertThrowsError(try fixture.service.arm(
            capability: fixture.capability,
            context: fixture.context
        )) { error in
            XCTAssertEqual(error as? BookToolError, .revisionMismatch)
        }
    }

    func testBookToolServiceReportsNoExtractableTextOnScannedPDF() async throws {
        let scannedURL = tempDir.appendingPathComponent("scanned.pdf")
        try PDFTestBuilder.writePDF(to: scannedURL, title: "Sách Scan", pages: ["", ""])
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let staged = try pdfRepo.stageImport(from: scannedURL)
        try pdfRepo.commitImport(staged)

        let service = BookToolService(epubRepository: FileEPUBRepository(root: epubsRoot), pdfRepository: pdfRepo)
        let capability = TurnCapability(
            generation: 1,
            turnId: "t-scan",
            providerId: "local",
            capabilityToken: "tok-scan"
        )
        try service.arm(
            capability: capability,
            context: TurnBookContext(
                format: .pdf,
                slug: staged.book.id,
                importId: staged.book.importId.uuidString,
                spoilerGuardEnabled: false,
                maxAllowedUnit: 1
            )
        )
        let capDict: [String: Any] = [
            "generation": 1,
            "turnId": "t-scan",
            "providerId": "local",
            "capabilityToken": "tok-scan",
        ]
        let readRes = try await service.handle(
            method: "book_read",
            params: ["capability": capDict, "unitIndex": 0]
        ) as? [String: Any]
        XCTAssertEqual(readRes?["noExtractableText"] as? Bool, true)
    }

    func testStudyToolServiceIsReplayIdempotentPersistsAcrossReloadAndRejectsConflicts() throws {
        let capability = TurnCapability(generation: 1, turnId: "tq", providerId: "local", capabilityToken: "tokq")
        let capDict: [String: Any] = [
            "generation": 1,
            "turnId": "tq",
            "providerId": "local",
            "capabilityToken": "tokq",
        ]
        let question: [String: Any] = [
            "id": "q1",
            "question": "Nhân vật chính tên là gì?",
            "options": ["An", "Bình", "Cường"],
            "correctIndex": 0,
            "explanation": "Trang 1 giới thiệu nhân vật chính là An.",
            "citation": "Trang 1",
        ]
        let params: [String: Any] = [
            "capability": capDict,
            "sessionId": 42,
            "quizId": "quiz-ch1",
            "questions": [question],
        ]

        let service1 = StudyToolService(sessionsDirectory: sessionsDir)
        service1.arm(capability: capability)
        let first = try service1.handle(method: "study_present_quiz", params: params)
        XCTAssertEqual(first["presented"] as? Bool, true)
        XCTAssertEqual(first["duplicate"] as? Bool, false)
        XCTAssertEqual(service1.quizzes(forSessionId: 42).count, 1)

        // Reload fresh StudyToolService instance from disk -> replay same quizId is idempotent
        let service2 = StudyToolService(sessionsDirectory: sessionsDir)
        service2.arm(capability: capability)
        let replay = try service2.handle(method: "study_present_quiz", params: params)
        XCTAssertEqual(replay["presented"] as? Bool, true)
        XCTAssertEqual(replay["duplicate"] as? Bool, true)
        XCTAssertEqual(service2.quizzes(forSessionId: 42).count, 1)

        // Conflicting reuse of same quizId with modified question MUST be rejected
        var tamperedQuestion = question
        tamperedQuestion["question"] = "Câu hỏi khác?"
        var conflictParams = params
        conflictParams["questions"] = [tamperedQuestion]
        let conflict = try service2.handle(method: "study_present_quiz", params: conflictParams)
        XCTAssertEqual(conflict["presented"] as? Bool, false)
        XCTAssertEqual(conflict["error"] as? String, "conflicting_quiz_id")

        // Cleanup removes quizzes for deleted session
        try service2.deleteQuizzes(forSessionIds: [42])
        XCTAssertTrue(service2.quizzes(forSessionId: 42).isEmpty)
    }

    func testArmedProviderTransportOriginPolicyAndPromptPresetReset() throws {
        let cap = TurnCapability(generation: 1, turnId: "t", providerId: "local", capabilityToken: "tok")
        let transport = try ArmedProviderTransport(
            capability: cap,
            baseURL: XCTUnwrap(URL(string: "http://127.0.0.1:11434/v1")),
            authHeaderStyle: .bearer,
            apiKey: "secret-key"
        )
        XCTAssertTrue(try transport
            .allows(targetURL: XCTUnwrap(URL(string: "http://127.0.0.1:11434/v1/chat/completions"))))
        XCTAssertFalse(try transport.allows(targetURL: XCTUnwrap(URL(string: "http://127.0.0.1:11434/v2/chat"))))
        XCTAssertFalse(try transport
            .allows(targetURL: XCTUnwrap(URL(string: "http://127.0.0.1:9999/v1/chat/completions"))))
        XCTAssertFalse(try transport
            .allows(targetURL: XCTUnwrap(URL(string: "https://evil.example.com/v1/chat/completions"))))

        let suiteName = "pi-settings-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(userDefaults: defaults)
        XCTAssertEqual(settings.promptText(for: .qaTutor), StudyPromptPresetID.qaTutor.defaultPrompt)
        settings.setPromptText("Custom tutor prompt", for: .qaTutor)
        XCTAssertEqual(settings.promptText(for: .qaTutor), "Custom tutor prompt")
        settings.resetPrompt(for: .qaTutor)
        XCTAssertEqual(settings.promptText(for: .qaTutor), StudyPromptPresetID.qaTutor.defaultPrompt)
    }
}

// swiftlint:enable trailing_comma
