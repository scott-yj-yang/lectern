import AVFoundation
import Foundation
import Testing
@testable import LecternKit

@Suite("Streaming audio") struct StreamingAudioTests {
    /// AAC in an .m4a, written with AVAudioFile (no fixture file, no ffmpeg). The file is closed before it is read:
    /// AVAudioFile writes the moov atom on close, so reading it while open gives an unplayable file.
    private func m4a(seconds: Double = 2) throws -> Data {
        let url = tempDir().appending(path: "tone.m4a")
        let frames = AVAudioFrameCount(44_100 * seconds)
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                                                                  AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1])
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
            buffer.frameLength = frames
            for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = 0.2 * sin(Float(i) * 0.05) }
            try file.write(from: buffer)
            file.close()
        }
        return try Data(contentsOf: url)
    }

    @Test func streamURLsCarryNoKeyAndRoundTrip() {
        let url = StreamingAudio.url(forPath: "/studio/books/b_1/chapters/s01/audio")
        #expect(url.absoluteString == "lectern-stream://studio/studio/books/b_1/chapters/s01/audio")
        #expect(StreamingAudio.path(of: url) == "/studio/books/b_1/chapters/s01/audio")
    }

    @MainActor @Test func aStreamedChapterPlaysWithItsDuration() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_1/chapters/s01/audio", ranged: try m4a(), contentType: "audio/mp4")
        let (asset, loader) = StreamingAudio.asset(path: "/studio/books/b_1/chapters/s01/audio", client: remoteClient(server))
        let seconds = try await asset.load(.duration).seconds
        #expect(abs(seconds - 2.0) < 0.15)
        _ = loader
        let reqs = await server.requests
        #expect(!reqs.isEmpty && reqs.allSatisfy { $0.value(forHTTPHeaderField: "Range") != nil })
        #expect(reqs.allSatisfy { !($0.url?.absoluteString.contains("k-123") ?? true) })
    }

    @MainActor @Test func aStreamWhoseFileIsReplacedReportsTheChange() async throws {
        let server = StubServer(); let path = "/studio/books/b_1/chapters/s01/audio"
        let (two, three) = (try m4a(seconds: 2), try m4a(seconds: 3))
        await server.on("GET \(path)", ranged: two, contentType: "audio/mp4")
        await server.onRequest { server, _ in      // the 2nd request (the first data read, after info) sees a new file
            if server.calls("GET \(path)") == 2 { server.replaceRanged("GET \(path)", bytes: three) }
        }
        let changed = Locked(0)
        let (asset, loader) = StreamingAudio.asset(path: path, client: remoteClient(server)) { changed.withLock { $0 += 1 } }
        _ = try? await asset.load(.duration)
        _ = loader
        #expect(changed.value == 1)
    }

    /// After a change, a later request (here: a second asset on the same loader) fails at once: no second report, and
    /// no more bytes fetched, which could come from the other render.
    @MainActor @Test func requestsAfterAChangeFailWithoutReportingAgainOrFetching() async throws {
        let server = StubServer(); let path = "/studio/books/b_1/chapters/s01/audio"
        let (two, three) = (try m4a(seconds: 2), try m4a(seconds: 3))
        await server.on("GET \(path)", ranged: two, contentType: "audio/mp4")
        await server.onRequest { server, _ in
            if server.calls("GET \(path)") == 2 { server.replaceRanged("GET \(path)", bytes: three) }
        }
        let changed = Locked(0)
        let (asset, loader) = StreamingAudio.asset(path: path, client: remoteClient(server)) { changed.withLock { $0 += 1 } }
        _ = try? await asset.load(.duration)
        let fetched = await server.calls("GET \(path)")

        let streamLoader = try #require(loader as? StreamingResourceLoader)
        let again = AVURLAsset(url: StreamingAudio.url(forPath: path))
        again.resourceLoader.setDelegate(streamLoader, queue: streamLoader.queue)
        await #expect(throws: (any Error).self) { _ = try await again.load(.duration) }
        #expect(changed.value == 1)
        #expect(await server.calls("GET \(path)") == fetched)
    }

    /// The player keeps the stream's loader (the asset holds it weakly) until `stop()` or the next load.
    @MainActor @Test func thePlayerHoldsTheStreamUntilStopOrTheNextLoad() async throws {
        let server = StubServer(); let path = "/studio/takes/t_1/audio"
        let bytes = try m4a()
        await server.on("GET \(path)", ranged: bytes, contentType: "audio/mp4")
        let file = tempDir().appending(path: "take.m4a")
        try bytes.write(to: file)
        let player = AudioPlayer()
        weak var held: AnyObject?

        func stream() {
            let (asset, loader) = StreamingAudio.asset(path: path, client: remoteClient(server))
            held = loader
            player.load(asset: asset, retaining: loader, source: .stream(path: path), item: .take("t_1"), title: "Take 1",
                        autoplay: false)
        }

        stream()
        #expect(held != nil && player.source == .stream(path: path) && player.waveform.isEmpty)
        player.load(file: file, item: .take("t_1"), title: "Take 1", autoplay: false)
        #expect(await eventually { held == nil })
        #expect(player.source == .file(file))

        stream()
        #expect(held != nil)
        player.stop()
        #expect(await eventually { held == nil })
        #expect(player.source == nil)
    }
}
