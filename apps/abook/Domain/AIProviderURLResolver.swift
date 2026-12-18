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

/// Resolves and validates OpenAI-compatible provider URLs consistently across Settings UI,
/// native `AIProviderProbeService`, `NetProxy`, outbound consent keys, and `pi-mobile`.
nonisolated enum AIProviderURLResolver {
    static func resolve(
        baseUrl rawURL: String,
        useExactRequestURL: Bool
    ) throws -> ResolvedProviderEndpoints {
        let (components, _) = try validateBaseComponents(rawURL: rawURL)

        if useExactRequestURL {
            var exactComponents = components
            if exactComponents.percentEncodedPath.isEmpty {
                exactComponents.percentEncodedPath = "/"
            }
            guard let normalizedExactURL = exactComponents.url else {
                throw AIProviderURLValidationError.invalidURL
            }
            return ResolvedProviderEndpoints(
                engineBaseURL: normalizedExactURL,
                chatCompletionsURL: normalizedExactURL,
                modelsURL: nil,
                useExactRequestURL: true
            )
        }

        var normalized = components
        let path = normalizedStandardBasePath(components.percentEncodedPath)
        normalized.percentEncodedPath = path

        guard let effectiveBaseURL = normalized.url else {
            throw AIProviderURLValidationError.invalidURL
        }

        var chatComponents = normalized
        chatComponents.percentEncodedPath = "\(path)/chat/completions"
        var modelsComponents = normalized
        modelsComponents.percentEncodedPath = "\(path)/models"

        guard let chatURL = chatComponents.url, let modelsURL = modelsComponents.url else {
            throw AIProviderURLValidationError.invalidURL
        }

        return ResolvedProviderEndpoints(
            engineBaseURL: effectiveBaseURL,
            chatCompletionsURL: chatURL,
            modelsURL: modelsURL,
            useExactRequestURL: false
        )
    }

    private static func validateBaseComponents(rawURL: String) throws -> (URLComponents, URL) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let rawScheme = components.scheme?.lowercased(),
              rawScheme == "http" || rawScheme == "https",
              let rawHost = components.host,
              !rawHost.isEmpty
        else {
            throw AIProviderURLValidationError.invalidURL
        }

        let hasUnsafeComponents = components.user != nil
            || components.password != nil
            || components.query != nil
            || components.fragment != nil
        if hasUnsafeComponents {
            throw AIProviderURLValidationError.unsafeURLComponents
        }

        let encodedPath = components.percentEncodedPath
        let loweredEncoded = encodedPath.lowercased()
        if loweredEncoded.contains("%2e") || loweredEncoded.contains("%2f") || loweredEncoded.contains("%5c") {
            throw AIProviderURLValidationError.unsafeURLComponents
        }
        let rawSegments = encodedPath.split(separator: "/", omittingEmptySubsequences: false)
        if rawSegments.contains(".") || rawSegments.contains("..") {
            throw AIProviderURLValidationError.unsafeURLComponents
        }

        guard let validatedURL = components.url else {
            throw AIProviderURLValidationError.invalidURL
        }
        return (components, validatedURL)
    }

    private static func normalizedStandardBasePath(_ encodedPath: String) -> String {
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
        if !endsWithVersionSegment(path) {
            path = path.isEmpty ? "/v1" : "\(path)/v1"
        }
        return path
    }

    static func authorityKey(for rawURL: String) -> String? {
        guard let (components, _) = try? validateBaseComponents(rawURL: rawURL) else { return nil }
        return normalizedAuthority(from: components)
    }

    static func exactWireKey(for rawURL: String) -> String? {
        guard let (components, _) = try? validateBaseComponents(rawURL: rawURL) else { return nil }
        guard let authority = normalizedAuthority(from: components) else { return nil }
        let wirePath = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        return "\(authority)\(wirePath)"
    }

    static func exactWireKey(for url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              let authority = normalizedAuthority(from: components)
        else { return nil }
        let wirePath = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        return "\(authority)\(wirePath)"
    }

    static func hasVersionSuffix(rawURL: String) -> Bool {
        guard let (components, _) = try? validateBaseComponents(rawURL: rawURL) else { return false }
        var path = components.percentEncodedPath
        while path.hasSuffix("/"), path.count > 1 {
            path.removeLast()
        }
        return endsWithVersionSegment(path)
    }

    static func previewFinalRequestURL(baseUrl rawURL: String, useExactRequestURL: Bool) -> String {
        if let resolved = try? resolve(baseUrl: rawURL, useExactRequestURL: useExactRequestURL) {
            return resolved.chatCompletionsURL.absoluteString
        }
        return rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizedAuthority(from components: URLComponents) -> String? {
        guard let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              !host.isEmpty
        else { return nil }
        let defaultPort = scheme == "https" ? 443 : 80
        let portSuffix = if let port = components.port, port != defaultPort {
            ":\(port)"
        } else {
            ""
        }
        return "\(scheme)://\(host)\(portSuffix)"
    }

    /// Detects OpenAI-compatible version suffix segments such as `/v1`, `/v2`, `/v4`, `/v1beta`.
    private static func endsWithVersionSegment(_ path: String) -> Bool {
        guard let lastSegment = path.split(separator: "/").last, lastSegment.count >= 2 else {
            return false
        }
        let lowered = lastSegment.lowercased()
        guard lowered.first == "v" else { return false }
        let afterV = lowered.dropFirst()
        guard let firstDigit = afterV.first, firstDigit.isNumber else { return false }
        return afterV.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" }
    }
}

/// Quick-fill presets for common OpenAI-compatible cloud & local providers.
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
