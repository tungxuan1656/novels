// swiftlint:disable trailing_comma
import Foundation
@testable import novels
import XCTest

@MainActor
final class BookSearchTests: XCTestCase {
    private var tempDir: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("book-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuiteName = "book-search-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: defaultsSuiteName)
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Matcher, Snippet & Session

    func testMatcherVietnameseDiacriticsDStrokeAndNFD() throws {
        let exactText = "Đôi MẮT sáng nhìn mất dấu vết mật mã trên mặt đất."
        let exact = BookSearchMatcher.matchRanges(in: exactText, query: "mắt", ignoreDiacritics: false)
        XCTAssertEqual(exact.count, 1)
        XCTAssertEqual(String(exactText[exact[0]]), "MẮT")

        let nfdWord = "Đu\u{031B}o\u{031B}\u{0300}ng"
        let text = "⚔️ Đường đi và \(nfdWord) phố đồ đạc rất đầy đủ."
        let folded = BookSearchMatcher.matchRanges(in: text, query: "duong", ignoreDiacritics: true)
        XCTAssertEqual(folded.count, 2)
        XCTAssertEqual(String(text[folded[0]]), "Đường")
        XCTAssertEqual(String(text[folded[1]]), nfdWord)

        let snippet = BookSearchMatcher.makeSnippet(in: text, matchRange: folded[0], contextRadius: 12)
        let nsRange = NSRange(location: snippet.matchUTF16Location, length: snippet.matchUTF16Length)
        XCTAssertEqual(try String(snippet.text[XCTUnwrap(Range(nsRange, in: snippet.text))]), "Đường")
    }

    func testSearchSessionSynchronouslyInvalidatesStaleRowsOnQueryChange() async throws {
        let repo = try makeTestZIPRepository(chapters: ["<h1>Ch 1</h1><p>Thanh kiếm cổ và thanh đao.</p>"])
        let book = try XCTUnwrap(try repo.book(slug: "kiem-dao"))
        let source = BookSearchSource.zip(book: book, repository: repo)

        let session = BookSearchSession()
        session.query = "kiếm"
        session.submitImmediately(source: source)
        try await waitUntil { !session.isSearching && !session.matches.isEmpty }
        XCTAssertEqual(session.matches.count, 1)

        // Changing the query clears stale rows synchronously before the debounce timer fires.
        session.query = "đao"
        session.onInputChanged(source: source)
        XCTAssertTrue(session.matches.isEmpty)
        XCTAssertEqual(session.phase, .idle)
        session.cancelActiveSearch()
    }

    // MARK: - ZIP Search & Kindle Return

    func testZIPSearchMapsTitleParagraphAndHardCap() async throws {
        let repo = try makeTestZIPRepository(chapters: [
            "<h1>Khởi đầu kiếm đạo</h1><p>Đoạn mở đầu.</p><p>Hắn rút thanh kiếm ra.</p>",
            "<h1>Chương hai</h1><p>Một thanh kiếm khác xuất hiện.</p><p>Kiếm khí ngập trời.</p>",
        ])
        let book = try XCTUnwrap(try repo.book(slug: "kiem-dao"))

        let all = await collectEvents(BookSearchService.search(
            source: .zip(book: book, repository: repo), query: "kiếm", ignoreDiacritics: false
        ))
        XCTAssertFalse(all.reachedLimit)
        XCTAssertEqual(all.matches.map(\.target), [
            .zip(chapterNumber: 1, paragraphIndex: nil),
            .zip(chapterNumber: 1, paragraphIndex: 1),
            .zip(chapterNumber: 2, paragraphIndex: 0),
            .zip(chapterNumber: 2, paragraphIndex: 1),
        ])

        let capped = await collectEvents(BookSearchService.search(
            source: .zip(book: book, repository: repo), query: "kiếm", ignoreDiacritics: false, maxResults: 2
        ))
        XCTAssertTrue(capped.reachedLimit)
        XCTAssertEqual(capped.matches.count, 2)
    }

