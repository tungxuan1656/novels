import Foundation
import Observation

@MainActor
@Observable
final class BookSearchSession {
    struct SearchKey: Equatable {
        let query: String
        let ignoreDiacritics: Bool
    }

    enum Phase: Equatable {
        case idle
        case scanning(scanned: Int, total: Int)
        case finished(scanned: Int, total: Int, reachedLimit: Bool)
        case interrupted(scanned: Int, total: Int)
    }

    static let minimumLiveQueryLength = 2
    private static let debounceNanoseconds: UInt64 = 250_000_000

    var query = ""
    var ignoreDiacritics = false
    private(set) var phase: Phase = .idle
    private(set) var matches: [BookSearchMatch] = []
    private(set) var executedKey: SearchKey?
    private(set) var hasExtractableText = true
    var selectedMatchID: String?

    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchGeneration = 0

    var trimmedQuery: String {
        BookSearchMatcher.normalizeQuery(query)
    }

    var currentKey: SearchKey {
        SearchKey(query: trimmedQuery, ignoreDiacritics: ignoreDiacritics)
    }

    var isSearching: Bool {
        if case .scanning = phase {
            return true
        }
        return false
    }

    var reachedResultLimit: Bool {
        if case let .finished(_, _, reached) = phase {
            return reached
        }
        return false
    }

    /// Synchronously invalidates stale results on key change; debounces only starting the new scan.
    func onInputChanged(source: BookSearchSource?, maxResults: Int = BookSearchService.defaultMaxResults) {
        debounceTask?.cancel()
        debounceTask = nil

        let key = currentKey
        if key == executedKey, phase != .idle {
            return
        }

        // Never leave previous-query rows clickable while typing or debouncing a new query.
        invalidateCurrentResults()

        guard key.query.count >= Self.minimumLiveQueryLength else { return }
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.debounceNanoseconds)
            guard !Task.isCancelled, let self, self.currentKey == key else { return }
            self.startSearch(source: source, key: key, maxResults: maxResults)
        }
    }

    func submitImmediately(source: BookSearchSource?, maxResults: Int = BookSearchService.defaultMaxResults) {
        debounceTask?.cancel()
        debounceTask = nil

        let key = currentKey
        guard !key.query.isEmpty else {
            invalidateCurrentResults()
            return
        }
        if key == executedKey {
            if case .scanning = phase {
                return
            }
            if case .finished = phase {
                return
            }
        }
        startSearch(source: source, key: key, maxResults: maxResults)
    }

    func resumeIfNeededOnAppear(source: BookSearchSource?, maxResults: Int = BookSearchService.defaultMaxResults) {
        let key = currentKey
        guard !key.query.isEmpty else { return }
        if key != executedKey {
            invalidateCurrentResults()
            if key.query.count >= Self.minimumLiveQueryLength {
                startSearch(source: source, key: key, maxResults: maxResults)
            }
            return
        }
        if case .interrupted = phase, matches.isEmpty {
            startSearch(source: source, key: key, maxResults: maxResults)
        }
    }

    func cancelActiveSearch() {
        debounceTask?.cancel()
        debounceTask = nil
        searchTask?.cancel()
        searchTask = nil
        if case let .scanning(scanned, total) = phase {
            phase = .interrupted(scanned: scanned, total: total)
        }
    }

    func clearQuery() {
        query = ""
        invalidateCurrentResults()
    }

    private func invalidateCurrentResults() {
        debounceTask?.cancel()
        debounceTask = nil
        searchTask?.cancel()
        searchTask = nil
        searchGeneration += 1
        executedKey = nil
        phase = .idle
        matches = []
        hasExtractableText = true
        selectedMatchID = nil
    }

    private func startSearch(source: BookSearchSource?, key: SearchKey, maxResults: Int) {
        guard let source else { return }
        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration

        executedKey = key
        matches = []
        hasExtractableText = true
        selectedMatchID = nil
        phase = .scanning(scanned: 0, total: 0)

        let stream = BookSearchService.search(
            source: source,
            query: key.query,
            ignoreDiacritics: key.ignoreDiacritics,
            maxResults: maxResults
        )
        searchTask = Task { [weak self] in
            for await event in stream {
                guard !Task.isCancelled, let self, self.searchGeneration == generation else { return }
                // swiftlint:disable switch_case_alignment
                switch event {
                    case let .batch(scanned, total, batchMatches):
                        self.phase = .scanning(scanned: scanned, total: total)
                        if !batchMatches.isEmpty {
                            self.matches.append(contentsOf: batchMatches)
                        }
                    case let .completed(scanned, total, reachedLimit, extractable):
                        self.hasExtractableText = extractable
                        self.phase = .finished(scanned: scanned, total: total, reachedLimit: reachedLimit)
                }
                // swiftlint:enable switch_case_alignment
            }
            guard let self, self.searchGeneration == generation else { return }
            if case let .scanning(scanned, total) = self.phase {
                self.phase = .interrupted(scanned: scanned, total: total)
            }
        }
    }
}
