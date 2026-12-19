#if os(iOS)
import MediaPlayer

@MainActor
final class ReadAloudNowPlaying {
    private let bookTitle: String
    private var targets: [(MPRemoteCommand, Any)] = []

    init(bookTitle: String) {
        self.bookTitle = bookTitle
    }

    func update(_ playback: ReadAloudPlayback) {
        if targets.isEmpty {
            guard playback.phase == .playing else { return }
            register(for: playback)
        }
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = playback.phase == .paused
        center.pauseCommand.isEnabled = playback.isActive
        // Keep Pause available during buffering; the user has not paused playback.
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: bookTitle,
            MPMediaItemPropertyArtist: playback.chapter.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            // swiftlint:disable:next trailing_comma
            MPNowPlayingInfoPropertyPlaybackRate: playback.systemPlaybackRate,
        ]
    }

    func clear() {
        guard !targets.isEmpty else { return }
        for (command, target) in targets {
            command.removeTarget(target)
        }
        targets.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func register(for playback: ReadAloudPlayback) {
        let center = MPRemoteCommandCenter.shared()
        bind(center.playCommand, to: playback) { $0.resumeFromSystem() }
        bind(center.pauseCommand, to: playback) { $0.pause() }
        center.togglePlayPauseCommand.isEnabled = true
        bind(center.togglePlayPauseCommand, to: playback) {
            if $0.isActive {
                $0.pause()
            } else {
                $0.resumeFromSystem()
            }
        }
    }

    private func bind(
        _ command: MPRemoteCommand,
        to playback: ReadAloudPlayback,
        action: @escaping @MainActor @Sendable (ReadAloudPlayback) -> Void
    ) {
        let target = command.addTarget { [weak playback] _ in
            Task { @MainActor in
                guard let playback, playback.ownsSystemPlayback else { return }
                action(playback)
            }
            return .success
        }
        targets.append((command, target))
    }
}
#endif
