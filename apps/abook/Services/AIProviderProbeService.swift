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
/// uses ephemeral cookie-less sessions, caps response size, and redacts any reflected API key.
final nonisolated class AIProviderProbeService: AIProviderProbing, Sendable {
    private static let maxResponseBytes = 2 * 1024 * 1024
    private static let requestTimeoutSeconds: TimeInterval = 20

    init() {}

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

        let (data, status) = try await performRequest(request, secretToRedact: trimmedKey)
        guard (200 ..< 300).contains(status) else {
            throw AIProviderProbeError.httpError(
                statusCode: status,
                message: extractSafeErrorMessage(from: data, secret: trimmedKey)
            )
        }
        let ids = parseModelIDs(from: data)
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
        return try await performRequest(request, secretToRedact: apiKey)
    }

    private func performRequest(
        _ request: URLRequest,
        secretToRedact: String?
    ) async throws -> (data: Data, status: Int) {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = Self.requestTimeoutSeconds
        config.timeoutIntervalForResource = Self.requestTimeoutSeconds + 5

        let delegate = RedirectBlockingDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if delegate.didBlockRedirect {
                throw AIProviderProbeError.redirectRejected
            }
            if let secret = secretToRedact, !secret.isEmpty,
               error.localizedDescription.contains(secret)
            { // swiftlint:disable:this opening_brace
                throw AIProviderProbeError.invalidResponse
            }
            throw error
        }

        if delegate.didBlockRedirect {
            throw AIProviderProbeError.redirectRejected
        }
        guard let http = response as? HTTPURLResponse else {
            throw AIProviderProbeError.invalidResponse
        }
        guard data.count <= Self.maxResponseBytes else {
            throw AIProviderProbeError.responseTooLarge
        }
        return (data, http.statusCode)
    }

    private func parseModelIDs(from data: Data) -> [String] {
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
        return rawIDs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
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

private final class RedirectBlockingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var blocked = false

    var didBlockRedirect: Bool {
        lock.withLock { blocked }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.withLock { blocked = true }
        task.cancel()
        completionHandler(nil)
    }
}

// swiftlint:enable switch_case_alignment trailing_comma