    func testZIPReaderPeekPreservesOriginModeZeroOffsetAndSession() async throws {
        let repo = try makeTestZIPRepository(chapters: [
            "<h1>Chương 1</h1><p>Đoạn tìm thấy.</p>",
            "<h1>Chương 2</h1><p>Đang đọc ở đây.</p>",
        ])
        let settings = SettingsStore(userDefaults: defaults)
        settings.aiMode = .rewrite
        settings.session = ReadingSession(bookId: "kiem-dao", onScreen: true, offset: 0, chapterNumber: 2)
        settings.save()

        let cache = try SQLiteProcessedChapterCache.inMemory()
        try cache.upsert(ProcessedChapter(
            bookId: "kiem-dao", chapterNumber: 2, mode: .rewrite, content: "Bản dịch chương 2",
            contentHash: SHA256.hex("Bản dịch chương 2"), createdAt: Date(), updatedAt: Date()
        ))

        let vm = ReaderViewModel(
            bookId: "kiem-dao", repository: repo, settingsStore: settings,
            cache: cache, prefetchManager: PrefetchManager()
        )
        await vm.load(source: .chapterChange)

        let origin = ZIPSearchOrigin(chapterNumber: 2, offset: 0, aiMode: .rewrite)
        await vm.jumpToSearchResult(chapterNumber: 1, origin: origin)
        XCTAssertTrue(vm.isSearchPeeking)
        XCTAssertEqual(vm.chapterNumber, 1)
        XCTAssertEqual(vm.aiMode, .none)
        XCTAssertEqual(settings.aiMode, .rewrite)
        XCTAssertEqual(settings.session?.chapterNumber, 2)

        vm.saveOffset(900)
        XCTAssertEqual(settings.session?.offset, 0)

        let restored = await vm.returnToSearchOrigin()
        XCTAssertEqual(restored, origin)
        XCTAssertFalse(vm.isSearchPeeking)
        XCTAssertEqual(vm.chapterNumber, 2)
        XCTAssertEqual(vm.aiMode, .rewrite)

        await vm.jumpToSearchResult(chapterNumber: 1, origin: origin)
        vm.confirmStayAtSearchLocation(offset: 450)
        XCTAssertFalse(vm.isSearchPeeking)
        XCTAssertEqual(settings.aiMode, .none)
        XCTAssertEqual(settings.session?.chapterNumber, 1)
        XCTAssertEqual(settings.session?.offset, 450)
    }

    // MARK: - EPUB Search, Binary Filter & TOC Peek Guard

    func testEPUBSearchIncludesNonLinearHTMLAndSkipsBinarySpineEntries() async throws {
        let epubURL = tempDir.appendingPathComponent("scope.epub")
        let ch1 = "<html><body><h1>Ch 1</h1><p>Không liên quan.</p></body></html>"
        let ch2 = "<html><body><h1>Ch 2</h1><p>Cũng không.</p></body></html>"
        let notes = "<html><body><p>Ghi chú có cụm từ đặc biệt.</p></body></html>"
        try writeCustomEPUB(
            to: epubURL,
            ch1HTML: ch1,
            ch2HTML: ch2,
            nonLinearHTML: notes,
            binarySpinePayload: Data("PNG\r\nđặc biệt\r\nBINARY".utf8)
        )
        let book = try EPUBParser.parse(archive: EPUBArchive(url: epubURL), fallbackTitle: "Mẫu")

        let result = await collectEvents(BookSearchService.search(
            source: .epub(book: book, archiveURL: epubURL), query: "đặc biệt", ignoreDiacritics: false
        ))
        XCTAssertEqual(result.matches.count, 1)
        XCTAssertTrue(result.matches[0].sectionTitle.hasPrefix("【Phụ lục】"))
        if case let .epub(spineIndex, _, _, witness) = result.matches[0].target {
            XCTAssertEqual(book.spine[spineIndex].href, "OEBPS/Text/notes.xhtml")
            XCTAssertTrue(witness.hasPrefix("đặc biệt"))
        } else {
            XCTFail("Expected EPUB target")
        }
    }

