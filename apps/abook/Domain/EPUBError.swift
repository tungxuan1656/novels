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
    case destinationChanged
    case bookNotFound(slug: String)

    var userMessage: String {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .fileNotAccessible:
                return String(
                    localized: "epub.error.fileNotAccessible",
                    defaultValue: "Không thể đọc tệp EPUB đã chọn"
                )
            case .invalidArchive:
                return String(
                    localized: "epub.error.invalidArchive",
                    defaultValue: "Tệp EPUB không hợp lệ, không thể nhập"
                )
            case .archiveTooLarge:
                return String(
                    localized: "epub.error.archiveTooLarge",
                    defaultValue: "Tệp EPUB vượt quá giới hạn dung lượng (100 MB)"
                )
            case .unsafePath:
                return String(
                    localized: "epub.error.unsafePath",
                    defaultValue: "Tệp EPUB chứa đường dẫn không hợp lệ"
                )
            case .drmProtected:
                return String(
                    localized: "epub.error.drmProtected",
                    defaultValue: "Sách EPUB có bảo vệ DRM, không thể nhập"
                )
            case .missingOPF, .malformedOPF:
                return String(
                    localized: "epub.error.malformedOPF",
                    defaultValue: "Tệp EPUB không đúng cấu trúc, không thể nhập"
                )
            case .emptySpine:
                return String(
                    localized: "epub.error.emptySpine",
                    defaultValue: "Tệp EPUB không có nội dung đọc được"
                )
            case .invalidSlug, .saveFailed:
                return String(
                    localized: "epub.error.saveFailed",
                    defaultValue: "Không thể lưu sách EPUB"
                )
            case .destinationChanged:
                return String(
                    localized: "epub.error.destinationChanged",
                    defaultValue: "Thư viện đã thay đổi trong lúc nhập, vui lòng thử lại"
                )
            case .bookNotFound:
                return String(
                    localized: "common.bookNotFound",
                    defaultValue: "Không tìm thấy sách"
                )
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
            case .destinationChanged: return "destinationChanged"
            case .bookNotFound: return "bookNotFound"
        }
        // swiftlint:enable switch_case_alignment
    }
}
