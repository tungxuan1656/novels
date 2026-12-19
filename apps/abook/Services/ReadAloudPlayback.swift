import AVFoundation
import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

@MainActor
protocol ReadAloudAudio: AnyObject {
    var rate: Float { get set }
    func play() -> Bool
    func pause()
    func stop()
}

@MainActor
final class ReadAloudNativeAudio: NSObject, ReadAloudAudio, AVAudioPlayerDelegate {
    private let player: AVAudioPlayer
    private let completion: @MainActor @Sendable (Bool) -> Void

    init(data: Data, completion: @escaping @MainActor @Sendable (Bool) -> Void) throws {
        player = try AVAudioPlayer(data: data)
        self.completion = completion
        super.init()
        player.delegate = self
        player.enableRate = true
    }

    var rate: Float {
        get { player.rate }
        set { player.rate = newValue }
    }

    func play() -> Bool {
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
        } catch {
            return false
        }
        #endif
        return player.play()
    }

    func pause() {
        player.pause()
    }

    func stop() {
        player.stop()
    }

    static func deactivate() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    nonisolated func audioPlayerDidFinishPlaying(_: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in completion(flag) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_: AVAudioPlayer, error _: (any Error)?) {
        Task { @MainActor in completion(false) }
    }
}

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
        didSet { audio?.rate = rate }
    }

    private(set) var index = 0
    private(set) var phase = Phase.ready
    private(set) var playStartCount = 0
    private let nextChapter: NextChapter?
    private var waitingForChapter = false
    private let makeAudio: AudioFactory
    private let deactivateAudio: () -> Void
    private var synthesize: Synthesis?
    private var isCurrent: (() -> Bool)?
    private var current: Task<Void, Never>?
    private var lookahead: Task<Data, any Error>?
    private var audio: (any ReadAloudAudio)?
    private var audioID: UUID?
    #if os(iOS)
    @ObservationIgnored private var backgroundLoad: UIBackgroundTaskIdentifier = .invalid
    #endif

    init(
        chapter: Chapter,
        nextChapter: NextChapter? = nil,
        makeAudio: AudioFactory? = nil,
        deactivateAudio: (() -> Void)? = nil
    ) {
        self.chapter = chapter
        self.nextChapter = nextChapter
        self.makeAudio = makeAudio ?? { try ReadAloudNativeAudio(data: $0, completion: $1) }
        self.deactivateAudio = deactivateAudio ?? ReadAloudNativeAudio.deactivate
    }

    isolated deinit {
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
        lookahead?.cancel()
        lookahead = nil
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
        if Self.owner === self {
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
        lookahead?.cancel()
        lookahead = nil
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

    private func load(prefetched: Task<Data, any Error>? = nil) {
        guard let synthesize, let isCurrent, isCurrent() else { stop(); return }
        phase = .loading
        beginBackgroundLoad()
        let text = rows[index]
        current = Task { [weak self] in
            guard !Task.isCancelled else { return }
            guard isCurrent() else { self?.stop(); return }
            do {
                let data: Data
                if let prefetched {
                    data = try await withTaskCancellationHandler {
                        try await prefetched.value
                    } onCancel: {
                        prefetched.cancel()
                    }
                } else {
                    data = try await synthesize(text)
                }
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

    private func prefetch() {
        guard let synthesize, let isCurrent, rows.indices.contains(index + 1) else { return }
        let text = rows[index + 1]
        lookahead = Task {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            return try await synthesize(text)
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
            guard phase == .playing else { return }
            let next = lookahead
            lookahead = nil
            load(prefetched: next)
        } else if nextChapter != nil {
            waitingForChapter = true
            if wasPlaying {
                advanceChapter()
            }
        } else {
            finish(deactivateSession: wasPlaying)
        }
    }

    private func advanceChapter() {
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

    private func beginBackgroundLoad() {
        #if os(iOS)
        guard backgroundLoad == .invalid else { return }
        // Audio mode covers playback; a finite task bridges gaps waiting for the next clip.
        backgroundLoad = UIApplication.shared.beginBackgroundTask(withName: "ABook Read Aloud") { [weak self] in
            self?.pause()
        }
        #endif
    }

    private func endBackgroundLoad() {
        #if os(iOS)
        guard backgroundLoad != .invalid else { return }
        let identifier = backgroundLoad
        backgroundLoad = .invalid
        UIApplication.shared.endBackgroundTask(identifier)
        #endif
    }

    private func finish(deactivateSession: Bool = true) {
        stop(deactivateSession: deactivateSession)
        phase = .finished
    }
}
