import Foundation
import PDFKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Tracks active `.staging-*` and `.pins/*.pdf` paths in this process so teardown
/// and startup cleanup never disturb another window's active import or open reader.
nonisolated enum PDFTempRegistry {
    private static let lock = NSLock()
    private static var activePaths = Set<String>()

    static func register(_ url: URL) {
        lock.lock()
        activePaths.insert(url.standardizedFileURL.path)
        lock.unlock()
    }

    static func unregister(_ url: URL) {
        lock.lock()
        activePaths.remove(url.standardizedFileURL.path)
        lock.unlock()
    }

    static func isActive(_ url: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activePaths.contains(url.standardizedFileURL.path)
    }
}

/// Serializes PDF repository commits, deletes, and hard-link pin creation per storage root.
nonisolated enum PDFRootLockTable {
    private static let tableLock = NSLock()
    private static var locks: [String: NSLock] = [:]

    static func lock(for root: URL) -> NSLock {
        let key = root.standardizedFileURL.path
        tableLock.lock()
        defer { tableLock.unlock() }
        if let existing = locks[key] {
            return existing
        }
        let created = NSLock()
        locks[key] = created
        return created
    }
}

/// Retains a private same-volume hard link to an immutable `book.pdf` inode so an open reader
/// and any in-flight background search stay pinned to the exact same revision across overwrites or deletes.
final nonisolated class PinnedPDFHandle: @unchecked Sendable {
    let book: PDFBook
    let pinnedURL: URL

    init(book: PDFBook, pinnedURL: URL) {
        self.book = book
        self.pinnedURL = pinnedURL
        PDFTempRegistry.register(pinnedURL)
    }

    deinit {
        if FileManager.default.fileExists(atPath: pinnedURL.path) {
            try? FileManager.default.removeItem(at: pinnedURL)
        }
        PDFTempRegistry.unregister(pinnedURL)
    }
}

nonisolated enum ExistingPDFDestination: Equatable, Sendable {
    case none
    case valid(PDFBook)
    case corrupt(slug: String)
}

nonisolated struct StagedPDFImport: Equatable, Sendable {
    let book: PDFBook
    let stagingDirectory: URL
    let existingDestination: ExistingPDFDestination
}

nonisolated protocol PDFBookRepository: Sendable {
    func listBooks() throws -> [PDFBook]
    func book(slug: String) throws -> PDFBook?
    func openPinnedHandle(slug: String) throws -> PinnedPDFHandle
    func coverURL(for book: PDFBook) -> URL?
    func stageImport(from sourceURL: URL) throws -> StagedPDFImport
    func commitImport(_ staged: StagedPDFImport) throws
    func discardImport(_ staged: StagedPDFImport)
    func deleteBook(slug: String, expectedImportId: UUID?) throws
    func cleanupAbandonedTemporaryFiles()
}

nonisolated extension PDFBookRepository {
    func deleteBook(slug: String) throws {
        try deleteBook(slug: slug, expectedImportId: nil)
    }

    func cleanupAbandonedTemporaryFiles() {}

    @concurrent
    func listBooksInBackground() async throws -> [PDFBook] {
        try Task.checkCancellation()
        let books = try listBooks()
        try Task.checkCancellation()
        return books
    }
}

