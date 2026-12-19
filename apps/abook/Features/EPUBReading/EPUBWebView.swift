import Foundation
import SwiftUI
import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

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

@MainActor
final class EPUBWebViewCoordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private enum RuleListState {
        case loading
        case ready
        case failed
    }

    let schemeHandler: EPUBSchemeHandler
    let book: EPUBBook
    var policy = EPUBNavigationPolicy()
    var lastLoadedGeneration = -1
    var lastAppliedCSS = ""
    var lastScrollToBottomTrigger = 0
    var lastFragmentRequestID: UUID?
    var lastLandingRequestID: UUID?
    var currentSpineIndex = 0
    var currentGeneration = 0
    var pendingRestoreProgress: Double = 0
    var pendingRestoreFragment: String?
    var pendingRestoreSearchLocator: EPUBSearchLocator?

    private var ruleListState: RuleListState = .loading
    private var latestState: EPUBWebRenderState?
    private weak var attachedWebView: WKWebView?
    private var ruleLoadTask: Task<Void, Never>?
    var readyGeneration = -1
    var lastPaintedHighlightsGeneration = -1
    var lastPaintedHighlights: [EPUBHighlightPaintItem] = []
    var lastClearSelectionTrigger = 0
    var pendingScrollToBottomGeneration: Int?
    var pendingFragmentRequest: (generation: Int, fragment: String)?
    var pendingLandingRequest: (generation: Int, request: EPUBLandingRequest)?

    let callbacks: EPUBWebCallbacks
    weak var pagerDriver: VerticalPagerGestureDriver?

    init(
        book: EPUBBook,
        archive: EPUBArchive,
        initialCSS: String,
        callbacks: EPUBWebCallbacks,
        pagerDriver: VerticalPagerGestureDriver? = nil
    ) {
        self.book = book
        schemeHandler = EPUBSchemeHandler(book: book, archive: archive, initialCSS: initialCSS)
        lastAppliedCSS = initialCSS
        self.callbacks = callbacks
        self.pagerDriver = pagerDriver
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
            name: "abookBridge"
        )
        if let cachedRules = EPUBContentRuleListCache.cached {
            config.userContentController.add(cachedRules)
            ruleListState = .ready
        } else {
            ruleListState = .loading
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        #if os(iOS)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        #else
        webView.setValue(false, forKey: "drawsBackground")
        #endif
        attachedWebView = webView
        attachPager(to: webView)
        registerSampler()
        if ruleListState == .loading {
            installOfflineRuleList(into: webView)
        }
        return webView
    }

    func update(webView: WKWebView, state: EPUBWebRenderState) {
        attachedWebView = webView
        attachPager(to: webView)
        latestState = state
        let previousSpineIndex = currentSpineIndex
        let previousGeneration = currentGeneration
        currentSpineIndex = state.spineIndex
        currentGeneration = state.generation
        pendingRestoreProgress = state.restoreProgress
        pendingRestoreFragment = state.restoreFragment
        pendingRestoreSearchLocator = state.restoreSearchLocator

        if state.css != lastAppliedCSS {
            lastAppliedCSS = state.css
            schemeHandler.updateCSS(state.css)
            if ruleListState == .ready,
               lastLoadedGeneration == state.generation,
               let encoded = jsonStringLiteral(state.css)
            { // swiftlint:disable:this opening_brace
                webView.evaluateJavaScript(
                    "window.__abookBridge && window.__abookBridge.applyStyle(\(encoded));",
                    in: nil,
                    in: epubBridgeWorld
                ) { _ in }
            }
        }

        if ruleListState == .failed, lastLoadedGeneration != state.generation {
            ruleListState = .loading
            installOfflineRuleList(into: webView)
        } else if ruleListState == .ready {
            performPendingLoadIfReady(webView: webView)
        }

        syncDeferredRequests(
            previousSpineIndex: previousSpineIndex,
            previousGeneration: previousGeneration,
            state: state,
            webView: webView
        )
        syncHighlightState(state: state, webView: webView)
    }

    func dismantle(webView: WKWebView) {
        ruleLoadTask?.cancel()
        ruleLoadTask = nil
        callbacks.onSamplerChange?(nil)
        attachedWebView = nil
        detachPager(from: webView)
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: "abookBridge",
            contentWorld: epubBridgeWorld
        )
        schemeHandler.cancelAll()
    }

    private func installOfflineRuleList(into webView: WKWebView) {
        ruleLoadTask?.cancel()
        ruleLoadTask = Task { @MainActor [weak self, weak webView] in
            do {
                let ruleList = try await EPUBContentRuleListCache.load()
                guard !Task.isCancelled, let self, let webView else { return }
                webView.configuration.userContentController.add(ruleList)
                self.ruleListState = .ready
                self.performPendingLoadIfReady(webView: webView)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.ruleListState = .failed
                self.lastLoadedGeneration = self.currentGeneration
                self.callbacks.onLoadFailed(
                    self.currentGeneration,
                    String(
                        localized: "reader.epub.offlineInitFailed",
                        defaultValue: "Không thể khởi tạo chế độ đọc ngoại tuyến"
                    )
                )
            }
        }
    }

    private func performPendingLoadIfReady(webView: WKWebView) {
        guard ruleListState == .ready,
              let state = latestState,
              let chapterURL = state.chapterURL,
              lastLoadedGeneration != state.generation
        else { return }
        lastLoadedGeneration = state.generation
        policy.prepareAppLoad(url: chapterURL)
        if let navigation = webView.load(URLRequest(url: chapterURL)) {
            policy.bindNavigation(ObjectIdentifier(navigation), generation: state.generation)
        }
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
                if readyGeneration == currentGeneration {
                    dispatchScrollToFragment(fragment, in: webView)
                } else {
                    pendingFragmentRequest = (currentGeneration, fragment)
                }
                decisionHandler(.cancel, preferences)
            case let .navigateInternal(targetIndex, fragment):
                callbacks.onNavigateInternal(targetIndex, fragment)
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
        let applyStylePrefix: String
        if let encodedCSS = jsonStringLiteral(lastAppliedCSS) {
            applyStylePrefix = "window.__abookBridge && window.__abookBridge.applyStyle(\(encodedCSS));"
        } else {
            applyStylePrefix = ""
        }
        let fragLiteral = pendingRestoreFragment.flatMap(jsonStringLiteral) ?? "null"
        let searchLiteral = pendingRestoreSearchLocator.flatMap(jsonEncodedLiteral) ?? "null"
        let script = "\(applyStylePrefix) window.__abookBridge && window.__abookBridge.init(\(currentGeneration), \(pendingRestoreProgress), \(fragLiteral), \(searchLiteral));"
        webView.evaluateJavaScript(script, in: nil, in: epubBridgeWorld) { _ in }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavigationFailure(navigation: navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleNavigationFailure(navigation: navigation, error: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        readyGeneration = -1
        callbacks.onLoadFailed(
            currentGeneration,
            String(localized: "reader.epub.processTerminated", defaultValue: "Trình đọc cần tải lại chương này")
        )
    }

    private func handleNavigationFailure(navigation: WKNavigation?, error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            return
        }
        let navID = navigation.map(ObjectIdentifier.init)
        guard policy.isActiveNavigation(navID, currentGeneration: currentGeneration) else {
            return
        }
        callbacks.onLoadFailed(
            currentGeneration,
            String(localized: "reader.epub.loadFailed", defaultValue: "Không thể hiển thị chương này")
        )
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
            let progress = body["progress"] as? Double ?? 0
            readyGeneration = generation
            callbacks.onReady(generation, progress)
            if generation == currentGeneration, body["searchMapped"] as? Bool == false {
                callbacks.onSearchLocatorFailed?(generation)
            }
            if generation == currentGeneration, let webView = attachedWebView {
                flushDeferredRequestsOnReady(generation: generation, webView: webView)
                if let highlights = latestState?.highlights {
                    dispatchHighlights(highlights, generation: generation, in: webView)
                }
            }
        } else if type == "scroll", let progress = body["progress"] as? Double {
            callbacks.onScroll(generation, progress)
        } else if type == "selectionActivity", let selectionActive = body["selectionActive"] as? Bool {
            callbacks.onSelectionActivityChange(generation, selectionActive)
        } else if type == "selection" {
            handleSelectionMessage(body, generation: generation)
        } else if type == "highlightTap", generation == readyGeneration,
                  let rawId = body["id"] as? String, let uuid = UUID(uuidString: rawId)
        { // swiftlint:disable:this opening_brace
            callbacks.onHighlightTap?(generation, uuid)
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

extension EPUBWebViewCoordinator {
    func sampleCurrentProgress() async -> (generation: Int, progress: Double)? {
        guard let webView = attachedWebView, readyGeneration == currentGeneration else {
            return nil
        }
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(
                "window.__abookBridge ? window.__abookBridge.sampleProgress() : null;",
                in: nil,
                in: epubBridgeWorld
            ) { result in
                guard case let .success(raw) = result,
                      let dict = raw as? [String: Any],
                      let generation = dict["generation"] as? Int,
                      let progress = dict["progress"] as? Double
                else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: (generation, progress))
            }
        }
    }

    func dispatchScrollToBottom(in webView: WKWebView) {
        webView.evaluateJavaScript(
            "window.__abookBridge && window.__abookBridge.scrollToBottom();",
            in: nil,
            in: epubBridgeWorld
        ) { _ in }
    }

    func dispatchScrollToFragment(_ fragment: String, in webView: WKWebView) {
        if let encoded = jsonStringLiteral(fragment) {
            webView.evaluateJavaScript(
                "window.__abookBridge && window.__abookBridge.scrollToFragment(\(encoded));",
                in: nil,
                in: epubBridgeWorld
            ) { _ in }
        }
    }
}

