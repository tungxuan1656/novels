// swiftlint:disable switch_case_alignment trailing_comma
import Foundation
import SQLite3

/// Exclusive native owner of ABook's single fixed-path `pi-durable` SQLite database.
///
/// Security & durability guarantees:
/// - Always opens one fixed path (`databaseURL`); caller-supplied DB names/paths are ignored.
/// - `sqlite3_set_authorizer` blocks `ATTACH`, `DETACH`, `load_extension`, disallowed pragmas, and `VACUUM INTO`.
/// - Generation-bound transaction tokens isolate multi-RPC transactions; unrelated operations wait until
/// commit/rollback.
/// - Engine termination or replacement rolls back any open transaction and closes the old handle before reopening.
@MainActor
final class SQLiteService {
    let databaseURL: URL
    private let connection = SQLiteEngineConnection()

    init(databaseURL: URL? = nil) {
        self.databaseURL = databaseURL ?? AppPaths.piSessionsSQLiteURL()
    }

    func resetForNewGeneration(_ newGeneration: Int) async {
        await connection.resetForNewGeneration(newGeneration)
    }

    func close() async {
        await connection.close()
    }

    func handle(method: String, params: [String: Any]) async throws -> Any? {
        guard let generation = params["generation"] as? Int else {
            throw SQLiteServiceError.staleGeneration
        }
        let txId = params["txId"] as? String
        switch method {
            case "open":
                try await connection.open(path: databaseURL, generation: generation)
                return ["ok": true]
            case "close":
                await connection.close(generation: generation)
                return ["ok": true]
            case "beginTx":
                let token = try await connection.beginTransaction(generation: generation)
                return ["txId": token]
            case "commitTx":
                guard let txId else { throw SQLiteServiceError.invalidTransaction }
                try await connection.commitTransaction(generation: generation, txId: txId)
                return ["ok": true]
            case "rollbackTx":
                guard let txId else { throw SQLiteServiceError.invalidTransaction }
                try await connection.rollbackTransaction(generation: generation, txId: txId)
                return ["ok": true]
            case "exec":
                let sql = params["sql"] as? String ?? ""
                try await connection.exec(sql: sql, generation: generation, txId: txId)
                return NSNull()
            case "run":
                let sql = params["sql"] as? String ?? ""
                let values = try (params["params"] as? [Any] ?? []).map(SQLiteWireValue.init(bridged:))
                _ = try await connection.query(sql: sql, values: values, limit: 0, generation: generation, txId: txId)
                return NSNull()
            case "runCounted":
                let sql = params["sql"] as? String ?? ""
                let values = try (params["params"] as? [Any] ?? []).map(SQLiteWireValue.init(bridged:))
                return try await connection.runCounted(sql: sql, values: values, generation: generation, txId: txId)
            case "get":
                let sql = params["sql"] as? String ?? ""
                let values = try (params["params"] as? [Any] ?? []).map(SQLiteWireValue.init(bridged:))
                let rows = try await connection.query(
                    sql: sql,
                    values: values,
                    limit: 1,
                    generation: generation,
                    txId: txId
                )
                return rows.first?.mapValues(\.bridged) ?? NSNull()
            case "all":
                let sql = params["sql"] as? String ?? ""
                let values = try (params["params"] as? [Any] ?? []).map(SQLiteWireValue.init(bridged:))
                let rows = try await connection.query(
                    sql: sql,
                    values: values,
                    limit: nil,
                    generation: generation,
                    txId: txId
                )
                return rows.map { $0.mapValues(\.bridged) }
            default:
                throw SQLiteServiceError.unknownMethod(method)
        }
    }

    func hasOpenTransactionForTesting() async -> Bool {
        await connection.hasOpenTransaction()
    }
}

