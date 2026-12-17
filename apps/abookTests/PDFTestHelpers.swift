import CoreGraphics
import Foundation
import PDFKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

enum PDFTestBuilder {
    static func writePDF(
        to url: URL,
        title: String = "Sách Mẫu PDF",
        author: String? = "Tác Giả PDF",
        pages: [String],
        pageSize: CGSize = CGSize(width: 612, height: 792),
        outlineTitles: [(title: String, pageIndex: Int)] = [],
        includeExternalOutlineLink: Bool = false,
        password: String? = nil
    ) throws {
        let data = try renderPagesData(pages: pages, pageSize: pageSize)
        guard let document = PDFDocument(data: data) else {
            throw NSError(domain: "PDFTestBuilder", code: 2)
        }
        var attributes: [PDFDocumentAttribute: Any] = [.titleAttribute: title]
        if let author {
            attributes[.authorAttribute] = author
        }
        document.documentAttributes = attributes

        attachOutline(
            to: document,
            outlineTitles: outlineTitles,
            includeExternalOutlineLink: includeExternalOutlineLink
        )

        var writeOptions: [PDFDocumentWriteOption: Any] = [:]
        if let password {
            writeOptions[.userPasswordOption] = password
            writeOptions[.ownerPasswordOption] = password
        }
        guard document.write(to: url, withOptions: writeOptions) else {
            throw NSError(domain: "PDFTestBuilder", code: 3)
        }
    }

    private static func renderPagesData(pages: [String], pageSize: CGSize) throws -> Data {
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        #if os(iOS)
        let renderer = UIGraphicsPDFRenderer(bounds: mediaBox)
        return renderer.pdfData { context in
            for pageText in pages {
                context.beginPage()
                UIColor.white.setFill()
                context.fill(mediaBox)
                if !pageText.isEmpty {
                    let rect = CGRect(x: 40, y: 40, width: mediaBox.width - 80, height: mediaBox.height - 80)
                    var attrs: [NSAttributedString.Key: Any] = [:]
                    attrs[.font] = UIFont.systemFont(ofSize: 16)
                    attrs[.foregroundColor] = UIColor.black
                    (pageText as NSString).draw(in: rect, withAttributes: attrs)
                }
            }
        }
        #else
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else {
            throw NSError(domain: "PDFTestBuilder", code: 1)
        }

        for pageText in pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(mediaBox)
            if !pageText.isEmpty {
                let rect = CGRect(x: 40, y: 40, width: mediaBox.width - 80, height: mediaBox.height - 80)
                let graphicsContext = NSGraphicsContext(cgContext: context, flipped: false)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = graphicsContext
                var attrs: [NSAttributedString.Key: Any] = [:]
                attrs[.font] = NSFont.systemFont(ofSize: 16)
                attrs[.foregroundColor] = NSColor.black
                (pageText as NSString).draw(in: rect, withAttributes: attrs)
                NSGraphicsContext.restoreGraphicsState()
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
        #endif
    }

    private static func attachOutline(
        to document: PDFDocument,
        outlineTitles: [(title: String, pageIndex: Int)],
        includeExternalOutlineLink: Bool
    ) {
        guard !outlineTitles.isEmpty || includeExternalOutlineLink else { return }
        let root = PDFOutline()
        for item in outlineTitles {
            if let page = document.page(at: item.pageIndex) {
                let child = PDFOutline()
                child.label = item.title
                child.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: 792))
                root.insertChild(child, at: root.numberOfChildren)
            }
        }
        if includeExternalOutlineLink, let externalURL = URL(string: "https://example.com/blocked") {
            let external = PDFOutline()
            external.label = "External Link"
            external.action = PDFActionURL(url: externalURL)
            root.insertChild(external, at: root.numberOfChildren)
        }
        document.outlineRoot = root
    }
}
