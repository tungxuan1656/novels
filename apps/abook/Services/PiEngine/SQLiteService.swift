// swiftlint:disable switch_case_alignment trailing_comma
import Foundation
import SQLite3

/// Exclusive native owner of ABook's single fixed-path `pi-durable` SQLite database.
///
/// Security & durability guarantees:
/// - Always opens one fixed path (`databaseURL`); caller-supplied DB names/paths are ignored.
/// - Read-only mode (`mode: "readOnly"`) performs zero logical SQL writes and zero source-file mutations:
///   absent DB returns `exists: false` without creating files; checkpointed DB uses `immutable=1`; live-WAL DB
///   reads from a crash-cleanable app-owned `.ro-snapshots/` copy swept on every open/reset/close.
/// - Closing/resetting an already-open writable generation rolls back any uncommitted transaction and performs
///   standard `sqlite3_close_v2` close (which may checkpoint already-committed WAL frames; no new rows/migrations).
/// - Host-only generation authority: only `resetForNewGeneration` advances `currentGeneration`.
/// - `sqlite3_set_authorizer` blocks `ATTACH`, `DETACH`, `load_extension` (via `arg2`),
///   raw JS `SQLITE_TRANSACTION`/`SQLITE_SAVEPOINT`, disallowed pragmas, and `VACUUM INTO`.
/// - Generation-bound transaction tokens isolate multi-RPC transactions; engine loss rolls back
///   any open transaction cleanly.
@MainActor
final class SQLiteService {
    let databaseURL: URL
    private let connection: SQLiteEngineConnection

    init(databaseURL: URL? = nil) {
        let resolvedURL = databaseURL ?? AppPaths.piSessionsSQLiteURL()
        self.databaseURL = resolvedURL
        connection = SQLiteEngineConnection(databaseURL: resolvedURL)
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
                let mode = (params["mode"] as? String) == "readOnly" ? SQLiteOpenMode.readOnly : .readWrite
                let exists = try await connection.open(path: databaseURL, generation: generation, mode: mode)
                return ["ok": true, "exists": exists]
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
            case "exec", "run", "runCounted", "get", "all":
                return try await handleQuery(method: method, params: params, generation: generation, txId: txId)
            default:
                throw SQLiteServiceError.unknownMethod(method)
        }
    }

    private func handleQuery(
        method: String,
        params: [String: Any],
        generation: Int,
        txId: String?
    ) async throws -> Any? {
        let sql = params["sql"] as? String ?? ""
        if method == "exec" {
            try await connection.exec(sql: sql, generation: generation, txId: txId)
            return NSNull()
        }
        let values = try (params["params"] as? [Any] ?? []).map(SQLiteWireValue.init(bridged:))
        switch method {
            case "run":
                _ = try await connection.query(sql: sql, values: values, limit: 0, generation: generation, txId: txId)
                return NSNull()
            case "runCounted":
                return try await connection.runCounted(sql: sql, values: values, generation: generation, txId: txId)
            case "get":
                let rows = try await connection.query(
                    sql: sql,
                    values: values,
                    limit: 1,
                    generation: generation,
                    txId: txId
                )
                return rows.first?.mapValues(\.bridged) ?? NSNull()
            default:
                let rows = try await connection.query(
                    sql: sql,
                    values: values,
                    limit: nil,
                    generation: generation,
                    txId: txId
                )
                return rows.map { $0.mapValues(\.bridged) }
        }
    }

    func hasOpenTransactionForTesting() async -> Bool {
        await connection.hasOpenTransaction()
    }
}

