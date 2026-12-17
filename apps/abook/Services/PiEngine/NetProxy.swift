// swiftlint:disable switch_case_alignment trailing_comma
import Foundation
import WebKit

/// Active provider transport authorization captured at turn start.
/// Real API keys stay exclusively inside this native struct and are NEVER exposed to JS or logs.
nonisolated struct ArmedProviderTransport: Sendable {
    let capability: TurnCapability
    let baseURL: URL
    let authHeaderStyle: AIAuthHeaderStyle
    let apiKey: String?

    func allows(targetURL: URL) -> Bool {
        guard targetURL.user == nil, targetURL.password == nil else { return false }
        guard let targetScheme = targetURL.scheme?.lowercased(),
              let baseScheme = baseURL.scheme?.lowercased(),
              targetScheme == baseScheme,
              targetScheme == "http" || targetScheme == "https",
              let targetHost = targetURL.host?.lowercased(),
              let baseHost = baseURL.host?.lowercased(),
              targetHost == baseHost
        else { return false }

        let targetPort = targetURL.port ?? (targetScheme == "https" ? 443 : 80)
        let basePort = baseURL.port ?? (baseScheme == "https" ? 443 : 80)
        guard targetPort == basePort else { return false }

        // Reject dot-segments and percent-encoded path separators/dots before path comparison.
        guard let rawComponents = URLComponents(url: targetURL, resolvingAgainstBaseURL: false) else {
            return false
        }
        let encodedPath = rawComponents.percentEncodedPath
        let loweredEncoded = encodedPath.lowercased()
        if loweredEncoded.contains("%2e") || loweredEncoded.contains("%2f") || loweredEncoded.contains("%5c") {
            return false
        }
        let rawSegments = encodedPath.split(separator: "/", omittingEmptySubsequences: false)
        if rawSegments.contains(".") || rawSegments.contains("..") {
            return false
        }

        let baseSegments = Self.canonicalPathSegments(of: baseURL)
        let targetSegments = Self.canonicalPathSegments(of: targetURL)
        if baseSegments.isEmpty {
            return true
        }
        guard targetSegments.count >= baseSegments.count else { return false }
        return Array(targetSegments.prefix(baseSegments.count)) == baseSegments
    }

    private static func canonicalPathSegments(of url: URL) -> [String] {
        url.standardized.pathComponents.filter { $0 != "/" && !$0.isEmpty }
    }
}

/// Streaming provider-scoped `URLSession` proxy for `abook-pi://app/net`.
///
/// Security guarantees:
/// - Rejects every request unless armed with a matching `(generation, turnId, providerId, capabilityToken)`.
/// - Enforces canonical active provider origin/port/base-path scope on the initial request (rejecting dot-segments,
///   encoded traversal, and URL userinfo).
/// - Strictly rejects all HTTP redirects (`willPerformHTTPRedirection`).
/// - Strips JS auth/cookie headers, injects real Keychain auth headers natively, and redacts any reflected secret
///   from upstream error responses before forwarding to WebKit.
/// - Uses a weak-referencing delegate proxy + `invalidate()` so `URLSession` never retains `NetProxy`.
@MainActor
final class NetProxy {
    private static let droppedRequestHeaders: Set<String> = [
        "host",
        "content-length",
        "connection",
        "authorization",
        "x-api-key",
        "cookie",
    ]
    private static let droppedResponseHeaders: Set<String> = [
        "content-encoding",
        "content-length",
        "transfer-encoding",
    ]

