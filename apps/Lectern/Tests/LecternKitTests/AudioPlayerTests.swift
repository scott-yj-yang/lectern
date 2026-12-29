import AVFoundation
import Foundation
import Testing
@testable import LecternKit

/// The player with real (silent) audio: its end, and the end while the scrubber's thumb is held.
@Suite("Audio player")
@MainActor
struct AudioPlayerTests {
    @MainActor private final class Ends { var count = 0 }

    /// The silence, playing.
    private func playing(_ ends: Ends) async throws -> AudioPlayer {
        let file = tempDir().appending(path: "chapter.m4a")
        try LongSilence.audio.write(to: file)
        let player = AudioPlayer()
        player.onFinish = { _ in ends.count += 1 }
        player.load(file: file, item: .take("t_1"), title: "")
        try #require(await eventually { player.duration > 0 && player.currentTime > 0.05 })
        return player
    }

    @Test func atItsEndTheAudioIsOverOnceAndPlayStartsItAgain() async throws {
        let ends = Ends()
        let player = try await playing(ends)
        defer { player.stop() }
        player.seek(to: player.duration)
        #expect(await eventually { ends.count == 1 })
        #expect(!player.isPlaying)
        player.play()
        #expect(await eventually { player.isPlaying && player.currentTime > 0.1 && player.currentTime < LongSilence.half })
        #expect(ends.count == 1)
    }

    /// Back into the audio after its end, then play: it plays from there.
    @Test func afterItsEndTheAudioCanStillBeMovedIn() async throws {
        let ends = Ends()
        let player = try await playing(ends)
        defer { player.stop() }
        player.seek(to: player.duration)
        #expect(await eventually { ends.count == 1 })
        player.seek(to: 1)
        player.play()
        #expect(await eventually { player.isPlaying && player.currentTime > 1.1 })
    }

    /// Dragged to the far right the chapter isn't over: the next one would start under the pointer.
    @Test func theEndWaitsWhileTheThumbIsHeld() async throws {
        let ends = Ends()
        let player = try await playing(ends)
        defer { player.stop() }
        player.drag(to: player.duration)
        #expect(await eventually { player.ranOut })
        #expect(ends.count == 0)
        #expect(player.isPlaying && player.goesOn)    // it goes on as it was when the thumb moves back
        player.drag(to: 1)
        #expect(await eventually { player.currentTime > 1.1 })
        player.release(at: 1.5)
        #expect(await eventually { player.currentTime > 1.6 && player.isPlaying })
        #expect(ends.count == 0)
    }

    @Test func letGoAtTheVeryEndTheAudioIsOver() async throws {
        let ends = Ends()
        let player = try await playing(ends)
        defer { player.stop() }
        player.drag(to: player.duration)
        #expect(await eventually { player.ranOut })
        player.release(at: player.duration)
        #expect(await eventually { ends.count == 1 })
        #expect(!player.isPlaying && player.currentTime == player.duration)
        try await Task.sleep(for: .milliseconds(300))
        #expect(ends.count == 1)
    }

    /// The thumb held still while the audio plays out, as a stream does (it moves only when let go).
    @Test(arguments: ["back", "at the end", "nowhere"])
    func theAudioRunsOutUnderAHeldThumb(_ letGo: String) async throws {
        let ends = Ends()
        let player = try await playing(ends)
        defer { player.stop() }
        player.hold()
        player.seek(to: player.duration - 0.4)
        #expect(await eventually { player.ranOut })
        #expect(ends.count == 0)
        switch letGo {
        case "back": player.release(at: 1)
        case "at the end": player.release(at: player.duration)
        default: player.release(at: nil)              // the drag was cancelled
        }
        if letGo == "back" {
            #expect(await eventually { player.isPlaying && player.currentTime > 1.1 && player.currentTime < LongSilence.half })
            #expect(ends.count == 0)
        } else {
            #expect(await eventually { ends.count == 1 })
        }
    }

    /// Paused, dragging to the end and letting go starts nothing.
    @Test func pausedTheEndIsOnlyAPlace() async throws {
        let ends = Ends()
        let player = try await playing(ends)
        defer { player.stop() }
        player.pause()
        player.drag(to: player.duration)
        player.release(at: player.duration)
        try await Task.sleep(for: .milliseconds(500))
        #expect(ends.count == 0 && !player.isPlaying)
    }

    /// AVPlayer takes a pause back for a moment while it is still starting: its clock then tells of the rate it had.
    @Test func aPauseStaysThoughTheClockSaysItPlays() async throws {
        let player = try await playing(Ends())
        defer { player.stop() }
        player.pause()
        player.tick(1, rate: 1)
        #expect(!player.isPlaying)
        player.play()
        player.tick(1, rate: 1)
        #expect(player.isPlaying)
    }

    /// Just after Play its rate may still read 0: a speed chosen then is heard as well as shown.
    @Test(arguments: [0.9, 1.1, 2])
    func aSpeedChosenAsItStartsIsHeard(_ rate: Float) async throws {
        let player = try await playing(Ends())
        defer { player.stop() }
        player.tick(1, rate: 0)
        player.rate = rate
        #expect(await eventually { player.isPlaying && player.player.rate == rate })
    }

    /// Paused in the last moment, the news of the end comes after the pause: the next chapter must not start.
    @Test func pausedAsItEndsTheAudioIsNotOver() async throws {
        let ends = Ends()
        let player = try await playing(ends)
        defer { player.stop() }
        player.seek(to: player.duration)
        player.pause()
        player.didEnd()
        #expect(ends.count == 0 && !player.isPlaying)
        player.play()
        #expect(await eventually { player.isPlaying && player.currentTime > 0.1 && player.currentTime < LongSilence.half })
        #expect(ends.count == 0)
    }

