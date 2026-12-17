// swiftlint:disable switch_case_alignment
import Foundation

nonisolated enum SQLiteOpenMode: Sendable {
    case readOnly
    case readWrite
}

final nonisolated class SQLiteAuthorizerState: @unchecked Sendable {
    var allowNativeControl = false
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

// swiftlint:enable switch_case_alignment
