// swiftlint:disable trailing_comma
@testable import abook
import Foundation
import SQLite3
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

    func testSQLiteServiceEnforcesReadOnlyAuthorizerHostGenerationAndRollback() async throws {
        let dbURL = sessionsDir.appendingPathComponent("pi_sessions.sqlite")
        let service = SQLiteService(databaseURL: dbURL)

        // Host must advance generation; JS cannot advance generation on open
        await service.resetForNewGeneration(1)
        do {
            _ = try await service.handle(method: "open", params: ["generation": 99, "mode": "readWrite"])
            XCTFail("JS must not advance SQLite generation")
        } catch let error as SQLiteServiceError {
            XCTAssertEqual(error, .staleGeneration)
        }

        // Read-only open on absent DB returns exists: false and creates NO file
        let roMissing = try await service.handle(method: "open", params: ["generation": 1, "mode": "readOnly"])
        XCTAssertEqual((roMissing as? [String: Any])?["exists"] as? Bool, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dbURL.path))

        // Writable open ignores caller-supplied path and enforces authorizer rules
        let openParams: [String: Any] = ["generation": 1, "mode": "readWrite", "db": "../../escape.sqlite"]
        _ = try await service.handle(method: "open", params: openParams)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path))
        await assertForbiddenSQLRejected(on: service, generation: 1)

        let createSQL = "CREATE TABLE items (id INTEGER PRIMARY KEY, val TEXT)"
        _ = try await service.handle(method: "exec", params: ["generation": 1, "sql": createSQL])
        let beginRes = try await service.handle(method: "beginTx", params: ["generation": 1]) as? [String: Any]
        let txId = try XCTUnwrap(beginRes?["txId"] as? String)
        let insertParams: [String: Any] = [
            "generation": 1, "txId": txId, "sql": "INSERT INTO items (val) VALUES (?)", "params": ["uncommitted"],
        ]
        _ = try await service.handle(method: "run", params: insertParams)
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

        _ = try await service.handle(method: "open", params: ["generation": 2, "mode": "readOnly"])
        let rows = try await service.handle(
            method: "all",
            params: ["generation": 2, "sql": "SELECT val FROM items"]
        ) as? [[String: Any]]
        XCTAssertEqual(rows?.count, 0, "Uncommitted transaction must have been rolled back on engine loss")
        await service.close()
    }

    func testReadOnlyReopenWithLiveOpenWALDoesNotMutateSourceOrLeaveSnapshots() async throws {
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        let dbURL = sessionsDir.appendingPathComponent("live_wal.sqlite")
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        let shmURL = URL(fileURLWithPath: dbURL.path + "-shm")

        var writerDB: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(dbURL.path, &writerDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil),
            SQLITE_OK
        )
        defer { sqlite3_close(writerDB) }
        for sql in [
            "PRAGMA journal_mode=WAL;",
            "PRAGMA wal_autocheckpoint=0;",
            "CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT);",
            "INSERT INTO notes (body) VALUES ('committed-in-live-wal');",
        ] {
            XCTAssertEqual(sqlite3_exec(writerDB, sql, nil, nil, nil), SQLITE_OK, sql)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: walURL.path))

        let beforeDB = try Data(contentsOf: dbURL)
        let beforeWAL = try Data(contentsOf: walURL)
        let beforeSHM = try? Data(contentsOf: shmURL)

        let service = SQLiteService(databaseURL: dbURL)
        await service.resetForNewGeneration(1)
        _ = try await service.handle(method: "open", params: ["generation": 1, "mode": "readOnly"])
        let rows = try await service.handle(
            method: "all",
            params: ["generation": 1, "sql": "SELECT body FROM notes"]
        ) as? [[String: Any]]
        XCTAssertEqual(rows?.first?["body"] as? String, "committed-in-live-wal")
        await service.close()

        XCTAssertEqual(try Data(contentsOf: dbURL), beforeDB)
        XCTAssertEqual(try Data(contentsOf: walURL), beforeWAL)
        XCTAssertEqual(try? Data(contentsOf: shmURL), beforeSHM)
        let snapshotRoot = sessionsDir.appendingPathComponent(".ro-snapshots", isDirectory: true)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: snapshotRoot.path),
            "Read-only reopen must not leave orphan snapshots"
        )
    }
}

