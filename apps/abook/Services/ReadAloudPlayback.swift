import AVFoundation
import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

@MainActor
@Observable
final class ReadAloudPlayback {
    enum Phase: Equatable {
        case ready, loading, playing, paused, loadingChapter, chapterFailed, finished, failed(VieNeuError)

        var needsSettings: Bool {
            // swiftlint:disable switch_case_alignment
            switch self {
                case .failed(.unauthorized), .failed(.endpointNotFound), .failed(.invalidRequest): true
                default: false
            }
            // swiftlint:enable switch_case_alignment
        }
    }

    struct Chapter {
        let index: Int
        let title: String
        let rows: [String]
    }

    typealias NextChapter = @MainActor (Int) async throws -> Chapter?
    typealias Synthesis = @MainActor (String) async throws -> Data
    typealias AudioFactory = @MainActor (Data, @escaping @MainActor @Sendable (Bool) -> Void) throws
        -> any ReadAloudAudio

    private weak static var owner: ReadAloudPlayback?
    private(set) var chapter: Chapter
    var rows: [String] {
        chapter.rows
    }

    var rate: Float = 1 {
        didSet {
            audio?.rate = rate
            updateNowPlaying()
            prefetch()
        }
    }

    private(set) var index = 0
    private(set) var phase = Phase.ready {
        didSet { updateNowPlaying() }
    }

    private(set) var playStartCount = 0
    private let nextChapter: NextChapter?
    private var waitingForChapter = false
    private let makeAudio: AudioFactory
    private let deactivateAudio: () -> Void
    private var synthesize: Synthesis?
    private var isCurrent: (() -> Bool)?
    private var current: Task<Void, Never>?
    @ObservationIgnored private var lookahead: Task<Void, Never>?
    @ObservationIgnored private var buffered: [BufferedClip] = []
    @ObservationIgnored private var bufferEnd: BufferEnd?
    @ObservationIgnored private var pendingPosition: BufferPosition?
    @ObservationIgnored private var waitingForBuffer = false
    private let durationOf: (Data) -> TimeInterval
    private var audio: (any ReadAloudAudio)?
    private var audioID: UUID?
    #if os(iOS)
    private let nowPlaying: ReadAloudNowPlaying?
    @ObservationIgnored private var backgroundLoad: UIBackgroundTaskIdentifier = .invalid
    #endif

    init(
        chapter: Chapter,
        bookTitle: String? = nil,
        nextChapter: NextChapter? = nil,
        makeAudio: AudioFactory? = nil,
        deactivateAudio: (() -> Void)? = nil,
        durationOf: ((Data) -> TimeInterval)? = nil
    ) {
        self.chapter = chapter
        #if os(iOS)
        nowPlaying = bookTitle.map { ReadAloudNowPlaying(bookTitle: $0) }
        #endif
        self.nextChapter = nextChapter
        self.makeAudio = makeAudio ?? { try ReadAloudNativeAudio(data: $0, completion: $1) }
        self.deactivateAudio = deactivateAudio ?? ReadAloudNativeAudio.deactivate
        self.durationOf = durationOf ?? { (try? AVAudioPlayer(data: $0).duration) ?? 0 }
    }

    isolated deinit {
        #if os(iOS)
        nowPlaying?.clear()
        #endif
        endBackgroundLoad()
        current?.cancel()
        lookahead?.cancel()
        audio?.stop()
    }

    var isActive: Bool {
        phase == .loading || phase == .playing || phase == .loadingChapter
    }

    func play(whileValid: @escaping () -> Bool = { true }, using synthesis: @escaping Synthesis) {
        guard !rows.isEmpty, !isActive, whileValid() else { return }
        if Self.owner !== self {
            Self.owner?.stop(deactivateSession: false)
            Self.owner = self
        }
        if isCurrent?() == false {
            discardClips()
        }
        synthesize = synthesis
        isCurrent = whileValid
        if phase == .finished {
            index = 0
        }
        if waitingForChapter {
            advanceChapter()
        } else if let audio {
            guard audio.play() else { fail(VieNeuError.invalidAudio); return }
            phase = .playing
            playStartCount += 1
            prefetch()
        } else {
            load()
        }
    }

    func select(_ offset: Int) {
        guard rows.indices.contains(offset) else { return }
        index = offset
        waitingForChapter = false
        if isActive {
            discardClips()
            load()
        } else {
            stop()
        }
    }

    func pause(deactivateSession: Bool = true) {
        guard isActive else { return }
        current?.cancel()
        current = nil
        clearBuffer()
        endBackgroundLoad()
        audio?.pause()
        if deactivateSession, Self.owner === self {
            deactivateAudio()
        }
        phase = .paused
    }

