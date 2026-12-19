import Foundation
import Observation

@MainActor
@Observable
final class EPUBReaderViewModel {
    let bookId: String
    let isPreviewOnly: Bool
    let previewImportId: UUID?
    let previewSpineIndex: Int?
    private let repository: any EPUBBookRepository
    let progressStore: EPUBProgressStore
    private let settingsStore: SettingsStore
    private let isMac: Bool

    var book: EPUBBook?
    var archive: EPUBArchive?
    var spineIndex = 0
    private(set) var lastCommittedSpineIndex = 0
    var loadGeneration = 0
    var isRestoring = true
    var pendingRestoreProgress: Double = 0
    var pendingRestoreFragment: String?
    var pendingRestoreSearchLocator: EPUBSearchLocator?
    var scrollToBottomTrigger = 0
    var scrollToFragmentRequest: (id: UUID, fragment: String)?
    var liveLandingRequest: EPUBLandingRequest?
    var searchOrigin: EPUBSearchOrigin?
    var isLoading = true
    var errorMessage: String?
    var chapterLoadError: String?
    @ObservationIgnored private var hasActiveSelection = false
    @ObservationIgnored private var selectionEndedAt: ContinuousClock.Instant?
    @ObservationIgnored var liveProgressSampler: EPUBProgressSampler?

    var isSearchPeeking: Bool {
        searchOrigin != nil || isPreviewOnly
    }

    var latestScrollProgress: Double = 0
    var lastSavedProgress: Double?
    var hasUnsavedScrollProgress = false
    private var debounceTask: Task<Void, Never>?

    init(
        bookId: String,
        repository: (any EPUBBookRepository)? = nil,
        progressStore: EPUBProgressStore? = nil,
        settingsStore: SettingsStore? = nil,
        isMac: Bool? = nil,
        isPreviewOnly: Bool = false,
        previewImportId: UUID? = nil,
        previewSpineIndex: Int? = nil
    ) {
        self.bookId = bookId
        self.isPreviewOnly = isPreviewOnly
        self.previewImportId = previewImportId
        self.previewSpineIndex = previewSpineIndex
        self.repository = repository ?? FileEPUBRepository()
        self.progressStore = progressStore ?? .shared
        self.settingsStore = settingsStore ?? .shared
        #if os(macOS)
        self.isMac = isMac ?? true
        #else
        self.isMac = isMac ?? false
        #endif
    }

    var currentCSS: String {
        EPUBThemeCSS.build(
            theme: settingsStore.readingTheme,
            typography: settingsStore.typography,
            isMac: isMac,
            textAlignment: settingsStore.epubTextAlignment
        )
    }

    var currentChapterURL: URL? {
        guard let book, book.spine.indices.contains(spineIndex) else { return nil }
        let encoded = EPUBPathResolver.encodeArchivePathForScheme(book.spine[spineIndex].href)
        return URL(string: "\(EPUBSchemeHandler.scheme)://book/\(encoded)")
    }

    var currentChapterTitle: String {
        guard let book, book.spine.indices.contains(spineIndex) else { return "" }
        if let title = book.spine[spineIndex].title, !title.isEmpty {
            return title
        }
        return book.title
    }

    var canReadAloud: Bool {
        guard let book, archive != nil, !isRestoring, chapterLoadError == nil,
              book.spine.indices.contains(spineIndex) else { return false }
        let item = book.spine[spineIndex]
        return EPUBSchemeHandler.isHTMLResource(path: item.href, mediaType: item.mediaType)
    }

    func readAloudSource() -> EPUBReadAloudSource? {
        guard canReadAloud, let book, let archive else { return nil }
        return EPUBReadAloudSource(
            book: book, archive: archive, spineIndex: spineIndex,
            generation: loadGeneration, sectionTitle: currentChapterTitle
        )
    }

    func isReadAloudSourceCurrent(_ source: EPUBReadAloudSource) -> Bool {
        guard book?.importId == source.book.importId, source.spineIndex == spineIndex,
              source.generation == loadGeneration, chapterLoadError == nil else { return false }
        return (try? repository.book(slug: bookId))?.importId == source.book.importId
    }

    var displayChapterCounter: String {
        guard let book else { return "" }
        let linear = book.linearSpineIndices
        if let linearPos = linear.firstIndex(of: spineIndex) {
            return "\(linearPos + 1)/\(linear.count)"
        }
        return "\(spineIndex + 1)/\(book.spine.count)"
    }

    var canGoPrev: Bool {
        previousLinearSpineIndex() != nil
    }

    var canGoNext: Bool {
        nextLinearSpineIndex() != nil
    }

    var prevPageInfo: ChapterTransitionPageInfo? {
        previousLinearSpineIndex().flatMap { pageInfo(forSpineIndex: $0) }
    }

    var nextPageInfo: ChapterTransitionPageInfo? {
        nextLinearSpineIndex().flatMap { pageInfo(forSpineIndex: $0) }
    }

