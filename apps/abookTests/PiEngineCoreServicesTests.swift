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

    func testBookToolServiceSearchBoundsScannedPDFAndDoesNotLeakOutOfBoundTextLayer() async throws {
        // Page 0 is scanned/empty, page 1 has text -> with maxAllowedUnit=0, search must report noExtractableText=true
        let mixedURL = tempDir.appendingPathComponent("mixed-scan.pdf")
        try PDFTestBuilder.writePDF(to: mixedURL, title: "Sách Scan Hỗn Hợp", pages: ["", "Trang sau có chữ bí mật"])
        let pdfRepo = FilePDFRepository(root: pdfsRoot)
        let staged = try pdfRepo.stageImport(from: mixedURL)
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
                spoilerGuardEnabled: true,
                maxAllowedUnit: 0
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

        let searchRes = try await service.handle(
            method: "book_search",
            params: ["capability": capDict, "query": "bí mật", "maxResults": 10]
        ) as? [String: Any]
        XCTAssertEqual((searchRes?["matches"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual(searchRes?["noExtractableText"] as? Bool, true)
    }

    func testStudyToolServiceBindsSessionIsReplayIdempotentAndCleansUpByBookKey() throws {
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

        // Reload fresh StudyToolService from disk -> replay is idempotent
        let service2 = StudyToolService(sessionsDirectory: sessionsDir)
        service2.arm(capability: capability, sessionId: 42, bookKey: "pdf:sample")
        let replay = try service2.handle(method: "study_present_quiz", params: params)
        XCTAssertEqual(replay["presented"] as? Bool, true)
        XCTAssertEqual(replay["duplicate"] as? Bool, true)

        // Conflicting reuse of same quizId with modified question MUST be rejected
        var tamperedQuestion = question
        tamperedQuestion["question"] = "Câu hỏi khác?"
        var conflictParams = params
        conflictParams["questions"] = [tamperedQuestion]
        let conflict = try service2.handle(method: "study_present_quiz", params: conflictParams)
        XCTAssertEqual(conflict["presented"] as? Bool, false)
        XCTAssertEqual(conflict["error"] as? String, "conflicting_quiz_id")

        // Cleanup by bookKey preserves in-memory state if atomic disk write fails, then succeeds on retry.
        let storeURL = sessionsDir.appendingPathComponent("presented_quizzes.json")
        let backupData = try Data(contentsOf: storeURL)
        try FileManager.default.removeItem(at: storeURL)
        try FileManager.default.createDirectory(at: storeURL, withIntermediateDirectories: true)
        XCTAssertThrowsError(try service2.deleteQuizzes(forBookKey: "pdf:sample"))
        XCTAssertEqual(
            service2.quizzes(forSessionId: 42).count,
            1,
            "Failed quiz deletion MUST NOT discard in-memory records before disk write succeeds"
        )
        try FileManager.default.removeItem(at: storeURL)
        try backupData.write(to: storeURL)

        try service2.deleteQuizzes(forBookKey: "pdf:sample")
        XCTAssertTrue(service2.quizzes(forSessionId: 42).isEmpty)
        let reloadedAfterDelete = StudyToolService(sessionsDirectory: sessionsDir)
        XCTAssertTrue(reloadedAfterDelete.quizzes(forSessionId: 42).isEmpty)
    }

    private func seedNotesDB(at dbURL: URL, bodies: [String]) async throws -> SQLiteService {
        let service = SQLiteService(databaseURL: dbURL)
        await service.resetForNewGeneration(1)
        _ = try await service.handle(method: "open", params: ["generation": 1, "mode": "readWrite"])
        let ver = try await service.handle(method: "all", params: ["generation": 1, "sql": "PRAGMA user_version"])
        XCTAssertEqual((ver as? [[String: Any]])?.count, 1)
        _ = try await service.handle(
            method: "exec",
            params: ["generation": 1, "sql": "CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT)"]
        )
        for body in bodies {
            _ = try await service.handle(
                method: "run",
                params: ["generation": 1, "sql": "INSERT INTO notes (body) VALUES (?)", "params": [body]]
            )
        }
        return service
    }

    func testSQLiteServiceReadOnlyWALReopenCheckpointed() async throws {
        let srcURL = sessionsDir.appendingPathComponent("wal_src.sqlite")
        let srcService = try await seedNotesDB(at: srcURL, bodies: ["checkpointed"])
        await srcService.close()

        // Explicitly checkpoint WAL into main DB file, then copy ONLY main DB (zero sidecars)
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(srcURL.path, &rawDB, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_wal_checkpoint_v2(rawDB, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil), SQLITE_OK)
        sqlite3_close_v2(rawDB)

        let dbURL = sessionsDir.appendingPathComponent("wal_checkpointed_only.sqlite")
        try FileManager.default.copyItem(at: srcURL, to: dbURL)
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        let shmURL = URL(fileURLWithPath: dbURL.path + "-shm")
        XCTAssertFalse(FileManager.default.fileExists(atPath: walURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shmURL.path))
        let bytesBefore = try Data(contentsOf: dbURL)

        let service = SQLiteService(databaseURL: dbURL)
        await service.resetForNewGeneration(2)
        let opened = try await service.handle(method: "open", params: ["generation": 2, "mode": "readOnly"])
        XCTAssertEqual((opened as? [String: Any])?["exists"] as? Bool, true)
        let rows = try await service.handle(method: "all", params: ["generation": 2, "sql": "SELECT body FROM notes"])
        XCTAssertEqual((rows as? [[String: Any]])?.first?["body"] as? String, "checkpointed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: walURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shmURL.path))
        XCTAssertEqual(try Data(contentsOf: dbURL), bytesBefore)
        await service.close()
    }

    func testSQLiteServiceReadOnlyLiveWALLeavesSourceUntouchedThroughClose() async throws {
        let dbURL = sessionsDir.appendingPathComponent("wal_live_src.sqlite")
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        let shmURL = URL(fileURLWithPath: dbURL.path + "-shm")
        let service = try await seedNotesDB(at: dbURL, bodies: ["checkpointed", "live-wal-row"])
        // Snapshot both live-WAL scenarios: (a) without -shm, (b) with -shm present
        for includeSHM in [false, true] {
            let snapDB = sessionsDir.appendingPathComponent("wal_live_\(includeSHM ? "shm" : "noshm").sqlite")
            let snapWAL = URL(fileURLWithPath: snapDB.path + "-wal")
            let snapSHM = URL(fileURLWithPath: snapDB.path + "-shm")
            try FileManager.default.copyItem(at: dbURL, to: snapDB)
            try FileManager.default.copyItem(at: walURL, to: snapWAL)
            if includeSHM, FileManager.default.fileExists(atPath: shmURL.path) {
                try FileManager.default.copyItem(at: shmURL, to: snapSHM)
            }
            let dbBefore = try Data(contentsOf: snapDB)
            let walBefore = try Data(contentsOf: snapWAL)
            let shmBefore = try? Data(contentsOf: snapSHM)

            let snapService = SQLiteService(databaseURL: snapDB)
            await snapService.resetForNewGeneration(1)
            _ = try await snapService.handle(method: "open", params: ["generation": 1, "mode": "readOnly"])
            let rows = try await snapService.handle(
                method: "all",
                params: ["generation": 1, "sql": "SELECT body FROM notes ORDER BY id ASC"]
            ) as? [[String: Any]]
            XCTAssertEqual(rows?.count, 2)
            XCTAssertEqual(rows?.last?["body"] as? String, "live-wal-row")
            do {
                _ = try await snapService.handle(
                    method: "run",
                    params: ["generation": 1, "sql": "INSERT INTO notes (body) VALUES (?)", "params": ["no"]]
                )
                XCTFail("Read-only handle must reject SQL writes")
            } catch {}
            await snapService.close()

            // Source DB, WAL, and SHM must be 100% byte-identical even AFTER close()
            XCTAssertEqual(try Data(contentsOf: snapDB), dbBefore)
            XCTAssertEqual(try Data(contentsOf: snapWAL), walBefore)
            XCTAssertEqual(try? Data(contentsOf: snapSHM), shmBefore)
        }

        let snapshotsRoot = sessionsDir.appendingPathComponent(".ro-snapshots", isDirectory: true)
        let orphanDir = snapshotsRoot.appendingPathComponent("killed-pid-orphan", isDirectory: true)
        try FileManager.default.createDirectory(at: orphanDir, withIntermediateDirectories: true)
        let orphanFile = orphanDir.appendingPathComponent("orphan.sqlite")
        try Data("ABOOK_PRIVATE_ORPHAN_TRANSCRIPT".utf8).write(to: orphanFile)
        let freshInstance = SQLiteService(databaseURL: dbURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: orphanDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: orphanDir.path) }
        do {
            try await freshInstance.purgeReadOnlySnapshots()
            XCTFail("Expected purgeReadOnlySnapshots to surface denied unlink error")
        } catch { XCTAssertTrue(FileManager.default.fileExists(atPath: orphanFile.path)) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: orphanDir.path)
        try await freshInstance.purgeReadOnlySnapshots()
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotsRoot.path))
        await service.close()
    }

    func testSecretStreamRedactorHandlesSplitKeyAndSplitUTF8Scalars() {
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
    }

    func testArmedProviderTransportCanonicalPathPolicyAndPromptPresetReset() throws {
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
            "http://127.0.0.1:9999/v1/chat/completions",
            "https://evil.example.com/v1/chat/completions",
        ] {
            XCTAssertFalse(try transport.allows(targetURL: XCTUnwrap(URL(string: denied))))
        }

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
