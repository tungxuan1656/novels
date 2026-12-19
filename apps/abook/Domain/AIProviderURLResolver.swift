// swiftlint:disable switch_case_alignment
import Foundation

nonisolated enum AIProviderURLValidationError: LocalizedError, Equatable, Sendable {
    case invalidURL
    case publicHTTPRequiresHTTPS
    case unsafeURLComponents
    case modelsFetchUnavailableInExactMode

    var errorDescription: String? {
        switch self {
            case .invalidURL:
                return String(
                    localized: "settings.ai.invalidURL",
                    defaultValue: "URL máy chủ phải bắt đầu bằng http:// hoặc https:// hợp lệ."
                )
            case .publicHTTPRequiresHTTPS:
                return String(
                    localized: "settings.ai.publicHTTPSRequired",
                    defaultValue: "Máy chủ AI công cộng phải dùng HTTPS. HTTP chỉ dành cho địa chỉ nội bộ."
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

        guard scheme == "https" || allowsLocalHTTP(host: components.percentEncodedHost?.lowercased()) else {
            throw AIProviderURLValidationError.publicHTTPRequiresHTTPS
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

    /// Canonical `scheme://host:port` origin used to detect cross-origin provider repointing.
    static func canonicalOrigin(for rawURL: String) -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              !host.isEmpty
        else {
            return nil
        }
        let port = components.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }

    private static func allowsLocalHTTP(host: String?) -> Bool {
        guard let host else { return false }
        if host == "localhost" || host == "[::1]" {
            return true
        }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard octets.count == 4, octets.map({ String($0) }).joined(separator: ".") == host else { return false }
        switch (octets[0], octets[1]) {
            case (10, _), (127, _), (172, 16 ... 31), (192, 168): return true
            default: return false
        }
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

    static let openAI = AIProviderPreset(
        id: "openai",
        name: "OpenAI",
        baseUrl: "https://api.openai.com",
        requiresAPIKey: true
    )

    static let custom = AIProviderPreset(
        id: "custom",
        name: "Custom",
        baseUrl: "https://",
        requiresAPIKey: false
    )

    static let all: [AIProviderPreset] = [openAI, custom]
}

// swiftlint:enable switch_case_alignment
