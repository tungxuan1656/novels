import Foundation

enum BookRepositoryError: Error, Equatable {
    case bookNotFound(slug: String)
    case invalidSlug(slug: String)
    case invalidChapterNumber(number: Int, count: Int)
    case missingChapterFile(slug: String, number: Int)
    case invalidValidatedRoot
}

nonisolated protocol BookRepository: Sendable {
    func listBooks() throws -> [Book]
    func book(slug: String) throws -> Book?
    func chapterHTML(slug: String, number: Int) throws -> String
    func makeChapterReader(slug: String) throws -> @Sendable (Int) throws -> String
    func save(validatedRoot: URL, slug: String) throws
    func deleteBook(slug: String) throws
}

extension BookRepository {
    func makeChapterReader(slug: String) throws -> @Sendable (Int) throws -> String {
        { number in try self.chapterHTML(slug: slug, number: number) }
    }

    @concurrent
    func listBooksInBackground() async throws -> [Book] {
        try Task.checkCancellation()
        let books = try listBooks()
        try Task.checkCancellation()
        return books
    }
}

/// FileManager operations are thread-safe; the repository has no mutable in-memory state.
nonisolated struct FileBookRepository: BookRepository, @unchecked Sendable {
    let root: URL
    let fileManager: FileManager

    init(root: URL, fileManager: FileManager = .default) {
        self.root = root
        self.fileManager = fileManager
    }

    func listBooks() throws -> [Book] {
        guard fileManager.fileExists(atPath: root.path) else { return [] }
        let contents = try fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        )
        var books: [Book] = []
        var seenIds = Set<String>()
        // Sort folders first so first-wins dedupe by book.id is deterministic.
        // Two folders can decode to the same book.id (id drift / slugify
        // fallback); without dedupe, List(books, id: \.id) diffs duplicate ids.
        for folderURL in contents.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: folderURL.path, isDirectory: &isDirectory),
                  isDirectory.boolValue
            else { continue }
            guard let book = validatedBook(at: folderURL) else { continue }
            guard seenIds.insert(book.id).inserted else { continue }
            books.append(book)
        }
        return books.sorted { $0.id < $1.id }
    }

    func book(slug: String) throws -> Book? {
        guard SlugValidator.isValid(slug) else { throw BookRepositoryError.invalidSlug(slug: slug) }
        guard let folderURL = resolveFolderURL(forSlug: slug) else { return nil }
        return validatedBook(at: folderURL)
    }

    func chapterHTML(slug: String, number: Int) throws -> String {
        let reader = try makeChapterReader(slug: slug)
        return try reader(number)
    }

    func makeChapterReader(slug: String) throws -> @Sendable (Int) throws -> String {
        guard SlugValidator.isValid(slug) else { throw BookRepositoryError.invalidSlug(slug: slug) }
        guard let folderURL = resolveFolderURL(forSlug: slug),
              let book = validatedBook(at: folderURL)
        else {
            throw BookRepositoryError.bookNotFound(slug: slug)
        }
        let chapterCount = book.count
        return { number in
            try self.readChapterHTML(at: folderURL, slug: slug, number: number, count: chapterCount)
        }
    }

    func save(validatedRoot: URL, slug: String) throws {
        guard SlugValidator.isValid(slug) else { throw BookRepositoryError.invalidSlug(slug: slug) }
        guard ZipValidator.isValidRoot(at: validatedRoot, fileManager: fileManager) else {
            throw BookRepositoryError.invalidValidatedRoot
        }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = root.appendingPathComponent(slug, isDirectory: true)
        let tmp = root.appendingPathComponent(".tmp-\(slug)-\(UUID().uuidString)", isDirectory: true)
        if fileManager.fileExists(atPath: tmp.path) {
            try? fileManager.removeItem(at: tmp)
        }
        do {
            try fileManager.copyItem(at: validatedRoot, to: tmp)
        } catch {
            try? fileManager.removeItem(at: tmp)
            throw error
        }
        // Atomic replacement: use replaceItemAt when destination exists to avoid crash window losing existing book
        if fileManager.fileExists(atPath: destination.path) {
            do {
                _ = try fileManager.replaceItem(
                    at: destination,
                    withItemAt: tmp,
                    backupItemName: nil,
                    options: [],
                    resultingItemURL: nil
                )
                // replaceItemAt consumes tmp; ensure cleanup if still present
                if fileManager.fileExists(atPath: tmp.path) {
                    try? fileManager.removeItem(at: tmp)
                }
            } catch {
                // Fallback: if replace fails, destination is still intact (atomic guarantee).
                // Do NOT have removed destination earlier. Try copy fallback without losing existing book.
                // If destination still exists, we failed to replace - keep original and clean tmp.
                // Only attempt copy if destination unexpectedly missing (e.g., replace removed it before failing).
                if fileManager.fileExists(atPath: destination.path) {
                    try? fileManager.removeItem(at: tmp)
                    throw error
                } else {
                    // Destination missing after failed replace - try to restore from tmp via copy
                    do {
                        try fileManager.copyItem(at: tmp, to: destination)
                        try? fileManager.removeItem(at: tmp)
                    } catch {
                        try? fileManager.removeItem(at: tmp)
                        throw error
                    }
                }
            }
        } else {
            do {
                try fileManager.moveItem(at: tmp, to: destination)
            } catch {
                // Cross-volume fallback: copy then clean tmp (destination did not exist, safe)
                do {
                    try fileManager.copyItem(at: tmp, to: destination)
                    try? fileManager.removeItem(at: tmp)
                } catch {
                    try? fileManager.removeItem(at: tmp)
                    throw error
                }
            }
        }
    }

    func deleteBook(slug: String) throws {
        guard SlugValidator.isValid(slug) else { throw BookRepositoryError.invalidSlug(slug: slug) }
        guard let folderURL = resolveFolderURL(forSlug: slug) else {
            throw BookRepositoryError.bookNotFound(slug: slug)
        }
        try fileManager.removeItem(at: folderURL)
    }

    // MARK: - Private

    private func readChapterHTML(at folderURL: URL, slug: String, number: Int, count: Int) throws -> String {
        guard number >= 1, number <= count else {
            throw BookRepositoryError.invalidChapterNumber(number: number, count: count)
        }
        let chapterURL = folderURL
            .appendingPathComponent("chapters/chapter-\(number).html", isDirectory: false)
        guard fileManager.fileExists(atPath: chapterURL.path) else {
            throw BookRepositoryError.missingChapterFile(slug: slug, number: number)
        }
        return try String(contentsOf: chapterURL, encoding: .utf8)
    }

    /// Resolves the on-disk folder for a book id.
    /// `listBooks()` surfaces `Book.id` decoded from `book.json` (with `slugify(name)`
    /// fallback), which can drift from the actual folder name. Prefer the exact
    /// `<root>/<slug>` folder when present; otherwise scan validated folders and match
    /// `book.id` (or folder name) case-insensitively so delete never silently no-ops.
    private func resolveFolderURL(forSlug slug: String) -> URL? {
        let exact = root.appendingPathComponent(slug, isDirectory: true)
        var isDirectory: ObjCBool = false
        let exactExists = fileManager.fileExists(atPath: exact.path, isDirectory: &isDirectory)
        if exactExists, isDirectory.boolValue {
            return exact
        }
        guard fileManager.fileExists(atPath: root.path) else { return nil }
        guard let contents = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        ) else { return nil }
        let wanted = slug.lowercased()
        var folderNameFallback: URL?
        for folderURL in contents {
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: folderURL.path, isDirectory: &isDir),
                  isDir.boolValue
            else { continue }
            if folderURL.lastPathComponent.lowercased() == wanted, folderNameFallback == nil {
                folderNameFallback = folderURL
            }
            if let book = validatedBook(at: folderURL), book.id.lowercased() == wanted {
                return folderURL
            }
        }
        return folderNameFallback
    }

    private func validatedBook(at folderURL: URL) -> Book? {
        let bookURL = folderURL.appendingPathComponent("book.json", isDirectory: false)
        guard fileManager.fileExists(atPath: bookURL.path) else { return nil }
        guard let data = try? Data(contentsOf: bookURL) else { return nil }
        guard let book = try? JSONDecoder().decode(Book.self, from: stripUTF8BOM(data)) else { return nil }
        guard book.count == book.references.count else { return nil }
        // swiftlint:disable:next empty_count - book.count is domain Int, not collection.count
        if book.count == 0 {
            return book
        }
        for number in 1 ... book.count {
            let chapterURL = folderURL.appendingPathComponent(
                "chapters/chapter-\(number).html",
                isDirectory: false
            )
            guard fileManager.fileExists(atPath: chapterURL.path) else { return nil }
        }
        return book
    }
}
