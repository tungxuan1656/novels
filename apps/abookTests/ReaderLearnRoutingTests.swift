@testable import abook
import Foundation
import XCTest

@MainActor
final class ReaderLearnRoutingTests: XCTestCase {
    func testResumeMatchesAnyExactAttachmentAndPrefersSingleBookThenActivityAndID() async throws {
        let fixture = try Fixture()
        let exact = fixture.attachment()
        let otherBook = fixture.attachment(alias: "b1", bookKey: "epub:other")
        let wrongFormat = fixture.attachment(bookKey: "epub:\(fixture.book.id)")
        let stale = fixture.attachment(importId: UUID())
        let multiBook = session(8, [otherBook, exact], active: 900)
        fixture.coordinator.sessions = [
            session(90, [exact], active: 900, kind: .chat),
            session(91, [wrongFormat, stale], active: 900),
            multiBook,
            session(4, [exact], created: 20),
            session(12, [exact], created: 40, active: 45),
            session(13, [exact], created: 45),
            session(11, [exact], created: 42), // swiftlint:disable:this trailing_comma
        ]

        let result = await fixture.model().openReaderLearn(attachedTo: fixture.item).value
        XCTAssertEqual(result, .opened(13))
        XCTAssertEqual(fixture.coordinator.sessions.count, 7)
        XCTAssertNil(fixture.settings.aiActiveModel)
        XCTAssertEqual(fixture.coordinator.sendTurnCalls, 0)

        fixture.coordinator.sessions.removeAll { [4, 11, 12, 13].contains($0.id) }
        let multiBookResult = await fixture.model().openReaderLearn(attachedTo: fixture.item).value
        XCTAssertEqual(multiBookResult, .opened(multiBook.id))
        XCTAssertEqual(fixture.coordinator.sessions.count, 3)
    }

    func testSuccessfulMissNeedsModelButFailedLookupNeverCreates() async throws {
        let fixture = try Fixture()
        let model = fixture.model()
        let result = await model.openReaderLearn(attachedTo: fixture.item).value
        XCTAssertEqual(result, .needsSettings)
        XCTAssertEqual(fixture.coordinator.listCalls, 1)
        XCTAssertTrue(fixture.coordinator.sessions.isEmpty)

        fixture.configureModel()
        let error = URLError(.cannotDecodeContentData)
        fixture.coordinator.listError = error
        let failed = await fixture.model().openReaderLearn(attachedTo: fixture.item).value
        XCTAssertEqual(failed, .failed(error.localizedDescription))
        XCTAssertTrue(fixture.coordinator.sessions.isEmpty)

        fixture.coordinator.listError = nil
        let retried = await fixture.model().openReaderLearn(attachedTo: fixture.item).value
        XCTAssertEqual(retried, .opened(1))
    }

    func testReaderWindowsShareOneGuardedCreationButExplicitLearningCanCreateSeparately() async throws {
        let fixture = try Fixture()
        fixture.configureModel()
        fixture.coordinator.gateList = true
        let firstWindow = fixture.model()
        let secondWindow = fixture.model()
        var firstWindowEpoch = UUID()
        let openingEpoch = firstWindowEpoch
        let first = firstWindow.openReaderLearn(attachedTo: fixture.item, while: { firstWindowEpoch == openingEpoch })
        await fixture.coordinator.waitForListStart()
        let second = secondWindow.openReaderLearn(attachedTo: fixture.item)
        firstWindowEpoch = UUID()
        fixture.coordinator.gateList = false
        fixture.coordinator.releaseList()

        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertEqual(firstResult, .opened(1))
        XCTAssertEqual(secondResult, firstResult)
        XCTAssertEqual(fixture.coordinator.listCalls, 2) // Lookup and the existing post-create refresh.
        XCTAssertEqual(fixture.coordinator.sessions.count, 1)
        let created = try XCTUnwrap(fixture.coordinator.sessions.first)
        XCTAssertEqual(created.kind, .learn)
        XCTAssertEqual(created.attachments, [fixture.attachment(alias: "b1")])
        XCTAssertEqual(fixture.coordinator.sendTurnCalls, 0)

        let explicit = await secondWindow.createReaderLearn(attachedTo: fixture.item)
        XCTAssertEqual(explicit, .opened(2))
        XCTAssertEqual(fixture.coordinator.sessions.count, 2)
    }

