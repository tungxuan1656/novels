// swiftlint:disable trailing_comma
@testable import abook
import Foundation
import XCTest

@MainActor
final class AIStudyAndSettingsTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var center: NotificationCenter!
    private var settingsStore: SettingsStore!
    private var keyStore: InMemoryAPIKeyStore!

    override func setUpWithError() throws {
        suiteName = "phase4a-core-fixes-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        center = NotificationCenter()
        settingsStore = SettingsStore(userDefaults: defaults, notificationCenter: center)
        keyStore = InMemoryAPIKeyStore()
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: suiteName)
    }

    func testInlineQuizPlacementDeduplicatesAndDefersFallbackUntilOlderPagesLoaded() {
        let quiz1 = StudyQuizPresentation(sessionId: 7, quizId: "q-1", questions: [])
        let quizOld = StudyQuizPresentation(sessionId: 7, quizId: "q-older", questions: [])
        let quizLive = StudyQuizPresentation(sessionId: 7, quizId: "q-live", questions: [])
        func quizItem(_ id: Int, err: Bool, presented: Bool, dup: Bool) -> StudyTranscriptItem {
            StudyTranscriptItem(
                id: id, kind: .tool, text: "{}", thinking: "", toolName: "study_present_quiz",
                isError: err, errorMessage: err ? "err" : nil,
                quizId: "q-1", quizPresented: presented, quizDuplicate: dup
            )
        }
        let items = [
            quizItem(10, err: true, presented: false, dup: false),
            quizItem(11, err: false, presented: true, dup: false),
            quizItem(12, err: false, presented: true, dup: true),
        ]

        // While older pages remain unloaded, q-older must NOT render as a bottom fallback
        let paginated = StudyTranscriptQuizPlacement.build(
            items: items,
            durableQuizzes: [quiz1, quizOld],
            liveQuizzes: [quiz1, quizLive],
            hasMoreOlderTranscript: true
        )
        XCTAssertEqual(paginated.anchoredByItemId.keys.sorted(), [11])
        XCTAssertEqual(paginated.anchoredByItemId[11]?.quizId, "q-1")
        XCTAssertTrue(paginated.fallbackQuizzes.isEmpty)
        XCTAssertEqual(paginated.liveQuizzes.map(\.quizId), ["q-live"])

        // Once all older pages are loaded, truly unmatched legacy quizzes render as fallbacks
        let exhausted = StudyTranscriptQuizPlacement.build(
            items: items,
            durableQuizzes: [quiz1, quizOld],
            liveQuizzes: [],
            hasMoreOlderTranscript: false
        )
        XCTAssertEqual(exhausted.anchoredByItemId[11]?.quizId, "q-1")
        XCTAssertEqual(exhausted.fallbackQuizzes.map(\.quizId), ["q-older"])
    }

    func testSettledMarkdownBlockParserHandlesHeadingsListsFencesAndQuotes() {
        let source = """
        # Chương 1
        Đoạn mở đầu có **chữ đậm**.
        Dòng thứ hai cùng đoạn.

        ## Ý chính
        - Điểm một
        * Điểm hai

        1. Bước đầu
        2) Bước sau

        > Trích dẫn quan trọng
        > Dòng trích dẫn tiếp

        ```swift
        let x = 1
        ```
        """

        let blocks = StudyMarkdownParser.parse(source)
        XCTAssertEqual(blocks, [
            .heading(level: 1, text: "Chương 1"),
            .paragraph("Đoạn mở đầu có **chữ đậm**.\nDòng thứ hai cùng đoạn."),
            .heading(level: 2, text: "Ý chính"),
            .bulletList(["Điểm một", "Điểm hai"]),
            .numberedList([
                StudyMarkdownNumberedItem(number: "1", text: "Bước đầu"),
                StudyMarkdownNumberedItem(number: "2", text: "Bước sau"),
            ]),
            .blockquote(["Trích dẫn quan trọng", "Dòng trích dẫn tiếp"]),
            .codeBlock(language: "swift", code: "let x = 1"),
        ])

        // Unclosed code fence still parses safely without dropping content
        let unclosed = StudyMarkdownParser.parse("```\nline1\nline2")
        XCTAssertEqual(unclosed, [.codeBlock(language: nil, code: "line1\nline2")])
    }

    func testMultiWindowSettingsDirtyPatchPreservesSiblingEditsAndPreventsRevival() {
        let winA = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore)
        let winB = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore)

        winA.selectProvider(id: "openai")
        winB.selectProvider(id: "openai")

        // Window A only edits provider name; Window B changes URL, adds a model, and adds a second provider
        winA.draftName = "OpenAI Work"
        winB.draftBaseURL = "https://proxy.example.com"
        XCTAssertTrue(winB.commitSelectedProviderEdits())
        winB.draftManualModelId = "gpt-4.1"
        XCTAssertTrue(winB.addManualModelToSelectedProvider())
        let addedByB = winB.addProvider(from: .custom)

        // Window A commits its name edit: must preserve Window B's URL, model, and newly added provider
        winA.flushCurrentDrafts()
        let openAI = settingsStore.provider(withId: "openai")
        XCTAssertEqual(openAI?.name, "OpenAI Work")
        XCTAssertEqual(openAI?.baseUrl, "https://proxy.example.com")
        XCTAssertEqual(openAI?.models.map(\.id), ["gpt-4.1"])
        XCTAssertNotNil(settingsStore.provider(withId: addedByB.id))

        // Toggling requiresAPIKey = false patches authHeaderStyle to AIAuthHeaderStyle.none
        winA.draftRequiresAPIKey = false
        XCTAssertTrue(winA.commitSelectedProviderEdits())
        XCTAssertEqual(settingsStore.provider(withId: "openai")?.authHeaderStyle, AIAuthHeaderStyle.none)

        // Window B deletes openai; Window A flushing must NOT revive it
        winA.draftName = "Should Not Revive"
        winB.deleteProvider(id: "openai")
        winA.flushCurrentDrafts()
        XCTAssertNil(settingsStore.provider(withId: "openai"))
    }

    func testMultiWindowSettingsBlocksStaleKeyBindingAndClearsKeyOnOriginChange() {
        let winA = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore)
        let winB = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore)

        winA.selectProvider(id: "openai")
        winB.selectProvider(id: "openai")

        // Saved key on origin A is cleared when Window B repoints to origin B
        winA.saveAPIKey("sk-origin-A", forProviderId: "openai")
        XCTAssertEqual(try? keyStore.readKey(forProvider: "openai"), "sk-origin-A")
        winB.draftBaseURL = "https://other.example.com"
        XCTAssertTrue(winB.commitSelectedProviderEdits())
        XCTAssertNil(try? keyStore.readKey(forProvider: "openai"))
        XCTAssertEqual(winA.draftAPIKey, "")

        // User in Window A types a key for other.example.com; Window B repoints to third.example.com
        winA.draftAPIKey = "sk-other-only"
        winB.draftBaseURL = "https://third.example.com"
        XCTAssertTrue(winB.commitSelectedProviderEdits())

        // Window A attempts to commit its pending key: refused so key never binds to third.example.com
        XCTAssertFalse(winA.commitDraftAPIKey(forProviderId: "openai"))
        XCTAssertNil(try? keyStore.readKey(forProvider: "openai"))
        XCTAssertNotNil(winA.errorMessage)
    }

    func testMultiWindowStaleFetchModelsDoesNotMergeAfterEndpointOrKeyChange() async {
        let probe = GatedProbeService()
        await probe.configure(models: ["stale-openai-model"])
        let winA = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore, probeService: probe)
        let winB = AISettingsViewModel(settingsStore: settingsStore, keyStore: keyStore, probeService: probe)

        winA.selectProvider(id: "openai")
        winB.selectProvider(id: "openai")
        winA.saveAPIKey("sk-key-A", forProviderId: "openai")

        // While Window A's fetch is in flight, Window B replaces the API key (same URL)
        let fetchTask = Task {
            await winA.fetchModelsForSelectedProvider()
        }
        await probe.waitUntilStarted()
        winB.saveAPIKey("sk-key-B", forProviderId: "openai")

        await probe.releaseFetch()
        await fetchTask.value

        XCTAssertEqual(settingsStore.provider(withId: "openai")?.models, [])
        XCTAssertNil(winA.fetchFeedback)

        // While Window A's fetch is in flight, Window B removes a model: stale fetch must NOT resurrect it
        _ = settingsStore.addManualModel("gpt-removed", toProviderId: "openai")
        settingsStore.setActiveModel(ActiveModelSelection(providerId: "openai", modelId: "gpt-removed"))
        await probe.configure(models: ["gpt-removed", "gpt-fresh"], resetGate: true)
        let fetchTask2 = Task { await winA.fetchModelsForSelectedProvider() }
        await probe.waitUntilStarted()
        winB.removeModel(modelId: "gpt-removed", fromProviderId: "openai")
        await probe.releaseFetch()
        await fetchTask2.value
        XCTAssertEqual(settingsStore.provider(withId: "openai")?.models, [])
        XCTAssertNil(settingsStore.aiActiveModel)
    }

    func testLibrarySearchMatcherHandlesVietnameseDiacriticsAndDStroke() {
        let book = LibraryItem.pdf(PDFBook(
            id: "dac-nhan-tam",
            importId: UUID(),
            title: "Đắc Nhân Tâm",
            author: "Nguyễn Văn An",
            pageCount: 10,
            coverFileName: nil,
            outline: [],
            importedAt: Date()
        ))
        XCTAssertTrue(LibrarySearchMatcher.matches(
            item: book,
            normalizedQuery: LibrarySearchMatcher.normalize("dac nhan")
        ))
        XCTAssertTrue(LibrarySearchMatcher.matches(
            item: book,
            normalizedQuery: LibrarySearchMatcher.normalize("NGUYEN VAN AN")
        ))
        XCTAssertFalse(LibrarySearchMatcher.matches(
            item: book,
            normalizedQuery: LibrarySearchMatcher.normalize("khong co")
        ))
    }
}

