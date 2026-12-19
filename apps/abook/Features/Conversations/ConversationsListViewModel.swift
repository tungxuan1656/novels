import Foundation
import Observation

@MainActor
@Observable
final class ConversationsListViewModel {
    struct Row: Identifiable, Equatable {
        let session: StudySessionSummary
        let attachmentStatuses: [StudyAttachmentStatus]

        var attachmentStatus: StudyAttachmentStatus {
            attachmentStatuses.first ?? .none
        }

        var id: Int {
            session.id
        }

        var sortTimestamp: Double {
            session.lastActiveAt ?? session.createdAt
        }
    }

    enum ReaderLearnResult: Equatable, Sendable {
        case cancelled
        case opened(Int)
        case needsSettings
        case failed(String?)
    }

    private nonisolated struct ReaderBookRevision: Hashable {
        let bookKey: String
        let importId: UUID
    }

    private struct ReaderLearnFlight {
        let task: Task<ReaderLearnResult, Never>
        var isCurrent: [() -> Bool]
    }

    private static var readerLearnFlights: [ReaderBookRevision: ReaderLearnFlight] = [:]

    var rows: [Row] = []
    var isLoading = false
    var isCreating = false
    var errorMessage: String?
    var pendingDeleteSession: StudySessionSummary?
    var showAttachPickerForNewChat = false
    var showSettingsSheet = false

    private let sessionKind: StudySessionKind
    private let coordinator: any StudyEngineControlling
    private let settingsStore: SettingsStore
    private let epubRepository: any EPUBBookRepository
    private let pdfRepository: any PDFBookRepository
    private let progressStore: EPUBProgressStore
    private let notificationCenter: NotificationCenter
    @ObservationIgnored private var sessionsObserver: NSObjectProtocol?
    @ObservationIgnored private var libraryObserver: NSObjectProtocol?

