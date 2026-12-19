@testable import abook
import Foundation
import Testing

@MainActor
@Suite(.serialized)
struct ReadAloudPlaybackTests {
    @Test func focusesOnlyOnStartAndStopsAtTheEnd() async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: ["First", "Second", "Third"])
        defer { player.stop() }
        #expect(await fixture.speech.calls.isEmpty)
        player.play(using: fixture.synthesis)
        #expect(player.phase == .loading)
        try await fixture.speech.waitForCalls(1)
        await fixture.speech.complete(0)
        try await wait { player.phase == .playing }
        #expect(player.index == 0)
        try await fixture.speech.waitForCalls(2)
        #expect(await fixture.speech.calls == ["First", "Second"])
        fixture.clips[0].finish()
        #expect(player.phase == .loading)
        #expect(player.index == 1)
        await fixture.speech.complete(1)
        try await wait { player.phase == .playing }
        try await fixture.speech.waitForCalls(3)
        await fixture.speech.complete(2)
        fixture.clips[1].finish()
        try await wait { fixture.clips.count == 3 }
        fixture.clips[2].finish()
        #expect(player.phase == .finished)
        #expect(player.index == 2)
        #expect(await fixture.speech.calls == ["First", "Second", "Third"])
    }

    @Test func cancelledSynthesisAndOldAudioCannotWinTakeover() async throws {
        let first = PlaybackFixture()
        let second = PlaybackFixture()
        let playerA = first.player(rows: ["Old", "Old next"])
        let playerB = second.player(rows: ["New", "New next"])
        defer { playerA.stop(); playerB.stop() }
        playerA.play(using: first.synthesis)
        try await first.speech.waitForCalls(1)
        playerB.select(1)
        #expect(playerA.phase == .loading)
        await first.speech.complete(0)
        try await wait { playerA.phase == .playing }
        try await first.speech.waitForCalls(2)
        playerB.play(using: second.synthesis)
        #expect(first.clips[0].stopped)
        #expect(playerA.phase == .ready)
        await first.speech.complete(1)
        first.clips[0].finish()
        try await second.speech.waitForCalls(1)
        #expect(await second.speech.calls == ["New next"])
        await second.speech.complete(0)
        try await wait { playerB.phase == .playing }
        #expect(first.clips.count == 1)
        #expect(playerA.index == 0)
        #expect(playerB.index == 1)
    }

    @Test func changedConfigurationDiscardsHeldResponseBeforePlaying() async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: ["First", "Second"])
        defer { player.stop() }
        var revision = 1
        player.play(whileValid: { revision == 1 }, using: fixture.synthesis)
        try await fixture.speech.waitForCalls(1)
        revision = 2
        await fixture.speech.complete(0)
        try await wait { player.phase == .ready }
        #expect(fixture.clips.isEmpty)
        #expect(player.playStartCount == 0)
        #expect(await fixture.speech.calls == ["First"])
    }

    @Test func resumeDiscardsPausedAudioFromAnOldConfiguration() async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: ["Sentence"])
        defer { player.stop() }
        var revision = 1
        player.play(whileValid: { revision == 1 }, using: fixture.synthesis)
        try await fixture.speech.waitForCalls(1)
        await fixture.speech.complete(0)
        try await wait { player.phase == .playing }
        player.pause()
        revision = 2
        player.play(whileValid: { revision == 2 }, using: fixture.synthesis)
        #expect(fixture.clips[0].starts == 1)
        #expect(fixture.clips[0].stopped)
        #expect(player.phase == .loading)
        try await fixture.speech.waitForCalls(2)
        await fixture.speech.complete(1)
        try await wait { fixture.clips.count == 2 }
        #expect(player.phase == .playing)
    }

    @Test(arguments: [true, false])
    func systemResumeOnlyUsesAnAuthorizedSource(stillValid: Bool) async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: ["Sentence"])
        defer { player.stop() }
        var sourceIsValid = true
        player.resumeFromSystem()
        #expect(await fixture.speech.calls.isEmpty)
        player.play(whileValid: { sourceIsValid }, using: fixture.synthesis)
        try await fixture.speech.waitForCalls(1)
        await fixture.speech.complete(0)
        try await wait { player.phase == .playing }
        player.pause()

        sourceIsValid = stillValid
        player.resumeFromSystem()
        #expect(player.phase == (stillValid ? .playing : .ready))
        #expect(fixture.clips[0].starts == (stillValid ? 2 : 1))
        #expect(await fixture.speech.calls == ["Sentence"])
    }

    @Test func pauseCancelsLookaheadButResumesTheSameAudio() async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: ["One", "Two"])
        defer { player.stop() }
        player.play(using: fixture.synthesis)
        try await fixture.speech.waitForCalls(1)
        await fixture.speech.complete(0)
        try await wait { player.phase == .playing }
        try await fixture.speech.waitForCalls(2)
        player.pause()
        #expect(fixture.clips[0].paused)
        #expect(player.phase == .paused)
        await fixture.speech.complete(1)
        player.play(using: fixture.synthesis)
        #expect(fixture.clips[0].starts == 2)
        try await fixture.speech.waitForCalls(3)
        #expect(await fixture.speech.calls == ["One", "Two", "Two"])
        await fixture.speech.complete(2)
    }

    @Test func pausingBetweenClipsCancelsThePendingHandoff() async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: ["One", "Two"])
        defer { player.stop() }
        player.play(using: fixture.synthesis)
        try await fixture.speech.waitForCalls(1)
        await fixture.speech.complete(0)
        try await wait { player.phase == .playing }
        try await fixture.speech.waitForCalls(2)
        fixture.clips[0].finish()
        #expect(player.phase == .loading)

        player.pause()
        await fixture.speech.complete(1)
        #expect(player.phase == .paused)
        #expect(player.index == 1)
        player.play(using: fixture.synthesis)
        try await fixture.speech.waitForCalls(3)
        #expect(fixture.clips.count == 1)
        #expect(await fixture.speech.calls == ["One", "Two", "Two"])
        await fixture.speech.complete(2)
        try await wait { player.phase == .playing }
        #expect(fixture.clips.count == 2)
    }

    @Test func completionWhilePausedAdvancesWithoutStartingAnotherClip() async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: ["First", "Second"])
        defer { player.stop() }
        player.play(using: fixture.synthesis)
        try await fixture.speech.waitForCalls(1)
        await fixture.speech.complete(0)
        try await fixture.speech.waitForCalls(2)
        player.pause()
        fixture.clips[0].finish()
        await fixture.speech.complete(1)
        #expect(player.phase == .paused)
        #expect(player.index == 1)
        #expect(player.playStartCount == 1)
        #expect(await fixture.speech.calls == ["First", "Second"])
        player.play(using: fixture.synthesis)
        try await fixture.speech.waitForCalls(3)
        #expect(await fixture.speech.calls == ["First", "Second", "Second"])
        await fixture.speech.complete(2)
        try await wait { player.phase == .playing }
        #expect(fixture.clips[0].starts == 1)
    }

    @Test(arguments: [true, false])
    func lastClipCompletingDuringInterruptionDoesNotDeactivateSession(success: Bool) async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: ["First"])
        defer { player.stop() }
        player.play(using: fixture.synthesis)
        try await fixture.speech.waitForCalls(1)
        await fixture.speech.complete(0)
        try await wait { player.phase == .playing }
        player.pause(deactivateSession: false)
        fixture.clips[0].finish(success: success)
        #expect(player.phase == (success ? .finished : .failed(.invalidAudio)))
        #expect(fixture.clips[0].stopped)
        #expect(fixture.deactivations == 0)
    }

    @Test func staleFailureIsDiscarded() async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: ["First"])
        defer { player.stop() }
        var sourceAvailable = true
        player.play(whileValid: { sourceAvailable }, using: fixture.synthesis)
        try await fixture.speech.waitForCalls(1)
        sourceAvailable = false
        await fixture.speech.complete(0, failingWith: .temporarilyUnavailable)
        try await wait { player.phase == .ready }
        #expect(fixture.clips.isEmpty)
    }

    @Test(arguments: [true, false])
    func offlineLookaheadGetsOneFreshAttemptAtHandoff(recovers: Bool) async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: ["First", "Second"])
        defer { player.stop() }
        player.play(using: fixture.synthesis)
        try await fixture.speech.waitForCalls(1)
        await fixture.speech.complete(0)
        try await fixture.speech.waitForCalls(2)
        await fixture.speech.complete(1, failingWith: .unreachable)
        #expect(player.phase == .playing)

        fixture.clips[0].finish()
        try await fixture.speech.waitForCalls(3)
        #expect(player.index == 1)
        await fixture.speech.complete(2, failingWith: recovers ? nil : .unreachable)
        try await wait { player.phase == (recovers ? .playing : .failed(.unreachable)) }
        #expect(await fixture.speech.calls == ["First", "Second", "Second"])
    }

    @Test func failedLookaheadDoesNotInterruptAndRetriesSelectedRow() async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: ["First", "Second"])
        defer { player.stop() }
        player.play(using: fixture.synthesis)
        try await fixture.speech.waitForCalls(1)
        await fixture.speech.complete(0)
        try await fixture.speech.waitForCalls(2)
        await fixture.speech.complete(1, failingWith: .temporarilyUnavailable)
        #expect(player.phase == .playing)
        fixture.clips[0].finish()
        try await wait { player.phase == .failed(.temporarilyUnavailable) }
        #expect(player.index == 1)
        player.play(using: fixture.synthesis)
        try await fixture.speech.waitForCalls(3)
        #expect(await fixture.speech.calls == ["First", "Second", "Second"])
        await fixture.speech.complete(2)
        try await wait { player.phase == .playing }
    }

    private func wait(for condition: () -> Bool) async throws {
        for _ in 0 ..< 200 {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw FixtureTimeout.notReached
    }
}