extension AIStudyAndSettingsTests {
    func testSettingsOriginBindingFailsClosedOnKeyFaultsRejectedURLAndKeylessProbe() async {
        let faultStore = FaultingAPIKeyStore()
        faultStore.seed("sk-origin-A", forProvider: "openai")
        let probe = GatedProbeService()
        await probe.configure(models: ["m1"])
        let vm = AISettingsViewModel(settingsStore: settingsStore, keyStore: faultStore, probeService: probe)
        vm.selectProvider(id: "openai")

        // 1) Even when readKey fails, origin change must still attempt deleteKey and abort if deleteKey fails
        faultStore.failRead = true
        faultStore.failDelete = true
        vm.draftBaseURL = "https://other.example.com"
        XCTAssertFalse(vm.commitSelectedProviderEdits())
        XCTAssertEqual(settingsStore.provider(withId: "openai")?.baseUrl, "https://api.openai.com")
        XCTAssertEqual(faultStore.rawValue(forProvider: "openai"), "sk-origin-A")
        // Same via applyPreset
        vm.applyPreset(.custom)
        XCTAssertEqual(settingsStore.provider(withId: "openai")?.baseUrl, "https://api.openai.com")
        XCTAssertEqual(faultStore.rawValue(forProvider: "openai"), "sk-origin-A")

        // When deleteKey succeeds (while readKey still fails), A's key is deleted before B commits
        faultStore.failDelete = false
        XCTAssertTrue(vm.commitSelectedProviderEdits())
        XCTAssertEqual(settingsStore.provider(withId: "openai")?.baseUrl, "https://other.example.com")
        XCTAssertNil(faultStore.rawValue(forProvider: "openai"))

        // 2) Dirty invalid URL + key intended for B must NOT save against still-live other.example.com
        faultStore.failRead = false
        vm.draftBaseURL = "not-a-valid-url"
        vm.draftAPIKey = "sk-intended-for-B"
        XCTAssertFalse(vm.commitDraftAPIKey(forProviderId: "openai"))
        vm.flushCurrentDrafts()
        XCTAssertNil(faultStore.rawValue(forProvider: "openai"))

        // 3) Key-write failure propagates to probe caller (zero probe calls)
        vm.draftBaseURL = "https://other.example.com"
        faultStore.failSave = true
        await vm.fetchModelsForSelectedProvider()
        let callsAfterSaveFault = await probe.fetchCalls
        XCTAssertEqual(callsAfterSaveFault, 0)
    }

