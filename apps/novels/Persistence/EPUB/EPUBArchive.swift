import Foundation
import ZIPFoundation

nonisolated enum ArchiveLookupResult {
    case found(entry: Entry, canonicalPath: String)
    case missing
    case ambiguous
}

/// Safe read-only wrapper around `ZIPFoundation.Archive` with unified lookup and byte/CRC validation.
/// Callers must serialize concurrent reads on a single instance (for example via a serial queue).
final nonisolated class EPUBArchive: @unchecked Sendable {
    static let defaultMaxSourceBytes: UInt64 = 100 * 1024 * 1024
    static let defaultMaxTotalUncompressedBytes: UInt64 = 100 * 1024 * 1024
    static let defaultMaxSingleEntryBytes: UInt64 = 25 * 1024 * 1024
    static let defaultMaxEntryCount = 5000

    let url: URL
    let orderedPaths: [String]

    private let archive: Archive
    private let exactEntries: [String: Entry]
    private let lowercasedEntries: [String: [(Entry, String)]]
    private let allFileEntries: [Entry]
    private let maxSingleEntryBytes: UInt64
    private let maxTotalUncompressedBytes: UInt64

    init(
        url: URL,
        maxEntryCount: Int = defaultMaxEntryCount,
        maxSingleEntryBytes: UInt64 = defaultMaxSingleEntryBytes,
        maxTotalUncompressedBytes: UInt64 = defaultMaxTotalUncompressedBytes
    ) throws {
        self.url = url
        self.maxSingleEntryBytes = maxSingleEntryBytes
        self.maxTotalUncompressedBytes = maxTotalUncompressedBytes

        let cdSummary = try EPUBCentralDirectoryValidator.validate(url: url, maxEntryCount: maxEntryCount)

        let opened: Archive
        do {
            opened = try Archive(url: url, accessMode: .read)
        } catch {
            throw EPUBError.invalidArchive
        }
        archive = opened

        var exact: [String: Entry] = [:]
        var lower: [String: [(Entry, String)]] = [:]
        var paths: [String] = []
        var fileEntries: [Entry] = []
        var totalEntriesSeen = 0

        for entry in opened {
            let entryIndex = totalEntriesSeen
            totalEntriesSeen += 1
            if totalEntriesSeen > maxEntryCount {
                throw EPUBError.archiveTooLarge
            }
            guard entryIndex < cdSummary.entries.count else {
                throw EPUBError.invalidArchive
            }
            try Self.verifyEntryParity(entry, matches: cdSummary.entries[entryIndex])
            if entry.type == .directory {
                if !entry.path.isEmpty {
                    let trimmed = entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
                    if !trimmed.isEmpty, EPUBPathResolver.validateArchiveEntryPath(trimmed) == nil {
                        throw EPUBError.unsafePath
                    }
                }
                continue
            }
            guard let canonical = EPUBPathResolver.validateArchiveEntryPath(entry.path) else {
                throw EPUBError.unsafePath
            }
            fileEntries.append(entry)
            if ZipValidator.isHygieneEntry(canonical) {
                continue
            }
            if exact[canonical] != nil {
                throw EPUBError.invalidArchive
            }
            exact[canonical] = entry
            lower[canonical.lowercased(), default: []].append((entry, canonical))
            paths.append(canonical)
        }

        guard UInt64(totalEntriesSeen) == cdSummary.entryCount else {
            throw EPUBError.invalidArchive
        }

        exactEntries = exact
        lowercasedEntries = lower
        orderedPaths = paths
        allFileEntries = fileEntries
    }

    func lookup(_ path: String) -> ArchiveLookupResult {
        if let entry = exactEntries[path] {
            return .found(entry: entry, canonicalPath: path)
        }
        guard let matches = lowercasedEntries[path.lowercased()], !matches.isEmpty else {
            return .missing
        }
        if matches.count == 1 {
            return .found(entry: matches[0].0, canonicalPath: matches[0].1)
        }
        return .ambiguous
    }

    /// Streams all file entries (including hygiene files) to verify actual uncompressed sizes, header sizes, and CRC32.
    func validateAllEntries() throws {
        var declaredTotal: UInt64 = 0
        for entry in allFileEntries {
            if entry.uncompressedSize > maxSingleEntryBytes {
                throw EPUBError.archiveTooLarge
            }
            let (nextTotal, overflow) = declaredTotal.addingReportingOverflow(entry.uncompressedSize)
            if overflow || nextTotal > maxTotalUncompressedBytes {
                throw EPUBError.archiveTooLarge
            }
            declaredTotal = nextTotal
        }

        var actualTotal: UInt64 = 0
        for entry in allFileEntries {
            try Task.checkCancellation()
            var actualEntry: UInt64 = 0
            let computedCRC: CRC32
            do {
                computedCRC = try archive.extract(entry, bufferSize: 64 * 1024, skipCRC32: false) { chunk in
                    try Task.checkCancellation()
                    let chunkBytes = UInt64(chunk.count)
                    actualEntry += chunkBytes
                    actualTotal += chunkBytes
                    if actualEntry > maxSingleEntryBytes || actualTotal > maxTotalUncompressedBytes {
                        throw EPUBError.archiveTooLarge
                    }
                }
            } catch let error as EPUBError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw EPUBError.invalidArchive
            }
            if actualEntry != entry.uncompressedSize || computedCRC != entry.checksum {
                throw EPUBError.invalidArchive
            }
        }
    }

    func extractData(forEntry entry: Entry, maxBytes: UInt64? = nil) throws -> Data {
        let limit = min(maxBytes ?? maxSingleEntryBytes, maxSingleEntryBytes)
        if entry.uncompressedSize > limit {
            throw EPUBError.archiveTooLarge
        }
        var buffer = Data()
        buffer.reserveCapacity(Int(min(entry.uncompressedSize, 4 * 1024 * 1024)))
        let computedCRC: CRC32
        do {
            computedCRC = try archive.extract(entry, bufferSize: 64 * 1024, skipCRC32: false) { chunk in
                let nextCount = UInt64(buffer.count) + UInt64(chunk.count)
                if nextCount > limit {
                    throw EPUBError.archiveTooLarge
                }
                buffer.append(chunk)
            }
        } catch let error as EPUBError {
            throw error
        } catch {
            throw EPUBError.invalidArchive
        }
        if UInt64(buffer.count) != entry.uncompressedSize || computedCRC != entry.checksum {
            throw EPUBError.invalidArchive
        }
        return buffer
    }

    private static func verifyEntryParity(
        _ entry: Entry,
        matches expected: ZIPCentralDirectoryEntryIdentity
    ) throws {
        guard entry.path(using: .isoLatin1) == expected.rawNameLatin1 else {
            throw EPUBError.invalidArchive
        }
        if expected.uncompressedSize32 != UInt32.max,
           entry.uncompressedSize != UInt64(expected.uncompressedSize32)
        { // swiftlint:disable:this opening_brace
            throw EPUBError.invalidArchive
        }
        if !expected.usesDataDescriptor, entry.type != .directory, entry.checksum != expected.crc32 {
            throw EPUBError.invalidArchive
        }
    }

    static func mimeType(forPath path: String, manifestMediaType: String? = nil) -> String {
        let trimmedType = manifestMediaType?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedType.isEmpty {
            return trimmedType
        }
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        // swiftlint:disable switch_case_alignment
        switch ext {
            case "xhtml", "xht": return "application/xhtml+xml"
            case "html", "htm": return "text/html"
            case "css": return "text/css"
            case "svg": return "image/svg+xml"
            case "png": return "image/png"
            case "jpg", "jpeg": return "image/jpeg"
            case "gif": return "image/gif"
            case "webp": return "image/webp"
            case "woff2": return "font/woff2"
            case "woff": return "font/woff"
            case "ttf": return "font/ttf"
            case "otf": return "font/otf"
            case "ncx": return "application/x-dtbncx+xml"
            default: return "application/octet-stream"
        }
        // swiftlint:enable switch_case_alignment
    }
}
