import Foundation

nonisolated struct AnnotationLocator: Equatable, Hashable, Sendable {
    let unitIndex: Int
    let utf16Start: Int
    let utf16Length: Int
    let witness: String
    let quote: String

    var utf16End: Int {
        utf16Start + utf16Length
    }
}

nonisolated struct BookAnnotation: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: UUID
    let unitIndex: Int
    let utf16Start: Int
    let utf16Length: Int
    let witness: String
    let quote: String
    var note: String?
    let createdAt: Date
    var updatedAt: Date

    var utf16End: Int {
        utf16Start + utf16Length
    }

    var trimmedNote: String? {
        guard let note else { return nil }
        let cleaned = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}

nonisolated struct BookAnnotationFile: Codable, Equatable, Sendable {
    static let currentVersion = 1

    let version: Int
    let importId: UUID
    var items: [BookAnnotation]
}

nonisolated enum HighlightUpsertResult: Equatable, Sendable {
    case created(BookAnnotation, all: [BookAnnotation])
    case existing(BookAnnotation, all: [BookAnnotation])
}

nonisolated enum AnnotationStoreError: Error, LocalizedError, Equatable {
    case invalidSlug
    case bookNotFound
    case revisionMismatch
    case corruptSidecar
    case unsupportedVersion
    case invalidLocator
    case overlappingHighlight
    case annotationNotFound
    case writeFailed

    var errorDescription: String? {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .invalidSlug, .bookNotFound:
                return String(
                    localized: "annotations.error.bookNotFound",
                    defaultValue: "Không tìm thấy sách trên máy."
                )
            case .revisionMismatch:
                return String(
                    localized: "annotations.error.revisionMismatch",
                    defaultValue: "Sách đã thay đổi phiên bản. Vui lòng mở lại sách từ Thư viện."
                )
            case .corruptSidecar, .unsupportedVersion:
                return String(
                    localized: "annotations.error.corruptSidecar",
                    defaultValue: "Tệp ghi chú bị lỗi hoặc không tương thích. Dữ liệu hiện có được giữ nguyên."
                )
            case .invalidLocator:
                return String(
                    localized: "annotations.error.invalidLocator",
                    defaultValue: "Không thể xác định vị trí đoạn văn đã chọn."
                )
            case .overlappingHighlight:
                return String(
                    localized: "annotations.error.overlapping",
                    defaultValue: "Đoạn này bị chồng lấn với đánh dấu đã có."
                )
            case .annotationNotFound:
                return String(
                    localized: "annotations.error.notFound",
                    defaultValue: "Đánh dấu này không còn tồn tại."
                )
            case .writeFailed:
                return String(
                    localized: "annotations.error.writeFailed",
                    defaultValue: "Không thể lưu ghi chú. Vui lòng thử lại."
                )
        }
        // swiftlint:enable switch_case_alignment
    }
}

nonisolated enum AnnotationMarkdownExporter {
    static func export(
        bookTitle: String,
        format: BookFormat,
        annotations: [BookAnnotation],
        unitTitleProvider: (Int) -> String
    ) -> String {
        let sorted = annotations.sorted {
            if $0.unitIndex != $1.unitIndex {
                return $0.unitIndex < $1.unitIndex
            }
            return $0.utf16Start < $1.utf16Start
        }
        var lines = ["# \(bookTitle.isEmpty ? "Sách" : bookTitle)"]
        var lastUnit: Int?
        for item in sorted {
            if lastUnit != item.unitIndex {
                lastUnit = item.unitIndex
                let unitTitle = unitTitleProvider(item.unitIndex).trimmingCharacters(in: .whitespacesAndNewlines)
                let fallback = format == .pdf ? "Trang \(item.unitIndex + 1)" : "Chương \(item.unitIndex + 1)"
                lines.append("")
                lines.append("## \(unitTitle.isEmpty ? fallback : unitTitle)")
            }
            lines.append("")
            let quotedLines = item.quote
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { "> \($0)" }
                .joined(separator: "\n")
            lines.append(quotedLines)
            if let note = item.trimmedNote {
                lines.append("")
                lines.append(note)
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
