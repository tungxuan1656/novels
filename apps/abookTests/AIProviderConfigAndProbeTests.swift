@testable import abook
import Foundation
import XCTest

@MainActor
final class AIProviderConfigAndProbeTests: XCTestCase {
    private var server: MockOpenAILoopbackServer!

    override func tearDownWithError() throws {
        server?.stop()
        server = nil
    }

    func testURLResolverStandardVersionedAndExactModes() throws {
        let openAI = try AIProviderURLResolver.resolve(baseUrl: "https://api.openai.com", useExactRequestURL: false)
        XCTAssertEqual(openAI.engineBaseURL.absoluteString, "https://api.openai.com/v1")
        XCTAssertEqual(openAI.chatCompletionsURL.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(openAI.modelsURL?.absoluteString, "https://api.openai.com/v1/models")

        let zhipu = try AIProviderURLResolver.resolve(
            baseUrl: "https://open.bigmodel.cn/api/paas/v4",
            useExactRequestURL: false
        )
        XCTAssertEqual(zhipu.chatCompletionsURL.absoluteString, "https://open.bigmodel.cn/api/paas/v4/chat/completions")

        let exact = try AIProviderURLResolver.resolve(
            baseUrl: "https://gateway.example.com/custom/llm",
            useExactRequestURL: true
        )
        XCTAssertEqual(exact.chatCompletionsURL.absoluteString, "https://gateway.example.com/custom/llm")
        XCTAssertNil(exact.modelsURL)

        let exactRoot = try AIProviderURLResolver.resolve(
            baseUrl: "https://gateway.example.com",
            useExactRequestURL: true
        )
        XCTAssertEqual(exactRoot.chatCompletionsURL.absoluteString, "https://gateway.example.com/")
    }

    func testProbeServiceFetchModelsTestConnectionAndErrorRedaction() async throws {
        server = MockOpenAILoopbackServer()
        try await server.start()
        let probe = AIProviderProbeService()
        let rootURL = "http://127.0.0.1:\(server.port)"

        // Fetch Models
        server.enqueue(.jsonResponse(
            status: 200,
            body: "{\"data\":[{\"id\":\"gpt-4.1\"},{\"id\":\"gpt-4.1-mini\"},{\"id\":\"gpt-4.1\"}]}"
        ))
        let models = try await probe.fetchModels(baseUrl: rootURL, useExactRequestURL: false, apiKey: "sk-probe-1")
        XCTAssertEqual(models, ["gpt-4.1", "gpt-4.1-mini"])
        XCTAssertEqual(server.requests().last?.path, "/v1/models")

        // Test Connection (auto-select first model + max_completion_tokens fallback)
        server.enqueue(.jsonResponse(status: 200, body: "{\"data\":[{\"id\":\"o4-mini\"}]}"))
        server.enqueue(.jsonResponse(status: 400, body: "{\"error\":{\"message\":\"Use max_completion_tokens\"}}"))
        server.enqueue(.jsonResponse(
            status: 200,
            body: "{\"id\":\"c1\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"ok\"}}]}"
        ))
        let result = try await probe.testConnection(
            baseUrl: rootURL,
            useExactRequestURL: false,
            apiKey: "sk-probe-1",
            modelId: nil
        )
        XCTAssertEqual(result.modelId, "o4-mini")
        XCTAssertTrue(server.requests().last?.body.contains("max_completion_tokens") == true)

        // Exact URL mode
        server.enqueue(.jsonResponse(
            status: 200,
            body: "{\"id\":\"c2\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"ok\"}}]}"
        ))
        let exactResult = try await probe.testConnection(
            baseUrl: "\(rootURL)/custom/gateway",
            useExactRequestURL: true,
            apiKey: nil,
            modelId: "local-llama"
        )
        XCTAssertEqual(exactResult.modelId, "local-llama")
        XCTAssertEqual(server.requests().last?.path, "/custom/gateway")

        // Reflected secret in HTTP error is redacted
        let secret = "sk-never-echo-99999"
        server.enqueue(.errorEchoingAuth(status: 401))
        do {
            _ = try await probe.fetchModels(baseUrl: rootURL, useExactRequestURL: false, apiKey: secret)
            XCTFail("Expected 401")
        } catch let error as AIProviderProbeError {
            XCTAssertFalse(error.localizedDescription.contains(secret))
            XCTAssertTrue(error.localizedDescription.contains("[REDACTED]"))
        }
    }

    func testProbeBlocksRedirectsOnModelsPingAndRetry() async throws {
        server = MockOpenAILoopbackServer()
        try await server.start()
        let probe = AIProviderProbeService()
        let rootURL = "http://127.0.0.1:\(server.port)"
        let redirectTarget = "\(rootURL)/leaked-target"

        // Redirect on GET /models is blocked without a second request
        server.enqueue(.redirect(location: redirectTarget))
        do {
            _ = try await probe.fetchModels(baseUrl: rootURL, useExactRequestURL: false, apiKey: "sk-secret-redir")
            XCTFail("Expected redirectBlocked on GET /models")
        } catch let error as AIProviderProbeError {
            XCTAssertEqual(error, .redirectBlocked(statusCode: 302))
        }
        XCTAssertEqual(server.requests().count, 1)

        // Redirect on POST /chat/completions is blocked without following
        server.enqueue(.redirect(location: redirectTarget))
        do {
            _ = try await probe.testConnection(
                baseUrl: rootURL,
                useExactRequestURL: false,
                apiKey: "sk-secret-redir",
                modelId: "gpt-4.1"
            )
            XCTFail("Expected redirectBlocked on POST /chat/completions")
        } catch let error as AIProviderProbeError {
            XCTAssertEqual(error, .redirectBlocked(statusCode: 302))
        }
        XCTAssertEqual(server.requests().count, 2)

        // Redirect on max_completion_tokens retry is also blocked without following
        server.enqueue(.jsonResponse(status: 400, body: "{\"error\":{\"message\":\"Use max_completion_tokens\"}}"))
        server.enqueue(.redirect(location: redirectTarget))
        do {
            _ = try await probe.testConnection(
                baseUrl: rootURL,
                useExactRequestURL: false,
                apiKey: "sk-secret-redir",
                modelId: "o4-mini"
            )
            XCTFail("Expected redirectBlocked on retry")
        } catch let error as AIProviderProbeError {
            XCTAssertEqual(error, .redirectBlocked(statusCode: 302))
        }
        XCTAssertEqual(server.requests().count, 4)
        XCTAssertFalse(server.requests().contains(where: { $0.path == "/leaked-target" }))
    }

    func testProbeRejectsNonCompletion2xxAndAcceptsEmptyReasoningContent() async throws {
        server = MockOpenAILoopbackServer()
        try await server.start()
        let probe = AIProviderProbeService()
        let rootURL = "http://127.0.0.1:\(server.port)"

        // 200 HTML, 204 empty, empty choices, and malformed assistant messages rejected
        server.enqueue(.rawResponse(status: 200, contentType: "text/html", body: "<html><body>Login</body></html>"))
        await assertInvalidCompletion(probe: probe, baseUrl: rootURL)

        server.enqueue(.rawResponse(status: 204, contentType: "text/plain", body: ""))
        await assertInvalidCompletion(probe: probe, baseUrl: rootURL)

        // 200 error JSON rejected with secret redaction
        let secret = "sk-redact-200-err"
        server.enqueue(.jsonResponse(status: 200, body: "{\"error\":{\"message\":\"Rejected key \(secret)\"}}"))
        do {
            _ = try await probe.testConnection(
                baseUrl: rootURL,
                useExactRequestURL: false,
                apiKey: secret,
                modelId: "m1"
            )
            XCTFail("Expected httpError for 200 error envelope")
        } catch let error as AIProviderProbeError {
            XCTAssertFalse(error.localizedDescription.contains(secret))
            XCTAssertTrue(error.localizedDescription.contains("[REDACTED]"))
        }

        // swiftlint:disable trailing_comma
        let invalidPayloads = [
            "{\"id\":\"c-empty\",\"choices\":[]}",
            "{\"id\":\"c-msg\",\"choices\":[{\"index\":0,\"message\":{}}]}",
            "{\"id\":\"c-obj\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":{}}}]}",
            "{\"id\":\"c-tc\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"tool_calls\":[17]}}]}",
        ]
        // swiftlint:enable trailing_comma
        for invalidBody in invalidPayloads {
            server.enqueue(.jsonResponse(status: 200, body: invalidBody))
            await assertInvalidCompletion(probe: probe, baseUrl: rootURL)
        }

        // 200 reasoning/tool-only response with null or empty content ACCEPTED
        server.enqueue(.jsonResponse(
            status: 200,
            body: "{\"id\":\"c-r\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":null}}]}"
        ))
        let reasoningResult = try await probe.testConnection(
            baseUrl: rootURL,
            useExactRequestURL: false,
            apiKey: nil,
            modelId: "o4-mini"
        )
        XCTAssertEqual(reasoningResult.statusCode, 200)
    }

    private func assertInvalidCompletion(probe: AIProviderProbeService, baseUrl: String) async {
        do {
            _ = try await probe.testConnection(baseUrl: baseUrl, useExactRequestURL: false, apiKey: nil, modelId: "m1")
            XCTFail("Expected invalidCompletionResponse")
        } catch let error as AIProviderProbeError {
            XCTAssertEqual(error, .invalidCompletionResponse)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
