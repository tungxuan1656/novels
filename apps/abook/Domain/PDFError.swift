import Foundation

nonisolated enum PDFError: Error, Equatable, Sendable {
    case fileNotAccessible
    case invalidPDF
    case fileTooLarge
    case passwordProtected
    case emptyDocument
    case invalidSlug
    case saveFailed
    case destinationChanged
    case bookNotFound(slug: String)

    var userMessage: String {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .fileNotAccessible:
                return String(
                    localized: "pdf.error.fileNotAccessible",
                    defaultValue: "Không thể đọc tệp PDF đã chọn"
                )
            case .invalidPDF:
                return String(
                    localized: "pdf.error.invalidPDF",
                    defaultValue: "Tệp PDF không hợp lệ, không thể nhập"
                )
            case .fileTooLarge:
                return String(
                    localized: "pdf.error.fileTooLarge",
                    defaultValue: "Tệp PDF vượt quá giới hạn dung lượng (200 MB)"
                )
            case .passwordProtected:
                return String(
                    localized: "pdf.error.passwordProtected",
                    defaultValue: "Tệp PDF có mật khẩu bảo vệ, không thể nhập"
                )
            case .emptyDocument:
                return String(
                    localized: "pdf.error.emptyDocument",
                    defaultValue: "Tệp PDF không có trang đọc được"
                )
            case .invalidSlug, .saveFailed:
                return String(
                    localized: "pdf.error.saveFailed",
                    defaultValue: "Không thể lưu sách PDF"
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
            case .invalidPDF: return "invalidPDF"
            case .fileTooLarge: return "fileTooLarge"
            case .passwordProtected: return "passwordProtected"
            case .emptyDocument: return "emptyDocument"
            case .invalidSlug: return "invalidSlug"
            case .saveFailed: return "saveFailed"
            case .destinationChanged: return "destinationChanged"
            case .bookNotFound: return "bookNotFound"
        }
        // swiftlint:enable switch_case_alignment
    }
}