    func testUnconfiguredCustomRejectsEarlyKeyAndValidKeylessProbesSucceedWithoutKeychain() async {
        let faultStore = FaultingAPIKeyStore()
        let probe = GatedProbeService()
        await probe.configure(models: ["llama3"])
        let vm = AISettingsViewModel(settingsStore: settingsStore, keyStore: faultStore, probeService: probe)

        // 1) Unconfigured Custom (https://) rejects saving an API key before a valid URL is configured
        let custom = vm.addProvider(from: .custom)
        vm.draftAPIKey = "sk-early-custom"
        XCTAssertFalse(vm.commitDraftAPIKey(forProviderId: custom.id))
        XCTAssertFalse(vm.saveAPIKey("sk-early-custom", forProviderId: custom.id))
        XCTAssertNil(faultStore.rawValue(forProvider: custom.id))

        // 2) Legacy stored key on nil origin is cleared on nil -> valid origin (both edit & applyPreset)
        vm.draftAPIKey = ""
        faultStore.seed("sk-legacy-nil", forProvider: custom.id)
        faultStore.failRead = true
        faultStore.failDelete = true
        vm.applyPreset(.openAI)
        XCTAssertEqual(settingsStore.provider(withId: custom.id)?.baseUrl, "https://")
        XCTAssertEqual(faultStore.rawValue(forProvider: custom.id), "sk-legacy-nil")
        faultStore.failDelete = false
        vm.draftBaseURL = "http://127.0.0.1:11434"
        XCTAssertTrue(vm.commitSelectedProviderEdits())
        XCTAssertNil(faultStore.rawValue(forProvider: custom.id))

        // 3) Valid keyless endpoint runs both probes with nil key, accepts results, and makes 0 Keychain reads
        let readsBefore = faultStore.readCallsByProvider[custom.id, default: 0]
        await probe.releaseFetch()
        await vm.fetchModelsForSelectedProvider()
        await vm.testConnectionForSelectedProvider()
        let fetchCount = await probe.fetchCalls
        let testCount = await probe.testCalls
        let fetchKey = await probe.lastFetchAPIKey
        let testKey = await probe.lastTestAPIKey
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(testCount, 1)
        XCTAssertNil(fetchKey)
        XCTAssertNil(testKey)
        XCTAssertEqual(settingsStore.provider(withId: custom.id)?.models.map(\.id), ["llama3"])
        XCTAssertNotNil(vm.fetchFeedback)
        XCTAssertNotNil(vm.testFeedback)
        XCTAssertEqual(faultStore.readCallsByProvider[custom.id, default: 0], readsBefore)

        // 4) Authenticated provider with Keychain read error invokes neither probe
        vm.selectProvider(id: "openai")
        await probe.configure(models: ["m"], resetGate: true)
        await probe.releaseFetch()
        await vm.fetchModelsForSelectedProvider()
        await vm.testConnectionForSelectedProvider()
        let authFetchCount = await probe.fetchCalls
        let authTestCount = await probe.testCalls
        XCTAssertEqual(authFetchCount, 1)
        XCTAssertEqual(authTestCount, 1)
        XCTAssertNotNil(vm.fetchFeedback)
    }

