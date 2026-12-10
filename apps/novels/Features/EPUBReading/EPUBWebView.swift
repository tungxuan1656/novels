import Foundation
import SwiftUI
import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

private let epubBridgeWorld = WKContentWorld.world(name: "com.tungxuan.novels.epubBridge")

/// Runs inside `epubBridgeWorld` (isolated from disabled book JS).
/// Wraps tables for horizontal scrolling and reports rAF-throttled scroll progress + ready events.
private let epubBridgeUserScript = """
(function() {
  let activeGen = 0;
  let reportingEnabled = false;
  let rafPending = false;
  let lastReported = -1;

  function wrapTables() {
    const tables = document.querySelectorAll('table');
    for (const table of tables) {
      if (table.parentElement && table.parentElement.classList.contains('novels-table-wrap')) {
        continue;
      }
      if (table.closest('table') !== table) {
        continue;
      }
      const wrapper = document.createElement('div');
      wrapper.className = 'novels-table-wrap';
      table.parentNode.insertBefore(wrapper, table);
      wrapper.appendChild(table);
    }
  }

  function currentProgress() {
    const doc = document.documentElement;
    const body = document.body;
    const scrollHeight = Math.max(doc ? doc.scrollHeight : 0, body ? body.scrollHeight : 0);
    const maxScroll = Math.max(0, scrollHeight - window.innerHeight);
    if (maxScroll <= 1) { return 0; }
    return Math.min(1, Math.max(0, window.scrollY / maxScroll));
  }

  function post(payload) {
    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.novelsBridge) {
      window.webkit.messageHandlers.novelsBridge.postMessage(payload);
    }
  }

  function sendScroll(force) {
    if (!reportingEnabled) { return; }
    const p = currentProgress();
    if (!force && lastReported >= 0 && Math.abs(p - lastReported) < 0.0005 && p > 0 && p < 1) {
      return;
    }
    lastReported = p;
    post({ type: 'scroll', generation: activeGen, progress: p });
  }

  function onScrollEvent() {
    if (!reportingEnabled || rafPending) { return; }
    rafPending = true;
    requestAnimationFrame(function() {
      rafPending = false;
      sendScroll(false);
    });
  }

  window.addEventListener('scroll', onScrollEvent, { passive: true });
  window.addEventListener('scrollend', function() { sendScroll(true); }, { passive: true });
  window.addEventListener('touchend', function() { sendScroll(true); }, { passive: true });

  window.__novelsBridge = {
    init: function(generation, progress, fragment) {
      activeGen = generation;
      reportingEnabled = false;
      lastReported = -1;
      wrapTables();
      if (fragment) {
        const el = document.getElementById(fragment) || document.getElementsByName(fragment)[0];
        if (el) { el.scrollIntoView({ behavior: 'instant', block: 'start' }); }
      } else if (progress > 0) {
        const doc = document.documentElement;
        const body = document.body;
        const scrollHeight = Math.max(doc ? doc.scrollHeight : 0, body ? body.scrollHeight : 0);
        const maxScroll = Math.max(0, scrollHeight - window.innerHeight);
        window.scrollTo(0, progress * maxScroll);
      }
      requestAnimationFrame(function() {
        reportingEnabled = true;
        post({ type: 'ready', generation: activeGen });
      });
    },
    applyStyle: function(cssText) {
      let el = document.getElementById('novels-epub-theme');
      if (!el) {
        el = document.createElement('style');
        el.id = 'novels-epub-theme';
        (document.head || document.documentElement).appendChild(el);
      }
      el.textContent = cssText;
    },
    scrollToFragment: function(fragment) {
      const el = document.getElementById(fragment) || document.getElementsByName(fragment)[0];
      if (el) {
        el.scrollIntoView({ behavior: 'smooth', block: 'start' });
        setTimeout(function() { sendScroll(true); }, 350);
      }
    },
    scrollToBottom: function() {
      const doc = document.documentElement;
      const body = document.body;
      const scrollHeight = Math.max(doc ? doc.scrollHeight : 0, body ? body.scrollHeight : 0);
      window.scrollTo({ top: scrollHeight, behavior: 'smooth' });
      setTimeout(function() { sendScroll(true); }, 400);
    }
  };
})();
"""