    func testEPUBReaderPeekAndTOCDoNotFlushUnconfirmedPreview() async throws {
        let epubURL = tempDir.appendingPathComponent("kindle.epub")
        try writeCustomEPUB(
            to: epubURL,
            ch1HTML: "<html><body><h1>Ch 1</h1><p>Mở đầu.</p></body></html>",
            ch2HTML: "<html><body><h1>Ch 2</h1><p>Kết quả ở chương hai.</p></body></html>",
            nonLinearHTML: "<html><body><h1>Notes</h1><p>Phụ lục.</p></body></html>"
        )
        let repo = FileEPUBRepository(root: tempDir.appendingPathComponent("epubs"))
        let staged = try repo.stageImport(from: epubURL)
        try repo.commitImport(staged)
        let book = staged.book
        let progressStore = EPUBProgressStore(defaults: defaults)
        progressStore.savePosition(book: book, spineIndex: 0, scrollProgress: 0.45)

        let vm = EPUBReaderViewModel(
            bookId: book.id, repository: repo, progressStore: progressStore,
            settingsStore: SettingsStore(userDefaults: defaults)
        )
        vm.loadBookIfNeeded()
        vm.handleBridgeReady(generation: vm.loadGeneration, progress: 0.45)

        let match = BookSearchMatch(
            id: "epub-1-0", sectionTitle: "【2/2】 Chương 2", snippet: "Kết quả ở chương hai.",
            matchUTF16Location: 0, matchUTF16Length: 7,
            target: .epub(spineIndex: 1, utf16Start: 5, utf16Length: 7, witness: "Kết quả ở chương hai.")
        )

        // Same-spine TOC anchor while a search locator is still loading must supersede the locator
        // and not save the superseded ready progress before the TOC scroll settles.
        await vm.jumpToSearchMatch(match)
        XCTAssertTrue(vm.isRestoring)
        vm.navigateFromTOC(spineIndex: 1, fragment: "sec-2")
        XCTAssertNil(vm.pendingRestoreSearchLocator)
        XCTAssertEqual(vm.scrollToFragmentRequest?.fragment, "sec-2")
        vm.handleBridgeReady(generation: vm.loadGeneration, progress: 0.77)
        let afterSupersededReady = try XCTUnwrap(progressStore.position(for: book))
        XCTAssertEqual(afterSupersededReady.spineIndex, 0)
        XCTAssertEqual(afterSupersededReady.scrollProgress, 0.45, accuracy: 0.001)

        // Cross-document TOC selection while peeking must NOT flush an unconfirmed preview.
        await vm.jumpToSearchMatch(match)
        vm.handleBridgeScroll(generation: vm.loadGeneration, progress: 0.9)
        vm.navigateFromTOC(spineIndex: 2, fragment: nil)
        XCTAssertFalse(vm.isSearchPeeking)
        XCTAssertEqual(vm.spineIndex, 2)
        let beforeTOCReady = try XCTUnwrap(progressStore.position(for: book))
        XCTAssertEqual(beforeTOCReady.spineIndex, 0)
        XCTAssertEqual(beforeTOCReady.scrollProgress, 0.45, accuracy: 0.001)

        // Once the explicit TOC chapter finishes loading, it commits normally.
        vm.handleBridgeReady(generation: vm.loadGeneration, progress: 0.0)
        let afterTOCReady = try XCTUnwrap(progressStore.position(for: book))
        XCTAssertEqual(afterTOCReady.spineIndex, 2)

        // Settled same-spine fragmentless TOC selection while peeking must land at chapter start (0.0),
        // never persisting the unconfirmed search preview offset.
        await vm.jumpToSearchMatch(match)
        vm.handleBridgeReady(generation: vm.loadGeneration, progress: 0.73)
        XCTAssertTrue(vm.isSearchPeeking)
        vm.navigateFromTOC(spineIndex: 1, fragment: nil)
        XCTAssertFalse(vm.isSearchPeeking)
        XCTAssertEqual(vm.liveLandingRequest?.action, .progress(0))
        XCTAssertEqual(vm.latestScrollProgress, 0, accuracy: 0.001)
        let afterSameSpineTOC = try XCTUnwrap(progressStore.position(for: book))
        XCTAssertEqual(afterSameSpineTOC.spineIndex, 1)
        XCTAssertEqual(afterSameSpineTOC.scrollProgress, 0, accuracy: 0.001)
    }
}

private struct SearchCollectionResult {
    let matches: [BookSearchMatch]
    let scanned: Int
    let total: Int
    let reachedLimit: Bool
}