    func loadBookIfNeeded() {
        guard book == nil else { return }
        isLoading = true
        errorMessage = nil
        do {
            guard let loaded = try repository.book(slug: bookId) else {
                errorMessage = EPUBError.bookNotFound(slug: bookId).userMessage
                isLoading = false
                return
            }
            if isPreviewOnly {
                guard let expectedImportId = previewImportId,
                      loaded.importId == expectedImportId,
                      let targetSpine = previewSpineIndex,
                      loaded.spine.indices.contains(targetSpine)
                else {
                    errorMessage = BookToolError.revisionMismatch.localizedDescription
                    isLoading = false
                    return
                }
            }
            let epubURL = try repository.archiveURL(slug: bookId)
            let openedArchive = try EPUBArchive(url: epubURL)
            book = loaded
            archive = openedArchive

            let initialIndex: Int
            let initialProgress: Double
            if isPreviewOnly, let targetSpine = previewSpineIndex {
                initialIndex = targetSpine
                initialProgress = 0
                lastCommittedSpineIndex = 0
            } else if let saved = progressStore.position(for: loaded) {
                initialIndex = saved.spineIndex
                initialProgress = saved.scrollProgress
                lastCommittedSpineIndex = max(0, initialIndex)
            } else {
                initialIndex = loaded.linearSpineIndices.first ?? 0
                initialProgress = 0
                lastCommittedSpineIndex = max(0, initialIndex)
            }
            beginDocumentLoad(
                spineIndex: initialIndex,
                restoreProgress: initialProgress,
                restoreFragment: nil
            )
            isLoading = false
        } catch let epubError as EPUBError {
            errorMessage = epubError.userMessage
            isLoading = false
        } catch {
            errorMessage = EPUBError.invalidArchive.userMessage
            isLoading = false
        }
    }

    func goPrev() {
        guard let target = previousLinearSpineIndex() else { return }
        navigateTo(spineIndex: target, fragment: nil)
    }

    func goNext() {
        guard let target = nextLinearSpineIndex() else { return }
        navigateTo(spineIndex: target, fragment: nil)
    }

    func navigateTo(spineIndex target: Int, fragment: String?) {
        guard let book, book.spine.indices.contains(target) else { return }
        if target == spineIndex {
            if let fragment, !fragment.isEmpty {
                scrollToFragmentRequest = (UUID(), fragment)
            }
            return
        }
        flushProgress()
        beginDocumentLoad(spineIndex: target, restoreProgress: 0, restoreFragment: fragment)
    }

    func requestScrollToBottom() {
        scrollToBottomTrigger += 1
    }

    /// Synchronously flushes the last unsaved scroll progress received from WebKit without changing `loadGeneration`.
    func flushProgress() {
        debounceTask?.cancel()
        debounceTask = nil
        guard let book, !isRestoring, !isSearchPeeking, hasUnsavedScrollProgress else { return }
        persistPosition(for: book, spineIndex: spineIndex, scrollProgress: latestScrollProgress)
        lastSavedProgress = latestScrollProgress
        hasUnsavedScrollProgress = false
    }

    /// Samples the live WebKit offset before flushing so explicit exit never drops a pending throttled scroll.
    func flushLiveProgress(timeoutMilliseconds: Int = 100) async {
        guard book != nil, !isRestoring, !isSearchPeeking else { return }
        let expectedGeneration = loadGeneration
        if let sampler = liveProgressSampler,
           let sample = await Self.sampleWithTimeout(milliseconds: timeoutMilliseconds, sampler: sampler)
        { // swiftlint:disable:this opening_brace
            guard loadGeneration == expectedGeneration, !isRestoring else { return }
            if sample.generation == expectedGeneration {
                let clamped = min(max(0, sample.progress), 1)
                latestScrollProgress = clamped
                hasUnsavedScrollProgress = clamped != lastSavedProgress
            }
        }
        guard loadGeneration == expectedGeneration else { return }
        flushProgress()
    }

    // MARK: - Private

    func persistPosition(for book: EPUBBook, spineIndex: Int, scrollProgress: Double) {
        guard !isPreviewOnly else { return }
        guard (try? repository.book(slug: book.id)?.importId) == book.importId else { return }
        progressStore.savePosition(
            book: book,
            spineIndex: spineIndex,
            scrollProgress: scrollProgress,
            verifiedCurrentRevision: true
        )
        lastCommittedSpineIndex = max(0, spineIndex)
    }

    func cancelPendingScrollSave() {
        debounceTask?.cancel()
        debounceTask = nil
        hasUnsavedScrollProgress = false
    }

    func beginDocumentLoad(
        spineIndex target: Int,
        restoreProgress: Double,
        restoreFragment: String?,
        restoreSearchLocator: EPUBSearchLocator? = nil
    ) {
        debounceTask?.cancel()
        debounceTask = nil
        chapterLoadError = nil
        spineIndex = target
        loadGeneration += 1
        isRestoring = true
        pendingRestoreProgress = min(max(0, restoreProgress), 1)
        pendingRestoreFragment = restoreFragment
        pendingRestoreSearchLocator = restoreSearchLocator
        latestScrollProgress = pendingRestoreProgress
        lastSavedProgress = nil
        hasUnsavedScrollProgress = false
        hasActiveSelection = false
        selectionEndedAt = nil
    }