    func stop(deactivateSession: Bool = true) {
        discardClips()
        waitingForChapter = false
        synthesize = nil
        isCurrent = nil
        if ownsSystemPlayback {
            #if os(iOS)
            nowPlaying?.clear()
            #endif
            Self.owner = nil
            if deactivateSession {
                deactivateAudio()
            }
        }
        phase = .ready
    }

    private func discardClips() {
        current?.cancel()
        current = nil
        clearBuffer()
        endBackgroundLoad()
        clearAudio()
    }

    private func clearAudio() {
        audioID = nil
        audio?.stop()
        audio = nil
    }

    private func fail(_ error: any Error, deactivateSession: Bool = true) {
        stop(deactivateSession: deactivateSession)
        phase = .failed(error as? VieNeuError ?? .unreachable)
    }

    private func load() {
        guard let synthesize, let isCurrent, isCurrent() else { stop(); return }
        phase = .loading
        beginBackgroundLoad()
        let text = rows[index]
        current = Task { [weak self] in
            guard !Task.isCancelled else { return }
            guard isCurrent() else { self?.stop(); return }
            do {
                let data = try await synthesize(text)
                try Task.checkCancellation()
                self?.startAudio(data)
            } catch {
                guard !Task.isCancelled else { return }
                guard isCurrent(), !(error is CancellationError) else { self?.stop(); return }
                self?.fail(error)
            }
        }
    }

    private func startAudio(_ data: Data) {
        current = nil
        guard isCurrent?() == true else { stop(); return }
        let id = UUID()
        do {
            let clip = try makeAudio(data) { [weak self] success in
                self?.finishedAudio(id: id, success: success)
            }
            clip.rate = rate
            audio = clip
            audioID = id
            guard clip.play() else { fail(VieNeuError.invalidAudio); return }
            endBackgroundLoad()
            phase = .playing
            playStartCount += 1
            prefetch()
        } catch {
            fail(VieNeuError.invalidAudio)
        }
    }

    private func finishedAudio(id: UUID, success: Bool) {
        guard phase == .playing || phase == .paused, audioID == id else { return }
        let wasPlaying = phase == .playing
        guard isCurrent?() == true else { stop(deactivateSession: wasPlaying); return }
        guard success else { fail(VieNeuError.invalidAudio, deactivateSession: wasPlaying); return }
        clearAudio()
        if rows.indices.contains(index + 1) {
            index += 1
        } else if nextChapter != nil {
            waitingForChapter = true
        } else {
            finish(deactivateSession: wasPlaying)
            return
        }
        guard wasPlaying else { return }
        continueBufferedPlayback()
    }
}

private extension ReadAloudPlayback {
    struct BufferPosition {
        let chapter: Chapter
        let index: Int
    }

    struct BufferedClip {
        let position: BufferPosition
        let data: Data
        let duration: TimeInterval
    }

    enum BufferEnd {
        case finished
        case chapterFailed
        case clipFailed(BufferPosition, VieNeuError)
    }

    func clearBuffer() {
        lookahead?.cancel()
        lookahead = nil
        buffered.removeAll()
        bufferEnd = nil
        pendingPosition = nil
        waitingForBuffer = false
    }

    func prefetch() {
        let maxBufferBytes = 32 * 1024 * 1024
        guard phase == .playing, lookahead == nil, bufferEnd == nil,
              buffered.count < 8,
              buffered.reduce(0, { $0 + $1.duration }) < 45 * Double(rate),
              buffered.reduce(0, { $0 + $1.data.count }) <= maxBufferBytes - VieNeuClient.maxSpeechBytes,
              let synthesize, let isCurrent
        else { return }
        let tail = buffered.last?.position ?? BufferPosition(chapter: chapter, index: index)
        let nextChapter = nextChapter
        lookahead = Task { [weak self] in
            var position = tail
            do {
                guard self?.canContinuePrefetch(isCurrent) == true else { return }
                if tail.chapter.rows.indices.contains(tail.index + 1) {
                    position = BufferPosition(chapter: tail.chapter, index: tail.index + 1)
                } else {
                    let next = try await nextChapter?(tail.chapter.index)
                    guard self?.canContinuePrefetch(isCurrent) == true else { return }
                    guard let next, !next.rows.isEmpty else { self?.completePrefetch(end: .finished); return }
                    position = BufferPosition(chapter: next, index: 0)
                    self?.pendingPosition = position
                    self?.selectPendingChapter()
                }
            } catch {
                guard self?.canContinuePrefetch(isCurrent) == true else { return }
                self?.completePrefetch(end: .chapterFailed)
                return
            }
            do {
                let data = try await synthesize(position.chapter.rows[position.index])
                guard let self, canContinuePrefetch(isCurrent) else { return }
                let duration = durationOf(data)
                guard duration.isFinite, duration > 0 else {
                    completePrefetch(end: .clipFailed(position, .invalidAudio))
                    return
                }
                buffered.append(BufferedClip(position: position, data: data, duration: duration))
                completePrefetch()
            } catch {
                guard self?.canContinuePrefetch(isCurrent) == true else { return }
                self?.completePrefetch(end: .clipFailed(position, error as? VieNeuError ?? .unreachable))
            }
        }
    }

