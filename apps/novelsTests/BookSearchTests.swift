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
            "<h1>Khởi đầu kiếm đạo</h1><p>Đoạn mở đầu.</p><p>Hắn rút thanh <b> kiếm</b> ra.</p>",
            "<h1>Chương hai</h1><p>Một thanh kiếm khác xuất hiện.</p><p>Kiếm khí ngập trời.</p>",
        ])
        let book = try XCTUnwrap(try repo.book(slug: "kiem-dao"))

        let phrase = await collectEvents(BookSearchService.search(
            source: .zip(book: book, repository: repo), query: "thanh kiếm", ignoreDiacritics: false
        ))
        XCTAssertEqual(phrase.matches.map(\.target), [
            .zip(chapterNumber: 1, paragraphIndex: 1),
            .zip(chapterNumber: 2, paragraphIndex: 0),
        ])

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

    func testZIPSearchValidatesBookOnceInsteadOfPerChapter() async throws {
        let chapterCount = 25
        let chapters = (1 ... chapterCount).map { "<h1>Chương \($0)</h1><p>Nội dung chương \($0).</p>" }
        let baseRepo = try makeTestZIPRepository(chapters: chapters)
        let book = try XCTUnwrap(try baseRepo.book(slug: "kiem-dao"))
        let countingFM = CountingFileManager()
        let countingRepo = FileBookRepository(root: baseRepo.root, fileManager: countingFM)

        let result = await collectEvents(BookSearchService.search(
            source: .zip(book: book, repository: countingRepo), query: "không-có-từ-này", ignoreDiacritics: false
        ))
        XCTAssertTrue(result.matches.isEmpty)
        // One upfront validation (~chapterCount + 2) plus one existence check per chapter (~chapterCount);
        // an O(N^2) per-chapter revalidation would exceed chapterCount * chapterCount (625).
        XCTAssertLessThan(countingFM.fileExistsCount, chapterCount * 4)
    }

    func testZIPStayAtTitleOnlyMatchUpdatesReadingProgressForReopen() async throws {
        let repo = try makeTestZIPRepository(chapters: [
            "<h1>Chương 1</h1><p>Đoạn đang đọc ban đầu.</p>",
            "<h1>Hồi kết đặc biệt</h1>",
        ])
        let settings = SettingsStore(userDefaults: defaults)
        settings.session = ReadingSession(bookId: "kiem-dao", onScreen: true, offset: 0, chapterNumber: 1)
        settings.save()

        let progressStore = ReadingProgressStore(defaults: defaults, cloud: nil, chapterCount: { _ in 2 })
        progressStore.save(bookId: "kiem-dao", chapter: 1, anchor: nil)

        let vm = try ReaderViewModel(
            bookId: "kiem-dao", repository: repo, settingsStore: settings,
            cache: SQLiteProcessedChapterCache.inMemory(), prefetchManager: PrefetchManager()
        )
        await vm.load(source: .chapterChange)

        let origin = ZIPSearchOrigin(chapterNumber: 1, offset: 0, aiMode: .none)
        await vm.jumpToSearchResult(chapterNumber: 2, origin: origin)
        XCTAssertTrue(vm.chapterBody.isEmpty)
        XCTAssertNil(vm.currentReadingLayout())

        vm.confirmStayAtSearchLocation(offset: 0, visibleParagraph: nil, progressStore: progressStore)
        XCTAssertFalse(vm.isSearchPeeking)
        let reopened = await progressStore.progressOnOpen(bookId: "kiem-dao")
        XCTAssertEqual(reopened?.progress.chapter, 2)
        XCTAssertNil(reopened?.progress.anchor)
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
}

private final nonisolated class CountingFileManager: FileManager, @unchecked Sendable {
    private let lock = NSLock()
    private var _fileExistsCount = 0

    var fileExistsCount: Int {
        lock.withLock { _fileExistsCount }
    }

    override func fileExists(atPath path: String) -> Bool {
        lock.withLock { _fileExistsCount += 1 }
        return super.fileExists(atPath: path)
    }

    override func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
        lock.withLock { _fileExistsCount += 1 }
        return super.fileExists(atPath: path, isDirectory: isDirectory)
    }
}

// swiftlint:enable trailing_comma