private extension BookSearchTests {
    func waitUntil(timeoutNanoseconds: UInt64 = 2_000_000_000, condition: () -> Bool) async throws {
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
        while !condition() {
            if DispatchTime.now().uptimeNanoseconds > deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func collectEvents(_ stream: AsyncStream<BookSearchEvent>) async -> SearchCollectionResult {
        var matches: [BookSearchMatch] = []
        var scanned = 0
        var total = 0
        var reachedLimit = false
        for await event in stream {
            // swiftlint:disable switch_case_alignment
            switch event {
                case let .batch(scannedCount, totalCount, batch):
                    scanned = scannedCount
                    total = totalCount
                    matches.append(contentsOf: batch)
                case let .completed(scannedCount, totalCount, limit):
                    scanned = scannedCount
                    total = totalCount
                    reachedLimit = limit
            }
            // swiftlint:enable switch_case_alignment
        }
        return SearchCollectionResult(matches: matches, scanned: scanned, total: total, reachedLimit: reachedLimit)
    }

    func makeTestZIPRepository(chapters: [String]) throws -> FileBookRepository {
        let booksRoot = tempDir.appendingPathComponent("books", isDirectory: true)
        let bookDir = booksRoot.appendingPathComponent("kiem-dao", isDirectory: true)
        let chaptersDir = bookDir.appendingPathComponent("chapters", isDirectory: true)
        try FileManager.default.createDirectory(at: chaptersDir, withIntermediateDirectories: true)

        let refs = chapters.indices.map { "Chương \($0 + 1)" }
        let book = Book(id: "kiem-dao", name: "Kiếm Đạo", author: nil, count: chapters.count, references: refs)
        try JSONEncoder().encode(book).write(to: bookDir.appendingPathComponent("book.json"))
        for (idx, html) in chapters.enumerated() {
            try Data(html.utf8).write(to: chaptersDir.appendingPathComponent("chapter-\(idx + 1).html"))
        }
        return FileBookRepository(root: booksRoot)
    }

    func writeCustomEPUB(
        to url: URL,
        ch1HTML: String,
        ch2HTML: String,
        nonLinearHTML: String? = nil,
        binarySpinePayload: Data? = nil
    ) throws {
        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        let notesItem = nonLinearHTML != nil
            ? "<item id=\"notes\" href=\"Text/notes.xhtml\" media-type=\"application/xhtml+xml\"/>" : ""
        let notesRef = nonLinearHTML != nil ? "<itemref idref=\"notes\" linear=\"no\"/>" : ""
        let imgItem = binarySpinePayload != nil
            ? "<item id=\"img1\" href=\"Images/plate.png\" media-type=\"image/png\"/>" : ""
        let imgRef = binarySpinePayload != nil ? "<itemref idref=\"img1\" linear=\"no\"/>" : ""
        let opfXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Kiếm EPUB</dc:title></metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch2" href="Text/ch2.xhtml" media-type="application/xhtml+xml"/>
            \(notesItem)\(imgItem)
          </manifest>
          <spine><itemref idref="ch1"/><itemref idref="ch2"/>\(notesRef)\(imgRef)</spine>
        </package>
        """
        let navHTML = """
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <body><nav epub:type="toc"><ol>
          <li><a href="Text/ch1.xhtml">Chương 1</a></li><li><a href="Text/ch2.xhtml">Chương 2</a></li>
        </ol></nav></body></html>
        """
        var entries: [EPUBTestZIPBuilder.EntrySpec] = [
            .init(name: "mimetype", data: Data("application/epub+zip".utf8)),
            .init(name: "META-INF/container.xml", data: Data(containerXML.utf8)),
            .init(name: "OEBPS/content.opf", data: Data(opfXML.utf8)),
            .init(name: "OEBPS/nav.xhtml", data: Data(navHTML.utf8)),
            .init(name: "OEBPS/Text/ch1.xhtml", data: Data(ch1HTML.utf8)),
            .init(name: "OEBPS/Text/ch2.xhtml", data: Data(ch2HTML.utf8)),
        ]
        if let nonLinearHTML {
            entries.append(.init(name: "OEBPS/Text/notes.xhtml", data: Data(nonLinearHTML.utf8)))
        }
        if let binarySpinePayload {
            entries.append(.init(name: "OEBPS/Images/plate.png", data: binarySpinePayload))
        }
        try EPUBTestZIPBuilder.writeZIP(entries: entries, to: url)
    }
}

// swiftlint:enable trailing_comma
