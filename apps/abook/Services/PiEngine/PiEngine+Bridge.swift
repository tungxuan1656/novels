// swiftlint:disable switch_case_alignment trailing_comma
import Foundation
import os
import WebKit

extension PiEngine {
    func disarmAllServices() {
        netProxy.disarm()
        bookToolService.disarm()
        studyToolService.disarm()
    }

    // swiftlint:disable:next function_parameter_count
    func armServicesForTurn(
        capability: TurnCapability,
        sessionId: Int,
        contexts: [TurnBookContext],
        baseURL: URL,
        apiKey: String?,
        provider: AIProviderConfig
    ) throws {
        if !contexts.isEmpty {
            try bookToolService.arm(capability: capability, contexts: contexts)
        } else {
            bookToolService.disarm()
        }
        studyToolService.arm(
            capability: capability,
            sessionId: sessionId,
            bookKey: contexts.first?.bookKey ?? "",
            armedBooks: bookToolService.armedBookScopes
        )
        netProxy.arm(ArmedProviderTransport(
            capability: capability,
            baseURL: baseURL,
            authHeaderStyle: provider.authHeaderStyle,
            apiKey: apiKey,
            useExactRequestURL: provider.useExactRequestURL
        ))
    }

    func resolveTransportCredentials(
        provider: AIProviderConfig,
        expectedAPIKey: String?? = nil
    ) throws -> (URL, String?) {
        let resolved: ResolvedProviderEndpoints
        do {
            resolved = try AIProviderURLResolver.resolve(
                baseUrl: provider.baseUrl,
                useExactRequestURL: provider.useExactRequestURL
            )
        } catch {
            throw PiEngineError.invalidProviderURL(provider.baseUrl)
        }
        if !provider.requiresAPIKey, provider.authHeaderStyle == .none {
            return (resolved.engineBaseURL, nil)
        }
        let stored = try keyStore.readKey(forProvider: provider.id)
        let normalizedStored = stored?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKey = (normalizedStored?.isEmpty == false) ? normalizedStored : nil
        if let expectedAPIKey {
            let normalizedExpected = expectedAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveExpected = (normalizedExpected?.isEmpty == false) ? normalizedExpected : nil
            guard effectiveKey == effectiveExpected else {
                throw PiEngineError.credentialChanged
            }
        }
        if provider.requiresAPIKey {
            guard let effectiveKey else {
                throw PiEngineError.missingAPIKey(provider.id)
            }
            return (resolved.engineBaseURL, effectiveKey)
        }
        return (resolved.engineBaseURL, effectiveKey)
    }

    // swiftlint:disable:next function_parameter_count
    func buildTurnParams(
        sessionId: Int,
        turnId: String,
        capabilityToken: String,
        contexts: [TurnBookContext],
        userSources: [StudySourceReference] = [],
        text: String?,
        continueInterrupted: Bool,
        presetId: StudyPromptPresetID,
        presetPrompt: String,
        model: ActiveModelSelection,
        thinkingLevel: AIThinkingLevel = .off
    ) -> [String: Any] {
        let booksPayload: [[String: Any]] = contexts.enumerated().map { index, context in
            let alias = context.attachmentAlias?.trimmingCharacters(in: .whitespacesAndNewlines)
            return [
                "alias": (alias?.isEmpty == false ? alias! : "b\(index + 1)"),
                "bookKey": context.bookKey,
                "importId": context.importId,
                "title": context.bookTitle,
                "format": context.format.rawValue,
                "committedUnitIndex": context.maxAllowedUnit,
                "spoilerGuardEnabled": context.spoilerGuardEnabled,
                "maxAllowedUnit": context.maxAllowedUnit,
            ]
        }
        var params: [String: Any] = [
            "sessionId": sessionId,
            "turnId": turnId,
            "requestId": UUID().uuidString,
            "capabilityToken": capabilityToken,
            "continueInterrupted": continueInterrupted,
            "books": booksPayload,
            "presetId": presetId.rawValue,
            "presetPrompt": presetPrompt,
            "model": ["provider": model.providerId, "modelId": model.modelId],
            "thinkingLevel": thinkingLevel.rawValue,
        ]
        if !userSources.isEmpty {
            params["userSources"] = userSources.map { $0.toEngineDictionary() }
        }
        if let text {
            params["text"] = text
        }
        return params
    }

