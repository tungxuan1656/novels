// swiftlint:disable switch_case_alignment trailing_comma
import Foundation
import SQLite3

nonisolated enum SQLiteOpenMode: Sendable {
    case readOnly
    case readWrite
}

final nonisolated class SQLiteAuthorizerState: @unchecked Sendable {
    var allowNativeControl = false
    var isReadOnly = false
}

nonisolated enum SQLiteAuthorizerPolicy {
    private static let inspectionPragmas: Set<String> = [
        "table_info",
        "table_list",
        "index_list",
        "index_info",
    ]
    private static let scalarReadOnlyPragmas: Set<String> = [
        "user_version",
        "schema_version",
        "quick_check",
        "integrity_check",
        "compile_options",
        "query_only",
    ]
    private static let nativeSetupPragmas: Set<String> = [
        "journal_mode",
        "synchronous",
        "wal_autocheckpoint",
        "foreign_keys",
        "busy_timeout",
        "page_size",
        "cache_size",
        "query_only",
    ]

    static let callback: @convention(c) (
        UnsafeMutableRawPointer?,
        Int32,
        UnsafePointer<CChar>?,
        UnsafePointer<CChar>?,
        UnsafePointer<CChar>?,
        UnsafePointer<CChar>?
    ) -> Int32 = { userData, actionCode, arg1, arg2, _, _ in
        let state = userData.map {
            Unmanaged<SQLiteAuthorizerState>.fromOpaque($0).takeUnretainedValue()
        }
        let allowNative = state?.allowNativeControl ?? false
        let readOnly = state?.isReadOnly ?? false
        switch actionCode {
            case SQLITE_ATTACH, SQLITE_DETACH:
                return SQLITE_DENY
            case SQLITE_TRANSACTION, SQLITE_SAVEPOINT:
                return allowNative ? SQLITE_OK : SQLITE_DENY
            case SQLITE_FUNCTION:
                if let arg2, String(cString: arg2).lowercased() == "load_extension" {
                    return SQLITE_DENY
                }
                return SQLITE_OK
            case SQLITE_PRAGMA:
                guard let arg1 else { return SQLITE_DENY }
                let pragmaName = String(cString: arg1).lowercased()
                if inspectionPragmas.contains(pragmaName) {
                    return SQLITE_OK
                }
                if scalarReadOnlyPragmas.contains(pragmaName), arg2 == nil {
                    return SQLITE_OK
                }
                if allowNative, nativeSetupPragmas.contains(pragmaName) {
                    return SQLITE_OK
                }
                return SQLITE_DENY
            case SQLITE_SELECT, SQLITE_READ:
                return SQLITE_OK
            default:
                return (readOnly && !allowNative) ? SQLITE_DENY : SQLITE_OK
        }
    }
}

nonisolated enum SQLiteServiceError: LocalizedError, Equatable {
    case closed
    case notOpen
    case staleGeneration
    case invalidTransaction
    case forbiddenSQL(String)
    case unsupportedValue(String)
    case unknownMethod(String)
    case sqlite(code: Int32, message: String)

    var errorDescription: String? {
        switch self {
            case .closed: "SQLite service closed"
            case .notOpen: "SQLite database is not open"
            case .staleGeneration: "SQLite request rejected from stale engine generation"
            case .invalidTransaction: "SQLite transaction token is missing or invalid"
            case let .forbiddenSQL(reason): "SQLite statement forbidden: \(reason)"
            case let .unsupportedValue(desc): "Unsupported SQLite value: \(desc)"
            case let .unknownMethod(method): "Unknown SQLite RPC method: \(method)"
            case let .sqlite(code, message): "SQLite error \(code): \(message)"
        }
    }
}

nonisolated enum SQLiteWireValue: Sendable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    private static let maxSafeInteger: Int64 = 9_007_199_254_740_991

    init(bridged value: Any) throws {
        switch value {
            case is NSNull:
                self = .null
            case let string as String:
                self = .text(string)
            case let number as NSNumber:
                let double = number.doubleValue
                let isFloat = CFNumberIsFloatType(number) && double.rounded() != double
                self = isFloat ? .real(double) : .integer(number.int64Value)
            case let tagged as [String: Any]:
                if let decimal = tagged["$bigint"] as? String, let integer = Int64(decimal) {
                    self = .integer(integer)
                } else if let base64 = tagged["$blob"] as? String, let data = Data(base64Encoded: base64) {
                    self = .blob(data)
                } else {
                    throw SQLiteServiceError.unsupportedValue(String(describing: value))
                }
            default:
                throw SQLiteServiceError.unsupportedValue(String(describing: value))
        }
    }

    init(statement: OpaquePointer, column index: Int32) {
        switch sqlite3_column_type(statement, index) {
            case SQLITE_NULL:
                self = .null
            case SQLITE_INTEGER:
                self = .integer(sqlite3_column_int64(statement, index))
            case SQLITE_FLOAT:
                self = .real(sqlite3_column_double(statement, index))
            case SQLITE_TEXT:
                if let ptr = sqlite3_column_text(statement, index) {
                    self = .text(String(cString: ptr))
                } else {
                    self = .text("")
                }
            case SQLITE_BLOB:
                let length = Int(sqlite3_column_bytes(statement, index))
                if length > 0, let ptr = sqlite3_column_blob(statement, index) {
                    self = .blob(Data(bytes: ptr, count: length))
                } else {
                    self = .blob(Data())
                }
            default:
                self = .null
        }
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    func bind(to statement: OpaquePointer, at bindIndex: Int32) -> Int32 {
        switch self {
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
    }

    var bridged: Any {
        switch self {
            case .null:
                return NSNull()
            case let .integer(integer):
                if abs(integer) <= Self.maxSafeInteger {
                    return NSNumber(value: integer)
                }
                return ["$bigint": String(integer)]
            case let .real(double):
                return NSNumber(value: double)
            case let .text(string):
                return string
            case let .blob(data):
                return ["$blob": data.base64EncodedString()]
        }
    }
}

// swiftlint:enable switch_case_alignment trailing_comma
