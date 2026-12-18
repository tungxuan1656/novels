import Foundation

enum StudyAttachmentStatus: Equatable {
    case none
    case live(attachment: BookAttachment, currentTitle: String)
    case staleRevision(attachment: BookAttachment, liveImportId: String, liveTitle: String)
    case missingBook(attachment: BookAttachment)
    case repositoryError(attachment: BookAttachment)

    var attachment: BookAttachment? {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .none: return nil
            case let .live(att, _): return att
            case let .staleRevision(att, _, _): return att
            case let .missingBook(att): return att
            case let .repositoryError(att): return att
        }
        // swiftlint:enable switch_case_alignment
    }

    var isReadOnly: Bool {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .none, .live: return false
            case .staleRevision, .missingBook, .repositoryError: return true
        }
        // swiftlint:enable switch_case_alignment
    }
}

enum PendingAttachmentMutation: Equatable {
    case detach(BookAttachment)
    case upgradeRevision(attachment: BookAttachment, liveImportId: String, liveTitle: String)
}

@MainActor
enum StudyAttachmentResolver {
    static func resolveStatus(
        for attachment: BookAttachment?,
        epubRepository: any EPUBBookRepository,
        pdfRepository: any PDFBookRepository
    ) -> StudyAttachmentStatus {
        guard let attachment else { return .none }
        guard let format = attachment.format, let slug = attachment.slug else {
            return .missingBook(attachment: attachment)
        }
        // swiftlint:disable switch_case_alignment
        switch format {
            case .epub:
                do {
                    guard let live = try epubRepository.book(slug: slug) else {
                        return .missingBook(attachment: attachment)
                    }
                    if live.importId.uuidString == attachment.importId {
                        return .live(attachment: attachment, currentTitle: live.title)
                    }
                    return .staleRevision(
                        attachment: attachment,
                        liveImportId: live.importId.uuidString,
                        liveTitle: live.title
                    )
                } catch {
                    return .repositoryError(attachment: attachment)
                }
            case .pdf:
                do {
                    guard let live = try pdfRepository.book(slug: slug) else {
                        return .missingBook(attachment: attachment)
                    }
                    if live.importId.uuidString == attachment.importId {
                        return .live(attachment: attachment, currentTitle: live.title)
                    }
                    return .staleRevision(
                        attachment: attachment,
                        liveImportId: live.importId.uuidString,
                        liveTitle: live.title
                    )
                } catch {
                    return .repositoryError(attachment: attachment)
                }
        }
        // swiftlint:enable switch_case_alignment
    }

    static func resolveCommittedUnit(
        for attachment: BookAttachment,
        epubRepository: any EPUBBookRepository,
        pdfRepository: any PDFBookRepository,
        progressStore: EPUBProgressStore
    ) -> Int {
        guard let format = attachment.format, let slug = attachment.slug else { return 0 }
        // swiftlint:disable switch_case_alignment
        switch format {
            case .epub:
                guard let book = try? epubRepository.book(slug: slug),
                      book.importId.uuidString == attachment.importId
                else { return 0 }
                return max(0, progressStore.position(for: book)?.spineIndex ?? 0)
            case .pdf:
                guard let book = try? pdfRepository.book(slug: slug),
                      book.importId.uuidString == attachment.importId
                else { return 0 }
                return max(0, progressStore.pdfPosition(for: book)?.pageIndex ?? 0)
        }
        // swiftlint:enable switch_case_alignment
    }

    static func makeLiveTurnContext(
        for attachment: BookAttachment,
        spoilerGuardEnabled: Bool,
        committedUnit: Int
    ) -> TurnBookContext? {
        guard let format = attachment.format, let slug = attachment.slug else { return nil }
        return TurnBookContext(
            format: format,
            slug: slug,
            importId: attachment.importId,
            spoilerGuardEnabled: spoilerGuardEnabled,
            maxAllowedUnit: max(0, committedUnit),
            attachmentAlias: attachment.alias
        )
    }
}