private extension EPUBWebViewCoordinator {
    func registerSampler() {
        callbacks.onSamplerChange? { [weak self] in
            await self?.sampleCurrentProgress()
        }
    }

    func attachPager(to webView: WKWebView) {
        #if os(iOS)
        pagerDriver?.attach(to: webView.scrollView)
        #endif
    }

    func detachPager(from webView: WKWebView) {
        #if os(iOS)
        pagerDriver?.detach(from: webView.scrollView)
        #endif
    }
}

struct EPUBWebView {
    let book: EPUBBook
    let archive: EPUBArchive
    let chapterURL: URL?
    let spineIndex: Int
    let generation: Int
    let css: String
    let restoreProgress: Double
    let restoreFragment: String?
    var restoreSearchLocator: EPUBSearchLocator?
    let scrollToBottomTrigger: Int
    let fragmentRequest: (id: UUID, fragment: String)?
    var liveLandingRequest: EPUBLandingRequest?
    var highlights: [EPUBHighlightPaintItem] = []
    var clearSelectionTrigger = 0
    let onReady: (Int, Double) -> Void
    let onScroll: (Int, Double) -> Void
    let onSelectionActivityChange: (Int, Bool) -> Void
    let onNavigateInternal: (Int, String?) -> Void
    let onLoadFailed: (Int, String) -> Void
    var onSamplerChange: ((EPUBProgressSampler?) -> Void)?
    var onSearchLocatorFailed: ((Int) -> Void)?
    var onSelectionChange: ((EPUBTextSelection) -> Void)?
    var onHighlightTap: ((Int, UUID) -> Void)?
    let pagerDriver: VerticalPagerGestureDriver?

