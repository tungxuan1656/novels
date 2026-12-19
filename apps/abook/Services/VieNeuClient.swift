import CFNetwork
import Foundation

nonisolated struct VieNeuDestination: Equatable, Sendable {
    let origin: URL

    init(_ rawValue: String) throws {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: value), parts.scheme?.lowercased() == "http",
              let host = parts.percentEncodedHost?.lowercased(), host == "localhost" || Self.isTailnetIPv4(host),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              ["", "/", "/v1", "/v1/"].contains(parts.percentEncodedPath),
              (1 ... 65535).contains(parts.port ?? 80),
              let url = URL(string: "http://\(host)\(parts.port.map { $0 == 80 ? "" : ":\($0)" } ?? "")")
        else { throw VieNeuError.invalidEndpoint }
        origin = url
    }

    private static func isTailnetIPv4(_ host: String) -> Bool {
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        let values = octets.compactMap { octet -> UInt8? in
            guard !octet.isEmpty, octet.count <= 3, octet.count == 1 || octet.first != "0",
                  octet.utf8.allSatisfy({ (48 ... 57).contains($0) }) else { return nil }
            return UInt8(octet)
        }
        return values.count == 4 && values[0] == 100 && (64 ... 127).contains(values[1])
    }
}

nonisolated struct VieNeuVoice: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

nonisolated enum VieNeuError: Error, Equatable {
    case invalidEndpoint
    case unauthorized
    case endpointNotFound
    case invalidRequest
    case temporarilyUnavailable
    case invalidResponse
    case responseTooLarge
    case noVoices
    case invalidAudio
    case unreachable
    case proxyBlocked
    case keyCleanupFailed
}

nonisolated struct VieNeuClient: Sendable {
    private struct VoiceList: Decodable { let data: [VieNeuVoice] }

    private struct SpeechBody: Encodable {
        let model = "vieneu-v3-turbo"
        let input: String
        let voice: String
        let responseFormat = "wav"
    }

    private let session: URLSession
    private let allowsDirectConnection: @Sendable (URL) -> Bool
    static let shared = VieNeuClient()
    static let maxSpeechBytes = 8 * 1024 * 1024

    init(
        configuration: URLSessionConfiguration = .ephemeral,
        allowsDirectConnection: @escaping @Sendable (URL) -> Bool = VieNeuClient.systemAllowsDirectConnection
    ) {
        self.allowsDirectConnection = allowsDirectConnection
        // Override inherited proxy settings as well as checking the current route before each request.
        configuration.connectionProxyDictionary = Dictionary(uniqueKeysWithValues: Self.proxyFlags.map { ($0, 0) })
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 40
        session = URLSession(configuration: configuration)
    }

    func checkHealth(at destination: VieNeuDestination) async throws {
        _ = try await receive(request(destination, path: "health"), maxBytes: 64 * 1024)
    }

    func voices(at destination: VieNeuDestination, key: String?) async throws -> [VieNeuVoice] {
        let data = try await receive(request(destination, path: "v1/voices", key: key), maxBytes: 256 * 1024)
        guard let list = try? JSONDecoder().decode(VoiceList.self, from: data),
              list.data.allSatisfy({ voice in
                  !voice.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                      !voice.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }), Set(list.data.map(\.id)).count == list.data.count
        else { throw VieNeuError.invalidResponse }
        return list.data
    }

    func speech(_ text: String, at destination: VieNeuDestination, voice: String, key: String?) async throws -> Data {
        guard !text.isEmpty, text.utf8.count <= ReadAloudText.maxClipBytes else { throw VieNeuError.invalidRequest }
        var request = request(destination, path: "v1/audio/speech", key: key)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        request.httpBody = try encoder.encode(SpeechBody(input: text, voice: voice))
        let data = try await receive(request, maxBytes: Self.maxSpeechBytes)
        guard data.count >= 12, data.prefix(4).elementsEqual("RIFF".utf8),
              data.dropFirst(8).prefix(4).elementsEqual("WAVE".utf8) else { throw VieNeuError.invalidAudio }
        return data
    }

    private func request(_ destination: VieNeuDestination, path: String, key: String? = nil) -> URLRequest {
        var request = URLRequest(
            url: destination.origin.appending(path: path),
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        if let key, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpShouldHandleCookies = false
        return request
    }

    private static func systemAllowsDirectConnection(to url: URL) -> Bool {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() else { return false }
        return permitsDirectConnection(to: url, proxySettings: settings)
    }

    private static let proxyFlags = [
        "HTTPEnable",
        "HTTPSEnable",
        "SOCKSEnable",
        "ProxyAutoConfigEnable",
        // swiftlint:disable:next trailing_comma
        "ProxyAutoDiscoveryEnable",
    ]

    private static func proxyPolicyIsClear(_ policy: [String: Any]) -> Bool {
        for key in proxyFlags {
            if let value = policy[key], (value as? NSNumber)?.doubleValue != 0 {
                return false
            }
        }
        if let scoped = policy["__SCOPED__"] {
            guard let interfaces = scoped as? [String: [String: Any]],
                  interfaces.values.allSatisfy(proxyPolicyIsClear) else { return false }
        }
        if let supplemental = policy["__SUPPLEMENTAL__"] {
            guard let policies = supplemental as? [[String: Any]],
                  policies.allSatisfy(proxyPolicyIsClear) else { return false }
        }
        return true
    }

    static func permitsDirectConnection(to url: URL, proxySettings: CFDictionary) -> Bool {
        // CFNetwork's per-URL result does not account for all automatic or interface-scoped settings.
        guard let policy = proxySettings as? [String: Any], proxyPolicyIsClear(policy),
              let proxies = CFNetworkCopyProxiesForURL(url as CFURL, proxySettings)
              .takeRetainedValue() as? [[String: Any]],
              proxies.count == 1 else { return false }
        return proxies[0][kCFProxyTypeKey as String] as? String == kCFProxyTypeNone as String
    }

    private func receive(_ request: URLRequest, maxBytes: Int) async throws -> Data {
        do {
            try Task.checkCancellation()
            guard let url = request.url, allowsDirectConnection(url) else { throw VieNeuError.proxyBlocked }
            let data = try await VieNeuResponse(maxBytes: maxBytes).receive(request, session: session)
            try Task.checkCancellation()
            return data
        } catch let error as VieNeuError {
            throw error
        } catch {
            try Task.checkCancellation()
            if (error as? URLError)?.code == .timedOut {
                throw VieNeuError.temporarilyUnavailable
            }
            throw VieNeuError.unreachable
        }
    }
}