    func testViewModelAdmissionRejectsLoweredSpoilerCeilingAndChangedDestination() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("vm-admit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let pdfURL = tempDir.appendingPathComponent("guide.pdf")
        try PDFTestBuilder.writePDF(
            to: pdfURL, title: "Guide", pages: ["Trang 1 mở đầu.", "Trang 2 bí mật Spoiler."], outlineTitles: []
        )
        let pdfRepo = FilePDFRepository(root: tempDir.appendingPathComponent("pdfs", isDirectory: true))
        let staged = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(staged)

        _ = settingsStore.addManualModel("gpt-test", toProviderId: "openai")
        settingsStore.setActiveModel(ActiveModelSelection(providerId: "openai", modelId: "gpt-test"))
        try keyStore.saveKey("sk-test", forProvider: "openai")
        if let provider = settingsStore.provider(withId: "openai") {
            settingsStore.recordConsent(forProvider: provider)
        }

        let coordinator = GatedStudyCoordinator()
        var committedUnit = 1
        let vm = AIStudyViewModel(
            format: .pdf, slug: staged.book.id, importId: staged.book.importId.uuidString, bookTitle: "Guide",
            committedSpoilerUnitProvider: { committedUnit },
            coordinator: coordinator, settingsStore: settingsStore, keyStore: keyStore,
            pdfRepository: pdfRepo, notificationCenter: center
        )
        let passage = PassageSelection(
            bookKey: staged.book.bookKey, importId: staged.book.importId.uuidString,
            unitIndex: 1, text: "Trang 2 bí mật Spoiler."
        )
        vm.attachedPassage = passage
        vm.draftText = "Giải thích trang 2"
        coordinator.gateCreate = true
        let send1 = Task { await vm.sendDraft() }
        await coordinator.waitForCreateStart()
        committedUnit = 0
        coordinator.releaseCreate()
        await send1.value
        XCTAssertEqual(coordinator.sendTurnCalls, 0)
        XCTAssertEqual(vm.pendingSpoilerPassage, passage)
        XCTAssertEqual(vm.draftText, "Giải thích trang 2")

        // Second case: changing provider destination while suspended blocks send and requests consent
        vm.pendingSpoilerPassage = nil
        vm.attachedPassage = nil
        vm.selectedSessionId = nil
        committedUnit = 1
        let send2 = Task { await vm.sendDraft() }
        await coordinator.waitForCreateStart()
        _ = settingsStore.patchProvider(id: "openai", patch: AIProviderFieldPatch(baseUrl: "https://new.example.com"))
        coordinator.releaseCreate()
        await send2.value
        XCTAssertEqual(coordinator.sendTurnCalls, 0)
        XCTAssertTrue(vm.showOutboundConsentAlert)
    }

