// swiftlint:disable trailing_comma
import Foundation
import WebKit

private final nonisolated class SchemeTaskCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

/// Offline `WKURLSchemeHandler` serving `novels-epub://book/<path>` and `novels-epub://fonts/<filename>`.
/// Serializes `EPUBArchive` reads on a private background queue and tracks active tasks on `MainActor`
/// using an independent cancellation token (avoiding closure self-capture retain cycles) so no callbacks
/// are delivered after `stop`.
@MainActor
final class EPUBSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "novels-epub"

    private nonisolated static let htmlMediaTypes: Set<String> = [
        "application/xhtml+xml",
        "text/html",
    ]

    private let book: EPUBBook
    private let archive: EPUBArchive
    private let fontBundle: Bundle
    private let spineMediaTypesByPath: [String: String]
    private var currentCSS: String

    private struct ActiveSchemeTask {
        let token: SchemeTaskCancellationToken
        let task: any WKURLSchemeTask
    }

    private let ioQueue = DispatchQueue(label: "com.tungxuan.novels.epub.scheme-io", qos: .userInitiated)
    private var activeTasks: [ObjectIdentifier: ActiveSchemeTask] = [:]

    init(
        book: EPUBBook,
        archive: EPUBArchive,
        initialCSS: String,
        fontBundle: Bundle = .main
    ) {
        self.book = book
        self.archive = archive
        currentCSS = initialCSS
        self.fontBundle = fontBundle
        spineMediaTypesByPath = Dictionary(
            book.spine.map { ($0.href, $0.mediaType.lowercased()) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    func updateCSS(_ css: String) {
        currentCSS = css
    }

    func cancelAll() {
        for active in activeTasks.values {
            active.token.cancel()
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
        let spineTypesRef = spineMediaTypesByPath

        let token = SchemeTaskCancellationToken()
        activeTasks[taskID] = ActiveSchemeTask(token: token, task: urlSchemeTask)

        ioQueue.async { [weak self] in
            if token.isCancelled {
                return
            }
            let outcome = Self.loadResource(
                url: url,
                book: bookRef,
                archive: archiveRef,
                spineMediaTypesByPath: spineTypesRef,
                css: cssSnapshot,
                fontBundle: bundleRef
            )
            if token.isCancelled {
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      !token.isCancelled,
                      let active = self.activeTasks.removeValue(forKey: taskID)
                else { return }
                // swiftlint:disable switch_case_alignment
                switch outcome {
                    case let .success((response, data)):
                        active.task.didReceive(response)
                        active.task.didReceive(data)
                        active.task.didFinish()
                    case let .failure(error):
                        active.task.didFailWithError(error)
                }
                // swiftlint:enable switch_case_alignment
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let taskID = ObjectIdentifier(urlSchemeTask)
        if let active = activeTasks.removeValue(forKey: taskID) {
            active.token.cancel()
        }
    }

    // swiftlint:disable:next function_parameter_count
    private nonisolated static func loadResource(
        url: URL,
        book: EPUBBook,
        archive: EPUBArchive,
        spineMediaTypesByPath: [String: String],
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
                    let spineMIME = spineMediaTypesByPath[canonicalPath]
                    let normalizedSpineMIME = spineMIME.map(normalizedMediaType)
                    let serveAsHTML = Self.isHTMLResource(path: canonicalPath, mediaType: spineMIME)
                    if serveAsHTML {
                        let prepared = EPUBHTMLPreparer.prepareChapterHTML(rawData, css: css)
                        let response = makeResponse(
                            url: url,
                            mime: "text/html; charset=utf-8",
                            csp: EPUBThemeCSS.contentSecurityPolicy,
                            byteCount: prepared.count
                        )
                        return .success((response, prepared))
                    }
                    let mime = normalizedSpineMIME ?? EPUBArchive.mimeType(forPath: canonicalPath)
                    let response = makeResponse(
                        url: url,
                        mime: mime,
                        csp: "default-src 'none';",
                        byteCount: rawData.count
                    )
                    return .success((response, rawData))
                } catch {
                    return .failure(URLError(.cannotDecodeRawData))
                }
        }
        // swiftlint:enable switch_case_alignment
    }

    private nonisolated static func makeResponse(
        url: URL,
        mime: String,
        csp: String,
        byteCount: Int
    ) -> URLResponse {
        HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": mime,
                "Content-Security-Policy": csp,
            ]
        ) ?? URLResponse(
            url: url,
            mimeType: mime,
            expectedContentLength: byteCount,
            textEncodingName: nil
        )
    }

    private nonisolated static func loadBundledFont(url: URL, bundle: Bundle) -> Result<(URLResponse, Data), Error> {
        guard let rawPath = EPUBPathResolver.referencePath(fromSchemeURL: url),
              let resolved = EPUBPathResolver.resolveReference(rawPath, relativeToBaseDir: ""),
              !resolved.path.isEmpty,
              !resolved.path.contains("/")
        else {
            return .failure(URLError(.fileDoesNotExist))
        }
        let fileName = resolved.path
        guard EPUBThemeCSS.allowedFontFileNames.contains(fileName) else {
            return .failure(URLError(.fileDoesNotExist))
        }
        let nsName = fileName as NSString
        let resourceName = nsName.deletingPathExtension
        let ext = nsName.pathExtension
        guard !resourceName.isEmpty,
              !ext.isEmpty,
              let fileURL = bundle.url(forResource: resourceName, withExtension: ext),
              let data = try? Data(contentsOf: fileURL)
        else {
            return .failure(URLError(.fileDoesNotExist))
        }
        let mime = EPUBArchive.mimeType(forPath: fileName)
        let response: URLResponse = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": mime,
                "Content-Security-Policy": "default-src 'none';",
            ]
        ) ?? URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil)
        return .success((response, data))
    }

    nonisolated static func isHTMLResource(path: String, mediaType: String?) -> Bool {
        if let mediaType, htmlMediaTypes.contains(normalizedMediaType(mediaType)) {
            return true
        }
        return isHTMLDocument(path: path)
    }

    private nonisolated static func normalizedMediaType(_ mediaType: String) -> String {
        let base = mediaType.split(separator: ";", maxSplits: 1).first ?? Substring(mediaType)
        return base.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private nonisolated static func isHTMLDocument(path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return ext == "xhtml" || ext == "html" || ext == "htm" || ext == "xht"
    }
}

// swiftlint:enable trailing_comma
