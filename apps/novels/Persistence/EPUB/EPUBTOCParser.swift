import Foundation
import SwiftSoup
import ZIPFoundation

nonisolated enum EPUBTOCParser {
    static func parse(
        archive: EPUBArchive,
        opfDoc: Document,
        manifest: [String: EPUBManifestItem],
        spine: [EPUBSpineItem]
    ) -> [EPUBTOCItem] {
        if let navItem = manifest.values.first(where: { $0.properties.contains("nav") }) {
            let navTOC = parseEPUB3Nav(archive: archive, navPath: navItem.canonicalPath, spine: spine)
            if !navTOC.isEmpty {
                return navTOC
            }
        }
        if let ncxPath = locateNCXPath(opfDoc: opfDoc, manifest: manifest) {
            let ncxTOC = parseEPUB2NCX(archive: archive, ncxPath: ncxPath, spine: spine)
            if !ncxTOC.isEmpty {
                return ncxTOC
            }
        }
        return []
    }

    // MARK: - EPUB 3 nav.xhtml

    private static func parseEPUB3Nav(
        archive: EPUBArchive,
        navPath: String,
        spine: [EPUBSpineItem]
    ) -> [EPUBTOCItem] {
        guard case let .found(entry, _) = archive.lookup(navPath),
              let data = try? archive.extractData(forEntry: entry),
              let html = EPUBParser.decodeText(data),
              let doc = try? SwiftSoup.parse(html)
        else {
            return []
        }
        let navs = EPUBParser.elements(in: doc, matchingLocalName: "nav")
        let tocNav = navs.first(where: { nav in
            let epubType = ((try? nav.attr("epub:type")) ?? "").lowercased()
            let role = ((try? nav.attr("role")) ?? "").lowercased()
            return epubType.split(whereSeparator: { $0.isWhitespace }).contains("toc")
                || role.contains("doc-toc")
        }) ?? navs.first(where: { !((try? $0.select("ol").array().isEmpty) ?? true) })

        guard let tocNav,
              let rootList = tocNav.children().array().first(where: { $0.tagName().lowercased() == "ol" })
              ?? (try? tocNav.select("ol").first())
        else {
            return []
        }

        let baseDir = EPUBPathResolver.parentDirectory(of: navPath)
        return parseNavList(rootList, prefix: "", baseDir: baseDir, archive: archive, spine: spine)
    }

    private static func parseNavList(
        _ list: Element,
        prefix: String,
        baseDir: String,
        archive: EPUBArchive,
        spine: [EPUBSpineItem]
    ) -> [EPUBTOCItem] {
        var items: [EPUBTOCItem] = []
        let listItems = list.children().array().filter { $0.tagName().lowercased() == "li" }
        for (offset, li) in listItems.enumerated() {
            let itemId = prefix.isEmpty ? "\(offset)" : "\(prefix).\(offset)"
            let directChildren = li.children().array()
            let anchor = directChildren.first(where: { $0.tagName().lowercased() == "a" })
            let labelNode = anchor ?? directChildren.first(where: {
                let tag = $0.tagName().lowercased()
                return tag == "span" || tag == "p" || tag.hasPrefix("h")
            })
            let title = ((try? labelNode?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            var resolvedHref: String?
            var fragment: String?
            var spineIndex: Int?
            let rawHref = (try? anchor?.attr("href")) ?? ""
            if !rawHref.isEmpty,
               let resolved = EPUBPathResolver.resolveReference(rawHref, relativeToBaseDir: baseDir)
            { // swiftlint:disable:this opening_brace
                if !resolved.path.isEmpty, case let .found(_, canonical) = archive.lookup(resolved.path) {
                    resolvedHref = canonical
                    fragment = resolved.fragment
                    spineIndex = matchSpineIndex(canonicalPath: canonical, spine: spine)
                }
            }

            let nestedLists = directChildren.filter { $0.tagName().lowercased() == "ol" }
            let children = nestedLists.flatMap {
                parseNavList($0, prefix: itemId, baseDir: baseDir, archive: archive, spine: spine)
            }
            if !title.isEmpty || !children.isEmpty {
                items.append(EPUBTOCItem(
                    id: itemId,
                    title: title.isEmpty ? "Mục \(offset + 1)" : title,
                    href: resolvedHref,
                    fragment: fragment,
                    spineIndex: spineIndex,
                    children: children
                ))
            }
        }
        return items
    }

    // MARK: - EPUB 2 toc.ncx

    private static func locateNCXPath(
        opfDoc: Document,
        manifest: [String: EPUBManifestItem]
    ) -> String? {
        if let spineElement = EPUBParser.elements(in: opfDoc, matchingLocalName: "spine").first,
           let tocId = try? spineElement.attr("toc"),
           !tocId.isEmpty,
           let item = manifest[tocId]
        { // swiftlint:disable:this opening_brace
            return item.canonicalPath
        }
        return manifest.values.first(where: {
            $0.mediaType.lowercased() == "application/x-dtbncx+xml"
                || $0.canonicalPath.lowercased().hasSuffix(".ncx")
        })?.canonicalPath
    }

    private static func parseEPUB2NCX(
        archive: EPUBArchive,
        ncxPath: String,
        spine: [EPUBSpineItem]
    ) -> [EPUBTOCItem] {
        guard case let .found(entry, _) = archive.lookup(ncxPath),
              let data = try? archive.extractData(forEntry: entry),
              let xml = EPUBParser.decodeText(data),
              let doc = try? SwiftSoup.parse(xml, "", Parser.xmlParser()),
              let navMap = EPUBParser.elements(in: doc, matchingLocalName: "navmap").first
        else {
            return []
        }
        let baseDir = EPUBPathResolver.parentDirectory(of: ncxPath)
        return parseNavPoints(in: navMap, prefix: "", baseDir: baseDir, archive: archive, spine: spine)
    }

    private static func parseNavPoints(
        in parent: Element,
        prefix: String,
        baseDir: String,
        archive: EPUBArchive,
        spine: [EPUBSpineItem]
    ) -> [EPUBTOCItem] {
        let navPoints = parent.children().array().filter { EPUBParser.localTagName($0) == "navpoint" }
        var items: [EPUBTOCItem] = []
        for (offset, navPoint) in navPoints.enumerated() {
            let itemId = prefix.isEmpty ? "\(offset)" : "\(prefix).\(offset)"
            let directChildren = navPoint.children().array()
            let label = directChildren.first(where: { EPUBParser.localTagName($0) == "navlabel" })
            let textNode = label.flatMap { EPUBParser.elements(in: $0, matchingLocalName: "text").first }
            let title = ((try? textNode?.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            let content = directChildren.first(where: { EPUBParser.localTagName($0) == "content" })
            var resolvedHref: String?
            var fragment: String?
            var spineIndex: Int?
            let rawSrc = (try? content?.attr("src")) ?? ""
            if !rawSrc.isEmpty,
               let resolved = EPUBPathResolver.resolveReference(rawSrc, relativeToBaseDir: baseDir)
            { // swiftlint:disable:this opening_brace
                if !resolved.path.isEmpty, case let .found(_, canonical) = archive.lookup(resolved.path) {
                    resolvedHref = canonical
                    fragment = resolved.fragment
                    spineIndex = matchSpineIndex(canonicalPath: canonical, spine: spine)
                }
            }

            let children = parseNavPoints(
                in: navPoint,
                prefix: itemId,
                baseDir: baseDir,
                archive: archive,
                spine: spine
            )
            if !title.isEmpty || !children.isEmpty {
                items.append(EPUBTOCItem(
                    id: itemId,
                    title: title.isEmpty ? "Mục \(offset + 1)" : title,
                    href: resolvedHref,
                    fragment: fragment,
                    spineIndex: spineIndex,
                    children: children
                ))
            }
        }
        return items
    }

    private static func matchSpineIndex(canonicalPath: String, spine: [EPUBSpineItem]) -> Int? {
        if let exact = spine.firstIndex(where: { $0.href == canonicalPath }) {
            return exact
        }
        let lower = canonicalPath.lowercased()
        let matches = spine.indices.filter { spine[$0].href.lowercased() == lower }
        return matches.count == 1 ? matches[0] : nil
    }
}
