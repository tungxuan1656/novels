@testable import abook
import Foundation
import XCTest

final class TestHostTests: XCTestCase {
    func testHostedTestProcessBypassesProductionStartup() {
        XCTAssertTrue(ABookApp.isUnitTestHost)
    }

    func testStoragePathsAreIsolatedToABook() {
        let epubRoot = AppPaths.epubsRoot()
        let pdfRoot = AppPaths.pdfsRoot()
        XCTAssertTrue(epubRoot.path.hasSuffix("/abook/epubs"))
        XCTAssertTrue(pdfRoot.path.hasSuffix("/abook/pdfs"))
        XCTAssertFalse(epubRoot.path.contains("/novels/"))
        XCTAssertFalse(pdfRoot.path.contains("/novels/"))
    }

    func testHostBundleRegistersEPUBAndPDFDocumentTypes() {
        let docTypes = Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? []
        let contentTypes = docTypes.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        XCTAssertTrue(contentTypes.contains("org.idpf.epub-container"))
        XCTAssertTrue(contentTypes.contains("com.adobe.pdf"))
    }

    func testHostBundleDisplayNameIsSach() {
        let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        XCTAssertEqual(displayName, "Sách")
    }
}
