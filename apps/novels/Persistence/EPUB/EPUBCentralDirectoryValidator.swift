import Foundation

nonisolated struct ZIPCentralDirectoryEntryIdentity: Sendable, Equatable {
    let rawNameLatin1: String
    let crc32: UInt32
    let uncompressedSize32: UInt32
    let usesDataDescriptor: Bool
}

nonisolated struct ZIPCentralDirectorySummary: Sendable {
    let entryCount: UInt64
    let offset: UInt64
    let size: UInt64
    let entries: [ZIPCentralDirectoryEntryIdentity]
}

/// Independently verifies ZIP EOCD (and ZIP64 EOCD when present) plus every Central Directory header
/// using the exact EOCD/ZIP64 rules of `ZIPFoundation 0.9.21`, returning per-entry identities so
/// `EPUBArchive` can prove both readers walk the exact same Central Directory.
nonisolated enum EPUBCentralDirectoryValidator {
    private static let eocdSignature: UInt32 = 0x0605_4B50
    private static let zip64LocatorSignature: UInt32 = 0x0706_4B50
    private static let zip64EOCDSignature: UInt32 = 0x0606_4B50
    private static let cdHeaderSignature: UInt32 = 0x0201_4B50

    private static let eocdMinSize = 22
    private static let zip64LocatorSize = 20
    private static let zip64EOCDMinSize = 56
    private static let zip64StandardRecordSize: UInt64 = 44
    private static let cdHeaderFixedSize = 46
    private static let maxCommentLength = 65535
    private static let maxCentralDirectoryBytes: UInt64 = 32 * 1024 * 1024

    private struct CentralDirectoryRegion {
        let entryCount: UInt64
        let offset: UInt64
        let size: UInt64
    }

    static func validate(url: URL, maxEntryCount: Int) throws -> ZIPCentralDirectorySummary {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw EPUBError.invalidArchive
        }
        defer { try? handle.close() }

        let fileSize: UInt64
        do {
            fileSize = try handle.seekToEnd()
        } catch {
            throw EPUBError.invalidArchive
        }
        guard fileSize >= UInt64(eocdMinSize) else {
            throw EPUBError.invalidArchive
        }

        let region = try locateCentralDirectory(handle: handle, fileSize: fileSize, maxEntryCount: maxEntryCount)
        let entries = try walkCentralDirectory(handle: handle, region: region)
        return ZIPCentralDirectorySummary(
            entryCount: region.entryCount,
            offset: region.offset,
            size: region.size,
            entries: entries
        )
    }

    private static func locateCentralDirectory(
        handle: FileHandle,
        fileSize: UInt64,
        maxEntryCount: Int
    ) throws -> CentralDirectoryRegion {
        let searchWindow = min(fileSize, UInt64(eocdMinSize + maxCommentLength))
        let windowStart = fileSize - searchWindow
        let tailData = try readSlice(handle: handle, offset: windowStart, count: Int(searchWindow))

        guard let eocdRelative = findUnambiguousLastEOCDOffset(in: tailData) else {
            throw EPUBError.invalidArchive
        }
        let eocdOffset = windowStart + UInt64(eocdRelative)

        let diskNumber = readUInt16(tailData, at: eocdRelative + 4)
        let cdDiskNumber = readUInt16(tailData, at: eocdRelative + 6)
        let entriesOnDisk = readUInt16(tailData, at: eocdRelative + 8)
        let totalEntries16 = readUInt16(tailData, at: eocdRelative + 10)
        let cdSize32 = readUInt32(tailData, at: eocdRelative + 12)
        let cdOffset32 = readUInt32(tailData, at: eocdRelative + 16)

        if let zip64 = try readZIP64RegionIfPresent(handle: handle, eocdOffset: eocdOffset) {
            try validateBounds(region: zip64.region, upperBound: zip64.upperBound, maxEntryCount: maxEntryCount)
            return zip64.region
        }

        guard diskNumber == 0,
              cdDiskNumber == 0,
              entriesOnDisk == totalEntries16,
              totalEntries16 != UInt16.max,
              cdSize32 != UInt32.max,
              cdOffset32 != UInt32.max
        else {
            throw EPUBError.invalidArchive
        }

        let region = CentralDirectoryRegion(
            entryCount: UInt64(totalEntries16),
            offset: UInt64(cdOffset32),
            size: UInt64(cdSize32)
        )
        try validateBounds(region: region, upperBound: eocdOffset, maxEntryCount: maxEntryCount)
        return region
    }

    /// Matches `ZIPFoundation 0.9.21`'s backwards scan by taking the LAST EOCD signature in the tail window
    /// and rejecting the archive if that signature's comment does not terminate cleanly at EOF.
    private static func findUnambiguousLastEOCDOffset(in tailData: Data) -> Int? {
        guard tailData.count >= eocdMinSize else { return nil }
        for offset in stride(from: tailData.count - eocdMinSize, through: 0, by: -1)
            where readUInt32(tailData, at: offset) == eocdSignature
        { // swiftlint:disable:this opening_brace
            let commentLength = Int(readUInt16(tailData, at: offset + 20))
            return offset + eocdMinSize + commentLength == tailData.count ? offset : nil
        }
        return nil
    }

    private static func readZIP64RegionIfPresent(
        handle: FileHandle,
        eocdOffset: UInt64
    ) throws -> (region: CentralDirectoryRegion, upperBound: UInt64)? {
        guard eocdOffset >= UInt64(zip64LocatorSize) else { return nil }
        let locatorOffset = eocdOffset - UInt64(zip64LocatorSize)
        let locator = try readSlice(handle: handle, offset: locatorOffset, count: zip64LocatorSize)
        guard readUInt32(locator, at: 0) == zip64LocatorSignature else {
            return nil
        }

        let startDisk = readUInt32(locator, at: 4)
        let zip64EOCDOffset = readUInt64(locator, at: 8)
        let totalDisks = readUInt32(locator, at: 16)
        let (recordMinEnd, minOverflow) = zip64EOCDOffset.addingReportingOverflow(UInt64(zip64EOCDMinSize))
        // `ZIPFoundation 0.9.21` reads the 56-byte ZIP64 EOCD immediately preceding the locator;
        // enforce exact alignment so both readers cannot select different ZIP64 records.
        guard startDisk == 0,
              totalDisks <= 1,
              !minOverflow,
              recordMinEnd <= locatorOffset,
              locatorOffset >= UInt64(zip64EOCDMinSize),
              zip64EOCDOffset == locatorOffset - UInt64(zip64EOCDMinSize)
        else {
            throw EPUBError.invalidArchive
        }

        let record = try readSlice(handle: handle, offset: zip64EOCDOffset, count: zip64EOCDMinSize)
        guard readUInt32(record, at: 0) == zip64EOCDSignature else {
            throw EPUBError.invalidArchive
        }
        let recordSize = readUInt64(record, at: 4)
        let (fullRecordSize, sizeOverflow) = recordSize.addingReportingOverflow(12)
        let (fullRecordEnd, endOverflow) = zip64EOCDOffset.addingReportingOverflow(fullRecordSize)
        guard recordSize == zip64StandardRecordSize,
              !sizeOverflow,
              !endOverflow,
              fullRecordEnd == locatorOffset
        else {
            throw EPUBError.invalidArchive
        }

        let diskNumber = readUInt32(record, at: 16)
        let cdDisk = readUInt32(record, at: 20)
        let entriesOnDisk = readUInt64(record, at: 24)
        let totalEntries = readUInt64(record, at: 32)
        let cdSize = readUInt64(record, at: 40)
        let cdOffset = readUInt64(record, at: 48)

        guard diskNumber == 0, cdDisk == 0, entriesOnDisk == totalEntries else {
            throw EPUBError.invalidArchive
        }
        return (
            CentralDirectoryRegion(entryCount: totalEntries, offset: cdOffset, size: cdSize),
            zip64EOCDOffset
        )
    }

    private static func validateBounds(
        region: CentralDirectoryRegion,
        upperBound: UInt64,
        maxEntryCount: Int
    ) throws {
        if region.entryCount > UInt64(maxEntryCount) {
            throw EPUBError.archiveTooLarge
        }
        if region.size > maxCentralDirectoryBytes {
            throw EPUBError.archiveTooLarge
        }
        let (cdEnd, overflow) = region.offset.addingReportingOverflow(region.size)
        guard !overflow, cdEnd <= upperBound else {
            throw EPUBError.invalidArchive
        }
    }

    private static func walkCentralDirectory(
        handle: FileHandle,
        region: CentralDirectoryRegion
    ) throws -> [ZIPCentralDirectoryEntryIdentity] {
        let cdData = try readSlice(handle: handle, offset: region.offset, count: Int(region.size))
        var cursor = 0
        var entries: [ZIPCentralDirectoryEntryIdentity] = []
        entries.reserveCapacity(Int(region.entryCount))

        while cursor < cdData.count {
            guard cursor + cdHeaderFixedSize <= cdData.count else {
                throw EPUBError.invalidArchive
            }
            guard readUInt32(cdData, at: cursor) == cdHeaderSignature else {
                throw EPUBError.invalidArchive
            }
            let generalPurposeFlags = readUInt16(cdData, at: cursor + 8)
            // Bit 0 indicates traditional/strong ZIP-level encryption (not allowed in EPUB).
            if (generalPurposeFlags & 0x0001) != 0 {
                throw EPUBError.drmProtected
            }
            let crc32 = readUInt32(cdData, at: cursor + 16)
            let uncompressedSize32 = readUInt32(cdData, at: cursor + 24)
            let nameLength = Int(readUInt16(cdData, at: cursor + 28))
            let extraLength = Int(readUInt16(cdData, at: cursor + 30))
            let commentLength = Int(readUInt16(cdData, at: cursor + 32))
            let nameStart = cursor + cdHeaderFixedSize
            let nameEnd = nameStart + nameLength
            let nextCursor = nameEnd + extraLength + commentLength
            guard nextCursor <= cdData.count else {
                throw EPUBError.invalidArchive
            }

            let rawNameData = cdData.subdata(in: nameStart ..< nameEnd)
            let rawNameLatin1 = String(data: rawNameData, encoding: .isoLatin1) ?? ""
            entries.append(ZIPCentralDirectoryEntryIdentity(
                rawNameLatin1: rawNameLatin1,
                crc32: crc32,
                uncompressedSize32: uncompressedSize32,
                usesDataDescriptor: (generalPurposeFlags & 0x0008) != 0
            ))
            cursor = nextCursor
            if UInt64(entries.count) > region.entryCount {
                throw EPUBError.invalidArchive
            }
        }

        guard UInt64(entries.count) == region.entryCount, cursor == cdData.count else {
            throw EPUBError.invalidArchive
        }
        return entries
    }

    private static func readSlice(handle: FileHandle, offset: UInt64, count: Int) throws -> Data {
        guard count >= 0 else { throw EPUBError.invalidArchive }
        if count == 0 {
            return Data()
        }
        do {
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: count), data.count == count else {
                throw EPUBError.invalidArchive
            }
            return data
        } catch let error as EPUBError {
            throw error
        } catch {
            throw EPUBError.invalidArchive
        }
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
        let low = UInt64(readUInt32(data, at: offset))
        let high = UInt64(readUInt32(data, at: offset + 4))
        return low | (high << 32)
    }
}