private actor SQLiteEngineConnection {
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private let databaseURL: URL
    private let snapshotsRoot: URL
    private let authorizerState = SQLiteAuthorizerState()
    private var db: OpaquePointer?
    private var isReadOnlyHandle = false
    private var readOnlySnapshotDirectory: URL?
    private var currentGeneration: Int = 0
    private var activeTransaction: (generation: Int, txId: String)?
    private var txWaiters: [CheckedContinuation<Void, Error>] = []

    init(databaseURL: URL) {
        self.databaseURL = databaseURL
        snapshotsRoot = databaseURL.deletingLastPathComponent()
            .appendingPathComponent(".ro-snapshots", isDirectory: true)
    }

    func open(path url: URL, generation: Int, mode: SQLiteOpenMode) throws -> Bool {
        // Host-only generation authority: JS cannot advance currentGeneration.
        guard currentGeneration > 0, generation == currentGeneration else {
            throw SQLiteServiceError.staleGeneration
        }
        rollbackAndCloseCurrent(errorForWaiters: SQLiteServiceError.staleGeneration)

        if mode == .readOnly, !FileManager.default.fileExists(atPath: url.path) {
            return false
        }

        if mode == .readWrite {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let handle: OpaquePointer
        let usedQueryOnlyFallback: Bool
        if mode == .readOnly {
            (handle, usedQueryOnlyFallback) = try openReadOnlyHandle(for: url)
        } else {
            var rawHandle: OpaquePointer?
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
            guard sqlite3_open_v2(url.path, &rawHandle, flags, nil) == SQLITE_OK, let opened = rawHandle else {
                let message = rawHandle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open database"
                sqlite3_close_v2(rawHandle)
                throw SQLiteServiceError.sqlite(code: SQLITE_CANTOPEN, message: message)
            }
            handle = opened
            usedQueryOnlyFallback = false
        }

        sqlite3_busy_timeout(handle, 5000)
        authorizerState.isReadOnly = (mode == .readOnly)
        let contextPtr = Unmanaged.passUnretained(authorizerState).toOpaque()
        sqlite3_set_authorizer(handle, SQLiteAuthorizerPolicy.callback, contextPtr)

        if usedQueryOnlyFallback {
            do {
                try executeNativePragmas(["PRAGMA query_only = ON"], on: handle)
            } catch {
                if let snapDir = readOnlySnapshotDirectory {
                    readOnlySnapshotDirectory = nil
                    try? FileManager.default.removeItem(at: snapDir)
                }
                throw error
            }
        } else if mode == .readWrite {
            try executeNativePragmas([
                "PRAGMA journal_mode = WAL",
                "PRAGMA synchronous = NORMAL",
                "PRAGMA wal_autocheckpoint = 1000",
                "PRAGMA foreign_keys = ON",
            ], on: handle)
        }
        db = handle
        isReadOnlyHandle = (mode == .readOnly)
        return true
    }

    private func openReadOnlyHandle(for url: URL) throws -> (OpaquePointer, Bool) {
        let walPath = url.path + "-wal"
        let walSize = (try? FileManager.default.attributesOfItem(atPath: walPath)[.size] as? NSNumber)?.int64Value ?? 0
        let hasLiveWAL = walSize > 0

        if !hasLiveWAL {
            // Checkpointed DB without live WAL: immutable=1 avoids SQLITE_CANTOPEN (14) AND writes zero sidecars.
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "immutable", value: "1")]
            let uriString = components?.url?.absoluteString ?? url.absoluteString
            var handle: OpaquePointer?
            let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX
            guard sqlite3_open_v2(uriString, &handle, flags, nil) == SQLITE_OK, let handle else {
                let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open immutable database"
                sqlite3_close_v2(handle)
                throw SQLiteServiceError.sqlite(code: SQLITE_CANTOPEN, message: message)
            }
            return (handle, false)
        }

        // Live WAL exists: copy (main DB + -wal) into an app-owned `.ro-snapshots/` directory so SQLite can index
        // live WAL frames without mutating source files, and any crash-orphaned copy is deterministically swept on
        // the next open/reset/close (preserving physical deletion guarantees across process lifetimes).
        let fm = FileManager.default
        let snapDir = snapshotsRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: snapDir, withIntermediateDirectories: true)
        let snapDB = snapDir.appendingPathComponent(url.lastPathComponent)
        do {
            try fm.copyItem(at: url, to: snapDB)
            try fm.copyItem(at: URL(fileURLWithPath: walPath), to: URL(fileURLWithPath: snapDB.path + "-wal"))
        } catch {
            try? fm.removeItem(at: snapDir)
            throw error
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(snapDB.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open WAL snapshot"
            sqlite3_close_v2(handle)
            try? fm.removeItem(at: snapDir)
            throw SQLiteServiceError.sqlite(code: SQLITE_CANTOPEN, message: message)
        }
        readOnlySnapshotDirectory = snapDir
        return (handle, true)
    }

    private func executeNativePragmas(_ pragmas: [String], on handle: OpaquePointer) throws {
        try withNativeControl {
            for pragma in pragmas {
                guard sqlite3_exec(handle, pragma, nil, nil, nil) == SQLITE_OK else {
                    let code = sqlite3_errcode(handle)
                    let message = String(cString: sqlite3_errmsg(handle))
                    sqlite3_close_v2(handle)
                    throw SQLiteServiceError.sqlite(code: code, message: message)
                }
            }
        }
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
        guard !isReadOnlyHandle
        else { throw SQLiteServiceError.forbiddenSQL("Transactions forbidden in read-only mode") }
        guard generation == currentGeneration else { throw SQLiteServiceError.staleGeneration }
        try withNativeControl {
            guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else {
                throw sqliteError(db)
            }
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
        let status: Int32 = withNativeControl {
            sqlite3_exec(db, "COMMIT", nil, nil, nil)
        }
        activeTransaction = nil
        resumeAllWaiters()
        if status != SQLITE_OK {
            if sqlite3_get_autocommit(db) == 0 {
                withNativeControl {
                    _ = sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
                }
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
        let status: Int32 = withNativeControl {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
        }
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

    private func withNativeControl<T>(_ body: () throws -> T) rethrows -> T {
        authorizerState.allowNativeControl = true
        defer { authorizerState.allowNativeControl = false }
        return try body()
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
                withNativeControl {
                    _ = sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
                }
            }
            sqlite3_close_v2(handle)
            db = nil
            isReadOnlyHandle = false
        }
        readOnlySnapshotDirectory = nil
        try? FileManager.default.removeItem(at: snapshotsRoot)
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
                    row[name] = SQLiteWireValue(statement: statement, column: col)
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

    func sqliteError(_ db: OpaquePointer) -> SQLiteServiceError {
        .sqlite(code: sqlite3_errcode(db), message: String(cString: sqlite3_errmsg(db)))
    }
}

// swiftlint:enable switch_case_alignment trailing_comma