private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var delegate: (any WKScriptMessageHandler)?

    init(delegate: any WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

struct EPUBWebRenderState {
    let chapterURL: URL?
    let spineIndex: Int
    let generation: Int
    let css: String
    let restoreProgress: Double
    let restoreFragment: String?
    let scrollToBottomTrigger: Int
    let fragmentRequest: (id: UUID, fragment: String)?
}

@MainActor
final class EPUBWebViewCoordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let schemeHandler: EPUBSchemeHandler
    let book: EPUBBook
    var policy = EPUBNavigationPolicy()
    var lastLoadedGeneration = -1
    var lastAppliedCSS = ""
    var lastScrollToBottomTrigger = 0
    var lastFragmentRequestID: UUID?
    var currentSpineIndex = 0
    var currentGeneration = 0
    var pendingRestoreProgress: Double = 0
    var pendingRestoreFragment: String?

    var onReady: (Int) -> Void
    var onScroll: (Int, Double) -> Void
    var onNavigateInternal: (Int, String?) -> Void

    init(
        book: EPUBBook,
        archive: EPUBArchive,
        initialCSS: String,
        onReady: @escaping (Int) -> Void,
        onScroll: @escaping (Int, Double) -> Void,
        onNavigateInternal: @escaping (Int, String?) -> Void
    ) {
        self.book = book
        schemeHandler = EPUBSchemeHandler(book: book, archive: archive, initialCSS: initialCSS)
        lastAppliedCSS = initialCSS
        self.onReady = onReady
        self.onScroll = onScroll
        self.onNavigateInternal = onNavigateInternal
    }

    func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(schemeHandler, forURLScheme: EPUBSchemeHandler.scheme)
        #if os(iOS)
        config.allowsInlineMediaPlayback = false
        #endif
        let userScript = WKUserScript(
            source: epubBridgeUserScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: epubBridgeWorld
        )
        config.userContentController.addUserScript(userScript)
        config.userContentController.add(
            WeakScriptMessageProxy(delegate: self),
            contentWorld: epubBridgeWorld,
            name: "novelsBridge"
        )
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        #if os(iOS)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        #else
        webView.setValue(false, forKey: "drawsBackground")
        #endif
        return webView
    }

    func update(webView: WKWebView, state: EPUBWebRenderState) {
        currentSpineIndex = state.spineIndex
        currentGeneration = state.generation
        pendingRestoreProgress = state.restoreProgress
        pendingRestoreFragment = state.restoreFragment

        if state.css != lastAppliedCSS {
            lastAppliedCSS = state.css
            schemeHandler.updateCSS(state.css)
            if lastLoadedGeneration == state.generation, let encoded = jsonStringLiteral(state.css) {
                webView.evaluateJavaScript(
                    "window.__novelsBridge && window.__novelsBridge.applyStyle(\(encoded));",
                    in: nil,
                    in: epubBridgeWorld
                ) { _ in }
            }
        }

        if let chapterURL = state.chapterURL, lastLoadedGeneration != state.generation {
            lastLoadedGeneration = state.generation
            policy.prepareAppLoad(url: chapterURL)
            if let navigation = webView.load(URLRequest(url: chapterURL)) {
                policy.bindNavigation(ObjectIdentifier(navigation), generation: state.generation)
            }
        }

        if state.scrollToBottomTrigger != lastScrollToBottomTrigger {
            lastScrollToBottomTrigger = state.scrollToBottomTrigger
            webView.evaluateJavaScript(
                "window.__novelsBridge && window.__novelsBridge.scrollToBottom();",
                in: nil,
                in: epubBridgeWorld
            ) { _ in }
        }

        if let fragmentRequest = state.fragmentRequest, fragmentRequest.id != lastFragmentRequestID {
            lastFragmentRequestID = fragmentRequest.id
            if let encoded = jsonStringLiteral(fragmentRequest.fragment) {
                webView.evaluateJavaScript(
                    "window.__novelsBridge && window.__novelsBridge.scrollToFragment(\(encoded));",
                    in: nil,
                    in: epubBridgeWorld
                ) { _ in }
            }
        }
    }

    func dismantle(webView: WKWebView) {
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: "novelsBridge",
            contentWorld: epubBridgeWorld
        )
        schemeHandler.cancelAll()
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        preferences.allowsContentJavaScript = false
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let isLinkActivated = navigationAction.navigationType == .linkActivated
        let decision = policy.decide(
            url: navigationAction.request.url,
            isMainFrame: isMainFrame,
            isLinkActivated: isLinkActivated,
            currentSpineIndex: currentSpineIndex,
            book: book
        )
        // swiftlint:disable switch_case_alignment
        switch decision {
            case .allowAppLoad:
                decisionHandler(.allow, preferences)
            case .cancel:
                decisionHandler(.cancel, preferences)
            case let .scrollToFragment(fragment):
                if let encoded = jsonStringLiteral(fragment) {
                    webView.evaluateJavaScript(
                        "window.__novelsBridge && window.__novelsBridge.scrollToFragment(\(encoded));",
                        in: nil,
                        in: epubBridgeWorld
                    ) { _ in }
                }
                decisionHandler(.cancel, preferences)
            case let .navigateInternal(targetIndex, fragment):
                onNavigateInternal(targetIndex, fragment)
                decisionHandler(.cancel, preferences)
            case let .openExternal(externalURL):
                openExternalURL(externalURL)
                decisionHandler(.cancel, preferences)
        }
        // swiftlint:enable switch_case_alignment
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let navID = navigation.map(ObjectIdentifier.init)
        guard policy.shouldInitializeBridge(for: navID, currentGeneration: currentGeneration) else {
            return
        }
        let fragLiteral = pendingRestoreFragment.flatMap(jsonStringLiteral) ?? "null"
        let script = "window.__novelsBridge && window.__novelsBridge.init(\(currentGeneration), \(pendingRestoreProgress), \(fragLiteral));"
        webView.evaluateJavaScript(script, in: nil, in: epubBridgeWorld) { _ in }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String,
              let generation = body["generation"] as? Int
        else { return }
        if type == "ready" {
            onReady(generation)
        } else if type == "scroll", let progress = body["progress"] as? Double {
            onScroll(generation, progress)
        }
    }

    private func openExternalURL(_ url: URL) {
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }

    private func jsonStringLiteral(_ value: String) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

