// swiftlint:disable switch_case_alignment trailing_comma
import Foundation

nonisolated struct AIProviderTestResult: Equatable, Sendable {
    let modelId: String
    let latencyMs: Int
    let statusCode: Int
}

nonisolated enum AIProviderProbeError: LocalizedError, Equatable, Sendable {
    case invalidResponse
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
                return message.isEmpty
                    ? String(localized: "settings.ai.probe.httpStatus", defaultValue: "Lỗi HTTP \(statusCode).")
                    : "HTTP \(statusCode): \(message)"
        }
    }
}

nonisolated protocol AIProviderProbing: Sendable {
    func fetchModels(baseUrl: String, useExactRequestURL: Bool, apiKey: String?) async throws -> [String]
    func testConnection(
        baseUrl: String,
        useExactRequestURL: Bool,
        apiKey: String?,
        modelId: String?
    ) async throws -> AIProviderTestResult
}

/// Simple native OpenAI-compatible `GET /models` and minimal chat-completion connection check.
final nonisolated class AIProviderProbeService: AIProviderProbing, Sendable {
    init() {}

    func fetchModels(baseUrl: String, useExactRequestURL: Bool, apiKey: String?) async throws -> [String] {
        let resolved = try AIProviderURLResolver.resolve(baseUrl: baseUrl, useExactRequestURL: useExactRequestURL)
        guard let modelsURL = resolved.modelsURL else {
            throw AIProviderURLValidationError.modelsFetchUnavailableInExactMode
        }
        var request = makeRequest(url: modelsURL, method: "GET", apiKey: apiKey)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, status) = try await perform(request)
        guard (200 ..< 300).contains(status) else {
            throw AIProviderProbeError.httpError(statusCode: status, message: safeErrorMessage(data, secret: apiKey))
        }
        let ids = parseModelIDs(from: data)
        guard !ids.isEmpty else { throw AIProviderProbeError.noModelsReturned }
        return ids
    }

    func testConnection(
        baseUrl: String,
        useExactRequestURL: Bool,
        apiKey: String?,
        modelId: String?
    ) async throws -> AIProviderTestResult {
        let resolved = try AIProviderURLResolver.resolve(baseUrl: baseUrl, useExactRequestURL: useExactRequestURL)
        let selectedModel: String
        if let explicit = modelId?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            selectedModel = explicit
        } else if !useExactRequestURL,
                  let first = try await fetchModels(baseUrl: baseUrl, useExactRequestURL: false, apiKey: apiKey).first
        { // swiftlint:disable:this opening_brace
            selectedModel = first
        } else {
            throw AIProviderProbeError.missingModelForTest
        }

        let started = ContinuousClock().now
        var response = try await sendPing(
            to: resolved.chatCompletionsURL,
            modelId: selectedModel,
            apiKey: apiKey,
            useMaxCompletionTokens: false
        )
        if response.status == 400,
           let text = String(data: response.data, encoding: .utf8),
           text.localizedCaseInsensitiveContains("max_completion_tokens")
        { // swiftlint:disable:this opening_brace
            response = try await sendPing(
                to: resolved.chatCompletionsURL,
                modelId: selectedModel,
                apiKey: apiKey,
                useMaxCompletionTokens: true
            )
        }
        guard (200 ..< 300).contains(response.status) else {
            throw AIProviderProbeError.httpError(
                statusCode: response.status,
                message: safeErrorMessage(response.data, secret: apiKey)
            )
        }
        let elapsed = ContinuousClock().now - started
        let ms = Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
        return AIProviderTestResult(modelId: selectedModel, latencyMs: max(1, ms), statusCode: response.status)
    }

    private func sendPing(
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
        payload[useMaxCompletionTokens ? "max_completion_tokens" : "max_tokens"] = useMaxCompletionTokens ? 16 : 1
        var request = makeRequest(url: url, method: "POST", apiKey: apiKey)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return try await perform(request)
    }

    private func makeRequest(url: URL, method: String, apiKey: String?) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func perform(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIProviderProbeError.invalidResponse
        }
        return (data, http.statusCode)
    }

    private func parseModelIDs(from data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let raw: [String] = if let items = json["data"] as? [[String: Any]] {
            items.compactMap { $0["id"] as? String }
        } else if let items = json["models"] as? [[String: Any]] {
            items.compactMap { ($0["id"] as? String) ?? ($0["name"] as? String) }
        } else {
            []
        }
        var seen = Set<String>()
        return raw
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func safeErrorMessage(_ data: Data, secret: String?) -> String {
        var msg = ""
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            msg = (json["error"] as? [String: Any])?["message"] as? String
                ?? json["message"] as? String
                ?? json["error"] as? String
                ?? ""
        }
        if msg.isEmpty, let utf8 = String(data: data, encoding: .utf8) {
            msg = utf8.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let key = secret?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            msg = msg.replacingOccurrences(of: key, with: "[REDACTED]")
        }
        return msg.count > 200 ? String(msg.prefix(200)) + "…" : msg
    }
}

// swiftlint:enable switch_case_alignment trailing_comma