extension PiEngineCoreServicesTests {
    private func assertForbiddenSQLRejected(on service: SQLiteService, generation: Int) async {
        for forbiddenSQL in [
            "ATTACH DATABASE '/tmp/pwn.sqlite' AS pwn",
            "VACUUM INTO '/tmp/pwn.sqlite'",
            "BEGIN IMMEDIATE",
            "SAVEPOINT sp1",
            "SELECT load_extension('evil')",
            "PRAGMA user_version = 42",
            "PRAGMA schema_version = 9",
        ] {
            do {
                _ = try await service.handle(method: "exec", params: ["generation": generation, "sql": forbiddenSQL])
                XCTFail("Expected authorizer to deny: \(forbiddenSQL)")
            } catch {}
        }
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

    func testStudyToolServiceBindsSessionIsReplayIdempotentAndGuardsCorruptStore() throws {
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
        service1.arm(capability: capability, sessionId: 42, bookKey: "pdf:sample")

        // Mismatched sessionId must be rejected
        var wrongSessionParams = params
        wrongSessionParams["sessionId"] = 999
        let mismatch = try service1.handle(method: "study_present_quiz", params: wrongSessionParams)
        XCTAssertEqual(mismatch["error"] as? String, "session_mismatch")

        let first = try service1.handle(method: "study_present_quiz", params: params)
        XCTAssertEqual(first["presented"] as? Bool, true)
        XCTAssertEqual(first["duplicate"] as? Bool, false)
        XCTAssertEqual(service1.quizzes(forSessionId: 42).count, 1)

        // Reload fresh StudyToolService from disk -> replay is idempotent even if bookKey differs (sessionId-owned)
        let service2 = StudyToolService(sessionsDirectory: sessionsDir)
        service2.arm(capability: capability, sessionId: 42, bookKey: "")
        let replay = try service2.handle(method: "study_present_quiz", params: params)
        XCTAssertEqual(replay["presented"] as? Bool, true)
        XCTAssertEqual(replay["duplicate"] as? Bool, true)
        XCTAssertEqual(replay["quizId"] as? String, "quiz-ch1")

        // Conflicting reuse of same quizId with modified question MUST be rejected
        var tamperedQuestion = question
        tamperedQuestion["question"] = "Câu hỏi khác?"
        var conflictParams = params
        conflictParams["questions"] = [tamperedQuestion]
        let conflict = try service2.handle(method: "study_present_quiz", params: conflictParams)
        XCTAssertEqual(conflict["presented"] as? Bool, false)
        XCTAssertEqual(conflict["error"] as? String, "conflicting_quiz_id")

        // Cleanup by sessionId preserves in-memory state if atomic disk write fails, then succeeds on retry.
        let storeURL = sessionsDir.appendingPathComponent("presented_quizzes.json")
        let backupData = try Data(contentsOf: storeURL)
        try FileManager.default.removeItem(at: storeURL)
        try FileManager.default.createDirectory(at: storeURL, withIntermediateDirectories: true)
        XCTAssertThrowsError(try service2.deleteQuizzes(forSessionIds: [42]))
        XCTAssertEqual(service2.quizzes(forSessionId: 42).count, 1)
        try FileManager.default.removeItem(at: storeURL)
        try backupData.write(to: storeURL)

        try service2.deleteQuizzes(forSessionIds: [42])
        XCTAssertTrue(service2.quizzes(forSessionId: 42).isEmpty)

        // Corrupt quiz store throws on delete and refuses destructive overwrite on present
        let corrupt = Data("{bad-json".utf8)
        try corrupt.write(to: storeURL)
        XCTAssertThrowsError(try service2.deleteQuizzes(forSessionIds: [42]))
        let blocked = try service2.handle(method: "study_present_quiz", params: params)
        XCTAssertEqual(blocked["error"] as? String, "store_unreadable")
        XCTAssertEqual(try Data(contentsOf: storeURL), corrupt)
    }

    func testSecretStreamRedactorAndArmedProviderTransportPolicy() throws {
        var redactor = SecretStreamRedactor(secret: "sk-split-secret-9999")
        let fullPayload = Data("Tiếng Việt trước sk-split-secret-9999 và tiếng Việt sau.".utf8)
        var assembled = Data()
        var cursor = 0
        for cut in [5, 25, 34, fullPayload.count] {
            assembled.append(redactor.process(fullPayload[cursor ..< cut]))
            cursor = cut
        }
        assembled.append(redactor.finish())
        XCTAssertEqual(String(bytes: assembled, encoding: .utf8), "Tiếng Việt trước [REDACTED] và tiếng Việt sau.")

        let cap = TurnCapability(generation: 1, turnId: "t", providerId: "local", capabilityToken: "tok")
        let baseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:11434/v1"))
        let transport = ArmedProviderTransport(capability: cap, baseURL: baseURL, authHeaderStyle: .bearer, apiKey: "k")
        XCTAssertTrue(try transport
            .allows(targetURL: XCTUnwrap(URL(string: "http://127.0.0.1:11434/v1/chat/completions"))))
        for denied in [
            "http://127.0.0.1:11434/v2/chat",
            "http://127.0.0.1:11434/v1/../admin",
            "http://127.0.0.1:11434/v1/%2e%2e/admin",
            "http://user:pass@127.0.0.1:11434/v1/chat/completions",
            "https://evil.example.com/v1/chat/completions",
        ] {
            XCTAssertFalse(try transport.allows(targetURL: XCTUnwrap(URL(string: denied))))
        }

        // Keyless LAN provider skips Keychain reads completely during transport credential resolution
        let throwingStore = ThrowingKeyStore()
        let engine = PiEngine(
            bundleDirectory: tempDir,
            sessionsDirectory: sessionsDir,
            epubRepository: FileEPUBRepository(root: epubsRoot),
            pdfRepository: FilePDFRepository(root: pdfsRoot),
            keyStore: throwingStore
        )
        let keylessProvider = AIProviderConfig(
            id: "ollama-lan",
            name: "Ollama LAN",
            baseUrl: "http://127.0.0.1:11434",
            protocolType: .openAICompletions,
            models: [AIModelConfig(id: "llama3", name: "llama3")],
            isBuiltIn: false,
            requiresAPIKey: false,
            authHeaderStyle: .none
        )
        let (resolvedURL, resolvedKey) = try engine.resolveTransportCredentials(provider: keylessProvider)
        XCTAssertEqual(resolvedURL.absoluteString, "http://127.0.0.1:11434/v1")
        XCTAssertNil(resolvedKey)
        XCTAssertEqual(throwingStore.readCalls, 0)
    }

    func testBookToolServiceMultiBookScopingEnforcesBookIdAndAtomicPinning() async throws {
        let pdfAURL = tempDir.appendingPathComponent("alpha.pdf")
        let pdfBURL = tempDir.appendingPathComponent("beta.pdf")
        try PDFTestBuilder.writePDF(
            to: pdfAURL, title: "Alpha", pages: ["Alpha P1", "Alpha P2 secret"], outlineTitles: []
        )
        try PDFTestBuilder.writePDF(
            to: pdfBURL, title: "Beta", pages: ["Beta P1", "Beta P2 open"], outlineTitles: []
        )
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let stagedA = try pdfRepo.stageImport(from: pdfAURL)
        try pdfRepo.commitImport(stagedA)
        let stagedB = try pdfRepo.stageImport(from: pdfBURL)
        try pdfRepo.commitImport(stagedB)

        let service = BookToolService(
            epubRepository: FileEPUBRepository(root: epubsRoot),
            pdfRepository: pdfRepo
        )
        let cap = TurnCapability(generation: 1, turnId: "t-mb", providerId: "local", capabilityToken: "tok-mb")
        let capDict: [String: Any] = [
            "generation": 1, "turnId": "t-mb", "providerId": "local", "capabilityToken": "tok-mb",
        ]
        let ctxA = TurnBookContext(
            format: .pdf, slug: stagedA.book.id, importId: stagedA.book.importId.uuidString,
            spoilerGuardEnabled: true, maxAllowedUnit: 0, attachmentAlias: "b1", bookTitle: "Alpha"
        )
        let ctxB = TurnBookContext(
            format: .pdf, slug: stagedB.book.id, importId: stagedB.book.importId.uuidString,
            spoilerGuardEnabled: false, maxAllowedUnit: 0, attachmentAlias: "b2", bookTitle: "Beta"
        )
        try service.arm(capability: cap, contexts: [ctxA, ctxB])

        let omitted = try await service.handle(
            method: "book_read", params: ["capability": capDict, "unitIndex": 0]
        ) as? [String: Any]
        XCTAssertEqual(omitted?["error"] as? String, "book_id_required")
        for badId in ["b9", " "] {
            let res = try await service.handle(
                method: "book_read", params: ["capability": capDict, "bookId": badId, "unitIndex": 0]
            ) as? [String: Any]
            XCTAssertEqual(res?["error"] as? String, "unknown_book_id")
        }

        let blockedA = try await service.handle(
            method: "book_read", params: ["capability": capDict, "bookId": "b1", "unitIndex": 1]
        ) as? [String: Any]
        XCTAssertEqual(blockedA?["error"] as? String, "spoiler_blocked")
        let openB = try await service.handle(
            method: "book_read", params: ["capability": capDict, "bookId": "b2", "unitIndex": 1]
        ) as? [String: Any]
        XCTAssertTrue((openB?["text"] as? String)?.contains("Beta P2 open") == true)

        try service.arm(capability: cap, contexts: [ctxA])
        let blankSingle = try await service.handle(
            method: "book_read", params: ["capability": capDict, "bookId": " ", "unitIndex": 0]
        ) as? [String: Any]
        XCTAssertEqual(blankSingle?["error"] as? String, "unknown_book_id")

        // Atomic pinning: stale book #2 rejects the whole arm call
        let staleB = TurnBookContext(
            format: .pdf, slug: stagedB.book.id, importId: UUID().uuidString,
            spoilerGuardEnabled: false, maxAllowedUnit: 0, attachmentAlias: "b2", bookTitle: "Beta"
        )
        XCTAssertThrowsError(try service.arm(capability: cap, contexts: [ctxA, staleB])) { error in
            XCTAssertEqual(error as? BookToolError, .revisionMismatch)
        }
    }
}

private final class ThrowingKeyStore: APIKeyStore, @unchecked Sendable {
    enum StubError: Error { case denied }
    var readCalls = 0

    func readKey(forProvider providerId: String) throws -> String? {
        readCalls += 1
        throw StubError.denied
    }

    func saveKey(_ key: String, forProvider providerId: String) throws {}
    func deleteKey(forProvider providerId: String) throws {}
    func hasKey(forProvider providerId: String) -> Bool {
        false
    }
}

// swiftlint:enable trailing_comma
