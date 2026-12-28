import AVFoundation
import Testing
@testable import LecternKit

/// The player with real (silent) audio: its end, and the end while the scrubber's thumb is held.
@Suite("Audio player")
@MainActor
struct AudioPlayerTests {
    /// A minute, so that it doesn't end by itself while other suites hold the main actor.
    private static let silence: Data = try! {
        let url = tempDir().appending(path: "silence.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480_000)!
        buffer.frameLength = 480_000
        buffer.floatChannelData![0].update(repeating: 0, count: 480_000)
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8_000,
                                                                   AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
            try file.write(from: buffer)
            file.close()
        }
        return try Data(contentsOf: url)
    }()

    @MainActor private final class Ends { var count = 0 }

    /// The silence, playing.
    private func playing(_ ends: Ends) async throws -> AudioPlayer {
        let file = tempDir().appending(path: "chapter.wav")
        try Self.silence.write(to: file)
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
        #expect(await eventually { player.isPlaying && player.currentTime > 0.1 && player.currentTime < 40 })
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
        #expect(player.isPlaying)                     // it goes on as it was when the thumb moves back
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
            #expect(await eventually { player.isPlaying && player.currentTime > 1.1 && player.currentTime < 40 })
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

    /// What loads next isn't held by a thumb that was on the audio before it.
    @Test func newAudioIsNotHeld() async throws {
        let ends = Ends()
        let player = try await playing(ends)
        defer { player.stop() }
        player.hold()
        let file = tempDir().appending(path: "next.wav")
        try Self.silence.write(to: file)
        player.load(file: file, item: .take("t_2"), title: "")
        try #require(await eventually { player.duration > 0 && player.currentTime > 0.05 })
        player.seek(to: player.duration)
        #expect(await eventually { ends.count == 1 })
    }
}