    /// Moved back, or played again, just as it ended: the news of the end comes after, and it plays on from there.
    @Test func movedBackAsItEndsTheAudioPlaysOn() async throws {
        let ends = Ends()
        let player = try await playing(ends)
        defer { player.stop() }
        player.seek(to: 1)
        player.player.pause()     // as AVPlayer does at the end
        player.didEnd()
        #expect(ends.count == 0)
        #expect(await eventually { player.isPlaying && player.currentTime > 1.1 && player.currentTime < LongSilence.half })
    }

    /// The same in its last moment, while AVPlayer's clock may still stand there: it goes to the new place once AVPlayer has got
    /// there. The next chapter must not start. Moved there twice: AVPlayer says at once that the first of them is over.
    @Test(arguments: [1, 2]) func movedBackInItsLastMomentTheAudioPlaysOn(times: Int) async throws {
        let ends = Ends()
        let player = try await playing(ends)
        defer { player.stop() }
        let last = player.duration - 0.5
        // So slowly that AVPlayer doesn't come to the end by itself as well before it has moved, which takes seconds on a busy
        // Mac: `didEnd()` here is the end's news, and a second one would count (`anEndThatComesAgainIsTheEnd`).
        player.rate = 0.01
        for _ in 0..<8 {
            player.pause()
            player.seek(to: last)
            try #require(await eventually { player.player.currentTime().seconds == last })
            player.play()
            for _ in 0..<times { player.seek(to: 1) }
            player.didEnd()
            #expect(ends.count == 0 && player.isPlaying)
        }
        player.rate = 1
        #expect(await eventually { player.isPlaying && player.currentTime > 1.1 && player.currentTime < LongSilence.half })
    }

    /// The app is busy from a jump into the chapter's last moments until its audio has run out: the news that AVPlayer got there
    /// and the news of the end, which comes only once, wait for it together. The book must go on.
    /// It keeps the main thread for one to two seconds, and every other test that needs it waits as long.
    @Test func anEndThatCameWhileTheAppWasBusyIsTheEnd() async throws {
        let ends = Ends()
        let player = try await playing(ends)
        defer { player.stop() }
        func isBusyUntilItRanOut() {
            let giveUp = Date.now + 5
            while player.player.currentTime().seconds < player.duration - 0.01, Date.now < giveUp { Thread.sleep(forTimeInterval: 0.01) }
            Thread.sleep(forTimeInterval: 0.1)
        }
        player.rate = 2
        try #require(await eventually { player.player.rate == 2 })
        player.seek(to: player.duration - 1.2)
        isBusyUntilItRanOut()
        #expect(await eventually { ends.count > 0 })   // on a slow Mac AVPlayer itself says it many seconds later
        #expect(ends.count == 1 && !player.isPlaying)
    }

    /// A file cut short ends before its length says: the first such end may be an old one, the next at that place is the end.
    @Test func anEndThatComesAgainIsTheEnd() async throws {
        let ends = Ends()
        let player = try await playing(ends)
        defer { player.stop() }
        func endsEarly() {
            player.seek(to: 1)
            player.player.pause()
            player.didEnd()
        }
        endsEarly()
        #expect(ends.count == 0 && player.isPlaying)
        endsEarly()
        #expect(ends.count == 1 && !player.isPlaying)
        player.play()             // again, and the first one may be old again
        endsEarly()
        #expect(ends.count == 1 && player.isPlaying)
    }

    /// AVPlayer may say late that it plays, but not for long: after that it has stopped, though it never left the place.
    @Test(arguments: ["Play", "the thumb let go"])
    func aStopWhereItStartedIsAStop(_ start: String) async throws {
        let player = try await playing(Ends())
        defer { player.stop() }
        if start == "Play" {
            player.pause()
            player.play()
        } else {
            player.drag(to: player.duration)
            try #require(await eventually { player.ranOut })
            player.release(at: 100)
        }
        player.player.pause()
        #expect(player.goesOn)
        #expect(await eventually(within: 3) { !player.goesOn })
    }

    /// What takes its place plays on when it was cut off, not when AVPlayer stopped by itself.
    @Test func whatFailsWasPlayingWhatStoppedWasNot() async throws {
        let player = try await playing(Ends())
        defer { player.stop() }
        try #require(await eventually { player.currentTime > 1.1 })   // well past its start
        #expect(player.goesOn)
        player.player.pause()
        #expect(!player.goesOn)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: player.player.currentItem)
        #expect(await eventually { !player.isPlaying && player.goesOn })
        player.pause()
        #expect(!player.goesOn)
    }

    /// Loaded paused over audio that plays, it is paused: AVPlayer would go on at the rate it had.
    @Test func newAudioLoadedPausedStaysSilent() async throws {
        let player = try await playing(Ends())
        defer { player.stop() }
        let file = tempDir().appending(path: "next.m4a")
        try LongSilence.audio.write(to: file)
        player.load(file: file, item: .take("t_2"), title: "", autoplay: false)
        #expect(!player.isPlaying)
        try #require(await eventually { player.duration > 0 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(!player.isPlaying && player.currentTime == 0)
    }

    /// What loads next isn't held by a thumb that was on the audio before it.
    @Test func newAudioIsNotHeld() async throws {
        let ends = Ends()
        let player = try await playing(ends)
        defer { player.stop() }
        player.hold()
        let file = tempDir().appending(path: "next.m4a")
        try LongSilence.audio.write(to: file)
        player.load(file: file, item: .take("t_2"), title: "")
        try #require(await eventually { player.duration > 0 && player.currentTime > 0.05 })
        player.seek(to: player.duration)
        #expect(await eventually { ends.count == 1 })
    }
}