    func canContinuePrefetch(_ isCurrent: () -> Bool) -> Bool {
        guard !Task.isCancelled else { return false }
        guard isCurrent() else { stop(); return false }
        return true
    }

    func completePrefetch(end: BufferEnd? = nil) {
        lookahead = nil
        pendingPosition = nil
        bufferEnd = end
        if waitingForBuffer {
            continueBufferedPlayback()
        } else if end == nil {
            prefetch()
        }
    }

    func continueBufferedPlayback() {
        if !buffered.isEmpty {
            let clip = buffered.removeFirst()
            moveTo(clip.position)
            startAudio(clip.data)
            return
        }
        // swiftlint:disable switch_case_alignment
        switch bufferEnd {
            case .finished:
                finish()
            case .chapterFailed:
                stop()
                waitingForChapter = true
                phase = .chapterFailed
            case let .clipFailed(position, error):
                moveTo(position)
                bufferEnd = nil
                // A stale network failure gets one fresh request at handoff, not a retry loop.
                if error == .unreachable {
                    load()
                } else {
                    fail(error)
                }
            case nil:
                waitingForBuffer = true
                selectPendingChapter()
                phase = waitingForChapter ? .loadingChapter : .loading
                beginBackgroundLoad()
        }
        // swiftlint:enable switch_case_alignment
    }

    func selectPendingChapter() {
        guard waitingForBuffer, waitingForChapter, let pendingPosition else { return }
        moveTo(pendingPosition)
        waitingForBuffer = true
        phase = .loading
    }

    func moveTo(_ position: BufferPosition) {
        chapter = position.chapter
        index = position.index
        waitingForChapter = false
        waitingForBuffer = false
    }

    func advanceChapter() {
        guard let nextChapter, let isCurrent, isCurrent() else { stop(); return }
        phase = .loadingChapter
        beginBackgroundLoad()
        let chapterIndex = chapter.index
        current = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let next = try await nextChapter(chapterIndex)
                try Task.checkCancellation()
                guard let self else { return }
                guard isCurrent() else { stop(); return }
                current = nil
                guard let next else { finish(); return }
                chapter = next
                index = 0
                waitingForChapter = false
                load()
            } catch {
                guard !Task.isCancelled, let self else { return }
                stop()
                if isCurrent() {
                    waitingForChapter = true
                    phase = .chapterFailed
                }
            }
        }
    }

    func beginBackgroundLoad() {
        #if os(iOS)
        guard backgroundLoad == .invalid else { return }
        // Audio mode covers playback; a finite task bridges gaps waiting for the next clip.
        backgroundLoad = UIApplication.shared.beginBackgroundTask(withName: "ABook Read Aloud") { [weak self] in
            self?.pause()
        }
        #endif
    }

    func endBackgroundLoad() {
        #if os(iOS)
        guard backgroundLoad != .invalid else { return }
        let identifier = backgroundLoad
        backgroundLoad = .invalid
        UIApplication.shared.endBackgroundTask(identifier)
        #endif
    }

    func finish(deactivateSession: Bool = true) {
        stop(deactivateSession: deactivateSession)
        phase = .finished
    }
}

extension ReadAloudPlayback {
    var ownsSystemPlayback: Bool {
        Self.owner === self
    }

    var systemPlaybackRate: Float {
        isActive ? rate : 0
    }

    func resumeFromSystem() {
        guard ownsSystemPlayback, phase == .paused, let synthesize, let isCurrent else { return }
        guard isCurrent() else { stop(); return }
        play(whileValid: isCurrent, using: synthesize)
    }

    private func updateNowPlaying() {
        #if os(iOS)
        if ownsSystemPlayback {
            nowPlaying?.update(self)
        }
        #endif
    }
}