    private var session: URLSession!
    private var armedTransport: ArmedProviderTransport?
    private var dataTasksBySchemeId: [ObjectIdentifier: URLSessionDataTask] = [:]
    private var schemeTasksByTaskId: [Int: any WKURLSchemeTask] = [:]
    private var requestIdsByTaskId: [Int: String] = [:]
    private var taskSecretsByTaskId: [Int: String] = [:]
    private var taskIsErrorStatus: Set<Int> = []
    private var failures: [String: String] = [:]
    private var failureOrder: [String] = []

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 10 * 60
        let delegateProxy = NetProxySessionDelegate()
        session = URLSession(configuration: config, delegate: delegateProxy, delegateQueue: .main)
        delegateProxy.owner = self
    }

    func arm(_ transport: ArmedProviderTransport) {
        armedTransport = transport
    }

    func disarm() {
        armedTransport = nil
        let activeTasks = Array(dataTasksBySchemeId.values)
        dataTasksBySchemeId.removeAll()
        schemeTasksByTaskId.removeAll()
        requestIdsByTaskId.removeAll()
        taskSecretsByTaskId.removeAll()
        taskIsErrorStatus.removeAll()
        for task in activeTasks {
            task.cancel()
        }
    }

    func invalidate() {
        disarm()
        session?.invalidateAndCancel()
    }

    func failureReason(for requestId: String) -> String? {
        failures[requestId]
    }

    func start(_ schemeTask: any WKURLSchemeTask) {
        let incoming = schemeTask.request
        let requestId = incoming.value(forHTTPHeaderField: "x-abook-request")

        guard let armed = armedTransport else {
            recordFailure("Network transport is disarmed", requestId: requestId)
            schemeTask.didFailWithError(URLError(.cancelled))
            return
        }
        guard let cap = Self.decodeCapability(incoming.value(forHTTPHeaderField: "x-abook-capability")),
              cap == armed.capability
        else {
            recordFailure("Unauthorized or stale turn capability", requestId: requestId)
            schemeTask.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }
        guard let targetString = incoming.value(forHTTPHeaderField: "x-abook-target"),
              let targetURL = URL(string: targetString),
              armed.allows(targetURL: targetURL)
        else {
            recordFailure("Target URL rejected by provider origin policy", requestId: requestId)
            schemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }

        var outgoing = URLRequest(url: targetURL)
        outgoing.httpMethod = incoming.httpMethod ?? "POST"
        outgoing.cachePolicy = .reloadIgnoringLocalCacheData
        for (name, value) in Self.decodeHeaders(incoming.value(forHTTPHeaderField: "x-abook-headers"))
            where !Self.droppedRequestHeaders.contains(name.lowercased())
        { // swiftlint:disable:this opening_brace
            outgoing.addValue(value, forHTTPHeaderField: name)
        }
        applyNativeAuth(to: &outgoing, armed: armed)
        outgoing.httpBody = incoming.httpBody ?? incoming.httpBodyStream.map(Self.readStream)

        let dataTask = session.dataTask(with: outgoing)
        dataTasksBySchemeId[ObjectIdentifier(schemeTask)] = dataTask
        schemeTasksByTaskId[dataTask.taskIdentifier] = schemeTask
        if let requestId {
            requestIdsByTaskId[dataTask.taskIdentifier] = requestId
        }
        if let secret = armed.apiKey, !secret.isEmpty {
            taskSecretsByTaskId[dataTask.taskIdentifier] = secret
        }
        dataTask.resume()
    }

    func stop(_ schemeTask: any WKURLSchemeTask) {
        guard let dataTask = dataTasksBySchemeId.removeValue(forKey: ObjectIdentifier(schemeTask)) else {
            return
        }
        schemeTasksByTaskId.removeValue(forKey: dataTask.taskIdentifier)
        requestIdsByTaskId.removeValue(forKey: dataTask.taskIdentifier)
        taskSecretsByTaskId.removeValue(forKey: dataTask.taskIdentifier)
        taskIsErrorStatus.remove(dataTask.taskIdentifier)
        dataTask.cancel()
    }

    func handleRedirection(taskId: Int, task: URLSessionTask) {
        let requestId = requestIdsByTaskId.removeValue(forKey: taskId)
        taskSecretsByTaskId.removeValue(forKey: taskId)
        taskIsErrorStatus.remove(taskId)
        recordFailure("Redirect rejected by provider origin policy", requestId: requestId)
        if let schemeTask = schemeTasksByTaskId.removeValue(forKey: taskId) {
            dataTasksBySchemeId.removeValue(forKey: ObjectIdentifier(schemeTask))
            schemeTask.didFailWithError(URLError(.httpTooManyRedirects))
        }
        task.cancel()
    }

    func handleResponse(taskId: Int, response: URLResponse) -> URLSession.ResponseDisposition {
        guard let schemeTask = schemeTasksByTaskId[taskId] else {
            return .cancel
        }
        let secret = taskSecretsByTaskId[taskId]
        let forwardedResponse: URLResponse
        if let http = response as? HTTPURLResponse, let requestURL = schemeTask.request.url {
            if http.statusCode >= 400 {
                taskIsErrorStatus.insert(taskId)
            }
            var filteredHeaders: [String: String] = [:]
            for (rawKey, rawValue) in http.allHeaderFields {
                guard let key = rawKey as? String, let value = rawValue as? String else { continue }
                if !Self.droppedResponseHeaders.contains(key.lowercased()) {
                    filteredHeaders[key] = Self.redactSecret(secret, in: value)
                }
            }
            filteredHeaders["Access-Control-Allow-Origin"] = "abook-pi://app"
            forwardedResponse = HTTPURLResponse(
                url: requestURL,
                statusCode: http.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: filteredHeaders
            ) ?? response
        } else {
            forwardedResponse = response
        }
        schemeTask.didReceive(forwardedResponse)
        return .allow
    }

    func handleData(taskId: Int, data: Data) {
        guard let schemeTask = schemeTasksByTaskId[taskId] else { return }
        if taskIsErrorStatus.contains(taskId),
           let secret = taskSecretsByTaskId[taskId],
           let text = String(bytes: data, encoding: .utf8),
           text.contains(secret)
        { // swiftlint:disable:this opening_brace
            let redacted = text.replacingOccurrences(of: secret, with: "[REDACTED]")
            schemeTask.didReceive(Data(redacted.utf8))
            return
        }
        schemeTask.didReceive(data)
    }

    func handleCompletion(taskId: Int, error: Error?) {
        let requestId = requestIdsByTaskId.removeValue(forKey: taskId)
        taskSecretsByTaskId.removeValue(forKey: taskId)
        taskIsErrorStatus.remove(taskId)
        guard let schemeTask = schemeTasksByTaskId.removeValue(forKey: taskId) else { return }
        dataTasksBySchemeId.removeValue(forKey: ObjectIdentifier(schemeTask))
        if let error {
            recordFailure(Self.sanitizedErrorReason(error), requestId: requestId)
            schemeTask.didFailWithError(error)
        } else {
            schemeTask.didFinish()
        }
    }

    private func applyNativeAuth(to request: inout URLRequest, armed: ArmedProviderTransport) {
        guard let apiKey = armed.apiKey, !apiKey.isEmpty else { return }
        switch armed.authHeaderStyle {
            case .bearer:
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            case .anthropicAPIKey:
                request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            case .none:
                break
        }
    }

    private func recordFailure(_ reason: String, requestId: String?) {
        guard let requestId else { return }
        failures[requestId] = reason
        failureOrder.append(requestId)
        if failureOrder.count > 64 {
            let oldest = failureOrder.removeFirst()
            failures.removeValue(forKey: oldest)
        }
    }

    private static func redactSecret(_ secret: String?, in value: String) -> String {
        guard let secret, !secret.isEmpty, value.contains(secret) else { return value }
        return value.replacingOccurrences(of: secret, with: "[REDACTED]")
    }

    private static func decodeCapability(_ encoded: String?) -> TurnCapability? {
        guard let encoded,
              let data = Data(base64Encoded: encoded),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let generation = dict["generation"] as? Int,
              let turnId = dict["turnId"] as? String,
              let providerId = dict["providerId"] as? String,
              let capabilityToken = dict["capabilityToken"] as? String
        else { return nil }
        return TurnCapability(
            generation: generation,
            turnId: turnId,
            providerId: providerId,
            capabilityToken: capabilityToken
        )
    }

    private static func decodeHeaders(_ encoded: String?) -> [(String, String)] {
        guard let encoded,
              let data = Data(base64Encoded: encoded),
              let pairs = try? JSONSerialization.jsonObject(with: data) as? [[String]]
        else { return [] }
        return pairs.compactMap { pair in
            guard pair.count == 2 else { return nil }
            return (pair[0], pair[1])
        }
    }

    private static func readStream(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 {
                break
            }
            data.append(buffer, count: count)
        }
        return data
    }

    private static func sanitizedErrorReason(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
                case NSURLErrorCancelled:
                    return "Request cancelled"
                case NSURLErrorNotConnectedToInternet:
                    return "network error: no internet connection"
                case NSURLErrorTimedOut:
                    return "network error: request timed out"
                case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost:
                    return "network error: cannot reach provider host"
                case NSURLErrorHTTPTooManyRedirects, NSURLErrorRedirectToNonExistentLocation:
                    return "Redirect rejected by provider origin policy"
                default:
                    return "network error: URLSession code \(nsError.code)"
            }
        }
        return "network error: \(nsError.domain):\(nsError.code)"
    }
}

private final class NetProxySessionDelegate: NSObject, URLSessionDataDelegate {
    weak var owner: NetProxy?

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let taskId = task.taskIdentifier
        MainActor.assumeIsolated {
            owner?.handleRedirection(taskId: taskId, task: task)
            completionHandler(nil)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let taskId = dataTask.taskIdentifier
        MainActor.assumeIsolated {
            let disposition = owner?.handleResponse(taskId: taskId, response: response) ?? .cancel
            completionHandler(disposition)
        }
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let taskId = dataTask.taskIdentifier
        MainActor.assumeIsolated {
            owner?.handleData(taskId: taskId, data: data)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskId = task.taskIdentifier
        MainActor.assumeIsolated {
            owner?.handleCompletion(taskId: taskId, error: error)
        }
    }
}

// swiftlint:enable switch_case_alignment trailing_comma
