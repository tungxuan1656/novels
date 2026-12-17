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

        let basePath = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if basePath.isEmpty {
            return true
        }
        let targetPath = targetURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return targetPath == basePath || targetPath.hasPrefix(basePath + "/")
    }
}

/// Streaming provider-scoped `URLSession` proxy for `abook-pi://app/net`.
///
/// Security guarantees:
/// - Rejects every request unless armed with a matching `(generation, turnId, providerId, capabilityToken)`.
/// - Enforces exact active provider origin/port/base-path scope on the initial request.
/// - Strictly rejects all HTTP redirects (`willPerformHTTPRedirection`) so credentials never leak to unrelated hosts.
/// - Strips JS auth/cookie headers and injects real Keychain auth headers natively.
/// - Streams SSE response chunks incrementally and propagates `WKURLSchemeTask` stop/disarm to native cancellation.
@MainActor
final class NetProxy: NSObject {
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
    private var failures: [String: String] = [:]
    private var failureOrder: [String] = []

    override init() {
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 10 * 60
        session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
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
        for task in activeTasks {
            task.cancel()
        }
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
        dataTask.resume()
    }

    func stop(_ schemeTask: any WKURLSchemeTask) {
        guard let dataTask = dataTasksBySchemeId.removeValue(forKey: ObjectIdentifier(schemeTask)) else {
            return
        }
        schemeTasksByTaskId.removeValue(forKey: dataTask.taskIdentifier)
        requestIdsByTaskId.removeValue(forKey: dataTask.taskIdentifier)
        dataTask.cancel()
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

extension NetProxy: URLSessionDataDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let taskId = task.taskIdentifier
        MainActor.assumeIsolated {
            let requestId = requestIdsByTaskId.removeValue(forKey: taskId)
            recordFailure("Redirect rejected by provider origin policy", requestId: requestId)
            if let schemeTask = schemeTasksByTaskId.removeValue(forKey: taskId) {
                dataTasksBySchemeId.removeValue(forKey: ObjectIdentifier(schemeTask))
                schemeTask.didFailWithError(URLError(.httpTooManyRedirects))
            }
            task.cancel()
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
            guard let schemeTask = schemeTasksByTaskId[taskId] else {
                completionHandler(.cancel)
                return
            }
            let forwardedResponse: URLResponse
            if let http = response as? HTTPURLResponse, let requestURL = schemeTask.request.url {
                var filteredHeaders: [String: String] = [:]
                for (rawKey, rawValue) in http.allHeaderFields {
                    guard let key = rawKey as? String, let value = rawValue as? String else { continue }
                    if !Self.droppedResponseHeaders.contains(key.lowercased()) {
                        filteredHeaders[key] = value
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
            completionHandler(.allow)
        }
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let taskId = dataTask.taskIdentifier
        MainActor.assumeIsolated {
            schemeTasksByTaskId[taskId]?.didReceive(data)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskId = task.taskIdentifier
        MainActor.assumeIsolated {
            let requestId = requestIdsByTaskId.removeValue(forKey: taskId)
            guard let schemeTask = schemeTasksByTaskId.removeValue(forKey: taskId) else { return }
            dataTasksBySchemeId.removeValue(forKey: ObjectIdentifier(schemeTask))
            if let error {
                recordFailure(Self.sanitizedErrorReason(error), requestId: requestId)
                schemeTask.didFailWithError(error)
            } else {
                schemeTask.didFinish()
            }
        }
    }
}

// swiftlint:enable switch_case_alignment trailing_comma
