// swiftlint:disable trailing_comma
import Foundation
import ZIPFoundation

/// Minimal deterministic STORE-ZIP (plus optional DEFLATE) builder for EPUB unit tests.
/// Writes directly from `(name, data)` tuples so tests can create case-colliding
/// paths, traversal names, corrupt CRCs, corrupt tail headers, encrypted flags, and oversized counts.
enum EPUBTestZIPBuilder {
    struct EntrySpec {
        let name: String
        let data: Data
        var overrideCRC: UInt32?
        var overrideUncompressedSize: UInt32?
        var overrideFlags: UInt16?
        var corruptLocalHeader: Bool = false
    }

    static func writeZIP(entries: [EntrySpec], to url: URL) throws {
        var localData = Data()
        var centralData = Data()
        var offset: UInt32 = 0

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = entry.overrideCRC ?? crc32(entry.data)
            let compSize = UInt32(entry.data.count)
            let uncompSize = entry.overrideUncompressedSize ?? compSize
            let flags = entry.overrideFlags ?? 0x0800

            var local = Data()
            appendUInt32(entry.corruptLocalHeader ? 0xDEAD_BEEF : 0x0403_4B50, to: &local)
            appendUInt16(20, to: &local)
            appendUInt16(flags, to: &local)
            appendUInt16(0, to: &local) // STORE
            appendUInt16(0, to: &local)
            appendUInt16(0, to: &local)
            appendUInt32(crc, to: &local)
            appendUInt32(compSize, to: &local)
            appendUInt32(uncompSize, to: &local)
            appendUInt16(UInt16(nameData.count), to: &local)
            appendUInt16(0, to: &local)

            var central = Data()
            appendUInt32(0x0201_4B50, to: &central)
            appendUInt16(20, to: &central)
            appendUInt16(20, to: &central)
            appendUInt16(flags, to: &central)
            appendUInt16(0, to: &central)
            appendUInt16(0, to: &central)
            appendUInt16(0, to: &central)
            appendUInt32(crc, to: &central)
            appendUInt32(compSize, to: &central)
            appendUInt32(uncompSize, to: &central)
            appendUInt16(UInt16(nameData.count), to: &central)
            appendUInt16(0, to: &central)
            appendUInt16(0, to: &central)
            appendUInt16(0, to: &central)
            appendUInt16(0, to: &central)
            appendUInt32(0, to: &central)
            appendUInt32(offset, to: &central)

            localData.append(local)
            localData.append(nameData)
            localData.append(entry.data)

            centralData.append(central)
            centralData.append(nameData)

            offset += UInt32(local.count + nameData.count + entry.data.count)
        }

        var eocd = Data()
        appendUInt32(0x0605_4B50, to: &eocd)
        appendUInt16(0, to: &eocd)
        appendUInt16(0, to: &eocd)
        appendUInt16(UInt16(entries.count), to: &eocd)
        appendUInt16(UInt16(entries.count), to: &eocd)
        appendUInt32(UInt32(centralData.count), to: &eocd)
        appendUInt32(offset, to: &eocd)
        appendUInt16(0, to: &eocd)

