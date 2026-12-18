import Foundation

/// Transactional per-revision `annotations.json` store serialized under the same root lock
/// as `FileEPUBRepository` and `FilePDFRepository` commits/deletes.
nonisolated struct AnnotationStore: Sendable {
    static let filename = "annotations.json"
    static let maxQuoteChars = 2000
    static let maxNoteChars = 4000

    private struct MetadataImportEnvelope: Decodable {
        let importId: UUID
    }

    let epubsRoot: URL
    let pdfsRoot: URL

    init(
        epubsRoot: URL = AppPaths.epubsRoot(),
        pdfsRoot: URL = AppPaths.pdfsRoot()
    ) {
        self.epubsRoot = epubsRoot
        self.pdfsRoot = pdfsRoot
    }

    func load(format: BookFormat, slug: String, expectedImportId: UUID) throws -> [BookAnnotation] {
        try withLockedSidecar(format: format, slug: slug, expectedImportId: expectedImportId) { items, _ in
            items
        }
    }

    func upsertHighlight(
        format: BookFormat,
        slug: String,
        expectedImportId: UUID,
        locator: AnnotationLocator,
        note: String? = nil,
        now: Date = Date()
    ) throws -> HighlightUpsertResult {
        let trimmedQuote = locator.quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidLocator(
            unitIndex: locator.unitIndex,
            utf16Start: locator.utf16Start,
            utf16Length: locator.utf16Length,
            witness: locator.witness,
            quote: trimmedQuote
        ) else {
            throw AnnotationStoreError.invalidLocator
        }
        let cappedQuote = trimmedQuote.count > Self.maxQuoteChars
            ? String(trimmedQuote.prefix(Self.maxQuoteChars))
            : trimmedQuote
        let cleanedNote = Self.normalizeNote(note)

        return try withLockedSidecar(
            format: format,
            slug: slug,
            expectedImportId: expectedImportId
        ) { items, sidecarURL in
            if let existing = items.first(where: {
                $0.unitIndex == locator.unitIndex
                    && $0.utf16Start == locator.utf16Start
                    && $0.utf16Length == locator.utf16Length
            }) {
                return .existing(existing, all: items)
            }
            let hasOverlap = items.contains { existing in
                existing.unitIndex == locator.unitIndex
                    && max(existing.utf16Start, locator.utf16Start) < min(existing.utf16End, locator.utf16End)
            }
            if hasOverlap {
                throw AnnotationStoreError.overlappingHighlight
            }
            let created = BookAnnotation(
                id: UUID(),
                unitIndex: locator.unitIndex,
                utf16Start: locator.utf16Start,
                utf16Length: locator.utf16Length,
                witness: locator.witness,
                quote: cappedQuote,
                note: cleanedNote,
                createdAt: now,
                updatedAt: now
            )
            var next = items
            next.append(created)
            next.sort(by: Self.sortOrder)
            try Self.writeSidecar(next, importId: expectedImportId, to: sidecarURL)
            return .created(created, all: next)
        }
    }

    func updateNote(
        format: BookFormat,
        slug: String,
        expectedImportId: UUID,
        id: UUID,
        note: String?,
        now: Date = Date()
    ) throws -> (updated: BookAnnotation, all: [BookAnnotation]) {
        let cleanedNote = Self.normalizeNote(note)
        return try withLockedSidecar(
            format: format,
            slug: slug,
            expectedImportId: expectedImportId
        ) { items, sidecarURL in
            guard let index = items.firstIndex(where: { $0.id == id }) else {
                throw AnnotationStoreError.annotationNotFound
            }
            var next = items
            next[index].note = cleanedNote
            next[index].updatedAt = now
            try Self.writeSidecar(next, importId: expectedImportId, to: sidecarURL)
            return (next[index], next)
        }
    }

    func delete(
        format: BookFormat,
        slug: String,
        expectedImportId: UUID,
        id: UUID
    ) throws -> [BookAnnotation] {
        try withLockedSidecar(
            format: format,
            slug: slug,
            expectedImportId: expectedImportId
        ) { items, sidecarURL in
            var next = items
            let before = next.count
            next.removeAll { $0.id == id }
            if next.count != before {
                try Self.writeSidecar(next, importId: expectedImportId, to: sidecarURL)
            }
            return next
        }
    }

    private func withLockedSidecar<T>(
        format: BookFormat,
        slug: String,
        expectedImportId: UUID,
        body: ([BookAnnotation], URL) throws -> T
    ) throws -> T {
        guard SlugValidator.isValid(slug) else {
            throw AnnotationStoreError.invalidSlug
        }
        let root = format == .epub ? epubsRoot : pdfsRoot
        let lock = format == .epub ? EPUBRootLockTable.lock(for: root) : PDFRootLockTable.lock(for: root)
        lock.lock()
        defer { lock.unlock() }

        let bookDir = root.appendingPathComponent(slug, isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: bookDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw AnnotationStoreError.bookNotFound
        }
        let metadataURL = bookDir.appendingPathComponent("metadata.json")
        guard let metaData = try? Data(contentsOf: metadataURL),
              let meta = try? JSONDecoder().decode(MetadataImportEnvelope.self, from: metaData)
        else {
            throw AnnotationStoreError.bookNotFound
        }
        guard meta.importId == expectedImportId else {
            throw AnnotationStoreError.revisionMismatch
        }

        let sidecarURL = bookDir.appendingPathComponent(Self.filename)
        let items = try Self.readSidecar(at: sidecarURL, expectedImportId: expectedImportId)
        return try body(items, sidecarURL)
    }

    private static func readSidecar(at url: URL, expectedImportId: UUID) throws -> [BookAnnotation] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as NSError where isNoSuchFile(error) {
            return []
        } catch {
            throw AnnotationStoreError.corruptSidecar
        }

        let decoded: BookAnnotationFile
        do {
            decoded = try JSONDecoder().decode(BookAnnotationFile.self, from: data)
        } catch {
            throw AnnotationStoreError.corruptSidecar
        }
        guard decoded.version == BookAnnotationFile.currentVersion else {
            throw AnnotationStoreError.unsupportedVersion
        }
        guard decoded.importId == expectedImportId else {
            throw AnnotationStoreError.revisionMismatch
        }
        var seenIds = Set<UUID>()
        for item in decoded.items {
            guard seenIds.insert(item.id).inserted,
                  isValidLocator(
                      unitIndex: item.unitIndex,
                      utf16Start: item.utf16Start,
                      utf16Length: item.utf16Length,
                      witness: item.witness,
                      quote: item.quote
                  )
            else {
                throw AnnotationStoreError.corruptSidecar
            }
        }
        return decoded.items.sorted(by: sortOrder)
    }

    private static func isValidLocator(
        unitIndex: Int,
        utf16Start: Int,
        utf16Length: Int,
        witness: String,
        quote: String
    ) -> Bool {
        guard unitIndex >= 0,
              utf16Start >= 0,
              utf16Length > 0,
              !witness.isEmpty,
              witness.utf16.count <= utf16Length,
              !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return false
        }
        let (_, overflow) = utf16Start.addingReportingOverflow(utf16Length)
        return !overflow
    }

    private static func writeSidecar(_ items: [BookAnnotation], importId: UUID, to url: URL) throws {
        let payload = BookAnnotationFile(
            version: BookAnnotationFile.currentVersion,
            importId: importId,
            items: items
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(payload)
            try data.write(to: url, options: .atomic)
        } catch {
            throw AnnotationStoreError.writeFailed
        }
    }

    private static func isNoSuchFile(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isNoSuchFile(underlying)
        }
        return false
    }

    private static func normalizeNote(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.count > maxNoteChars ? String(trimmed.prefix(maxNoteChars)) : trimmed
    }

    private static func sortOrder(_ lhs: BookAnnotation, _ rhs: BookAnnotation) -> Bool {
        if lhs.unitIndex != rhs.unitIndex {
            return lhs.unitIndex < rhs.unitIndex
        }
        if lhs.utf16Start != rhs.utf16Start {
            return lhs.utf16Start < rhs.utf16Start
        }
        return lhs.createdAt < rhs.createdAt
    }
}
