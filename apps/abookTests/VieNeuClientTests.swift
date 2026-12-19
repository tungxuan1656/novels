@testable import abook
import CFNetwork
import Foundation
import Synchronization
import Testing

@MainActor
struct VieNeuClientTests {
    @Test func normalizesLocalhostAndCanonicalTailnetIPv4() throws {
        let destination = try VieNeuDestination(" HTTP://100.64.1.2:80/v1/ ")
        #expect(destination.origin.absoluteString == "http://100.64.1.2")
        #expect(try VieNeuDestination("http://100.127.255.255:18190").origin.port == 18190)
        let local = try VieNeuDestination(" HTTP://LOCALHOST:18190/v1/ ")
        #expect(local.origin.absoluteString == "http://localhost:18190")
        for invalid in [
            "http://100.63.255.255", "http://100.128.0.0", "http://100.64.01.2", "http://100.64.0x1.2",
            "http://100.64.1", "http://100.64.1.%32", "http://[::ffff:100.64.1.2]", "http://127.0.0.1",
            "http://example.com", "http://100.64.1.2:0", "http://100.64.1.2/v1?x=1",
            "http://localhost.example.com", "http://localhost.", "http://%6cocalhost", "http://localhost@100.64.1.2",
            // swiftlint:disable:next trailing_comma
            "http://user@100.64.1.2", "http://100.64.1.2/v1/voices", "https://100.64.1.2",
        ] {
            #expect(throws: VieNeuError.invalidEndpoint) { try VieNeuDestination(invalid) }
        }
    }

    @Test func keyAndBookConsentAreSeparateAndDestinationBound() throws {
        let suite = "abook.tests.tts.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = InMemoryAPIKeyStore()
        let settings = ReadAloudSettings(defaults: defaults, keys: keys)
        let first = try VieNeuDestination("http://100.64.1.2:18190")
        let second = try VieNeuDestination("http://localhost:18190")
        try settings.save(first, key: "fixture-key")
        let firstKeyID = try #require(settings.values.keyID)
        #expect(throws: VieNeuError.unauthorized) { try settings.credential() }
        settings.confirmHTTP(key: true, text: false)
        #expect(try settings.credential() == "fixture-key")
        #expect(!settings.values.textConfirmed)
        settings.confirmHTTP(key: false, text: true)
        settings.selectVoice(VieNeuVoice(id: "test-id", name: "Fixture"))
        try settings.save(first, key: "replacement")
        #expect(!settings.values.keyConfirmed)
        #expect(settings.values.textConfirmed)
        #expect(settings.values.keyID != firstKeyID)
        #expect(!keys.hasKey(forProvider: "tts.vieneu:http://100.64.1.2:18190:\(firstKeyID)"))
        try settings.save(second, key: nil)
        #expect(try settings.credential() == nil)
        #expect(!settings.values.textConfirmed)
        #expect(settings.values.voiceID == nil)
        let restored = ReadAloudSettings(defaults: defaults, keys: keys)
        #expect(restored.destination == second)
        #expect(try restored.credential() == nil)
    }