        var output = Data()
        output.append(localData)
        output.append(centralData)
        output.append(eocd)
        try output.write(to: url)
    }

    static func writeDeflatedZIP(entries: [(name: String, data: Data)], to url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let archive = try Archive(url: url, accessMode: .create)
        for item in entries {
            let data = item.data
            try archive.addEntry(
                with: item.name,
                type: .file,
                uncompressedSize: Int64(data.count),
                compressionMethod: .deflate
            ) { position, size in
                let start = Int(position)
                let end = min(start + size, data.count)
                return data.subdata(in: start ..< end)
            }
        }
    }

    /// Writes a minimal ZIP64 archive (standard 56-byte ZIP64 EOCD + 20-byte Locator + 22-byte EOCD)
    /// with an optional override for the Locator's `zip64EOCDOffset` to test overflow / out-of-bounds traps.
    static func writeZIP64(
        entries: [EntrySpec],
        overrideZIP64Offset: UInt64? = nil,
        to url: URL
    ) throws {
        try writeZIP(entries: entries, to: url)
        var raw = try Data(contentsOf: url)
        guard raw.count >= 22 else { return }
        let eocdStart = raw.count - 22
        let entryCount = UInt64(entries.count)
        let cdSize = UInt64(readUInt32(raw, at: eocdStart + 12))
        let cdOffset = UInt64(readUInt32(raw, at: eocdStart + 16))
        raw.removeSubrange(eocdStart ..< raw.count)

        let zip64EOCDOffset = UInt64(raw.count)
        var zip64Record = Data()
        appendUInt32(0x0606_4B50, to: &zip64Record)
        appendUInt64(44, to: &zip64Record)
        appendUInt16(45, to: &zip64Record)
        appendUInt16(45, to: &zip64Record)
        appendUInt32(0, to: &zip64Record)
        appendUInt32(0, to: &zip64Record)
        appendUInt64(entryCount, to: &zip64Record)
        appendUInt64(entryCount, to: &zip64Record)
        appendUInt64(cdSize, to: &zip64Record)
        appendUInt64(cdOffset, to: &zip64Record)

        var zip64Locator = Data()
        appendUInt32(0x0706_4B50, to: &zip64Locator)
        appendUInt32(0, to: &zip64Locator)
        appendUInt64(overrideZIP64Offset ?? zip64EOCDOffset, to: &zip64Locator)
        appendUInt32(1, to: &zip64Locator)

        var eocd = Data()
        appendUInt32(0x0605_4B50, to: &eocd)
        appendUInt16(0, to: &eocd)
        appendUInt16(0, to: &eocd)
        appendUInt16(UInt16.max, to: &eocd)
        appendUInt16(UInt16.max, to: &eocd)
        appendUInt32(UInt32.max, to: &eocd)
        appendUInt32(UInt32.max, to: &eocd)
        appendUInt16(0, to: &eocd)

        raw.append(zip64Record)
        raw.append(zip64Locator)
        raw.append(eocd)
        try raw.write(to: url)
    }

    /// Patches a single-entry ZIP's local header and central directory `uncompressedSize` field
    /// so tests can verify streaming inflate limits when declared sizes lie below the cap.
    static func patchSingleEntryDeclaredUncompressedSize(in url: URL, to spoofedSize: UInt32) throws {
        var data = try Data(contentsOf: url)
        guard data.count >= 68 else { return }
        writeUInt32(spoofedSize, in: &data, at: 22) // Local File Header uncompressedSize
        let eocdStart = data.count - 22
        let cdOffset = Int(readUInt32(data, at: eocdStart + 16))
        writeUInt32(spoofedSize, in: &data, at: cdOffset + 24) // Central Directory uncompressedSize
        try data.write(to: url)
    }

    /// Appends a ZIP comment containing a conflicting EOCD signature after a valid EOCD.
    static func appendConflictingEOCDComment(to url: URL) throws {
        var data = try Data(contentsOf: url)
        guard data.count >= 22 else { return }
        let eocdStart = data.count - 22
        var fakeComment = Data()
        appendUInt32(0x0605_4B50, to: &fakeComment)
        fakeComment.append(Data(repeating: 0, count: 22))
        writeUInt16(UInt16(fakeComment.count), in: &data, at: eocdStart + 20)
        data.append(fakeComment)
        try data.write(to: url)
    }

    // swiftlint:disable:next function_body_length
    static func writeSimpleEPUB3(
        to url: URL,
        title: String = "Sách Mẫu EPUB 3",
        author: String? = "Nguyễn Văn A",
        extraEntries: [EntrySpec] = [],
        includeNonLinearNotes: Bool = false
    ) throws {
        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        let authorTag = author.map { "<dc:creator>\($0)</dc:creator>" } ?? ""
        let notesManifest = includeNonLinearNotes
            ? "<item id=\"notes\" href=\"Text/notes.xhtml\" media-type=\"application/xhtml+xml\"/>" : ""
        let notesSpine = includeNonLinearNotes ? "<itemref idref=\"notes\" linear=\"no\"/>" : ""
        let opfXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>\(title)</dc:title>
            \(authorTag)
            <dc:language>vi</dc:language>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="cover" href="Images/cover.png" media-type="image/png" properties="cover-image"/>
            <item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch2" href="Text/ch2.xhtml" media-type="application/xhtml+xml"/>
            \(notesManifest)
          </manifest>
          <spine>
            <itemref idref="ch1"/>
            <itemref idref="ch2"/>
            \(notesSpine)
          </spine>
        </package>
        """
        let notesNav = includeNonLinearNotes ? "<li><a href=\"Text/notes.xhtml#n1\">Chú thích</a></li>" : ""
        let navHTML = """
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <body>
          <nav epub:type="toc">
            <ol>
              <li>
                <a href="Text/ch1.xhtml">Chương 1</a>
                <ol>
                  <li><a href="Text/ch1.xhtml#sec-1">Mục 1.1</a></li>
                </ol>
              </li>
              <li><a href="Text/ch2.xhtml">Chương 2</a></li>
              \(notesNav)
            </ol>
          </nav>
        </body>
        </html>
        """
        let ch1HTML = "<html><body><h1>Chương 1</h1>"
            + "<p id=\"sec-1\">Nội dung <b>đậm</b> và <i>nghiêng</i>.</p></body></html>"
        let ch2HTML = "<html><body><h1>Chương 2</h1>"
            + "<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table></body></html>"
        var entries: [EntrySpec] = [
            EntrySpec(name: "mimetype", data: Data("application/epub+zip".utf8)),
            EntrySpec(name: "META-INF/container.xml", data: Data(containerXML.utf8)),
            EntrySpec(name: "OEBPS/content.opf", data: Data(opfXML.utf8)),
            EntrySpec(name: "OEBPS/nav.xhtml", data: Data(navHTML.utf8)),
            EntrySpec(name: "OEBPS/Images/cover.png", data: Data([0x89, 0x50, 0x4E, 0x47])),
            EntrySpec(name: "OEBPS/Text/ch1.xhtml", data: Data(ch1HTML.utf8)),
            EntrySpec(name: "OEBPS/Text/ch2.xhtml", data: Data(ch2HTML.utf8)),
        ]
        if includeNonLinearNotes {
            let notesHTML = "<html><body><p id=\"n1\">Ghi chú cuối sách</p></body></html>"
            entries.append(EntrySpec(name: "OEBPS/Text/notes.xhtml", data: Data(notesHTML.utf8)))
        }
        entries.append(contentsOf: extraEntries)
        try writeZIP(entries: entries, to: url)
    }

    private static let crcTable: [UInt32] = (0 ..< 256).map { index in
        var crc = UInt32(index)
        for _ in 0 ..< 8 {
            crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
        }
        return crc
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = (crc >> 8) ^ crcTable[idx]
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func appendUInt16(_ value: UInt16, to data: inout Data) {
        var little = value.littleEndian
        data.append(Data(bytes: &little, count: 2))
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        var little = value.littleEndian
        data.append(Data(bytes: &little, count: 4))
    }

    private static func appendUInt64(_ value: UInt64, to data: inout Data) {
        var little = value.littleEndian
        data.append(Data(bytes: &little, count: 8))
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func writeUInt16(_ value: UInt16, in data: inout Data, at offset: Int) {
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    private static func writeUInt32(_ value: UInt32, in data: inout Data, at offset: Int) {
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
        data[offset + 2] = UInt8((value >> 16) & 0xFF)
        data[offset + 3] = UInt8((value >> 24) & 0xFF)
    }
}

// swiftlint:enable trailing_comma