private actor SQLiteEngineConnection {
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let allowedPragmas: Set<String> = [
        "journal_mode",
        "synchronous",
        "wal_autocheckpoint",
        "foreign_keys",
        "busy_timeout",
        "table_info",
        "table_list",
        "index_list",
        "index_info",
        "user_version",
        "schema_version",
        "quick_check",
        "integrity_check",
        "compile_options",
        "page_size",
        "cache_size",
    ]

    private var db: OpaquePointer?
    private var currentGeneration: Int = 0
    private var activeTransaction: (generation: Int, txId: String)?
    private var txWaiters: [CheckedContinuation<Void, Error>] = []

    func open(path url: URL, generation: Int) throws {
        guard generation >= currentGeneration else {
            throw SQLiteServiceError.staleGeneration
        }
        rollbackAndCloseCurrent(errorForWaiters: SQLiteServiceError.staleGeneration)
        currentGeneration = generation

        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open database"
            sqlite3_close_v2(handle)
            throw SQLiteServiceError.sqlite(code: SQLITE_CANTOPEN, message: message)
        }

        sqlite3_busy_timeout(handle, 5000)
        sqlite3_set_authorizer(handle, Self.authorizerCallback, nil)

        for pragma in [
            "PRAGMA journal_mode = WAL",
            "PRAGMA synchronous = NORMAL",
            "PRAGMA wal_autocheckpoint = 1000",
            "PRAGMA foreign_keys = ON",
        ] {
            guard sqlite3_exec(handle, pragma, nil, nil, nil) == SQLITE_OK else {
                let code = sqlite3_errcode(handle)
                let message = String(cString: sqlite3_errmsg(handle))
                sqlite3_close_v2(handle)
                throw SQLiteServiceError.sqlite(code: code, message: message)
            }
        }
        db = handle
    }

    func resetForNewGeneration(_ newGeneration: Int) {
        if newGeneration > currentGeneration {
            currentGeneration = newGeneration
        }
        rollbackAndCloseCurrent(errorForWaiters: SQLiteServiceError.staleGeneration)
    }

    func close(generation: Int? = nil) {
        if let generation, generation != currentGeneration {
            return
        }
        rollbackAndCloseCurrent(errorForWaiters: SQLiteServiceError.closed)
    }

    func hasOpenTransaction() -> Bool {
        if activeTransaction != nil {
            return true
        }
        guard let db else { return false }
        return sqlite3_get_autocommit(db) == 0
    }

    func beginTransaction(generation: Int) async throws -> String {
        try await waitForTransactionAccess(generation: generation, txId: nil)
        guard let db else { throw SQLiteServiceError.notOpen }
        guard generation == currentGeneration else { throw SQLiteServiceError.staleGeneration }
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else {
            throw sqliteError(db)
        }
        let txId = UUID().uuidString
        activeTransaction = (generation: generation, txId: txId)
        return txId
    }

    func commitTransaction(generation: Int, txId: String) throws {
        guard generation == currentGeneration else { throw SQLiteServiceError.staleGeneration }
        guard let active = activeTransaction, active.generation == generation, active.txId == txId else {
            throw SQLiteServiceError.invalidTransaction
        }
        guard let db else { throw SQLiteServiceError.notOpen }
        let status = sqlite3_exec(db, "COMMIT", nil, nil, nil)
        activeTransaction = nil
        resumeAllWaiters()
        if status != SQLITE_OK {
            if sqlite3_get_autocommit(db) == 0 {
                _ = sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            }
            throw sqliteError(db)
        }
    }

    func rollbackTransaction(generation: Int, txId: String) throws {
        guard generation == currentGeneration else { throw SQLiteServiceError.staleGeneration }
        guard let active = activeTransaction, active.generation == generation, active.txId == txId else {
            throw SQLiteServiceError.invalidTransaction
        }
        guard let db else { throw SQLiteServiceError.notOpen }
        let status = sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
        activeTransaction = nil
        resumeAllWaiters()
        if status != SQLITE_OK {
            throw sqliteError(db)
        }
    }

    func exec(sql: String, generation: Int, txId: String?) async throws {
        try validateNoForbiddenSyntax(sql)
        try await waitForTransactionAccess(generation: generation, txId: txId)
        guard let db else { throw SQLiteServiceError.notOpen }
        guard generation == currentGeneration else { throw SQLiteServiceError.staleGeneration }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw sqliteError(db)
        }
    }

    func runCounted(sql: String, values: [SQLiteWireValue], generation: Int, txId: String?) async throws -> Int {
        try validateNoForbiddenSyntax(sql)
        try await waitForTransactionAccess(generation: generation, txId: txId)
        guard let db else { throw SQLiteServiceError.notOpen }
        guard generation == currentGeneration else { throw SQLiteServiceError.staleGeneration }
        _ = try executePrepared(db: db, sql: sql, values: values, limit: 0)
        return Int(sqlite3_changes(db))
    }

    func query(
        sql: String,
        values: [SQLiteWireValue],
        limit: Int?,
        generation: Int,
        txId: String?
    ) async throws -> [[String: SQLiteWireValue]] {
        try validateNoForbiddenSyntax(sql)
        try await waitForTransactionAccess(generation: generation, txId: txId)
        guard let db else { throw SQLiteServiceError.notOpen }
        guard generation == currentGeneration else { throw SQLiteServiceError.staleGeneration }
        return try executePrepared(db: db, sql: sql, values: values, limit: limit)
    }

    private func waitForTransactionAccess(generation: Int, txId: String?) async throws {
        guard generation == currentGeneration else {
            throw SQLiteServiceError.staleGeneration
        }
        if let txId {
            guard let active = activeTransaction, active.generation == generation, active.txId == txId else {
                throw SQLiteServiceError.invalidTransaction
            }
            return
        }
        while activeTransaction != nil {
            try await withCheckedThrowingContinuation { continuation in
                txWaiters.append(continuation)
            }
            guard generation == currentGeneration else {
                throw SQLiteServiceError.staleGeneration
            }
        }
    }

    private func resumeAllWaiters() {
        let waiters = txWaiters
        txWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func rollbackAndCloseCurrent(errorForWaiters: Error) {
        if let handle = db {
            if sqlite3_get_autocommit(handle) == 0 {
                _ = sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
            }
            sqlite3_close_v2(handle)
            db = nil
        }
        activeTransaction = nil
        let waiters = txWaiters
        txWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(throwing: errorForWaiters)
        }
    }

    private func validateNoForbiddenSyntax(_ sql: String) throws {
        let upper = sql.uppercased()
        if upper.contains("VACUUM"), upper.contains("INTO") {
            throw SQLiteServiceError.forbiddenSQL("VACUUM INTO is forbidden")
        }
        if upper.contains("ATTACH"), upper.contains("DATABASE") {
            throw SQLiteServiceError.forbiddenSQL("ATTACH DATABASE is forbidden")
        }
    }
}