    @Test func blocksProxyBeforeStartingTransport() async throws {
        let endpoint = try VieNeuDestination("http://100.64.1.2:18190")
        let direct = [:] as CFDictionary
        let proxy = ["HTTPEnable": 1, "HTTPProxy": "proxy.example", "HTTPPort": 8080] as [String: Any]
        let pac = [
            "ProxyAutoConfigEnable": 1,
            // swiftlint:disable:next trailing_comma
            "ProxyAutoConfigURLString": "http://proxy.example/route.pac",
        ] as [String: Any]
        #expect(VieNeuClient.permitsDirectConnection(to: endpoint.origin, proxySettings: direct))
        let policies: [[String: Any]] = [
            proxy, pac, ["HTTPEnable": 1], ["SOCKSEnable": 1], ["ProxyAutoDiscoveryEnable": 1],
            ["ProxyAutoConfigEnable": 1, "ProxyAutoConfigJavaScript": "return 'PROXY proxy.example:8080';"],
            // swiftlint:disable:next trailing_comma
            ["__SCOPED__": ["en0": proxy]], ["__SUPPLEMENTAL__": [pac]],
        ]
        for policy in policies {
            #expect(!VieNeuClient.permitsDirectConnection(to: endpoint.origin, proxySettings: policy as CFDictionary))
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VieNeuFixtureProtocol.self]
        let client = VieNeuClient(configuration: configuration, allowsDirectConnection: { _ in false })
        #expect(configuration.connectionProxyDictionary?["ProxyAutoDiscoveryEnable"] as? Int == 0)
        #expect(configuration.connectionProxyDictionary?["HTTPEnable"] as? Int == 0)
        let blockedEndpoint = try VieNeuDestination("http://100.64.1.8:18190")
        await #expect(throws: VieNeuError.proxyBlocked) {
            try await client.speech("Xin chao.", at: blockedEndpoint, voice: "fixture-id", key: "fixture-key")
        }
    }

    @Test func failedKeyDeletionCanBeRetriedAfterRelaunch() throws {
        let suite = "abook.tests.tts.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = FailingDeletionKeyStore()
        let endpoint = try VieNeuDestination("http://100.64.1.2:18190")
        let settings = ReadAloudSettings(defaults: defaults, keys: keys)
        try settings.save(endpoint, key: "fixture-key")
        #expect(throws: VieNeuError.keyCleanupFailed) { try settings.save(endpoint, key: "") }
        #expect(try settings.credential() == nil)
        let restored = ReadAloudSettings(defaults: defaults, keys: keys)
        let account = try #require(restored.values.obsoleteKeyAccount)
        #expect(keys.hasKey(forProvider: account))
        let other = try VieNeuDestination("http://100.64.1.3:18190")
        #expect(throws: VieNeuError.keyCleanupFailed) { try restored.save(other, key: "replacement") }
        #expect(restored.destination == endpoint)
        #expect(!restored.values.usesKey)
        #expect(restored.values.obsoleteKeyAccount == account)
        keys.allowDeletion.withLock { $0 = true }
        try restored.save(endpoint, key: nil)
        #expect(!keys.hasKey(forProvider: account))
        #expect(restored.values.obsoleteKeyAccount == nil)
    }

    @Test func exercisesWireContractAndBounds() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VieNeuFixtureProtocol.self]
        let client = VieNeuClient(configuration: configuration, allowsDirectConnection: { _ in true })
        let endpoint = try VieNeuDestination("http://100.64.1.2:18190/v1")
        try await client.checkHealth(at: endpoint)
        let voices = try await client.voices(at: endpoint, key: "fixture-key")
        #expect(voices == [VieNeuVoice(id: "fixture-id", name: "Fixture")])
        #expect(try await client.speech("Xin chao.", at: endpoint, voice: "fixture-id", key: "fixture-key").count == 12)
        await #expect(throws: VieNeuError.unauthorized) { try await client.voices(at: endpoint, key: nil) }
        await #expect(throws: VieNeuError.responseTooLarge) {
            try await client.voices(at: VieNeuDestination("http://100.64.1.3:18190"), key: nil)
        }
        await #expect(throws: VieNeuError.invalidResponse) {
            try await client.voices(at: VieNeuDestination("http://100.64.1.4:18190"), key: nil)
        }
        await #expect(throws: VieNeuError.responseTooLarge) {
            try await client.voices(at: VieNeuDestination("http://100.64.1.7:18190"), key: nil)
        }
        await #expect(throws: VieNeuError.invalidResponse) {
            try await client.speech(
                "Xin chao.",
                at: VieNeuDestination("http://100.64.1.5:18190"),
                voice: "fixture-id",
                key: "fixture-key"
            )
        }
    }
}

