import Foundation
import PDFKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

nonisolated extension FilePDFRepository {
    func replaceDestination(_ destination: URL, with staged: StagedPDFImport) throws {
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
            PDFTempRegistry.unregister(staged.stagingDirectory)
        } catch {
            discardImport(staged)
            throw PDFError.saveFailed
        }
    }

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
            throw PDFError.fileNotAccessible
        }
    }

    func copyCoordinatedFile(from sourceURL: URL, to destinationURL: URL) throws {
        if let attrs = try? fileManager.attributesOfItem(atPath: sourceURL.path),
           let size = attrs[.size] as? NSNumber,
           size.uint64Value > maxSourceBytes
        { // swiftlint:disable:this opening_brace
            throw PDFError.fileTooLarge
        }
        let reader: FileHandle
        do {
            reader = try FileHandle(forReadingFrom: sourceURL)
        } catch {
            throw PDFError.fileNotAccessible
        }
        defer { try? reader.close() }

        guard fileManager.createFile(atPath: destinationURL.path, contents: nil) else {
            throw PDFError.saveFailed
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
                throw PDFError.fileNotAccessible
            }
            if chunk.isEmpty {
                break
            }
            copied += UInt64(chunk.count)
            if copied > maxSourceBytes {
                throw PDFError.fileTooLarge
            }
            do {
                try writer.write(contentsOf: chunk)
            } catch {
                throw PDFError.saveFailed
            }
        }
    }

    func resolvedTitle(document: PDFDocument, fallbackTitle: String) -> String {
        if let raw = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        let trimmedFallback = fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedFallback.isEmpty {
            return trimmedFallback
        }
        return String(localized: "common.untitledBook", defaultValue: "Sách không tên")
    }

    func resolvedAuthor(document: PDFDocument) -> String? {
        guard let raw = document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func resolvedSlug(title: String, fallbackTitle: String) -> String {
        for candidate in [title, fallbackTitle] {
            let slug = SlugValidator.slugify(candidate)
            if !slug.isEmpty, SlugValidator.isValid(slug) {
                return slug
            }
        }
        return "pdf-\(UUID().uuidString.prefix(8).lowercased())"
    }

    func extractOutline(from document: PDFDocument) -> [PDFOutlineItem] {
        guard let rootOutline = document.outlineRoot else { return [] }
        var totalItems = 0

        func walk(_ node: PDFOutline, depth: Int, prefix: String) -> [PDFOutlineItem] {
            guard depth <= Self.maxOutlineDepth, totalItems < Self.maxOutlineItems else { return [] }
            var items: [PDFOutlineItem] = []
            for idx in 0 ..< node.numberOfChildren {
                guard totalItems < Self.maxOutlineItems, let child = node.child(at: idx) else { break }
                let id = prefix.isEmpty ? "\(idx)" : "\(prefix)-\(idx)"
                let pageIndex = localPageIndex(for: child, in: document)
                let label = child.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                totalItems += 1
                let children = walk(child, depth: depth + 1, prefix: id)
                guard pageIndex != nil || !children.isEmpty else { continue }
                let resolvedLabel = label.isEmpty
                    ? pageIndex.map {
                        String(localized: "pdf.pageNumber", defaultValue: "Trang \($0 + 1)")
                    } ?? String(localized: "pdf.sectionNumber", defaultValue: "Mục \(idx + 1)")
                    : label
                items.append(PDFOutlineItem(
                    id: id,
                    title: resolvedLabel,
                    pageIndex: pageIndex,
                    children: children
                ))
            }
            return items
        }

        return walk(rootOutline, depth: 0, prefix: "")
    }

    func localPageIndex(for outline: PDFOutline, in document: PDFDocument) -> Int? {
        if let destPage = outline.destination?.page {
            let idx = document.index(for: destPage)
            return idx != NSNotFound && idx >= 0 && idx < document.pageCount ? idx : nil
        }
        if let goTo = outline.action as? PDFActionGoTo, let destPage = goTo.destination.page {
            let idx = document.index(for: destPage)
            return idx != NSNotFound && idx >= 0 && idx < document.pageCount ? idx : nil
        }
        return nil
    }

    func renderCoverIfPresent(document: PDFDocument, into stagingDir: URL) -> String? {
        guard let firstPage = document.page(at: 0) else { return nil }
        let bounds = firstPage.bounds(for: .cropBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(Self.maxCoverDimension / max(bounds.width, bounds.height), 1.0)
        let targetSize = CGSize(
            width: max(1, (bounds.width * scale).rounded()),
            height: max(1, (bounds.height * scale).rounded())
        )
        let image = firstPage.thumbnail(of: targetSize, for: .cropBox)
        #if os(iOS)
        guard let pngData = image.pngData() else { return nil }
        #else
        guard let tiffData = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiffData),
              let pngData = rep.representation(using: .png, properties: [:])
        else { return nil }
        #endif
        guard !pngData.isEmpty, UInt64(pngData.count) <= Self.maxCoverBytes else { return nil }
        let fileName = "cover.png"
        let url = stagingDir.appendingPathComponent(fileName, isDirectory: false)
        guard (try? pngData.write(to: url, options: .atomic)) != nil else { return nil }
        return fileName
    }

    func inspectDestination(slug: String) -> ExistingPDFDestination {
        let folder = root.appendingPathComponent(slug, isDirectory: true)
        guard fileManager.fileExists(atPath: folder.path) else {
            return .none
        }
        if let valid = validatedBook(at: folder) {
            return .valid(valid)
        }
        return .corrupt(slug: slug)
    }

    func validatedBook(at folderURL: URL) -> PDFBook? {
        let metadataURL = folderURL.appendingPathComponent("metadata.json", isDirectory: false)
        let pdfURL = folderURL.appendingPathComponent("book.pdf", isDirectory: false)
        guard fileManager.fileExists(atPath: metadataURL.path),
              fileManager.fileExists(atPath: pdfURL.path),
              let data = try? Data(contentsOf: metadataURL),
              let book = try? makeDecoder().decode(PDFBook.self, from: data),
              book.pageCount > 0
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
