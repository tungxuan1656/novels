import AVFoundation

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