private extension SQLiteEngineConnection {
    func executePrepared(
        db: OpaquePointer,
        sql: String,
        values: [SQLiteWireValue],
        limit: Int?
    ) throws -> [[String: SQLiteWireValue]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw sqliteError(db)
        }
        defer { sqlite3_finalize(statement) }

        for (index, value) in values.enumerated() {
            let bindIndex = Int32(index + 1)
            let status: Int32 = switch value {
                case .null:
                    sqlite3_bind_null(statement, bindIndex)
                case let .integer(intVal):
                    sqlite3_bind_int64(statement, bindIndex, intVal)
                case let .real(doubleVal):
                    sqlite3_bind_double(statement, bindIndex, doubleVal)
                case let .text(stringVal):
                    sqlite3_bind_text(statement, bindIndex, stringVal, -1, Self.transient)
                case let .blob(dataVal):
                    dataVal.withUnsafeBytes { rawBuffer in
                        sqlite3_bind_blob(
                            statement,
                            bindIndex,
                            rawBuffer.baseAddress,
                            Int32(dataVal.count),
                            Self.transient
                        )
                    }
            }
            guard status == SQLITE_OK else {
                throw sqliteError(db)
            }
        }

        var rows: [[String: SQLiteWireValue]] = []
        let columnCount = sqlite3_column_count(statement)
        while true {
            let stepResult = sqlite3_step(statement)
            if stepResult == SQLITE_ROW {
                if let limit, limit == 0 {
                    continue
                }
                var row: [String: SQLiteWireValue] = [:]
                for col in 0 ..< columnCount {
                    guard let namePtr = sqlite3_column_name(statement, col) else { continue }
                    let name = String(cString: namePtr)
                    row[name] = readColumn(statement: statement, index: col)
                }
                rows.append(row)
                if let limit, rows.count >= limit {
                    break
                }
            } else if stepResult == SQLITE_DONE {
                break
            } else {
                throw sqliteError(db)
            }
        }
        return rows
    }

    func readColumn(statement: OpaquePointer, index: Int32) -> SQLiteWireValue {
        switch sqlite3_column_type(statement, index) {
            case SQLITE_NULL:
                return .null
            case SQLITE_INTEGER:
                return .integer(sqlite3_column_int64(statement, index))
            case SQLITE_FLOAT:
                return .real(sqlite3_column_double(statement, index))
            case SQLITE_TEXT:
                if let ptr = sqlite3_column_text(statement, index) {
                    return .text(String(cString: ptr))
                }
                return .text("")
            case SQLITE_BLOB:
                let length = Int(sqlite3_column_bytes(statement, index))
                if length > 0, let ptr = sqlite3_column_blob(statement, index) {
                    return .blob(Data(bytes: ptr, count: length))
                }
                return .blob(Data())
            default:
                return .null
        }
    }

    func sqliteError(_ db: OpaquePointer) -> SQLiteServiceError {
        .sqlite(code: sqlite3_errcode(db), message: String(cString: sqlite3_errmsg(db)))
    }

    static let authorizerCallback: @convention(c) (
        UnsafeMutableRawPointer?,
        Int32,
        UnsafePointer<CChar>?,
        UnsafePointer<CChar>?,
        UnsafePointer<CChar>?,
        UnsafePointer<CChar>?
    ) -> Int32 = { _, actionCode, arg1, _, _, _ in
        switch actionCode {
            case SQLITE_ATTACH, SQLITE_DETACH:
                return SQLITE_DENY
            case SQLITE_FUNCTION:
                if let arg1, String(cString: arg1).lowercased() == "load_extension" {
                    return SQLITE_DENY
                }
                return SQLITE_OK
            case SQLITE_PRAGMA:
                guard let arg1 else { return SQLITE_DENY }
                let pragmaName = String(cString: arg1).lowercased()
                return allowedPragmas.contains(pragmaName) ? SQLITE_OK : SQLITE_DENY
            default:
                return SQLITE_OK
        }
    }
}

// swiftlint:enable switch_case_alignment trailing_comma
