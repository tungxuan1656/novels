import Foundation

nonisolated enum ExistingEPUBDestination: Equatable, Sendable {
    case none
    case valid(EPUBBook)
    case corrupt(slug: String)
}

nonisolated struct StagedEPUBImport: Equatable, Sendable {
    let book: EPUBBook
    let stagingDirectory: URL
    let existingDestination: ExistingEPUBDestination
}

nonisolated protocol EPUBBookRepository: Sendable {
    func listBooks() throws -> [EPUBBook]
    func book(slug: String) throws -> EPUBBook?
    func archiveURL(slug: String) throws -> URL
    func coverURL(for book: EPUBBook) -> URL?
    func stageImport(from sourceURL: URL) throws -> StagedEPUBImport
    func commitImport(_ staged: StagedEPUBImport) throws
    func discardImport(_ staged: StagedEPUBImport)
    func deleteBook(slug: String) throws
}

nonisolated extension EPUBBookRepository {
    @concurrent
    func listBooksInBackground() async throws -> [EPUBBook] {
        try Task.checkCancellation()
        let books = try listBooks()
        try Task.checkCancellation()
        return books
    }
}

/// FileManager-backed repository storing local EPUBs under `Application Support/novels/epubs/<slug>/`.
nonisolated struct FileEPUBRepository: EPUBBookRepository, @unchecked Sendable {
    static let maxCoverBytes: UInt64 = 5 * 1024 * 1024

    let root: URL
    let fileManager: FileManager
    let maxSourceBytes: UInt64

    init(
        root: URL = AppPaths.epubsRoot(),
        fileManager: FileManager = .default,
        maxSourceBytes: UInt64 = EPUBArchive.defaultMaxSourceBytes
    ) {
        self.root = root
        self.fileManager = fileManager
        self.maxSourceBytes = maxSourceBytes
    }

    func listBooks() throws -> [EPUBBook] {
        guard fileManager.fileExists(atPath: root.path) else { return [] }
        let contents = try fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        )
        var books: [EPUBBook] = []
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

    func book(slug: String) throws -> EPUBBook? {
        guard SlugValidator.isValid(slug) else { throw EPUBError.invalidSlug }
        let folder = root.appendingPathComponent(slug, isDirectory: true)
        return validatedBook(at: folder)
    }

    func archiveURL(slug: String) throws -> URL {
        guard SlugValidator.isValid(slug) else { throw EPUBError.invalidSlug }
        let epubURL = root
            .appendingPathComponent(slug, isDirectory: true)
            .appendingPathComponent("book.epub", isDirectory: false)
        guard fileManager.fileExists(atPath: epubURL.path) else {
            throw EPUBError.bookNotFound(slug: slug)
        }
        return epubURL
    }

    func coverURL(for book: EPUBBook) -> URL? {
        guard SlugValidator.isValid(book.id), let coverFileName = book.coverFileName else { return nil }
        let url = root
            .appendingPathComponent(book.id, isDirectory: true)
            .appendingPathComponent(coverFileName, isDirectory: false)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func stageImport(from sourceURL: URL) throws -> StagedEPUBImport {
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let stagingDir = root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        do {
            let stagedEPUBURL = stagingDir.appendingPathComponent("book.epub", isDirectory: false)
            try copySourceFile(from: sourceURL, to: stagedEPUBURL)

            let archive = try EPUBArchive(url: stagedEPUBURL)
            try archive.validateAllEntries()
            let fallbackTitle = sourceURL.deletingPathExtension().lastPathComponent
            let parsed = try EPUBParser.parse(archive: archive, fallbackTitle: fallbackTitle)

            let coverFileName = extractCoverIfPresent(
                coverPath: parsed.coverPath,
                from: archive,
                into: stagingDir
            )
            let finalBook = EPUBBook(
                id: parsed.id,
                importId: parsed.importId,
                title: parsed.title,
                author: parsed.author,
                language: parsed.language,
                coverPath: parsed.coverPath,
                coverFileName: coverFileName,
                opfBasePath: parsed.opfBasePath,
                spine: parsed.spine,
                toc: parsed.toc,
                obfuscatedFontPaths: parsed.obfuscatedFontPaths,
                importedAt: parsed.importedAt
            )

            let metadataData = try makeEncoder().encode(finalBook)
            let metadataURL = stagingDir.appendingPathComponent("metadata.json", isDirectory: false)
            try metadataData.write(to: metadataURL, options: .atomic)

            let existing = inspectDestination(slug: finalBook.id)
            return StagedEPUBImport(
                book: finalBook,
                stagingDirectory: stagingDir,
                existingDestination: existing
            )
        } catch {
            try? fileManager.removeItem(at: stagingDir)
            throw error
        }
    }

    func commitImport(_ staged: StagedEPUBImport) throws {
        guard SlugValidator.isValid(staged.book.id) else {
            discardImport(staged)
            throw EPUBError.invalidSlug
        }
        guard fileManager.fileExists(atPath: staged.stagingDirectory.path) else {
            throw EPUBError.saveFailed
        }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = root.appendingPathComponent(staged.book.id, isDirectory: true)
        if fileManager.fileExists(atPath: destination.path) {
            do {
                _ = try fileManager.replaceItem(
                    at: destination,
                    withItemAt: staged.stagingDirectory,
                    backupItemName: nil,
                    options: [],
                    resultingItemURL: nil
                )
                if fileManager.fileExists(atPath: staged.stagingDirectory.path) {
                    try? fileManager.removeItem(at: staged.stagingDirectory)
                }
            } catch {
                discardImport(staged)
                throw EPUBError.saveFailed
            }
        } else {
            do {
                try fileManager.moveItem(at: staged.stagingDirectory, to: destination)
            } catch {
                discardImport(staged)
                throw EPUBError.saveFailed
            }
        }
    }

    func discardImport(_ staged: StagedEPUBImport) {
        if fileManager.fileExists(atPath: staged.stagingDirectory.path) {
            try? fileManager.removeItem(at: staged.stagingDirectory)
        }
    }

    func deleteBook(slug: String) throws {
        guard SlugValidator.isValid(slug) else { throw EPUBError.invalidSlug }
        let destination = root.appendingPathComponent(slug, isDirectory: true)
        guard fileManager.fileExists(atPath: destination.path) else {
            throw EPUBError.bookNotFound(slug: slug)
        }
        try fileManager.removeItem(at: destination)
    }

    // MARK: - Private

    private func copySourceFile(from sourceURL: URL, to destinationURL: URL) throws {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }
        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: sourceURL, options: [], error: &coordinatorError) { coordinated in
            do {
                try copyCoordinatedFile(from: coordinated, to: destinationURL)
            } catch {
                copyError = error
            }
        }
        if let copyError {
            throw copyError
        }
        if coordinatorError != nil {
            throw EPUBError.fileNotAccessible
        }
    }

    private func copyCoordinatedFile(from sourceURL: URL, to destinationURL: URL) throws {
        if let attrs = try? fileManager.attributesOfItem(atPath: sourceURL.path),
           let size = attrs[.size] as? NSNumber,
           size.uint64Value > maxSourceBytes
        { // swiftlint:disable:this opening_brace
            throw EPUBError.archiveTooLarge
        }
        let reader: FileHandle
        do {
            reader = try FileHandle(forReadingFrom: sourceURL)
        } catch {
            throw EPUBError.fileNotAccessible
        }
        defer { try? reader.close() }

        guard fileManager.createFile(atPath: destinationURL.path, contents: nil) else {
            throw EPUBError.saveFailed
        }
        let writer = try FileHandle(forWritingTo: destinationURL)
        defer { try? writer.close() }

        var copied: UInt64 = 0
        while true {
            try Task.checkCancellation()
            let chunk: Data
            do {
                chunk = try reader.read(upToCount: 64 * 1024) ?? Data()
            } catch {
                throw EPUBError.fileNotAccessible
            }
            if chunk.isEmpty {
                break
            }
            copied += UInt64(chunk.count)
            if copied > maxSourceBytes {
                throw EPUBError.archiveTooLarge
            }
            do {
                try writer.write(contentsOf: chunk)
            } catch {
                throw EPUBError.saveFailed
            }
        }
    }

    private func extractCoverIfPresent(
        coverPath: String?,
        from archive: EPUBArchive,
        into stagingDir: URL
    ) -> String? {
        guard let coverPath,
              case let .found(entry, canonical) = archive.lookup(coverPath),
              let data = try? archive.extractData(forEntry: entry, maxBytes: Self.maxCoverBytes),
              !data.isEmpty
        else { return nil }
        let ext = URL(fileURLWithPath: canonical).pathExtension.lowercased()
        let safeExt = ["png", "jpg", "jpeg", "webp", "gif"].contains(ext) ? ext : "img"
        let fileName = "cover.\(safeExt)"
        let url = stagingDir.appendingPathComponent(fileName, isDirectory: false)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        return fileName
    }

    private func inspectDestination(slug: String) -> ExistingEPUBDestination {
        let folder = root.appendingPathComponent(slug, isDirectory: true)
        guard fileManager.fileExists(atPath: folder.path) else {
            return .none
        }
        if let valid = validatedBook(at: folder) {
            return .valid(valid)
        }
        return .corrupt(slug: slug)
    }

    private func validatedBook(at folderURL: URL) -> EPUBBook? {
        let metadataURL = folderURL.appendingPathComponent("metadata.json", isDirectory: false)
        let epubURL = folderURL.appendingPathComponent("book.epub", isDirectory: false)
        guard fileManager.fileExists(atPath: metadataURL.path),
              fileManager.fileExists(atPath: epubURL.path),
              let data = try? Data(contentsOf: metadataURL),
              let book = try? makeDecoder().decode(EPUBBook.self, from: data),
              !book.spine.isEmpty
        else { return nil }
        return book
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