/// FileManager-backed repository storing local PDFs under `Application Support/abook/pdfs/<slug>/`.
nonisolated struct FilePDFRepository: PDFBookRepository, @unchecked Sendable {
    static let defaultMaxSourceBytes: UInt64 = 200 * 1024 * 1024
    static let maxCoverBytes: UInt64 = 5 * 1024 * 1024
    static let maxCoverDimension: CGFloat = 360
    static let maxOutlineDepth = 16
    static let maxOutlineItems = 5000

    let root: URL
    let fileManager: FileManager
    let maxSourceBytes: UInt64

    init(
        root: URL = AppPaths.pdfsRoot(),
        fileManager: FileManager = .default,
        maxSourceBytes: UInt64 = defaultMaxSourceBytes
    ) {
        self.root = root
        self.fileManager = fileManager
        self.maxSourceBytes = maxSourceBytes
    }

    func listBooks() throws -> [PDFBook] {
        guard fileManager.fileExists(atPath: root.path) else { return [] }
        let contents = try fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        )
        var books: [PDFBook] = []
        var seenIds = Set<String>()
        for folderURL in contents.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: folderURL.path, isDirectory: &isDir),
                  isDir.boolValue,
                  let book = validatedBook(at: folderURL),
                  seenIds.insert(book.id).inserted
            else { continue }
            books.append(book)
        }
        return books.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func book(slug: String) throws -> PDFBook? {
        guard SlugValidator.isValid(slug) else { throw PDFError.invalidSlug }
        let folder = root.appendingPathComponent(slug, isDirectory: true)
        return validatedBook(at: folder)
    }

    func openPinnedHandle(slug: String) throws -> PinnedPDFHandle {
        guard SlugValidator.isValid(slug) else { throw PDFError.invalidSlug }
        let lock = PDFRootLockTable.lock(for: root)
        lock.lock()
        defer { lock.unlock() }

        let folder = root.appendingPathComponent(slug, isDirectory: true)
        guard let book = validatedBook(at: folder) else {
            throw PDFError.bookNotFound(slug: slug)
        }
        let pdfURL = folder.appendingPathComponent("book.pdf", isDirectory: false)
        guard fileManager.fileExists(atPath: pdfURL.path) else {
            throw PDFError.bookNotFound(slug: slug)
        }
        let pinsDir = root.appendingPathComponent(".pins", isDirectory: true)
        try fileManager.createDirectory(at: pinsDir, withIntermediateDirectories: true)
        let pinURL = pinsDir.appendingPathComponent("\(UUID().uuidString).pdf", isDirectory: false)
        // Register before linking while holding the root lock so concurrent startup cleanup can never unlink it.
        PDFTempRegistry.register(pinURL)
        do {
            try fileManager.linkItem(at: pdfURL, to: pinURL)
        } catch {
            PDFTempRegistry.unregister(pinURL)
            throw PDFError.fileNotAccessible
        }
        return PinnedPDFHandle(book: book, pinnedURL: pinURL)
    }

    func coverURL(for book: PDFBook) -> URL? {
        guard SlugValidator.isValid(book.id), let coverFileName = book.coverFileName else { return nil }
        let url = root
            .appendingPathComponent(book.id, isDirectory: true)
            .appendingPathComponent(coverFileName, isDirectory: false)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func stageImport(from sourceURL: URL) throws -> StagedPDFImport {
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let stagingDir = root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        PDFTempRegistry.register(stagingDir)
        do {
            try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let stagedPDFURL = stagingDir.appendingPathComponent("book.pdf", isDirectory: false)
            try copySourceFile(from: sourceURL, to: stagedPDFURL)

            guard let document = PDFDocument(url: stagedPDFURL) else {
                throw PDFError.invalidPDF
            }
            if document.isLocked {
                throw PDFError.passwordProtected
            }
            guard document.pageCount > 0 else {
                throw PDFError.emptyDocument
            }

            let fallbackTitle = sourceURL.deletingPathExtension().lastPathComponent
            let title = resolvedTitle(document: document, fallbackTitle: fallbackTitle)
            let author = resolvedAuthor(document: document)
            let slug = resolvedSlug(title: title, fallbackTitle: fallbackTitle)
            let outline = extractOutline(from: document)
            let coverFileName = renderCoverIfPresent(document: document, into: stagingDir)

            let finalBook = PDFBook(
                id: slug,
                importId: UUID(),
                title: title,
                author: author,
                pageCount: document.pageCount,
                coverFileName: coverFileName,
                outline: outline,
                importedAt: Date()
            )
            let metadataData = try makeEncoder().encode(finalBook)
            let metadataURL = stagingDir.appendingPathComponent("metadata.json", isDirectory: false)
            try metadataData.write(to: metadataURL, options: .atomic)

            let lock = PDFRootLockTable.lock(for: root)
            lock.lock()
            let existing = inspectDestination(slug: finalBook.id)
            lock.unlock()

            return StagedPDFImport(
                book: finalBook,
                stagingDirectory: stagingDir,
                existingDestination: existing
            )
        } catch {
            try? fileManager.removeItem(at: stagingDir)
            PDFTempRegistry.unregister(stagingDir)
            throw error
        }
    }

    func commitImport(_ staged: StagedPDFImport) throws {
        guard SlugValidator.isValid(staged.book.id) else {
            discardImport(staged)
            throw PDFError.invalidSlug
        }
        guard fileManager.fileExists(atPath: staged.stagingDirectory.path) else {
            throw PDFError.saveFailed
        }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let lock = PDFRootLockTable.lock(for: root)
        lock.lock()
        defer { lock.unlock() }

        let destination = root.appendingPathComponent(staged.book.id, isDirectory: true)
        // swiftlint:disable switch_case_alignment
        switch staged.existingDestination {
            case .none:
                do {
                    try fileManager.moveItem(at: staged.stagingDirectory, to: destination)
                    PDFTempRegistry.unregister(staged.stagingDirectory)
                } catch {
                    discardImport(staged)
                    if fileManager.fileExists(atPath: destination.path) {
                        throw PDFError.destinationChanged
                    }
                    throw PDFError.saveFailed
                }
            case let .valid(expectedExisting):
                guard case let .valid(current) = inspectDestination(slug: staged.book.id),
                      current.importId == expectedExisting.importId
                else {
                    discardImport(staged)
                    throw PDFError.destinationChanged
                }
                try replaceDestination(destination, with: staged)
            case let .corrupt(expectedSlug):
                guard inspectDestination(slug: staged.book.id) == .corrupt(slug: expectedSlug) else {
                    discardImport(staged)
                    throw PDFError.destinationChanged
                }
                try replaceDestination(destination, with: staged)
        }
        // swiftlint:enable switch_case_alignment
    }

    func discardImport(_ staged: StagedPDFImport) {
        if fileManager.fileExists(atPath: staged.stagingDirectory.path) {
            try? fileManager.removeItem(at: staged.stagingDirectory)
        }
        PDFTempRegistry.unregister(staged.stagingDirectory)
    }

    func deleteBook(slug: String, expectedImportId: UUID? = nil) throws {
        guard SlugValidator.isValid(slug) else { throw PDFError.invalidSlug }
        let lock = PDFRootLockTable.lock(for: root)
        lock.lock()
        defer { lock.unlock() }

        let destination = root.appendingPathComponent(slug, isDirectory: true)
        guard fileManager.fileExists(atPath: destination.path) else {
            throw PDFError.bookNotFound(slug: slug)
        }
        if let expectedImportId {
            guard case let .valid(current) = inspectDestination(slug: slug),
                  current.importId == expectedImportId
            else {
                throw PDFError.destinationChanged
            }
        }
        try fileManager.removeItem(at: destination)
    }

    func cleanupAbandonedTemporaryFiles() {
        let lock = PDFRootLockTable.lock(for: root)
        lock.lock()
        defer { lock.unlock() }

        guard fileManager.fileExists(atPath: root.path) else { return }
        if let contents = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) {
            for url in contents where url.lastPathComponent.hasPrefix(".staging-") {
                guard !PDFTempRegistry.isActive(url) else { continue }
                try? fileManager.removeItem(at: url)
            }
        }
        let pinsDir = root.appendingPathComponent(".pins", isDirectory: true)
        if let pins = try? fileManager.contentsOfDirectory(at: pinsDir, includingPropertiesForKeys: nil, options: []) {
            for pinURL in pins {
                guard !PDFTempRegistry.isActive(pinURL) else { continue }
                try? fileManager.removeItem(at: pinURL)
            }
        }
    }
}
