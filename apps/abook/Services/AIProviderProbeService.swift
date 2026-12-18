// swiftlint:disable switch_case_alignment trailing_comma
import Foundation

nonisolated struct AIProviderTestResult: Equatable, Sendable {
    let modelId: String
    let latencyMs: Int
    let statusCode: Int
}

nonisolated enum AIProviderProbeError: LocalizedError, Equatable, Sendable {
    case invalidResponse
    case responseTooLarge
    case redirectRejected
    case secretReflectedInResponse
    case noModelsReturned
    case missingModelForTest
    case httpError(statusCode: Int, message: String)

    var errorDescription: String? {
        switch self {
            case .invalidResponse:
                return String(
                    localized: "settings.ai.probe.invalidResponse",
                    defaultValue: "Phản hồi từ máy chủ không hợp lệ."
                )
            case .responseTooLarge:
                return String(
                    localized: "settings.ai.probe.responseTooLarge",
                    defaultValue: "Phản hồi từ máy chủ vượt quá giới hạn cho phép."
                )
            case .redirectRejected:
                return String(
                    localized: "settings.ai.probe.redirectRejected",
                    defaultValue: "Máy chủ chuyển hướng không được phép vì lý do bảo mật."
                )
            case .secretReflectedInResponse:
                return String(
                    localized: "settings.ai.probe.secretReflected",
                    defaultValue: "Phản hồi từ máy chủ chứa lại API key nên đã bị từ chối để bảo vệ bí mật."
                )
            case .noModelsReturned:
                return String(
                    localized: "settings.ai.probe.noModelsReturned",
                    defaultValue: "Không tìm thấy mô hình nào từ máy chủ."
                )
            case .missingModelForTest:
                return String(
                    localized: "settings.ai.probe.missingModelForTest",
                    defaultValue: "Chưa có mô hình để kiểm tra. Hãy tải danh sách mô hình hoặc thêm mô hình thủ công."
                )
            case let .httpError(statusCode, message):
                if message.isEmpty {
                    return String(
                        localized: "settings.ai.probe.httpStatus",
                        defaultValue: "Lỗi HTTP \(statusCode)."
                    )
                }
                return "HTTP \(statusCode): \(message)"
        }
    }
}

nonisolated protocol AIProviderProbing: Sendable {
    func fetchModels(
        baseUrl: String,
        useExactRequestURL: Bool,
        apiKey: String?
    ) async throws -> [String]

    func testConnection(
        baseUrl: String,
        useExactRequestURL: Bool,
        apiKey: String?,
        modelId: String?
    ) async throws -> AIProviderTestResult
}