extension ReadAloudPlaybackTests {
    @Test func fillsTimeBufferSequentiallyAndRefillsAfterHandoff() async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: ["A", "B", "C", "D", "E"], clipDuration: 25)
        defer { player.stop() }
        player.play(using: fixture.synthesis)
        for index in 0 ..< 3 {
            try await fixture.speech.waitForCalls(index + 1)
            await fixture.speech.complete(index)
        }
        try await wait { fixture.durationReads == 2 }
        #expect(await fixture.speech.calls == ["A", "B", "C"])
        #expect(player.index == 0)
        fixture.clips[0].finish()
        #expect(player.phase == .playing)
        #expect(player.index == 1)
        try await fixture.speech.waitForCalls(4)
        #expect(await fixture.speech.calls == ["A", "B", "C", "D"])
        await fixture.speech.complete(3)
    }

    @Test(arguments: [true, false])
    func hardBufferCapRefillsAfterConsumption(limitByBytes: Bool) async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: (0 ..< 12).map(String.init), clipDuration: 1)
        defer { player.stop() }
        let cap = limitByBytes ? 4 : 8
        let bytes = limitByBytes ? VieNeuClient.maxSpeechBytes : 1
        player.play(using: fixture.synthesis)
        for index in 0 ... cap {
            try await fixture.speech.waitForCalls(index + 1)
            await fixture.speech.complete(index, bytes: bytes)
        }
        try await wait { fixture.durationReads >= cap }
        try await Task.sleep(for: .milliseconds(30))
        #expect(await fixture.speech.calls.count == cap + 1)
        fixture.clips[0].finish()
        try await fixture.speech.waitForCalls(cap + 2)
        #expect(await fixture.speech.calls.last == String(cap + 1))
        await fixture.speech.complete(cap + 1, bytes: bytes)
    }

    @Test func selectsNextChapterBeforeItsFirstAudioArrives() async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: ["Last sentence"]) { index in
            index == 0 ? .init(index: 2, title: "Next chapter", rows: ["First sentence"]) : nil
        }
        defer { player.stop() }
        player.play(using: fixture.synthesis)
        try await fixture.speech.waitForCalls(1)
        await fixture.speech.complete(0)
        try await fixture.speech.waitForCalls(2)
        fixture.clips[0].finish()
        #expect(player.chapter.index == 2)
        #expect(player.index == 0)
        #expect(player.phase == .loading)
        #expect(player.playStartCount == 1 && player.systemPlaybackRate == 1)
        player.resumeFromSystem()
        player.pause()
        #expect(player.systemPlaybackRate == 0)
        player.stop()
        await fixture.speech.complete(1)
        player.play(using: fixture.synthesis)
        try await fixture.speech.waitForCalls(3)
        #expect(await fixture.speech.calls == ["Last sentence", "First sentence", "First sentence"])
        await fixture.speech.complete(2)
        try await wait { player.phase == .playing }
    }

    @Test func invalidatedSourceClearsPendingBufferHandoff() async throws {
        let fixture = PlaybackFixture()
        let player = fixture.player(rows: ["First", "Second"])
        defer { player.stop() }
        var isCurrent = true
        player.play(whileValid: { isCurrent }, using: fixture.synthesis)
        try await fixture.speech.waitForCalls(1)
        await fixture.speech.complete(0)
        try await fixture.speech.waitForCalls(2)
        fixture.clips[0].finish()
        #expect(player.phase == .loading)
        isCurrent = false
        await fixture.speech.complete(1)
        try await wait { player.phase == .ready }
        #expect(fixture.clips.count == 1)
    }

    @Test func naturalCompletionLoadsNextChapterAndKeepsSpeed() async throws {
        let fixture = PlaybackFixture()
        var requestedChapters: [Int] = []
        let player = fixture.player(rows: ["Last sentence"]) { index in
            requestedChapters.append(index)
            return index == 0 ? .init(index: 2, title: "Next chapter", rows: ["First sentence"]) : nil
        }
        defer { player.stop() }
        player.rate = 1.5
        player.play(using: fixture.synthesis)
        try await fixture.speech.waitForCalls(1)
        await fixture.speech.complete(0)
        try await wait { player.phase == .playing }
        #expect(fixture.clips[0].rate == 1.5)
        player.rate = 2
        #expect(fixture.clips[0].rate == 2)
        try await fixture.speech.waitForCalls(2)
        #expect(requestedChapters == [0])
        #expect(player.chapter.index == 0)
        #expect(await fixture.speech.calls == ["Last sentence", "First sentence"])
        await fixture.speech.complete(1)
        fixture.clips[0].finish()
        try await wait { fixture.clips.count == 2 }
        #expect(player.chapter.index == 2)
        #expect(player.index == 0)
        #expect(fixture.clips[1].rate == 2)
        fixture.clips[1].finish()
        try await wait { player.phase == .finished }
        #expect(requestedChapters == [0, 2])
    }

    @Test func stopDuringChapterLoadDiscardsLateResult() async throws {
        let fixture = PlaybackFixture()
        let chapterGate = ControlledSpeech()
        let player = fixture.player(rows: ["Last sentence"]) { _ in
            _ = try await chapterGate.synthesize("hold")
            return .init(index: 1, title: "Next chapter", rows: ["Must not synthesize"])
        }
        defer { player.stop() }
        player.play(using: fixture.synthesis)
        try await fixture.speech.waitForCalls(1)
        await fixture.speech.complete(0)
        try await wait { player.phase == .playing }
        fixture.clips[0].finish()
        try await chapterGate.waitForCalls(1)
        player.stop()
        await chapterGate.complete(0)
        await Task.yield()
        #expect(player.chapter.index == 0)
        #expect(player.phase == .ready)
        #expect(await fixture.speech.calls == ["Last sentence"])
    }
}