    func testLeavingAndReopeningSameBookDoesNotCreateForStaleReader() async throws {
        let fixture = try Fixture()
        fixture.configureModel()
        let origin = Router.Route.pdfReading(bookId: fixture.book.id)
        var activeRoute = origin
        fixture.coordinator.gateList = true
        let request = fixture.model().openReaderLearn(attachedTo: fixture.item, while: { activeRoute == origin })
        await fixture.coordinator.waitForListStart()
        activeRoute = .pdfReading(bookId: fixture.book.id)
        XCTAssertNotEqual(activeRoute, origin)
        fixture.coordinator.gateList = false
        fixture.coordinator.releaseList()

        let result = await request.value
        XCTAssertEqual(result, .cancelled)
        XCTAssertTrue(fixture.coordinator.sessions.isEmpty)
    }

    func testLeavingDuringCreateDiscardsTheUnclaimedSession() async throws {
        let fixture = try Fixture()
        fixture.configureModel()
        var isCurrent = true
        fixture.coordinator.gateCreate = true
        let request = fixture.model().openReaderLearn(attachedTo: fixture.item, while: { isCurrent })
        await fixture.coordinator.waitForCreateStart()
        isCurrent = false
        fixture.coordinator.releaseCreate()

        let result = await request.value
        XCTAssertEqual(result, .cancelled)
        XCTAssertTrue(fixture.coordinator.sessions.isEmpty)
    }

    func testPinnedRevisionOverwrittenDuringLookupDoesNotResumeOrCreate() async throws {
        let fixture = try Fixture()
        fixture.configureModel()
        fixture.coordinator.sessions = [session(9, [fixture.attachment()])]
        fixture.coordinator.gateList = true
        let request = fixture.model().openReaderLearn(attachedTo: fixture.item)
        await fixture.coordinator.waitForListStart()
        do {
            let overwritten = PDFBook(
                id: fixture.book.id, importId: UUID(), title: fixture.book.title, author: nil,
                pageCount: 1, coverFileName: nil, outline: [], importedAt: Date()
            )
            try fixture.writeMetadata(for: overwritten)
        } catch {
            fixture.coordinator.releaseList()
            throw error
        }
        fixture.coordinator.releaseList()

        let result = await request.value
        XCTAssertEqual(result, .failed(BookToolError.revisionMismatch.localizedDescription))
        XCTAssertEqual(fixture.coordinator.sessions.map(\.id), [9])
    }

    private func session(
        _ id: Int, _ attachments: [BookAttachment], created: Double = 1,
        active: Double? = nil, kind: StudySessionKind = .learn
    ) -> StudySessionSummary {
        StudySessionSummary(
            id: id, bookKey: attachments[0].bookKey, importId: attachments[0].importId,
            attachments: attachments, nextAttachmentAliasIndex: 3, title: "Study", createdAt: created,
            lastActiveAt: active, spoilerGuardEnabled: true, presetId: StudyPromptPresetID.qaTutor.rawValue,
            modelProvider: "openai", modelId: "gpt-test", interruptedTurn: nil, kind: kind
        )
    }

    @MainActor
    private final class Fixture {
        let coordinator = GatedStudyCoordinator()
        let center = NotificationCenter()
        let settings: SettingsStore
        let repository: FilePDFRepository
        let book = PDFBook(
            id: "reader-learn", importId: UUID(), title: "Reader Learn", author: nil,
            pageCount: 1, coverFileName: nil, outline: [], importedAt: Date()
        )
        let suite: String
        let root: URL

        var item: abook.LibraryItem {
            .pdf(book)
        }

        init() throws {
            suite = "reader-learn-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            settings = SettingsStore(userDefaults: defaults, notificationCenter: center)
            root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
            repository = FilePDFRepository(root: root)
            let folder = root.appendingPathComponent(book.id, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent("book.pdf"))
            try writeMetadata(for: book)
        }

        deinit {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        func writeMetadata(for book: PDFBook) throws {
            let metadata = root.appendingPathComponent(book.id).appendingPathComponent("metadata.json")
            try repository.makeEncoder().encode(book).write(to: metadata)
        }

        func model() -> ConversationsListViewModel {
            ConversationsListViewModel(
                sessionKind: .learn, coordinator: coordinator, settingsStore: settings,
                epubRepository: FileEPUBRepository(root: root.appendingPathComponent("epubs")),
                pdfRepository: repository, progressStore: EPUBProgressStore(defaults: settings.userDefaults),
                notificationCenter: center
            )
        }

        func configureModel() {
            _ = settings.addManualModel("gpt-test", toProviderId: "openai")
        }

        func attachment(alias: String = "b2", bookKey: String? = nil, importId: UUID? = nil) -> BookAttachment {
            BookAttachment(
                alias: alias, bookKey: bookKey ?? item.id, importId: (importId ?? book.importId).uuidString,
                title: book.title, spoilerGuardEnabled: true
            )
        }
    }
}