    func scheduleDebouncedSave() {
        guard !isSearchPeeking else { return }
        debounceTask?.cancel()
        let capturedGeneration = loadGeneration
        let capturedIndex = spineIndex
        let capturedProgress = latestScrollProgress
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            guard !self.isSearchPeeking,
                  self.loadGeneration == capturedGeneration,
                  self.spineIndex == capturedIndex,
                  let book = self.book
            else { return }
            self.persistPosition(
                for: book,
                spineIndex: capturedIndex,
                scrollProgress: capturedProgress
            )
            self.lastSavedProgress = capturedProgress
            if self.latestScrollProgress == capturedProgress {
                self.hasUnsavedScrollProgress = false
            }
        }
    }
}

extension EPUBReaderViewModel {
    func handleBridgeReady(generation: Int, progress: Double? = nil) {
        guard generation == loadGeneration else { return }
        chapterLoadError = nil
        isRestoring = false
        pendingRestoreFragment = nil
        pendingRestoreSearchLocator = nil
        if let progress {
            latestScrollProgress = min(max(0, progress), 1)
        }
        if let book, !isSearchPeeking {
            persistPosition(for: book, spineIndex: spineIndex, scrollProgress: latestScrollProgress)
            lastSavedProgress = latestScrollProgress
            hasUnsavedScrollProgress = false
        }
    }

    func handleChapterLoadFailure(generation: Int, message: String) {
        guard generation == loadGeneration else { return }
        chapterLoadError = message
    }

    func retryCurrentChapter() {
        guard book != nil else { return }
        beginDocumentLoad(
            spineIndex: spineIndex,
            restoreProgress: latestScrollProgress,
            restoreFragment: pendingRestoreFragment,
            restoreSearchLocator: pendingRestoreSearchLocator
        )
    }

    func handleBridgeScroll(generation: Int, progress: Double) {
        guard generation == loadGeneration, !isRestoring else { return }
        let clamped = min(max(0, progress), 1)
        if clamped == lastSavedProgress {
            cancelPendingScrollSave()
            latestScrollProgress = clamped
            return
        }
        if hasUnsavedScrollProgress, clamped == latestScrollProgress {
            return
        }
        latestScrollProgress = clamped
        hasUnsavedScrollProgress = true
        scheduleDebouncedSave()
    }

    func handleSelectionActivity(
        generation: Int, hasSelection: Bool, now: ContinuousClock.Instant = .now
    ) {
        guard generation == loadGeneration else { return }
        if hasActiveSelection, !hasSelection {
            selectionEndedAt = now
        }
        hasActiveSelection = hasSelection
    }

    func isSelectionPagingBlocked(now: ContinuousClock.Instant = .now) -> Bool {
        // A drag can collapse a selection before UIKit delivers its end event.
        hasActiveSelection || (selectionEndedAt.map { now - $0 < .milliseconds(350) } ?? false)
    }
}

private extension EPUBReaderViewModel {
    static func sampleWithTimeout(
        milliseconds: Int,
        sampler: @escaping EPUBProgressSampler
    ) async -> (generation: Int, progress: Double)? {
        await withCheckedContinuation { continuation in
            var resumed = false
            let finish: @MainActor ((generation: Int, progress: Double)?) -> Void = { value in
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: value)
            }
            let timeoutTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(milliseconds))
                finish(nil)
            }
            Task { @MainActor in
                let value = await sampler()
                timeoutTask.cancel()
                finish(value)
            }
        }
    }

    func previousLinearSpineIndex() -> Int? {
        guard let book else { return nil }
        let linear = book.linearSpineIndices
        if let pos = linear.firstIndex(of: spineIndex) {
            return pos > 0 ? linear[pos - 1] : nil
        }
        return linear.last(where: { $0 < spineIndex })
    }

    func nextLinearSpineIndex() -> Int? {
        guard let book else { return nil }
        let linear = book.linearSpineIndices
        if let pos = linear.firstIndex(of: spineIndex) {
            return pos + 1 < linear.count ? linear[pos + 1] : nil
        }
        return linear.first(where: { $0 > spineIndex })
    }

    func pageInfo(forSpineIndex target: Int) -> ChapterTransitionPageInfo? {
        guard let book, book.spine.indices.contains(target) else { return nil }
        let linear = book.linearSpineIndices
        let counter = linear.firstIndex(of: target).map { "【\($0 + 1)/\(linear.count)】" }
            ?? "【\(target + 1)/\(book.spine.count)】"
        let trimmed = book.spine[target].title?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ChapterTransitionPageInfo(
            counter: counter,
            title: trimmed?.isEmpty == false ? trimmed : nil
        )
    }
}

extension EPUBReaderViewModel {
    /// Committed reading unit for Spoiler Guard. Tracked independently from transient loads and search peeks.
    var committedSpoilerUnit: Int {
        max(0, lastCommittedSpineIndex)
    }
}
