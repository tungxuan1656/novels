import Foundation

nonisolated enum EPUBError: Error, Equatable, Sendable {
    case fileNotAccessible
    case invalidArchive
    case archiveTooLarge
    case unsafePath
    case drmProtected
    case missingOPF
    case malformedOPF
    case emptySpine
    case invalidSlug
    case saveFailed
    case bookNotFound(slug: String)

    var userMessage: String {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .fileNotAccessible:
                return "Không thể đọc tệp EPUB đã chọn"
            case .invalidArchive:
                return "Tệp EPUB không hợp lệ, không thể nhập"
            case .archiveTooLarge:
                return "Tệp EPUB vượt quá giới hạn dung lượng (100 MB)"
            case .unsafePath:
                return "Tệp EPUB chứa đường dẫn không hợp lệ"
            case .drmProtected:
                return "Sách EPUB có bảo vệ DRM, không thể nhập"
            case .missingOPF, .malformedOPF:
                return "Tệp EPUB không đúng cấu trúc, không thể nhập"
            case .emptySpine:
                return "Tệp EPUB không có nội dung đọc được"
            case .invalidSlug, .saveFailed:
                return "Không thể lưu sách EPUB"
            case .bookNotFound:
                return "Không tìm thấy sách"
        }
        // swiftlint:enable switch_case_alignment
    }

    var diagnosticCode: String {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .fileNotAccessible: return "fileNotAccessible"
            case .invalidArchive: return "invalidArchive"
            case .archiveTooLarge: return "archiveTooLarge"
            case .unsafePath: return "unsafePath"
            case .drmProtected: return "drmProtected"
            case .missingOPF: return "missingOPF"
            case .malformedOPF: return "malformedOPF"
            case .emptySpine: return "emptySpine"
            case .invalidSlug: return "invalidSlug"
            case .saveFailed: return "saveFailed"
            case .bookNotFound: return "bookNotFound"
        }
        // swiftlint:enable switch_case_alignment
    }
}