    func makeCoordinator() -> EPUBWebViewCoordinator {
        EPUBWebViewCoordinator(
            book: book, archive: archive, initialCSS: css,
            callbacks: EPUBWebCallbacks(
                onReady: onReady, onScroll: onScroll, onSelectionActivityChange: onSelectionActivityChange,
                onNavigateInternal: onNavigateInternal, onLoadFailed: onLoadFailed,
                onSamplerChange: onSamplerChange, onSearchLocatorFailed: onSearchLocatorFailed,
                onSelectionChange: onSelectionChange, onHighlightTap: onHighlightTap
            ),
            pagerDriver: pagerDriver
        )
    }

    private var renderState: EPUBWebRenderState {
        EPUBWebRenderState(
            chapterURL: chapterURL, spineIndex: spineIndex, generation: generation, css: css,
            restoreProgress: restoreProgress, restoreFragment: restoreFragment,
            restoreSearchLocator: restoreSearchLocator, scrollToBottomTrigger: scrollToBottomTrigger,
            fragmentRequest: fragmentRequest, liveLandingRequest: liveLandingRequest,
            highlights: highlights, clearSelectionTrigger: clearSelectionTrigger
        )
    }
}

#if os(iOS)
extension EPUBWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.makeWebView()
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.update(webView: uiView, state: renderState)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: EPUBWebViewCoordinator) {
        coordinator.dismantle(webView: uiView)
    }
}
#else
extension EPUBWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView {
        context.coordinator.makeWebView()
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.update(webView: nsView, state: renderState)
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: EPUBWebViewCoordinator) {
        coordinator.dismantle(webView: nsView)
    }
}
#endif