private final nonisolated class FailingDeletionKeyStore: APIKeyStore {
    let allowDeletion = Mutex(false)
    private let store = InMemoryAPIKeyStore()

    func saveKey(_ key: String, forProvider providerId: String) throws {
        try store.saveKey(key, forProvider: providerId)
    }

    func readKey(forProvider providerId: String) throws -> String? {
        try store.readKey(forProvider: providerId)
    }

    func hasKey(forProvider providerId: String) -> Bool {
        store.hasKey(forProvider: providerId)
    }

    func deleteKey(forProvider providerId: String) throws {
        guard allowDeletion.withLock({ $0 }) else { throw KeychainError.unexpectedStatus(-1) }
        try store.deleteKey(forProvider: providerId)
    }
}

private final nonisolated class VieNeuFixtureProtocol: URLProtocol, @unchecked Sendable {
    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else { return }
        if url.host() == "100.64.1.8" {
            Issue.record("A proxy-blocked request reached transport")
        }
        let key = request.value(forHTTPHeaderField: "Authorization")
        let fixture: (Int, Data)
        // swiftlint:disable switch_case_alignment
        switch (url.host(), url.path, request.httpMethod, key) {
            case ("100.64.1.7", "/v1/voices", "GET", nil):
                guard let response = HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil
                ) else { return }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                let chunk = Data(repeating: 32, count: 128 * 1024)
                client?.urlProtocol(self, didLoad: chunk)
                client?.urlProtocol(self, didLoad: chunk)
                client?.urlProtocol(self, didLoad: Data([32]))
                client?.urlProtocolDidFinishLoading(self)
                return
            case ("100.64.1.3", "/v1/voices", "GET", nil):
                fixture = (200, Data(repeating: 32, count: 256 * 1024 + 1))
            case ("100.64.1.4", "/v1/voices", "GET", nil):
                fixture = (200, Data(#"{"data":[{"id":"","name":"Fixture"}]}"#.utf8))
            case ("100.64.1.5", "/v1/audio/speech", "POST", "Bearer fixture-key"):
                guard let other = URL(string: "http://100.64.1.6:18190/catch"), let response = HTTPURLResponse(
                    url: url, statusCode: 307, httpVersion: "HTTP/1.1", headerFields: ["Location": other.absoluteString]
                ) else { return }
                var redirect = request
                redirect.url = other
                client?.urlProtocol(self, wasRedirectedTo: redirect, redirectResponse: response)
                return
            case ("100.64.1.6", _, _, _):
                Issue.record("A TTS request followed a redirect")
                fixture = (422, Data())
            case ("100.64.1.2", "/health", "GET", nil):
                fixture = (200, Data("{}".utf8))
            case ("100.64.1.2", "/v1/voices", "GET", "Bearer fixture-key"):
                fixture = (200, Data(#"{"object":"list","data":[{"id":"fixture-id","name":"Fixture"}]}"#.utf8))
            case ("100.64.1.2", "/v1/voices", "GET", nil):
                fixture = (401, Data())
            case ("100.64.1.2", "/v1/audio/speech", "POST", "Bearer fixture-key"):
                let expected = [
                    "voice": "fixture-id",
                    "model": "vieneu-v3-turbo",
                    "input": "Xin chao.",
                    // swiftlint:disable:next trailing_comma
                    "response_format": "wav",
                ]
                let body = request.httpBody ?? Self.readStream(request.httpBodyStream)
                let actual = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: String]
                fixture = actual == expected ? (200, Data("RIFF0000WAVE".utf8)) : (422, Data())
            default:
                fixture = (400, Data())
        }
        // swiftlint:enable switch_case_alignment
        if let response = HTTPURLResponse(
            url: url, statusCode: fixture.0, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": "\(fixture.1.count)"]
        ) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: fixture.1)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private static func readStream(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 1024)
        let count = stream.read(&buffer, maxLength: buffer.count)
        return count > 0 ? Data(buffer.prefix(count)) : nil
    }

    override func stopLoading() {}
}
