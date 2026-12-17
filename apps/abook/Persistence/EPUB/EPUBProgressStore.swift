import Foundation

@MainActor
final class EPUBProgressStore {
    static let shared = EPUBProgressStore(defaults: .standard, repository: FileEPUBRepository())

    private let defaults: UserDefaults
    private let repository: (any EPUBBookRepository)?
    private var inProcessActiveOwnerId: UUID?

    var hasLiveInProcessOwner: Bool {
        inProcessActiveOwnerId != nil
    }

    private let positionsDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private let positionsEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    init(defaults: UserDefaults = .standard, repository: (any EPUBBookRepository)? = nil) {
        self.defaults = defaults
        self.repository = repository
    }

    static func storageKey(for slug: String) -> String {
        "epub:\(slug)"
    }

    func position(for book: EPUBBook) -> EPUBReadingPosition? {
        guard let saved = loadPositions()[Self.storageKey(for: book.id)],
              saved.importId == book.importId,
              book.spine.indices.contains(saved.spineIndex)
        else { return nil }
        return saved
    }

    func savePosition(
        book: EPUBBook,
        spineIndex: Int,
        scrollProgress: Double,
        verifiedCurrentRevision: Bool = false
    ) {
        guard !book.spine.isEmpty else { return }
        let isAuthoritativelyCurrent: Bool
        if let repository {
            guard (try? repository.book(slug: book.id)?.importId) == book.importId else { return }
            isAuthoritativelyCurrent = true
        } else {
            isAuthoritativelyCurrent = verifiedCurrentRevision
        }
        let clampedIndex = min(max(0, spineIndex), book.spine.count - 1)
        let clampedProgress = min(max(0, scrollProgress), 1)
        let key = Self.storageKey(for: book.id)
        let bookTimestamp = book.importedAt.timeIntervalSinceReferenceDate
        var all = loadPositions()
        if let existing = all[key] {
            if existing.importId == book.importId {
                if existing.spineIndex == clampedIndex, existing.scrollProgress == clampedProgress {
                    return
                }
            } else if !isAuthoritativelyCurrent,
                      let existingTimestamp = existing.bookImportedAt,
                      bookTimestamp <= existingTimestamp
            { // swiftlint:disable:this opening_brace
                return
            }
        }
        all[key] = EPUBReadingPosition(
            bookId: book.id,
            importId: book.importId,
            spineIndex: clampedIndex,
            scrollProgress: clampedProgress,
            updatedAt: Date(),
            bookImportedAt: bookTimestamp
        )
        persistPositions(all)
    }

    func removePosition(bookId: String, expectedImportId: UUID? = nil) {
        let key = Self.storageKey(for: bookId)
        var all = loadPositions()
        guard let existing = all[key] else { return }
        if let expectedImportId, existing.importId != expectedImportId {
            return
        }
        all.removeValue(forKey: key)
        persistPositions(all)
    }

    func activeSession() -> EPUBReadingSession? {
        guard let data = defaults.data(forKey: DefaultsKeys.epubReadingSession) else { return nil }
        return try? JSONDecoder().decode(EPUBReadingSession.self, from: data)
    }

    func setActiveSession(_ session: EPUBReadingSession?) {
        if let session, let data = try? JSONEncoder().encode(session) {
            defaults.set(data, forKey: DefaultsKeys.epubReadingSession)
            inProcessActiveOwnerId = session.onScreen ? session.ownerId : nil
        } else {
            defaults.removeObject(forKey: DefaultsKeys.epubReadingSession)
            inProcessActiveOwnerId = nil
        }
    }

    func clearOnScreen(ownerId: UUID? = nil, allowColdTakeover: Bool = false) {
        guard var session = activeSession() else { return }
        if let ownerId {
            let ownedByAnotherLiveScene = inProcessActiveOwnerId != nil && inProcessActiveOwnerId != ownerId
            if ownedByAnotherLiveScene {
                return
            }
            if !allowColdTakeover, let sessionOwner = session.ownerId, sessionOwner != ownerId {
                return
            }
        }
        session.onScreen = false
        setActiveSession(session)
    }

    private func loadPositions() -> [String: EPUBReadingPosition] {
        guard let data = defaults.data(forKey: DefaultsKeys.epubPositions) else { return [:] }
        return (try? positionsDecoder.decode([String: EPUBReadingPosition].self, from: data)) ?? [:]
    }

    private func persistPositions(_ positions: [String: EPUBReadingPosition]) {
        if let data = try? positionsEncoder.encode(positions) {
            defaults.set(data, forKey: DefaultsKeys.epubPositions)
        }
    }
}