    init(
        sessionKind: StudySessionKind = .chat,
        coordinator: (any StudyEngineControlling)? = nil,
        settingsStore: SettingsStore? = nil,
        epubRepository: (any EPUBBookRepository)? = nil,
        pdfRepository: (any PDFBookRepository)? = nil,
        progressStore: EPUBProgressStore? = nil,
        notificationCenter: NotificationCenter = .default
    ) {
        self.sessionKind = sessionKind
        self.coordinator = coordinator ?? PiEngineCoordinator.shared
        self.settingsStore = settingsStore ?? .shared
        self.epubRepository = epubRepository ?? FileEPUBRepository()
        self.pdfRepository = pdfRepository ?? FilePDFRepository()
        self.progressStore = progressStore ?? .shared
        self.notificationCenter = notificationCenter

        sessionsObserver = notificationCenter.addObserver(
            forName: .abookStudySessionsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.load() }
            }
        }
        libraryObserver = notificationCenter.addObserver(
            forName: .abookLibraryDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.recomputeAttachmentStatuses()
            }
        }
    }

    deinit {
        if let observer = sessionsObserver {
            notificationCenter.removeObserver(observer)
        }
        if let observer = libraryObserver {
            notificationCenter.removeObserver(observer)
        }
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            _ = try await coordinator.ensureStarted(providers: settingsStore.allProviders())
            let sessions = try await coordinator.listSessions(bookKey: nil)
            rows = sessions
                .filter { $0.kind == sessionKind }
                .map { session in
                    Row(
                        session: session,
                        attachmentStatuses: session.attachments.map { att in
                            StudyAttachmentResolver.resolveStatus(
                                for: att,
                                epubRepository: epubRepository,
                                pdfRepository: pdfRepository
                            )
                        }
                    )
                }
                .sorted { $0.sortTimestamp > $1.sortTimestamp }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func recomputeAttachmentStatuses() {
        rows = rows.map { row in
            Row(
                session: row.session,
                attachmentStatuses: row.session.attachments.map { att in
                    StudyAttachmentResolver.resolveStatus(
                        for: att,
                        epubRepository: epubRepository,
                        pdfRepository: pdfRepository
                    )
                }
            )
        }
    }

    func createStandaloneConversation() async -> StudySessionSummary? {
        guard !isCreating else { return nil }
        guard let model = resolveModelForCreation() else {
            showSettingsSheet = true
            return nil
        }
        isCreating = true
        errorMessage = nil
        defer { isCreating = false }

        do {
            _ = try await coordinator.ensureStarted(providers: settingsStore.allProviders())
            let title = if sessionKind == .learn {
                String(localized: "learn.defaultTitle", defaultValue: "Bài học \(rows.count + 1)")
            } else {
                String(localized: "conversations.defaultTitle", defaultValue: "Phiên hội thoại \(rows.count + 1)")
            }
            let created = try await coordinator.createSession(
                context: nil,
                bookTitle: "",
                title: title,
                presetId: .qaTutor,
                model: model,
                kind: sessionKind
            )
            await load()
            return created
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func createConversation(
        attachedTo item: LibraryItem, while isCurrent: () -> Bool = { true }
    ) async -> StudySessionSummary? {
        guard isCurrent(), !isCreating else { return nil }
        guard let model = resolveModelForCreation() else {
            showSettingsSheet = true
            return nil
        }
        isCreating = true
        errorMessage = nil
        defer { isCreating = false }

        let context: TurnBookContext
        let bookTitle: String
        // swiftlint:disable switch_case_alignment
        switch item {
            case let .epub(book):
                context = TurnBookContext(
                    format: .epub,
                    slug: book.id,
                    importId: book.importId.uuidString,
                    spoilerGuardEnabled: true,
                    maxAllowedUnit: max(0, progressStore.position(for: book)?.spineIndex ?? 0)
                )
                bookTitle = book.title
            case let .pdf(book):
                context = TurnBookContext(
                    format: .pdf,
                    slug: book.id,
                    importId: book.importId.uuidString,
                    spoilerGuardEnabled: true,
                    maxAllowedUnit: max(0, progressStore.pdfPosition(for: book)?.pageIndex ?? 0)
                )
                bookTitle = book.title
        }
        // swiftlint:enable switch_case_alignment

        do {
            _ = try await coordinator.ensureStarted(providers: settingsStore.allProviders())
            guard isCurrent() else { return nil }
            let created = try await coordinator.createSession(
                context: context,
                bookTitle: bookTitle,
                title: bookTitle,
                presetId: .qaTutor,
                model: model,
                kind: sessionKind
            )
            guard isCurrent() else {
                // Creation can finish after the last requesting reader has gone away.
                try await coordinator.deleteSession(sessionId: created.id)
                return nil
            }
            await load()
            return created
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func renameSession(_ session: StudySessionSummary, title: String) async {
        errorMessage = nil
        do {
            try await coordinator.renameSession(sessionId: session.id, title: title)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteSession(_ session: StudySessionSummary) async {
        errorMessage = nil
        do {
            try await coordinator.deleteSession(sessionId: session.id)
            rows.removeAll { $0.id == session.id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func resolveModelForCreation() -> ActiveModelSelection? {
        if let active = settingsStore.aiActiveModel,
           let provider = settingsStore.provider(withId: active.providerId),
           provider.models.contains(where: { $0.id == active.modelId })
        { // swiftlint:disable:this opening_brace
            return active
        }
        for provider in settingsStore.allProviders() {
            if let first = provider.models.first {
                return ActiveModelSelection(providerId: provider.id, modelId: first.id)
            }
        }
        return nil
    }
}

extension ConversationsListViewModel {
    func openReaderLearn(
        attachedTo item: LibraryItem, while isCurrent: @escaping () -> Bool = { true }
    ) -> Task<ReaderLearnResult, Never> {
        let revision = ReaderBookRevision(bookKey: item.id, importId: readerImportId(for: item))
        if let flight = Self.readerLearnFlights[revision]?.task {
            Self.readerLearnFlights[revision]?.isCurrent.append(isCurrent)
            return flight
        }

        let flight = Task {
            defer { Self.readerLearnFlights.removeValue(forKey: revision) }
            let hasCurrentReader = { Self.readerLearnFlights[revision]?.isCurrent.contains { $0() } == true }
            guard hasCurrentReader() else { return ReaderLearnResult.cancelled }
            do {
                _ = try await coordinator.ensureStarted(providers: settingsStore.allProviders())
                let sessions = try await coordinator.listSessions(bookKey: revision.bookKey)
                guard hasCurrentReader() else { return .cancelled }
                try verifyReaderRevision(of: item, expectedImportId: revision.importId)
                if let session = Self.preferredReaderLearnSession(
                    in: sessions, bookKey: revision.bookKey, importId: revision.importId.uuidString
                ) {
                    return ReaderLearnResult.opened(session.id)
                }
                return await createReaderLearn(attachedTo: item, while: hasCurrentReader)
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        Self.readerLearnFlights[revision] = ReaderLearnFlight(task: flight, isCurrent: [isCurrent])
        return flight
    }

    func createReaderLearn(
        attachedTo item: LibraryItem, while isCurrent: () -> Bool = { true }
    ) async -> ReaderLearnResult {
        if let session = await createConversation(attachedTo: item, while: isCurrent) {
            return .opened(session.id)
        }
        guard isCurrent() else { return .cancelled }
        return showSettingsSheet ? .needsSettings : .failed(errorMessage)
    }

    private static func preferredReaderLearnSession(
        in sessions: [StudySessionSummary], bookKey: String, importId: String
    ) -> StudySessionSummary? {
        sessions.filter { session in
            session.kind == .learn && session.attachments.contains {
                $0.bookKey == bookKey && $0.importId == importId
            }
        }.max { lhs, rhs in
            (lhs.attachments.count == 1 ? 1 : 0, lhs.lastActiveAt ?? lhs.createdAt, lhs.id)
                < (rhs.attachments.count == 1 ? 1 : 0, rhs.lastActiveAt ?? rhs.createdAt, rhs.id)
        }
    }

    // swiftlint:disable switch_case_alignment
    private func readerImportId(for item: LibraryItem) -> UUID {
        switch item {
            case let .epub(book): book.importId
            case let .pdf(book): book.importId
        }
    }

    private func verifyReaderRevision(of item: LibraryItem, expectedImportId: UUID) throws {
        let currentImportId = switch item {
            case let .epub(book): try epubRepository.book(slug: book.id)?.importId
            case let .pdf(book): try pdfRepository.book(slug: book.id)?.importId
        }
        guard let currentImportId else { throw BookToolError.bookNotFound }
        guard currentImportId == expectedImportId else { throw BookToolError.revisionMismatch }
    }

    // swiftlint:enable switch_case_alignment
}
