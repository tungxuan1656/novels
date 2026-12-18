import Foundation

/// Tracks in-flight `.staging-*` directories owned by live imports in this process so
/// startup cleanup and scene teardown never remove another window's active staging directory.
nonisolated enum EPUBStagingRegistry {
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

/// Serializes EPUB repository commits, deletes, and revision-bound sidecar writes per storage root.
nonisolated enum EPUBRootLockTable {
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
    func deleteBook(slug: String, expectedImportId: UUID?) throws
    func cleanupAbandonedStagingDirectories()
}

nonisolated extension EPUBBookRepository {
    func deleteBook(slug: String) throws {
        try deleteBook(slug: slug, expectedImportId: nil)
    }

    func cleanupAbandonedStagingDirectories() {}

    @concurrent
    func listBooksInBackground() async throws -> [EPUBBook] {
        try Task.checkCancellation()
        let books = try listBooks()
        try Task.checkCancellation()
        return books
    }
}

/// FileManager-backed repository storing local EPUBs under `Application Support/abook/epubs/<slug>/`.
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
        EPUBStagingRegistry.register(stagingDir)
        do {
            try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)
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
            EPUBStagingRegistry.unregister(stagingDir)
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
        let rootLock = EPUBRootLockTable.lock(for: root)
        rootLock.lock()
        defer { rootLock.unlock() }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = root.appendingPathComponent(staged.book.id, isDirectory: true)
        // swiftlint:disable switch_case_alignment
        switch staged.existingDestination {
            case .none:
                do {
                    try fileManager.moveItem(at: staged.stagingDirectory, to: destination)
                    EPUBStagingRegistry.unregister(staged.stagingDirectory)
                } catch {
                    discardImport(staged)
                    if fileManager.fileExists(atPath: destination.path) {
                        throw EPUBError.destinationChanged
                    }
                    throw EPUBError.saveFailed
                }
            case let .valid(expectedExisting):
                guard case let .valid(current) = inspectDestination(slug: staged.book.id),
                      current.importId == expectedExisting.importId
                else {
                    discardImport(staged)
                    throw EPUBError.destinationChanged
                }
                try replaceDestination(destination, with: staged)
            case let .corrupt(expectedSlug):
                guard inspectDestination(slug: staged.book.id) == .corrupt(slug: expectedSlug) else {
                    discardImport(staged)
                    throw EPUBError.destinationChanged
                }
                try replaceDestination(destination, with: staged)
        }
        // swiftlint:enable switch_case_alignment
    }

    private func replaceDestination(_ destination: URL, with staged: StagedEPUBImport) throws {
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
            EPUBStagingRegistry.unregister(staged.stagingDirectory)
        } catch {
            discardImport(staged)
            throw EPUBError.saveFailed
        }
    }

    func discardImport(_ staged: StagedEPUBImport) {
        if fileManager.fileExists(atPath: staged.stagingDirectory.path) {
            try? fileManager.removeItem(at: staged.stagingDirectory)
        }
        EPUBStagingRegistry.unregister(staged.stagingDirectory)
    }

    func cleanupAbandonedStagingDirectories() {
        guard fileManager.fileExists(atPath: root.path),
              let contents = try? fileManager.contentsOfDirectory(
                  at: root,
                  includingPropertiesForKeys: [.isDirectoryKey],
                  options: []
              )
        else { return }
        for url in contents where url.lastPathComponent.hasPrefix(".staging-") {
            guard !EPUBStagingRegistry.isActive(url) else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    func deleteBook(slug: String, expectedImportId: UUID? = nil) throws {
        guard SlugValidator.isValid(slug) else { throw EPUBError.invalidSlug }
        let rootLock = EPUBRootLockTable.lock(for: root)
        rootLock.lock()
        defer { rootLock.unlock() }
        let destination = root.appendingPathComponent(slug, isDirectory: true)
        guard fileManager.fileExists(atPath: destination.path) else {
            throw EPUBError.bookNotFound(slug: slug)
        }
        if let expectedImportId {
            guard case let .valid(current) = inspectDestination(slug: slug),
                  current.importId == expectedImportId
            else {
                throw EPUBError.destinationChanged
            }
        }
        try fileManager.removeItem(at: destination)
    }
}

private extension FileEPUBRepository {
    func copySourceFile(from sourceURL: URL, to destinationURL: URL) throws {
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

    func copyCoordinatedFile(from sourceURL: URL, to destinationURL: URL) throws {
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

    func extractCoverIfPresent(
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

    func inspectDestination(slug: String) -> ExistingEPUBDestination {
        let folder = root.appendingPathComponent(slug, isDirectory: true)
        guard fileManager.fileExists(atPath: folder.path) else {
            return .none
        }
        if let valid = validatedBook(at: folder) {
            return .valid(valid)
        }
        return .corrupt(slug: slug)
    }

    func validatedBook(at folderURL: URL) -> EPUBBook? {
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

    func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
