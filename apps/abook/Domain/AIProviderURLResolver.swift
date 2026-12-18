// swiftlint:disable switch_case_alignment trailing_comma
import Foundation

nonisolated enum AIProviderURLValidationError: LocalizedError, Equatable, Sendable {
    case invalidURL
    case unsafeURLComponents
    case modelsFetchUnavailableInExactMode

    var errorDescription: String? {
        switch self {
            case .invalidURL:
                return String(
                    localized: "settings.ai.invalidURL",
                    defaultValue: "URL máy chủ phải bắt đầu bằng http:// hoặc https:// hợp lệ."
                )
            case .unsafeURLComponents:
                return String(
                    localized: "settings.ai.urlNoCredentials",
                    defaultValue: """
                    URL máy chủ không được chứa thông tin đăng nhập, tham số truy vấn hoặc dấu #. \
                    Hãy nhập API key ở ô bảo mật riêng.
                    """
                )
            case .modelsFetchUnavailableInExactMode:
                return String(
                    localized: "settings.ai.exactModeNoFetchModels",
                    defaultValue: """
                    Chế độ dùng chính xác URL không tự động gắn /models. \
                    Hãy thêm mô hình thủ công hoặc tắt chế độ này.
                    """
                )
        }
    }
}

nonisolated struct ResolvedProviderEndpoints: Equatable, Sendable {
    let engineBaseURL: URL
    let chatCompletionsURL: URL
    let modelsURL: URL?
    let useExactRequestURL: Bool
}

nonisolated enum AIProviderURLResolver {
    static func resolve(
        baseUrl rawURL: String,
        useExactRequestURL: Bool
    ) throws -> ResolvedProviderEndpoints {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty
        else {
            throw AIProviderURLValidationError.invalidURL
        }
        guard components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil
        else {
            throw AIProviderURLValidationError.unsafeURLComponents
        }

        if useExactRequestURL {
            var exact = components
            if exact.percentEncodedPath.isEmpty {
                exact.percentEncodedPath = "/"
            }
            guard let url = exact.url else { throw AIProviderURLValidationError.invalidURL }
            return ResolvedProviderEndpoints(
                engineBaseURL: url,
                chatCompletionsURL: url,
                modelsURL: nil,
                useExactRequestURL: true
            )
        }

        var normalized = components
        let path = standardBasePath(components.percentEncodedPath)
        normalized.percentEncodedPath = path
        var chat = normalized
        chat.percentEncodedPath = "\(path)/chat/completions"
        var models = normalized
        models.percentEncodedPath = "\(path)/models"
        guard let baseURL = normalized.url, let chatURL = chat.url, let modelsURL = models.url else {
            throw AIProviderURLValidationError.invalidURL
        }
        return ResolvedProviderEndpoints(
            engineBaseURL: baseURL,
            chatCompletionsURL: chatURL,
            modelsURL: modelsURL,
            useExactRequestURL: false
        )
    }

    static func previewFinalRequestURL(baseUrl rawURL: String, useExactRequestURL: Bool) -> String {
        (try? resolve(baseUrl: rawURL, useExactRequestURL: useExactRequestURL))?.chatCompletionsURL.absoluteString
            ?? rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func standardBasePath(_ encodedPath: String) -> String {
        var path = encodedPath
        while path.hasSuffix("/"), path.count > 1 {
            path.removeLast()
        }
        if path == "/" {
            path = ""
        }
        if path.lowercased().hasSuffix("/chat/completions") {
            path.removeLast("/chat/completions".count)
            while path.hasSuffix("/"), path.count > 1 {
                path.removeLast()
            }
            if path == "/" {
                path = ""
            }
        }
        return endsWithVersionSegment(path) ? path : (path.isEmpty ? "/v1" : "\(path)/v1")
    }

    private static func endsWithVersionSegment(_ path: String) -> Bool {
        guard let last = path.split(separator: "/").last, last.count >= 2 else { return false }
        let lowered = last.lowercased()
        guard lowered.first == "v", let digit = lowered.dropFirst().first, digit.isNumber else { return false }
        return lowered.dropFirst().allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" }
    }
}

nonisolated struct AIProviderPreset: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let baseUrl: String
    let requiresAPIKey: Bool
    let defaultModels: [AIModelConfig]

    static let all: [AIProviderPreset] = [
        AIProviderPreset(
            id: "openai",
            name: "OpenAI",
            baseUrl: "https://api.openai.com",
            requiresAPIKey: true,
            defaultModels: [
                AIModelConfig(id: "gpt-4.1-mini", name: "GPT-4.1 mini", contextWindow: 1_047_576, maxTokens: 16384),
                AIModelConfig(id: "gpt-4.1", name: "GPT-4.1", contextWindow: 1_047_576, maxTokens: 16384),
                AIModelConfig(
                    id: "o4-mini",
                    name: "o4-mini",
                    contextWindow: 200_000,
                    maxTokens: 16384,
                    reasoning: true
                ),
            ]
        ),
        AIProviderPreset(
            id: "deepseek",
            name: "DeepSeek",
            baseUrl: "https://api.deepseek.com",
            requiresAPIKey: true,
            defaultModels: [
                AIModelConfig(id: "deepseek-chat", name: "DeepSeek Chat", contextWindow: 128_000, maxTokens: 8192),
                AIModelConfig(
                    id: "deepseek-reasoner",
                    name: "DeepSeek Reasoner",
                    contextWindow: 128_000,
                    maxTokens: 8192,
                    reasoning: true
                ),
            ]
        ),
        AIProviderPreset(
            id: "ollama",
            name: "Ollama",
            baseUrl: "http://127.0.0.1:11434",
            requiresAPIKey: false,
            defaultModels: []
        ),
        AIProviderPreset(
            id: "lm-studio",
            name: "LM Studio",
            baseUrl: "http://127.0.0.1:1234",
            requiresAPIKey: false,
            defaultModels: []
        ),
        AIProviderPreset(
            id: "openrouter",
            name: "OpenRouter",
            baseUrl: "https://openrouter.ai/api/v1",
            requiresAPIKey: true,
            defaultModels: []
        ),
        AIProviderPreset(
            id: "siliconflow",
            name: "SiliconFlow",
            baseUrl: "https://api.siliconflow.cn/v1",
            requiresAPIKey: true,
            defaultModels: []
        ),
        AIProviderPreset(
            id: "moonshot",
            name: "Moonshot",
            baseUrl: "https://api.moonshot.cn/v1",
            requiresAPIKey: true,
            defaultModels: []
        ),
        AIProviderPreset(
            id: "zhipu-glm",
            name: "智谱 GLM",
            baseUrl: "https://open.bigmodel.cn/api/paas/v4",
            requiresAPIKey: true,
            defaultModels: []
        ),
        AIProviderPreset(
            id: "dashscope",
            name: "阿里云通义",
            baseUrl: "https://dashscope.aliyuncs.com/compatible-mode/v1",
            requiresAPIKey: true,
            defaultModels: []
        ),
        AIProviderPreset(
            id: "custom",
            name: "Custom",
            baseUrl: "https://",
            requiresAPIKey: false,
            defaultModels: []
        ),
    ]
}

// swiftlint:enable switch_case_alignment trailing_comma
