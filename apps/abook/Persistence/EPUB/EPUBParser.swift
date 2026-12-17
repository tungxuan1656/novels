import Foundation
import SwiftSoup
import ZIPFoundation

nonisolated struct EPUBManifestItem: Sendable {
    let id: String
    let canonicalPath: String
    let mediaType: String
    let properties: Set<String>
}

nonisolated enum EPUBParser {
    private static let fontExtensions: Set<String> = ["ttf", "otf", "woff", "woff2"]

    static func parse(archive: EPUBArchive, fallbackTitle: String) throws -> EPUBBook {
        let opfCanonicalPath = try locateOPF(in: archive)
        let opfBasePath = EPUBPathResolver.parentDirectory(of: opfCanonicalPath)
        let opfXML = try readText(from: archive, path: opfCanonicalPath, errorOnMissing: .missingOPF)

        let opfDoc: Document
        do {
            opfDoc = try SwiftSoup.parse(opfXML, "", Parser.xmlParser())
        } catch {
            throw EPUBError.malformedOPF
        }

        let manifest = try parseManifest(opfDoc: opfDoc, opfBasePath: opfBasePath, archive: archive)
        let rawSpine = try parseSpine(opfDoc: opfDoc, manifest: manifest)
        let spinePaths = Set(rawSpine.map(\.href))
        let obfuscatedFonts = try validateEncryptionAndCollectObfuscatedFonts(
            archive: archive,
            manifestByPath: Dictionary(
                manifest.values.map { ($0.canonicalPath, $0) },
                uniquingKeysWith: { first, _ in first }
            ),
            spinePaths: spinePaths
        )

        let rawTitle = extractTitle(opfDoc: opfDoc, fallbackTitle: fallbackTitle)
        let slug = SlugValidator.slugify(rawTitle)
        guard SlugValidator.isValid(slug) else {
            throw EPUBError.invalidSlug
        }
        let author = extractAuthor(opfDoc: opfDoc)
        let language = extractFirstTagText(opfDoc: opfDoc, localNames: ["language"])
        let coverPath = extractCoverPath(opfDoc: opfDoc, manifest: manifest)

        let toc = EPUBTOCParser.parse(
            archive: archive,
            opfDoc: opfDoc,
            manifest: manifest,
            spine: rawSpine
        )
        let enrichedSpine = enrichSpineTitles(spine: rawSpine, toc: toc)

        return EPUBBook(
            id: slug,
            importId: UUID(),
            title: rawTitle,
            author: author,
            language: language,
            coverPath: coverPath,
            coverFileName: nil,
            opfBasePath: opfBasePath,
            spine: enrichedSpine,
            toc: toc,
            obfuscatedFontPaths: obfuscatedFonts,
            importedAt: Date()
        )
    }

    static func decodeText(_ data: Data) -> String? {
        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.index(after: data.startIndex)]
            if (b0 == 0xFE && b1 == 0xFF) || (b0 == 0xFF && b1 == 0xFE) {
                return String(data: data, encoding: .utf16)
            }
            if data.count >= 4, data.count % 2 == 0 {
                if b0 == 0x00, b1 == 0x3C, let utf16BE = String(data: data, encoding: .utf16BigEndian) {
                    return utf16BE
                }
                if b0 == 0x3C, b1 == 0x00, let utf16LE = String(data: data, encoding: .utf16LittleEndian) {
                    return utf16LE
                }
            }
        }
        let stripped = EPUBArchive.stripUTF8BOM(data)
        if let utf8 = String(data: stripped, encoding: .utf8) {
            return utf8
        }
        if let cp1252 = String(data: data, encoding: .windowsCP1252) {
            return cp1252
        }
        return String(data: data, encoding: .isoLatin1)
    }

    // MARK: - Container & OPF

    private static func locateOPF(in archive: EPUBArchive) throws -> String {
        // swiftlint:disable switch_case_alignment
        switch archive.lookup("META-INF/container.xml") {
            case .ambiguous:
                throw EPUBError.unsafePath
            case let .found(entry, _):
                let data = try archive.extractData(forEntry: entry)
                guard let xml = decodeText(data),
                      let doc = try? SwiftSoup.parse(xml, "", Parser.xmlParser())
                else {
                    throw EPUBError.missingOPF
                }
                let rootfiles = elements(in: doc, matchingLocalName: "rootfile")
                for rootfile in rootfiles {
                    let fullPath = (try? rootfile.attr("full-path")) ?? ""
                    guard !fullPath.isEmpty,
                          let resolved = EPUBPathResolver.resolveReference(fullPath, relativeToBaseDir: ""),
                          !resolved.path.isEmpty
                    else { continue }
                    switch archive.lookup(resolved.path) {
                        case let .found(_, canonical):
                            return canonical
                        case .ambiguous:
                            throw EPUBError.unsafePath
                        case .missing:
                            throw EPUBError.missingOPF
                    }
                }
                throw EPUBError.missingOPF
            case .missing:
                let opfCandidates = archive.orderedPaths.filter { $0.lowercased().hasSuffix(".opf") }
                guard opfCandidates.count == 1 else {
                    throw EPUBError.missingOPF
                }
                return opfCandidates[0]
        }
        // swiftlint:enable switch_case_alignment
    }

    private static func parseManifest(
        opfDoc: Document,
        opfBasePath: String,
        archive: EPUBArchive
    ) throws -> [String: EPUBManifestItem] {
        var result: [String: EPUBManifestItem] = [:]
        for element in elements(in: opfDoc, matchingLocalName: "item") {
            let itemId = (try? element.attr("id"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let href = (try? element.attr("href"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !itemId.isEmpty, !href.isEmpty else { continue }
            guard let resolved = EPUBPathResolver.resolveReference(href, relativeToBaseDir: opfBasePath),
                  !resolved.path.isEmpty
            else { continue }

            let canonicalPath: String
            // swiftlint:disable switch_case_alignment
            switch archive.lookup(resolved.path) {
                case let .found(_, canonical):
                    canonicalPath = canonical
                case .ambiguous:
                    throw EPUBError.unsafePath
                case .missing:
                    continue
            }
            // swiftlint:enable switch_case_alignment

            let mediaType = (try? element.attr("media-type"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let propsRaw = (try? element.attr("properties")) ?? ""
            let props = Set(propsRaw.split(whereSeparator: { $0.isWhitespace }).map(String.init))
            result[itemId] = EPUBManifestItem(
                id: itemId,
                canonicalPath: canonicalPath,
                mediaType: EPUBArchive.mimeType(forPath: canonicalPath, manifestMediaType: mediaType),
                properties: props
            )
        }
        return result
    }

    private static func parseSpine(
        opfDoc: Document,
        manifest: [String: EPUBManifestItem]
    ) throws -> [EPUBSpineItem] {
        var items: [EPUBSpineItem] = []
        var idCounts: [String: Int] = [:]
        let itemRefs = elements(in: opfDoc, matchingLocalName: "itemref")
        guard itemRefs.count <= EPUBArchive.defaultMaxEntryCount else {
            throw EPUBError.archiveTooLarge
        }
        for element in itemRefs {
            let idref = (try? element.attr("idref"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !idref.isEmpty, let manifestItem = manifest[idref] else { continue }
            let linearAttr = (try? element.attr("linear"))?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let linear = linearAttr != "no"
            let count = (idCounts[idref] ?? 0) + 1
            idCounts[idref] = count
            let uniqueId = count == 1 ? idref : "\(idref)-\(count)"
            items.append(EPUBSpineItem(
                id: uniqueId,
                href: manifestItem.canonicalPath,
                mediaType: manifestItem.mediaType,
                title: nil,
                linear: linear
            ))
        }
        guard !items.isEmpty else {
            throw EPUBError.emptySpine
        }
        return items
    }

    // MARK: - Fail-Closed DRM Check

    private static func validateEncryptionAndCollectObfuscatedFonts(
        archive: EPUBArchive,
        manifestByPath: [String: EPUBManifestItem],
        spinePaths: Set<String>
    ) throws -> Set<String> {
        let entry: Entry
        // swiftlint:disable switch_case_alignment
        switch archive.lookup("META-INF/encryption.xml") {
            case .missing:
                return []
            case .ambiguous:
                throw EPUBError.drmProtected
            case let .found(foundEntry, _):
                entry = foundEntry
        }
        // swiftlint:enable switch_case_alignment

        let data: Data
        do {
            data = try archive.extractData(forEntry: entry)
        } catch {
            throw EPUBError.drmProtected
        }

        let encryptionEntries = try EPUBEncryptionXMLParser.parse(data)
        var obfuscatedFonts = Set<String>()
        for item in encryptionEntries {
            guard let resolved = EPUBPathResolver.resolveReference(item.rawURI, relativeToBaseDir: ""),
                  !resolved.path.isEmpty,
                  resolved.fragment == nil
            else {
                throw EPUBError.drmProtected
            }

            let canonicalPath: String
            // swiftlint:disable switch_case_alignment
            switch archive.lookup(resolved.path) {
                case let .found(_, canonical):
                    canonicalPath = canonical
                case .missing, .ambiguous:
                    throw EPUBError.drmProtected
            }
            // swiftlint:enable switch_case_alignment

            guard !spinePaths.contains(canonicalPath),
                  isVerifiedFontResource(path: canonicalPath, manifestItem: manifestByPath[canonicalPath])
            else {
                throw EPUBError.drmProtected
            }
            obfuscatedFonts.insert(canonicalPath)
        }
        return obfuscatedFonts
    }
}

private nonisolated extension EPUBParser {
    static func isVerifiedFontResource(path: String, manifestItem: EPUBManifestItem?) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        guard fontExtensions.contains(ext) else {
            return false
        }
        if let mediaType = manifestItem?.mediaType.lowercased() {
            return mediaType.hasPrefix("font/")
                || mediaType.hasPrefix("application/font-")
                || mediaType.hasPrefix("application/x-font-")
                || mediaType == "application/vnd.ms-opentype"
                || mediaType == "application/octet-stream"
        }
        return true
    }

    // MARK: - Metadata Helpers

    static func extractTitle(opfDoc: Document, fallbackTitle: String) -> String {
        if let title = extractFirstTagText(opfDoc: opfDoc, localNames: ["title"]), !title.isEmpty {
            return title
        }
        let trimmedFallback = fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedFallback.isEmpty ? "Sách không tên" : trimmedFallback
    }

    static func extractAuthor(opfDoc: Document) -> String? {
        let creators = elements(in: opfDoc, matchingLocalName: "creator")
        for creator in creators {
            let role = (try? creator.attr("opf:role"))?.lowercased() ?? (try? creator.attr("role"))?.lowercased()
            if role == "aut", let text = cleanedText(creator) {
                return text
            }
        }
        return creators.compactMap(cleanedText).first
    }

    static func extractCoverPath(
        opfDoc: Document,
        manifest: [String: EPUBManifestItem]
    ) -> String? {
        if let item = manifest.values.first(where: { $0.properties.contains("cover-image") }) {
            return item.canonicalPath
        }
        for meta in elements(in: opfDoc, matchingLocalName: "meta") {
            let name = (try? meta.attr("name"))?.lowercased()
            if name == "cover", let content = try? meta.attr("content"), !content.isEmpty {
                if let item = manifest[content], item.mediaType.hasPrefix("image/") {
                    return item.canonicalPath
                }
                if let item = manifest.values.first(where: {
                    $0.canonicalPath.lowercased().hasSuffix(content.lowercased()) && $0.mediaType.hasPrefix("image/")
                }) {
                    return item.canonicalPath
                }
            }
        }
        return manifest.values.first(where: {
            $0.mediaType.hasPrefix("image/")
                && ($0.id.lowercased().contains("cover") || $0.canonicalPath.lowercased().contains("cover"))
        })?.canonicalPath
    }

    static func enrichSpineTitles(spine: [EPUBSpineItem], toc: [EPUBTOCItem]) -> [EPUBSpineItem] {
        var titlesByIndex: [Int: String] = [:]
        func walk(_ items: [EPUBTOCItem]) {
            for item in items {
                if let idx = item.spineIndex, titlesByIndex[idx] == nil, !item.title.isEmpty {
                    titlesByIndex[idx] = item.title
                }
                walk(item.children)
            }
        }
        walk(toc)
        return spine.enumerated().map { index, item in
            EPUBSpineItem(
                id: item.id,
                href: item.href,
                mediaType: item.mediaType,
                title: titlesByIndex[index] ?? item.title,
                linear: item.linear
            )
        }
    }

    static func readText(from archive: EPUBArchive, path: String, errorOnMissing: EPUBError) throws -> String {
        guard case let .found(entry, _) = archive.lookup(path) else {
            throw errorOnMissing
        }
        let data = try archive.extractData(forEntry: entry)
        guard let text = decodeText(data) else {
            throw EPUBError.malformedOPF
        }
        return text
    }

    static func extractFirstTagText(opfDoc: Document, localNames: [String]) -> String? {
        for localName in localNames {
            if let text = elements(in: opfDoc, matchingLocalName: localName).compactMap(cleanedText).first {
                return text
            }
        }
        return nil
    }

    static func cleanedText(_ element: Element) -> String? {
        guard let raw = try? element.text() else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

nonisolated extension EPUBParser {
    static func elements(in root: Element, matchingLocalName target: String) -> [Element] {
        let lowerTarget = target.lowercased()
        guard let all = try? root.getAllElements().array() else { return [] }
        return all.filter { localTagName($0) == lowerTarget }
    }

    static func localTagName(_ element: Element) -> String {
        let raw = element.tagName().lowercased()
        if let colon = raw.lastIndex(of: ":") {
            return String(raw[raw.index(after: colon)...])
        }
        return raw
    }
}
