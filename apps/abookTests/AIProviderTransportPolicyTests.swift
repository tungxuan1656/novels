@testable import abook
import XCTest

@MainActor
final class AIProviderTransportPolicyTests: XCTestCase {
    func testProviderTransportRequiresHTTPSOutsideLocalAddresses() throws {
        for host in ["localhost", "127.0.0.1", "[::1]", "10.1.2.3", "172.31.2.3", "192.168.2.3"] {
            XCTAssertNoThrow(try AIProviderURLResolver.resolve(
                baseUrl: "http://\(host):11434",
                useExactRequestURL: false
            ))
        }
        for host in ["example.com", "localhost.example.com", "[2001:db8::1]", "8.8.8.8", "172.32.2.3", "127.1"] {
            for exact in [false, true] {
                XCTAssertThrowsError(try AIProviderURLResolver.resolve(
                    baseUrl: "http://\(host)",
                    useExactRequestURL: exact
                )) {
                    XCTAssertEqual($0 as? AIProviderURLValidationError, .publicHTTPRequiresHTTPS)
                }
            }
        }
    }

    func testKeyedConnectionProbeRejectsPublicHTTPBeforeNetwork() async {
        do {
            _ = try await AIProviderProbeService().testConnection(
                baseUrl: "http://provider.invalid", useExactRequestURL: true, apiKey: "fixture-key", modelId: "fixture"
            )
            XCTFail("Expected public HTTP to be rejected")
        } catch {
            XCTAssertEqual(error as? AIProviderURLValidationError, .publicHTTPRequiresHTTPS)
        }
    }
}
