// swiftlint:disable trailing_comma
import Foundation

/// Verified source reference derived strictly from native tool outputs or vetted `"Hỏi AI"` passages.
nonisolated struct StudySourceReference: Codable, Equatable, Hashable, Identifiable, Sendable {
    let bookKey: String
    let importId: String
    let unitIndex: Int
    let title: String?
    let bookTitle: String?
    let format: BookFormat?

    var id: String {
        "\(bookKey)|\(importId)|\(unitIndex)"
    }

    var resolvedFormat: BookFormat? {
        if let format {
            return format
        }
        if bookKey.hasPrefix("epub:") {
            return .epub
        }
        if bookKey.hasPrefix("pdf:") {
            return .pdf
        }
        return nil
    }

    var slug: String? {
        guard let colon = bookKey.firstIndex(of: ":") else { return nil }
        let raw = String(bookKey[bookKey.index(after: colon)...])
        return raw.isEmpty ? nil : raw
    }

    func toEngineDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "bookKey": bookKey,
            "importId": importId,
            "unitIndex": unitIndex,
        ]
        if let title, !title.isEmpty {
            dict["title"] = title
        }
        if let bookTitle, !bookTitle.isEmpty {
            dict["bookTitle"] = bookTitle
        }
        if let fmt = resolvedFormat {
            dict["format"] = fmt.rawValue
        }
        return dict
    }
}

/// Exact-revision transient source peek request (never mutates committed reading progress or `activeSession`).
nonisolated struct StudySourcePeekRequest: Equatable, Hashable, Identifiable, Sendable {
    let id = UUID()
    let source: StudySourceReference
    let format: BookFormat
    let slug: String
    let importId: UUID
    let unitIndex: Int
}

nonisolated enum StudyAttachmentMutationAction: Equatable, Sendable {
    case attach(context: TurnBookContext, title: String)
    case detach(alias: String)
    case upgradeRevision(alias: String, newImportId: String, newTitle: String, spoilerGuardEnabled: Bool)
    case setSpoilerGuard(alias: String, expectedEnabled: Bool, enabled: Bool)

    func toEngineDictionary() -> [String: Any] {
        // swiftlint:disable switch_case_alignment
        switch self {
            case let .attach(context, title):
                return [
                    "type": "attach",
                    "bookKey": context.bookKey,
                    "importId": context.importId,
                    "title": title,
                    "spoilerGuardEnabled": context.spoilerGuardEnabled,
                ]
            case let .detach(alias):
                return ["type": "detach", "alias": alias]
            case let .upgradeRevision(alias, newImportId, newTitle, spoilerGuardEnabled):
                return [
                    "type": "upgradeRevision",
                    "alias": alias,
                    "importId": newImportId,
                    "title": newTitle,
                    "spoilerGuardEnabled": spoilerGuardEnabled,
                ]
            case let .setSpoilerGuard(alias, expectedEnabled, enabled):
                return [
                    "type": "setSpoilerGuard",
                    "alias": alias,
                    "expectedSpoilerGuardEnabled": expectedEnabled,
                    "spoilerGuardEnabled": enabled,
                ]
        }
        // swiftlint:enable switch_case_alignment
    }
}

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

    var displayTitle: String {
        // swiftlint:disable switch_case_alignment
        switch self {
            case .none:
                return ""
            case let .live(att, currentTitle):
                return currentTitle.isEmpty ? att.title : currentTitle
            case let .staleRevision(att, _, liveTitle):
                return liveTitle.isEmpty ? att.title : liveTitle
            case let .missingBook(att), let .repositoryError(att):
                return att.title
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
        committedUnit: Int,
        bookTitle: String? = nil
    ) -> TurnBookContext? {
        guard let format = attachment.format, let slug = attachment.slug else { return nil }
        let resolvedTitle = (bookTitle?.isEmpty == false) ? (bookTitle ?? attachment.title) : attachment.title
        return TurnBookContext(
            format: format,
            slug: slug,
            importId: attachment.importId,
            spoilerGuardEnabled: spoilerGuardEnabled,
            maxAllowedUnit: max(0, committedUnit),
            attachmentAlias: attachment.alias,
            bookTitle: resolvedTitle
        )
    }

    /// Resolves an exact-revision source jump (never substitutes a newer revision).
    /// Detached books remain jumpable as long as the exact `importId` is still live in the library.
    static func resolveSourceJump(
        for source: StudySourceReference,
        epubRepository: any EPUBBookRepository,
        pdfRepository: any PDFBookRepository
    ) -> StudySourcePeekRequest? {
        guard source.unitIndex >= 0,
              let format = source.resolvedFormat,
              let slug = source.slug,
              let importId = UUID(uuidString: source.importId)
        else {
            return nil
        }
        // swiftlint:disable switch_case_alignment
        switch format {
            case .epub:
                guard let book = try? epubRepository.book(slug: slug),
                      book.importId == importId,
                      book.spine.indices.contains(source.unitIndex)
                else {
                    return nil
                }
            case .pdf:
                guard let book = try? pdfRepository.book(slug: slug),
                      book.importId == importId,
                      source.unitIndex < book.pageCount
                else {
                    return nil
                }
        }
        // swiftlint:enable switch_case_alignment
        return StudySourcePeekRequest(
            source: source,
            format: format,
            slug: slug,
            importId: importId,
            unitIndex: source.unitIndex
        )
    }
}

// swiftlint:enable trailing_comma
