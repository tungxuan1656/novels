import Foundation

@MainActor
final class EPUBProgressStore {
    static let shared = EPUBProgressStore()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func position(for book: EPUBBook) -> EPUBReadingPosition? {
        guard let saved = loadPositions()[book.id],
              saved.importId == book.importId,
              book.spine.indices.contains(saved.spineIndex)
        else { return nil }
        return saved
    }

    func savePosition(book: EPUBBook, spineIndex: Int, scrollProgress: Double) {
        guard !book.spine.isEmpty else { return }
        let clampedIndex = min(max(0, spineIndex), book.spine.count - 1)
        let clampedProgress = min(max(0, scrollProgress), 1)
        var all = loadPositions()
        all[book.id] = EPUBReadingPosition(
            bookId: book.id,
            importId: book.importId,
            spineIndex: clampedIndex,
            scrollProgress: clampedProgress,
            updatedAt: Date()
        )
        persistPositions(all)
    }

    func removePosition(bookId: String) {
        var all = loadPositions()
        guard all.removeValue(forKey: bookId) != nil else { return }
        persistPositions(all)
    }

    func activeSession() -> EPUBReadingSession? {
        guard let data = defaults.data(forKey: DefaultsKeys.epubReadingSession) else { return nil }
        return try? JSONDecoder().decode(EPUBReadingSession.self, from: data)
    }

    func setActiveSession(_ session: EPUBReadingSession?) {
        if let session, let data = try? JSONEncoder().encode(session) {
            defaults.set(data, forKey: DefaultsKeys.epubReadingSession)
        } else {
            defaults.removeObject(forKey: DefaultsKeys.epubReadingSession)
        }
    }

    func clearOnScreen() {
        guard var session = activeSession() else { return }
        session.onScreen = false
        setActiveSession(session)
    }

    private func loadPositions() -> [String: EPUBReadingPosition] {
        guard let data = defaults.data(forKey: DefaultsKeys.epubPositions) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: EPUBReadingPosition].self, from: data)) ?? [:]
    }

    private func persistPositions(_ positions: [String: EPUBReadingPosition]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(positions) {
            defaults.set(data, forKey: DefaultsKeys.epubPositions)
        }
    }
}