    func testIdleRefreshDrainDoesNotUnlockConcurrentSecondCreate() async {
        _ = settingsStore.addManualModel("gpt-test", toProviderId: "openai")
        settingsStore.setActiveModel(ActiveModelSelection(providerId: "openai", modelId: "gpt-test"))
        let coordinator = GatedStudyCoordinator()
        let vm = AIStudyViewModel(
            format: .pdf, slug: "book-1", importId: UUID().uuidString, bookTitle: "Book 1",
            committedSpoilerUnitProvider: { 0 },
            coordinator: coordinator, settingsStore: settingsStore, keyStore: keyStore,
            notificationCenter: center
        )
        vm.hasOpenedPanel = true

        coordinator.gateCreate = true
        coordinator.gateList = true
        let create1 = Task { await vm.createNewSession() }
        await coordinator.waitForCreateStart()
        // Post notification while create1 is busy -> marks pendingSessionRefresh
        center.post(name: .abookStudySessionsDidChange, object: nil, userInfo: ["sessionId": 99])
        coordinator.releaseCreate()
        // Wait for create1's idle drain to suspend in listSessions
        await coordinator.waitForListStart()

        // Start create2 while drain1 is suspended; post a second notification while create2 is busy
        let create2 = Task { await vm.createNewSession() }
        await coordinator.waitForCreateStart()
        center.post(name: .abookStudySessionsDidChange, object: nil, userInfo: ["sessionId": 100])

        coordinator.gateList = false
        coordinator.releaseList()
        await create1.value
        XCTAssertTrue(vm.isCreatingSession)

        coordinator.releaseCreate()
        await create2.value
        XCTAssertFalse(vm.isCreatingSession)
        XCTAssertEqual(coordinator.listCalls, 2)
    }