#if os(iOS)
struct EPUBWebView: UIViewRepresentable {
    let book: EPUBBook
    let archive: EPUBArchive
    let chapterURL: URL?
    let spineIndex: Int
    let generation: Int
    let css: String
    let restoreProgress: Double
    let restoreFragment: String?
    let scrollToBottomTrigger: Int
    let fragmentRequest: (id: UUID, fragment: String)?
    let onReady: (Int) -> Void
    let onScroll: (Int, Double) -> Void
    let onNavigateInternal: (Int, String?) -> Void

    func makeCoordinator() -> EPUBWebViewCoordinator {
        EPUBWebViewCoordinator(
            book: book,
            archive: archive,
            initialCSS: css,
            onReady: onReady,
            onScroll: onScroll,
            onNavigateInternal: onNavigateInternal
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.makeWebView()
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.update(
            webView: uiView,
            state: EPUBWebRenderState(
                chapterURL: chapterURL,
                spineIndex: spineIndex,
                generation: generation,
                css: css,
                restoreProgress: restoreProgress,
                restoreFragment: restoreFragment,
                scrollToBottomTrigger: scrollToBottomTrigger,
                fragmentRequest: fragmentRequest
            )
        )
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: EPUBWebViewCoordinator) {
        coordinator.dismantle(webView: uiView)
    }
}
#else
struct EPUBWebView: NSViewRepresentable {
    let book: EPUBBook
    let archive: EPUBArchive
    let chapterURL: URL?
    let spineIndex: Int
    let generation: Int
    let css: String
    let restoreProgress: Double
    let restoreFragment: String?
    let scrollToBottomTrigger: Int
    let fragmentRequest: (id: UUID, fragment: String)?
    let onReady: (Int) -> Void
    let onScroll: (Int, Double) -> Void
    let onNavigateInternal: (Int, String?) -> Void

    func makeCoordinator() -> EPUBWebViewCoordinator {
        EPUBWebViewCoordinator(
            book: book,
            archive: archive,
            initialCSS: css,
            onReady: onReady,
            onScroll: onScroll,
            onNavigateInternal: onNavigateInternal
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        context.coordinator.makeWebView()
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.update(
            webView: nsView,
            state: EPUBWebRenderState(
                chapterURL: chapterURL,
                spineIndex: spineIndex,
                generation: generation,
                css: css,
                restoreProgress: restoreProgress,
                restoreFragment: restoreFragment,
                scrollToBottomTrigger: scrollToBottomTrigger,
                fragmentRequest: fragmentRequest
            )
        )
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: EPUBWebViewCoordinator) {
        coordinator.dismantle(webView: nsView)
    }
}
#endif