    func bootFreshGeneration(providers: [AIProviderConfig]) async throws -> PiOpenSnapshot {
        try Task.checkCancellation()
        for file in PiEngine.requiredBundleFiles {
            let fileURL = bundleDirectory.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw PiEngineError.missingEngineBundle(fileURL.path)
            }
        }

        generation += 1
        let targetGeneration = generation
        disarmAllServices()
        teardownWebView()
        await sqliteService.resetForNewGeneration(targetGeneration)
        guard generation == targetGeneration else {
            throw CancellationError()
        }

        let config = WKWebViewConfiguration()
        config.preferences.inactiveSchedulingPolicy = .none
        config.setURLSchemeHandler(schemeHandler, forURLScheme: EngineSchemeHandler.scheme)
        config.userContentController.addScriptMessageHandler(scriptBridge, contentWorld: .page, name: "pi")

        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        view.navigationDelegate = self
        webView = view

        try await waitForWebViewReady(view: view, expectedGeneration: targetGeneration, timeoutSeconds: 15)
        guard generation == targetGeneration, webView === view else {
            throw CancellationError()
        }

        let openRaw = try await sendCommand("open", params: [
            "generation": targetGeneration,
            "providers": providers.map { $0.toEngineDictionary() },
        ])
        guard generation == targetGeneration, webView === view else {
            throw CancellationError()
        }
        isOpened = true
        let dict = openRaw as? [String: Any] ?? [:]
        let sessions = Self.parseSessions(dict["sessions"])
        let interruptedIds = dict["interruptedSessionIds"] as? [Int] ?? []
        let pendingPurgeIds = dict["pendingPurgeIds"] as? [Int] ?? []
        return PiOpenSnapshot(sessions: sessions, interruptedIds: interruptedIds, pendingPurgeIds: pendingPurgeIds)
    }

    private func waitForWebViewReady(
        view: WKWebView,
        expectedGeneration: Int,
        timeoutSeconds: UInt64
    ) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if generation != expectedGeneration || webView !== view {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                failReadyIfPending(CancellationError())
                readyContinuation = continuation
                readyGeneration = expectedGeneration
                readyTimeoutTask?.cancel()
                readyTimeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    self?.failReadyIfPending(PiEngineError.bootTimedOut, forGeneration: expectedGeneration)
                }
                let indexURL = URL(string: "\(EngineSchemeHandler.scheme)://\(EngineSchemeHandler.host)/index.html")!
                view.load(URLRequest(url: indexURL))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.failReadyIfPending(CancellationError(), forGeneration: expectedGeneration)
            }
        }
    }

    func failReadyIfPending(_ error: Error, forGeneration expectedGeneration: Int? = nil) {
        if let expectedGeneration, readyGeneration != expectedGeneration {
            return
        }
        readyTimeoutTask?.cancel()
        readyTimeoutTask = nil
        readyGeneration = nil
        if let continuation = readyContinuation {
            readyContinuation = nil
            continuation.resume(throwing: error)
        }
    }

    func teardownWebView() {
        failReadyIfPending(PiEngineError.contentProcessTerminated)
        guard let old = webView else { return }
        webView = nil
        old.navigationDelegate = nil
        old.stopLoading()
        old.configuration.userContentController.removeScriptMessageHandler(forName: "pi", contentWorld: .page)
        old.configuration.preferences.inactiveSchedulingPolicy = .suspend
    }

    func sendCommand(_ method: String, params: [String: Any] = [:]) async throws -> Any? {
        guard let webView else {
            throw PiEngineError.notStarted
        }
        do {
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any?, Error>) in
                webView.callAsyncJavaScript(
                    "return await window.__pi.command(method, params)",
                    arguments: ["method": method, "params": params],
                    in: nil,
                    in: .page
                ) { result in
                    switch result {
                        case let .success(value):
                            continuation.resume(returning: value)
                        case let .failure(error):
                            continuation.resume(throwing: error)
                    }
                }
            }
        } catch let error as NSError {
            if let jsMessage = error.userInfo["WKJavaScriptExceptionMessage"] as? String {
                throw PiEngineError.commandFailed(method, jsMessage)
            }
            throw error
        }
    }

    func handleBridgeMessage(_ message: WKScriptMessage) async throws -> Any? {
        guard message.frameInfo.isMainFrame, message.webView === webView else {
            throw PiEngineError.contentProcessTerminated
        }
        guard let body = message.body as? [String: Any],
              let service = body["service"] as? String,
              let method = body["method"] as? String
        else {
            throw PiEngineError.commandFailed("bridge", "Malformed message payload")
        }
        let params = body["params"] as? [String: Any] ?? [:]
        switch service {
            case "sqlite":
                return try await sqliteService.handle(method: method, params: params)
            case "bookTools":
                return try await bookToolService.handle(method: method, params: params)
            case "studyTools":
                return try studyToolService.handle(method: method, params: params)
            case "net":
                if method == "failure", let id = params["id"] as? String {
                    return netProxy.failureReason(for: id) ?? NSNull()
                }
                return NSNull()
            case "events":
                if method == "emit" {
                    handleEngineEvent(params)
                }
                return NSNull()
            case "log":
                let text = (body["params"] as? String) ?? ""
                logger.warning("pi-mobile [\(method, privacy: .public)]: \(text, privacy: .private)")
                return NSNull()
            default:
                throw PiEngineError.commandFailed("\(service).\(method)", "Unknown native service")
        }
    }

    private func handleEngineEvent(_ dict: [String: Any]) {
        guard let type = dict["type"] as? String else { return }
        if type == "ready" {
            readyTimeoutTask?.cancel()
            readyTimeoutTask = nil
            readyGeneration = nil
            if let continuation = readyContinuation {
                readyContinuation = nil
                continuation.resume()
            }
            onEvent?(.ready)
            return
        }

        // Discard stale events from prior generations or invalidated/stopped turns.
        guard let eventGeneration = dict["generation"] as? Int,
              eventGeneration == generation,
              let turnId = dict["turnId"] as? String,
              turnId == activeEventTurnId,
              let sessionId = dict["sessionId"] as? Int
        else { return }

        if let parsed = Self.parseStreamEvent(
            type: type,
            generation: eventGeneration,
            sessionId: sessionId,
            turnId: turnId,
            dict: dict
        ) {
            onEvent?(parsed)
        }
    }

    /// Test helper invoking the exact production `WKNavigationDelegate.webViewWebContentProcessDidTerminate` callback.
    func triggerWebContentProcessTerminationForTesting() async -> PiOpenSnapshot? {
        guard let currentView = webView else { return nil }
        webViewWebContentProcessDidTerminate(currentView)
        if let recoveryTask {
            return try? await recoveryTask.value
        }
        return nil
    }

    @discardableResult
    func beginWebContentTerminationRecovery() -> Task<PiOpenSnapshot, Error> {
        logger.error("pi-mobile WebContent process terminated; recovering read-only without replaying turns")
        recoveryTask?.cancel()
        activeTurnId = nil
        activeEventTurnId = nil
        activeSessionId = nil
        activeBookKeys = []
        releaseAllTurnWaiters()
        isOpened = false
        disarmAllServices()
        teardownWebView()

        let token = UUID()
        activeRecoveryToken = token
        let providers = currentProviders
        let task = Task { @MainActor [weak self] () throws -> PiOpenSnapshot in
            guard let self else { throw PiEngineError.notStarted }
            // Fence BEFORE bootFreshGeneration so a canceled/superseded recovery never mutates generation or WebView.
            guard !Task.isCancelled, self.activeRecoveryToken == token else {
                throw CancellationError()
            }
            do {
                let snapshot = try await self.bootFreshGeneration(providers: providers)
                guard !Task.isCancelled, self.activeRecoveryToken == token else {
                    throw CancellationError()
                }
                self.recoveryTask = nil
                self.onContentProcessTerminated?(snapshot)
                return snapshot
            } catch {
                guard self.activeRecoveryToken == token else {
                    throw error
                }
                self.recoveryTask = nil
                self.isOpened = false
                self.teardownWebView()
                self.onContentProcessTerminated?(nil)
                throw error
            }
        }
        recoveryTask = task
        return task
    }
}

extension PiEngine: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard webView === self.webView,
              let url = navigationAction.request.url,
              url.scheme?.lowercased() == EngineSchemeHandler.scheme,
              url.host?.lowercased() == EngineSchemeHandler.host,
              url.path == "/index.html"
        else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        failReadyIfPending(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        failReadyIfPending(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        _ = beginWebContentTerminationRecovery()
    }
}

@MainActor
final class PiScriptMessageBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: PiEngine?

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard let owner else {
            return (nil, "PiEngine deallocated")
        }
        do {
            let result = try await owner.handleBridgeMessage(message)
            return (result, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }
}

// swiftlint:enable switch_case_alignment trailing_comma
