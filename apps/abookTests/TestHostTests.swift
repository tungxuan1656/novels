@testable import abook
import Foundation
import XCTest

final class TestHostTests: XCTestCase {
    func testHostedTestProcessBypassesProductionStartup() {
        XCTAssertTrue(ABookApp.isUnitTestHost)
    }

    func testStoragePathsAreIsolatedToABook() {
        let root = AppPaths.epubsRoot()
        XCTAssertTrue(root.path.hasSuffix("/abook/epubs"))
        XCTAssertFalse(root.path.contains("/novels/"))
    }

    func testHostBundleRegistersEPUBDocumentType() {
        let docTypes = Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? []
        let contentTypes = docTypes.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        XCTAssertTrue(contentTypes.contains("org.idpf.epub-container"))
    }
}
