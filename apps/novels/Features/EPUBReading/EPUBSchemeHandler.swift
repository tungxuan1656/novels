// swiftlint:disable trailing_comma
import Foundation
import WebKit

/// Serves EPUB archive entries and bundled fonts offline over `novels-epub://`.
/// Serializes all `EPUBArchive` reads on one background queue and guarantees zero callbacks after `stop`.
@MainActor
final class EPUBSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "novels-epub"

    private let book: EPUBBook
    private let archive: EPUBArchive
    private let fontBundle: Bundle
    private let ioQueue = DispatchQueue(label: "com.tungxuan.novels.epub-io", qos: .userInitiated)
    private var currentCSS: String
    private var activeTasks: [ObjectIdentifier: DispatchWorkItem] = [:]

    init(book: EPUBBook, archive: EPUBArchive, initialCSS: String, fontBundle: Bundle = .main) {
        self.book = book
        self.archive = archive
        currentCSS = initialCSS
        self.fontBundle = fontBundle
    }

    func updateCSS(_ css: String) {
        currentCSS = css
    }

    func cancelAll() {
        for item in activeTasks.values {
            item.cancel()
        }
        activeTasks.removeAll()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let taskID = ObjectIdentifier(urlSchemeTask)
        let cssSnapshot = currentCSS
        let archiveRef = archive
        let bookRef = book
        let bundleRef = fontBundle

        var workItem: DispatchWorkItem?
        workItem = DispatchWorkItem { [weak self] in
            if workItem?.isCancelled == true {
                return
            }
            let outcome = Self.loadResource(
                url: url,
                book: bookRef,
                archive: archiveRef,
                css: cssSnapshot,
                fontBundle: bundleRef
            )
            DispatchQueue.main.async { [weak self] in
                guard let self, self.activeTasks.removeValue(forKey: taskID) != nil else { return }
                // swiftlint:disable switch_case_alignment
                switch outcome {
                    case let .success((response, data)):
                        urlSchemeTask.didReceive(response)
                        urlSchemeTask.didReceive(data)
                        urlSchemeTask.didFinish()
                    case let .failure(error):
                        urlSchemeTask.didFailWithError(error)
                }
                // swiftlint:enable switch_case_alignment
            }
        }
        if let workItem {
            activeTasks[taskID] = workItem
            ioQueue.async(execute: workItem)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let taskID = ObjectIdentifier(urlSchemeTask)
        if let item = activeTasks.removeValue(forKey: taskID) {
            item.cancel()
        }
    }

    private nonisolated static func loadResource(
        url: URL,
        book: EPUBBook,
        archive: EPUBArchive,
        css: String,
        fontBundle: Bundle
    ) -> Result<(URLResponse, Data), Error> {
        guard url.scheme?.lowercased() == scheme, let host = url.host?.lowercased() else {
            return .failure(URLError(.unsupportedURL))
        }
        if host == "fonts" {
            return loadBundledFont(url: url, bundle: fontBundle)
        }
        guard host == "book",
              let rawRef = EPUBPathResolver.referencePath(fromSchemeURL: url),
              let resolved = EPUBPathResolver.resolveReference(rawRef, relativeToBaseDir: ""),
              !resolved.path.isEmpty
        else {
            return .failure(URLError(.fileDoesNotExist))
        }

        // swiftlint:disable switch_case_alignment
        switch archive.lookup(resolved.path) {
            case .missing, .ambiguous:
                return .failure(URLError(.fileDoesNotExist))
            case let .found(entry, canonicalPath):
                if book.obfuscatedFontPaths.contains(canonicalPath) {
                    return .failure(URLError(.fileDoesNotExist))
                }
                do {
                    let rawData = try archive.extractData(forEntry: entry)
                    if isHTMLDocument(path: canonicalPath) {
                        let prepared = EPUBHTMLPreparer.prepareChapterHTML(rawData, css: css)
                        let headers = [
                            "Content-Type": "text/html; charset=utf-8",
                            "Content-Security-Policy": EPUBThemeCSS.contentSecurityPolicy,
                        ]
                        if let response = HTTPURLResponse(
                            url: url,
                            statusCode: 200,
                            httpVersion: "HTTP/1.1",
                            headerFields: headers
                        ) {
                            return .success((response, prepared))
                        }
                    }
                    let mime = EPUBArchive.mimeType(forPath: canonicalPath)
                    let headers = [
                        "Content-Type": mime,
                        "Content-Security-Policy": "default-src 'none';",
                    ]
                    let response: URLResponse = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: headers
                    ) ?? URLResponse(
                        url: url,
                        mimeType: mime,
                        expectedContentLength: rawData.count,
                        textEncodingName: nil
                    )
                    return .success((response, rawData))
                } catch {
                    return .failure(URLError(.cannotDecodeRawData))
                }
        }
        // swiftlint:enable switch_case_alignment
    }

    private nonisolated static func loadBundledFont(url: URL, bundle: Bundle) -> Result<(URLResponse, Data), Error> {
        guard let rawName = EPUBPathResolver.referencePath(fromSchemeURL: url),
              !rawName.contains("/"),
              EPUBThemeCSS.allowedFontFileNames.contains(rawName)
        else {
            return .failure(URLError(.fileDoesNotExist))
        }
        let stem = (rawName as NSString).deletingPathExtension
        let ext = (rawName as NSString).pathExtension
        guard let fontURL = bundle.url(forResource: stem, withExtension: ext),
              let data = try? Data(contentsOf: fontURL)
        else {
            return .failure(URLError(.fileDoesNotExist))
        }
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "font/ttf"]
        ) ?? URLResponse(
            url: url,
            mimeType: "font/ttf",
            expectedContentLength: data.count,
            textEncodingName: nil
        )
        return .success((response, data))
    }

    private nonisolated static func isHTMLDocument(path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return ext == "xhtml" || ext == "xht" || ext == "html" || ext == "htm"
    }
}

// swiftlint:enable trailing_comma