private enum FixtureTimeout: Error { case notReached }

private actor ControlledSpeech {
    private(set) var calls: [String] = []
    private var pending: [Int: CheckedContinuation<Data, any Error>] = [:]

    func synthesize(_ text: String) async throws -> Data {
        let index = calls.count
        calls.append(text)
        return try await withCheckedThrowingContinuation { pending[index] = $0 }
    }

    func complete(_ index: Int, failingWith error: VieNeuError? = nil, bytes: Int = 1) {
        let request = pending.removeValue(forKey: index)
        if let error {
            request?.resume(throwing: error)
        } else {
            request?.resume(returning: Data(repeating: 1, count: bytes))
        }
    }

    func waitForCalls(_ count: Int) async throws {
        for _ in 0 ..< 200 {
            if calls.count >= count {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw FixtureTimeout.notReached
    }
}

@MainActor
private final class PlaybackFixture {
    final class Clip: ReadAloudAudio {
        let completion: @MainActor @Sendable (Bool) -> Void
        var rate: Float = 1
        private(set) var starts = 0
        private(set) var paused = false
        private(set) var stopped = false

        init(completion: @escaping @MainActor @Sendable (Bool) -> Void) {
            self.completion = completion
        }

        func play() -> Bool {
            starts += 1; return true
        }

        func pause() {
            paused = true
        }

        func stop() {
            stopped = true
        }

        func finish(success: Bool = true) {
            completion(success)
        }
    }

    let speech = ControlledSpeech()

    var synthesis: ReadAloudPlayback.Synthesis {
        let speech = speech
        return { try await speech.synthesize($0) }
    }

    private(set) var clips: [Clip] = []
    private(set) var deactivations = 0

    private(set) var durationReads = 0

    func player(
        rows: [String], clipDuration: TimeInterval = 60, nextChapter: ReadAloudPlayback.NextChapter? = nil
    ) -> ReadAloudPlayback {
        ReadAloudPlayback(
            chapter: .init(index: 0, title: "First", rows: rows),
            nextChapter: nextChapter,
            makeAudio: { [weak self] _, completion in
                let clip = Clip(completion: completion)
                self?.clips.append(clip)
                return clip
            },
            deactivateAudio: { [weak self] in self?.deactivations += 1 },
            durationOf: { [weak self] _ in
                self?.durationReads += 1
                return clipDuration
            }
        )
    }
}
