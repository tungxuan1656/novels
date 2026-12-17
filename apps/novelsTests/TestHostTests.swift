@testable import novels
import XCTest

@MainActor
final class TestHostTests: XCTestCase {
    func testHostedUnitTestsBypassProductionStartup() {
        XCTAssertTrue(NovelsApp.isUnitTestHost)
    }

    func testHostBundleDoesNotRegisterEPUBDocumentType() {
        let docTypes = Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? []
        let contentTypes = docTypes.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        XCTAssertFalse(contentTypes.contains("org.idpf.epub-container"))
    }
}