    func testChatDoesNotSelectLearnSessionDuringQueuedRefresh() async {
        let importId = UUID().uuidString
        let coordinator = GatedStudyCoordinator()
        coordinator.sessions = [
            StudySessionSummary(
                id: 2, bookKey: "pdf:book-1", importId: importId, title: "Learn",
                createdAt: 2, lastActiveAt: 2, spoilerGuardEnabled: true, presetId: "qa_tutor",
                modelProvider: "openai", modelId: "gpt-test", interruptedTurn: nil, kind: .learn
            ),
            StudySessionSummary(
                id: 1, bookKey: "pdf:book-1", importId: importId, title: "Q&A",
                createdAt: 1, lastActiveAt: 1, spoilerGuardEnabled: true,
                presetId: StudyPromptPresetID.qaTutor.rawValue,
                modelProvider: "openai", modelId: "gpt-test", interruptedTurn: nil
            ),
        ]
        let vm = AIStudyViewModel(
            format: .pdf, slug: "book-1", importId: importId, bookTitle: "Book 1",
            committedSpoilerUnitProvider: { 0 },
            coordinator: coordinator, settingsStore: settingsStore, keyStore: keyStore,
            notificationCenter: center
        )
        coordinator.gateList = true
        let boot = Task { await vm.onPanelOpened() }
        await coordinator.waitForListStart()
        center.post(name: .abookStudySessionsDidChange, object: nil, userInfo: ["sessionId": 99])
        coordinator.gateList = false
        coordinator.releaseList()
        await boot.value
        XCTAssertEqual(coordinator.listCalls, 2)
        XCTAssertEqual(vm.sessions.map(\.id), [1])
        XCTAssertEqual(vm.selectedSessionId, 1)
    }

    func testSourceJumpResolverRequiresExactLiveRevisionAndAllowsDetachedLiveBook() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("src-jump-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let pdfURL = tempDir.appendingPathComponent("notes.pdf")
        try PDFTestBuilder.writePDF(to: pdfURL, title: "Notes", pages: ["P1", "P2"], outlineTitles: [])
        let pdfRepo = FilePDFRepository(root: tempDir.appendingPathComponent("pdfs", isDirectory: true))
        let epubRepo = FileEPUBRepository(root: tempDir.appendingPathComponent("epubs", isDirectory: true))
        let stagedV1 = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(stagedV1)

        let liveRef = StudySourceReference(
            bookKey: stagedV1.book.bookKey,
            importId: stagedV1.book.importId.uuidString,
            unitIndex: 1,
            title: "Trang 2",
            bookTitle: "Notes",
            format: .pdf
        )
        let validJump = StudyAttachmentResolver.resolveSourceJump(
            for: liveRef, epubRepository: epubRepo, pdfRepository: pdfRepo
        )
        XCTAssertEqual(validJump?.unitIndex, 1)
        XCTAssertEqual(validJump?.importId, stagedV1.book.importId)

        let oobRef = StudySourceReference(
            bookKey: stagedV1.book.bookKey, importId: stagedV1.book.importId.uuidString,
            unitIndex: 5, title: nil, bookTitle: "Notes", format: .pdf
        )
        XCTAssertNil(StudyAttachmentResolver.resolveSourceJump(
            for: oobRef, epubRepository: epubRepo, pdfRepository: pdfRepo
        ))

        // Overwrite with v2 -> v1 source MUST return nil (never substitute newer revision)
        let stagedV2 = try pdfRepo.stageImport(from: pdfURL)
        try pdfRepo.commitImport(stagedV2)
        XCTAssertNil(StudyAttachmentResolver.resolveSourceJump(
            for: liveRef, epubRepository: epubRepo, pdfRepository: pdfRepo
        ))
    }
}

// swiftlint:enable trailing_comma
