// swiftlint:disable trailing_comma
import Foundation
import WebKit

/// Custom URL scheme handler strictly for `abook-pi://` (completely separate from `abook-epub://`).
///
/// Serves ONLY the three static prebuilt engine files (`index.html`, `engine.js`, `quickjs.wasm`)
/// from `bundleDirectory` and forwards `abook-pi://app/net` to `NetProxy`. Rejects all other paths,
/// traversal attempts, and any request from a replaced/stale `WKWebView`.
@MainActor
final class EngineSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "abook-pi"
    static let host = "app"

    private static let allowedStaticFiles: [String: String] = [
        "/index.html": "text/html; charset=utf-8",
        "/engine.js": "application/javascript; charset=utf-8",
        "/quickjs.wasm": "application/wasm",
    ]

    let bundleDirectory: URL
    let netProxy: NetProxy
    var isCurrentWebView: ((WKWebView) -> Bool)?

    init(bundleDirectory: URL, netProxy: NetProxy) {
        self.bundleDirectory = bundleDirectory
        self.netProxy = netProxy
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        if let isCurrentWebView, !isCurrentWebView(webView) {
            urlSchemeTask.didFailWithError(URLError(.cancelled))
            return
        }
        guard let url = urlSchemeTask.request.url,
              url.scheme?.lowercased() == Self.scheme,
              url.host?.lowercased() == Self.host
        else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }

        let path = url.path
        if path == "/net" {
            netProxy.start(urlSchemeTask)
            return
        }

        guard let contentType = Self.allowedStaticFiles[path] else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let fileName = String(path.dropFirst())
        let fileURL = bundleDirectory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: fileURL) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": contentType,
                "Content-Length": String(data.count),
                "Cache-Control": "no-store",
            ]
        )!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        if urlSchemeTask.request.url?.path == "/net" {
            netProxy.stop(urlSchemeTask)
        }
    }
}

// swiftlint:enable trailing_comma