/// Native OpenAI-compatible provider probe service for explicit user-initiated `Fetch Models`
/// and `Test Connection` actions. Never sends book content, strictly blocks HTTP redirects,
/// enforces an incremental download byte cap, rejects secret-bearing model metadata, and redacts
/// reflected API keys from error details.
final nonisolated class AIProviderProbeService: AIProviderProbing, Sendable {
    static let defaultMaxResponseBytes = 2 * 1024 * 1024
    private static let requestTimeoutSeconds: TimeInterval = 20

    private let maxResponseBytes: Int

    init(maxResponseBytes: Int = AIProviderProbeService.defaultMaxResponseBytes) {
        self.maxResponseBytes = maxResponseBytes
    }

    func fetchModels(
        baseUrl: String,
        useExactRequestURL: Bool,
        apiKey: String?
    ) async throws -> [String] {
        let resolved = try AIProviderURLResolver.resolve(
            baseUrl: baseUrl,
            useExactRequestURL: useExactRequestURL
        )
        guard let modelsURL = resolved.modelsURL else {
            throw AIProviderURLValidationError.modelsFetchUnavailableInExactMode
        }
        var request = URLRequest(url: modelsURL)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let trimmedKey = normalizedAPIKey(apiKey)
        if let trimmedKey {
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }

        let (data, status) = try await performBoundedRequest(request, secretToRedact: trimmedKey)
        guard (200 ..< 300).contains(status) else {
            throw AIProviderProbeError.httpError(
                statusCode: status,
                message: extractSafeErrorMessage(from: data, secret: trimmedKey)
            )
        }
        let ids = try parseValidatedModelIDs(from: data, secret: trimmedKey)
        guard !ids.isEmpty else {
            throw AIProviderProbeError.noModelsReturned
        }
        return ids
    }

    func testConnection(
        baseUrl: String,
        useExactRequestURL: Bool,
        apiKey: String?,
        modelId: String?
    ) async throws -> AIProviderTestResult {
        let resolved = try AIProviderURLResolver.resolve(
            baseUrl: baseUrl,
            useExactRequestURL: useExactRequestURL
        )
        let trimmedKey = normalizedAPIKey(apiKey)
        let selectedModel = try await resolveTestModelId(
            explicitModelId: modelId,
            baseUrl: baseUrl,
            useExactRequestURL: useExactRequestURL,
            apiKey: trimmedKey
        )

        let clock = ContinuousClock()
        let started = clock.now
        let first = try await sendCompletionPing(
            to: resolved.chatCompletionsURL,
            modelId: selectedModel,
            apiKey: trimmedKey,
            useMaxCompletionTokens: false
        )
        let finalResponse: (data: Data, status: Int)
        if first.status == 400,
           let bodyText = String(data: first.data, encoding: .utf8),
           bodyText.localizedCaseInsensitiveContains("max_completion_tokens")
        { // swiftlint:disable:this opening_brace
            finalResponse = try await sendCompletionPing(
                to: resolved.chatCompletionsURL,
                modelId: selectedModel,
                apiKey: trimmedKey,
                useMaxCompletionTokens: true
            )
        } else {
            finalResponse = first
        }

        guard (200 ..< 300).contains(finalResponse.status) else {
            throw AIProviderProbeError.httpError(
                statusCode: finalResponse.status,
                message: extractSafeErrorMessage(from: finalResponse.data, secret: trimmedKey)
            )
        }

        let elapsed = clock.now - started
        let millis = Int(elapsed.components.seconds * 1000)
            + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
        return AIProviderTestResult(
            modelId: selectedModel,
            latencyMs: max(1, millis),
            statusCode: finalResponse.status
        )
    }

    private func resolveTestModelId(
        explicitModelId: String?,
        baseUrl: String,
        useExactRequestURL: Bool,
        apiKey: String?
    ) async throws -> String {
        if let trimmed = explicitModelId?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return trimmed
        }
        guard !useExactRequestURL else {
            throw AIProviderProbeError.missingModelForTest
        }
        let fetched = try await fetchModels(baseUrl: baseUrl, useExactRequestURL: false, apiKey: apiKey)
        guard let first = fetched.first else {
            throw AIProviderProbeError.missingModelForTest
        }
        return first
    }

    private func sendCompletionPing(
        to url: URL,
        modelId: String,
        apiKey: String?,
        useMaxCompletionTokens: Bool
    ) async throws -> (data: Data, status: Int) {
        var payload: [String: Any] = [
            "model": modelId,
            "messages": [["role": "user", "content": "Hi"]],
            "stream": false,
        ]
        if useMaxCompletionTokens {
            payload["max_completion_tokens"] = 16
        } else {
            payload["max_tokens"] = 1
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let apiKey {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return try await performBoundedRequest(request, secretToRedact: apiKey)
    }

    private func performBoundedRequest(
        _ request: URLRequest,
        secretToRedact: String?
    ) async throws -> (data: Data, status: Int) {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = Self.requestTimeoutSeconds
        config.timeoutIntervalForResource = Self.requestTimeoutSeconds + 5

        let delegate = BoundedProbeSessionDelegate(
            maxBytes: maxResponseBytes,
            secretToRedact: secretToRedact
        )
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(request: request, in: session, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel()
        }
    }

    private func parseValidatedModelIDs(from data: Data, secret: String?) throws -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var rawIDs: [String] = []
        if let items = json["data"] as? [[String: Any]] {
            rawIDs = items.compactMap { $0["id"] as? String }
        } else if let items = json["models"] as? [[String: Any]] {
            rawIDs = items.compactMap { ($0["id"] as? String) ?? ($0["name"] as? String) }
        }
        var seen = Set<String>()
        var validated: [String] = []
        for raw in rawIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let secret, !secret.isEmpty, trimmed.contains(secret) {
                throw AIProviderProbeError.secretReflectedInResponse
            }
            if seen.insert(trimmed).inserted {
                validated.append(trimmed)
            }
        }
        return validated.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func normalizedAPIKey(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func extractSafeErrorMessage(from data: Data, secret: String?) -> String {
        var message = ""
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errDict = json["error"] as? [String: Any], let msg = errDict["message"] as? String {
                message = msg
            } else if let msg = json["message"] as? String {
                message = msg
            } else if let errStr = json["error"] as? String {
                message = errStr
            }
        }
        if message.isEmpty, let utf8 = String(data: data, encoding: .utf8) {
            message = utf8.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let secret, !secret.isEmpty {
            message = message.replacingOccurrences(of: secret, with: "[REDACTED]")
        }
        if message.count > 220 {
            message = String(message.prefix(220)) + "…"
        }
        return message
    }
}

private final class BoundedProbeSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: Int
    private let secretToRedact: String?
    private var continuation: CheckedContinuation<(Data, Int), Error>?
    private var dataTask: URLSessionDataTask?
    private var buffer = Data()
    private var statusCode: Int?
    private var terminalError: Error?
    private var cancelled = false

    init(maxBytes: Int, secretToRedact: String?) {
        self.maxBytes = maxBytes
        self.secretToRedact = secretToRedact
    }

    func start(
        request: URLRequest,
        in session: URLSession,
        continuation: CheckedContinuation<(Data, Int), Error>
    ) {
        let shouldStart: URLSessionDataTask? = lock.withLock {
            if cancelled {
                return nil
            }
            let task = session.dataTask(with: request)
            self.continuation = continuation
            dataTask = task
            return task
        }
        guard let task = shouldStart else {
            continuation.resume(throwing: CancellationError())
            return
        }
        task.resume()
    }

    func cancel() {
        let (task, pending): (URLSessionDataTask?, CheckedContinuation<(Data, Int), Error>?) = lock.withLock {
            cancelled = true
            if let task = dataTask {
                return (task, nil)
            }
            let current = continuation
            continuation = nil
            return (nil, current)
        }
        task?.cancel()
        pending?.resume(throwing: CancellationError())
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.withLock {
            if terminalError == nil {
                terminalError = AIProviderProbeError.redirectRejected
            }
        }
        task.cancel()
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            lock.withLock { terminalError = AIProviderProbeError.invalidResponse }
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > Int64(maxBytes) {
            lock.withLock { terminalError = AIProviderProbeError.responseTooLarge }
            completionHandler(.cancel)
            return
        }
        lock.withLock { statusCode = http.statusCode }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let exceeded: Bool = lock.withLock {
            if terminalError != nil {
                return true
            }
            if buffer.count + data.count > maxBytes {
                terminalError = AIProviderProbeError.responseTooLarge
                buffer.removeAll(keepingCapacity: false)
                return true
            }
            buffer.append(data)
            return false
        }
        if exceeded {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let outcome: Result<(Data, Int), Error> = lock.withLock {
            if let terminalError {
                return .failure(terminalError)
            }
            if let error {
                if let secret = secretToRedact, !secret.isEmpty,
                   error.localizedDescription.contains(secret)
                { // swiftlint:disable:this opening_brace
                    return .failure(AIProviderProbeError.invalidResponse)
                }
                return .failure(error)
            }
            guard let statusCode else {
                return .failure(AIProviderProbeError.invalidResponse)
            }
            return .success((buffer, statusCode))
        }
        let pending: CheckedContinuation<(Data, Int), Error>? = lock.withLock {
            let current = continuation
            continuation = nil
            dataTask = nil
            return current
        }
        pending?.resume(with: outcome)
    }
}

// swiftlint:enable switch_case_alignment trailing_comma
