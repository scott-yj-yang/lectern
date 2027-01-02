import Foundation
import MediaPlayer
import Testing
@testable import LecternKit

/// What Control Centre and the media keys see of the player, through a fake centre: the real one is the app's alone.
@Suite("Media keys and Control Centre", .sounding)
@MainActor
struct SystemPlaybackTests {
    private final class FakeCenter: NowPlayingCenter {
        var shown: [SystemNowPlaying?] = []
        var onCommand: (@MainActor (SystemCommand) -> Void)?
        var system: SystemPlayback?   // kept, as the app's delegate keeps its own
        func show(_ info: SystemNowPlaying?) { shown.append(info) }
        var last: SystemNowPlaying? { shown.last ?? nil }
    }

    /// The demo, watched. Nothing plays yet.
    private func watched() -> (AppState, FakeCenter, SystemPlayback) {
        let state = PreviewData.appState(tab: .chapters)
        let center = FakeCenter()
        let system = SystemPlayback(state: state, center: center)
        center.system = system
        system.start()
        return (state, center, system)
    }

    private func playChapter(_ state: AppState, at time: Double = 100) async {
        await state.playChapter(bookID: PreviewData.bookID, sectionID: "s05", title: "")
        state.player.seek(to: time)
    }

    private func readLive(_ state: AppState) async throws {
        await state.loadReader(bookID: PreviewData.bookID, sectionID: "s09")
        let document = try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s09"))
        await state.playReader(document, segment: 2, target: .sentence(5))
    }

    /// Lets the changes made so far reach the centre.
    private func settle() async { for _ in 0..<5 { try? await Task.sleep(for: .milliseconds(4)) } }

    // MARK: What it shows

    @Test func aChapter() async throws {
        let (state, center, _) = watched()
        #expect(center.shown.isEmpty)   // not even "nothing": another app may be playing
        await playChapter(state)
        state.player.rate = 1.25
        #expect(await eventually { center.last?.rate == 1.25 })
        let info = try #require(center.last)
        #expect(info.title == state.nowPlaying?.title && !info.title.isEmpty)
        #expect(info.book == "The Yosemite")
        #expect(info.duration == state.player.duration && info.elapsed == 100)
        #expect(info.isPlaying && !info.isLive)
        for command in [SystemCommand.pause, .toggle, .back, .ahead, .previous, .next, .move(to: 5)] { #expect(info.allows(command)) }
        #expect(!info.allows(.play))
    }

    @Test func aTake() async throws {
        let (state, center, _) = watched()
        state.player.showPreview(take: PreviewData.takes[2], at: 3, playing: false)
        #expect(await eventually { center.last != nil })
        let info = try #require(center.last)
        #expect(info.title == PreviewData.takes[2].displayName)
        #expect(info.book == "The Yosemite, take \(PreviewData.takes[2].number)")
        #expect(info.duration == PreviewData.takes[2].durationS && info.elapsed == 3)
        #expect(!info.isPlaying)
        for command in [SystemCommand.play, .toggle, .back, .ahead, .move(to: 1)] { #expect(info.allows(command)) }
        for command in [SystemCommand.pause, .previous, .next] { #expect(!info.allows(command)) }
    }

    /// Read live there is no length and nowhere to seek; previous and next are sentences, as in the player.
    @Test func aLiveChapter() async throws {
        let (state, center, _) = watched()
        try await readLive(state)
        #expect(await eventually { center.last?.isLive == true })
        let info = try #require(center.last)
        #expect(info.duration == nil && info.elapsed == 0 && info.isPlaying)
        for command in [SystemCommand.pause, .toggle, .previous, .next] { #expect(info.allows(command)) }
        for command in [SystemCommand.play, .back, .ahead, .move(to: 1)] { #expect(!info.allows(command)) }
    }

    @Test func whatIsLoadingCanBeCancelled() async throws {
        let (state, center, _) = watched()
        PreviewData.showLoading("s05", on: state)
        #expect(await eventually { center.last != nil })
        let info = try #require(center.last)
        #expect(info.isPlaying && info.duration == nil && info.elapsed == 0)
        #expect(info.allows(.pause) && info.allows(.toggle) && !info.allows(.play) && !info.allows(.ahead) && !info.allows(.move(to: 3)))
    }

    @Test func stoppingClearsIt() async {
        let (state, center, _) = watched()
        await playChapter(state)
        #expect(await eventually { center.last != nil })
        state.stopPlayback()
        #expect(await eventually { center.last == nil })
        await settle()
        #expect(center.shown.filter { $0 == nil }.count == 1)
    }

    // MARK: When it shows it

    /// The player's clock moves ten times a second; the system counts for itself between two updates.
    @Test func theClockMovingIsNoUpdate() async throws {
        let (state, center, system) = watched()
        let file = tempDir().appending(path: "chapter.m4a")
        try LongSilence.audio.write(to: file)
        defer { state.stopPlayback() }
        state.player.load(file: file, item: .chapter(bookID: PreviewData.bookID, sectionID: "s05"), title: "")
        try #require(await eventually { state.player.duration > 0 && state.player.currentTime > 0.3 })
        await settle()
        try #require(center.last?.duration == state.player.duration)
        let (looks, shown, time) = (system.looks, center.shown.count, state.player.currentTime)
        #expect(await eventually { state.player.currentTime > time + 0.6 })
        #expect(system.looks == looks)
        #expect(center.shown.count == shown)
    }

    /// A stream whose next piece is late: the system stops its clock while the audio waits, and hears where it is as it goes
    /// on (under a held thumb, once that is let go).
    @Test(arguments: [false, true])
    func aStreamThatWaitedIsOneUpdateAsItGoesOn(held: Bool) async throws {
        let (state, center, _) = watched()
        let (path, server, gate) = ("/studio/books/b_1/chapters/s01/audio", StubServer(), RequestGate())
        let (bytes, piece) = (await Task.detached { noiseThenSilence }.value, Int(RangePlan.streamChunk))   // half a second to write
        await server.on("GET \(path)", ranged: bytes, contentType: "audio/mp4")
        let client = APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()), transport: { request in
            let from = request.value(forHTTPHeaderField: "Range").flatMap { Int($0.split(whereSeparator: { "=-".contains($0) })[1]) } ?? 0
            if (piece..<bytes.count - piece).contains(from) { await gate.hold() }   // the file's index is at its end
            return try await server.handle(request)
        })
        let (asset, loader) = StreamingAudio.asset(path: path, client: client)
        defer { state.stopPlayback() }
        state.player.rate = 2
        state.player.load(asset: asset, retaining: loader, source: .stream(path: path),
                          item: .chapter(bookID: PreviewData.bookID, sectionID: "s05"), title: "")
        try #require(await eventually { state.player.currentTime > 0.3 && state.player.duration > 0 })   // its length is an update too
        // Where it stands says nothing: short of cores, the clock runs on past the audio (to 26 s, with four there) until
        // AVPlayer notices that it has run out.
        var stood = 0.0
        try #require(await eventually {
            stood = state.player.playbackTime()
            try? await Task.sleep(for: .milliseconds(300))
            return state.player.playbackTime() == stood && state.player.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        })
        try #require(await gate.held > 0 && state.player.isPlaying)
        #expect(await eventually { center.last?.isWaiting == true })
        #expect(center.last?.isPlaying == true && abs((center.last?.elapsed ?? -1) - stood) < 0.5)
        await settle()
        let shown = center.shown.count
        if held { state.player.hold() }
        await gate.open()
        if held {
            #expect(await eventually { state.player.currentTime > stood + 1 })
            #expect(center.shown.count == shown)
            state.player.release(at: nil)
        }
        try #require(await eventually { center.shown.count > shown })
        let info = try #require(center.last)
        #expect(info.isPlaying && info.elapsed >= stood && info.elapsed <= state.player.playbackTime())
        #expect(await eventually { state.player.currentTime > stood + 1 })
        #expect(center.shown.count == shown + 1)
        #expect(center.last?.isWaiting == false && center.last?.isPlaying == true)
    }

    @Test func eachChangeIsOneUpdate() async {
        let (state, center, _) = watched()
        await playChapter(state, at: 0)
        await settle()
        var count = center.shown.count
        func updates(_ change: () -> Void) async -> Int {
            change()
            await settle()
            defer { count = center.shown.count }
            return center.shown.count - count
        }
        #expect(await updates { state.player.seek(to: 200) } == 1)
        #expect(center.last?.elapsed == 200)
        #expect(await updates { state.player.seek(to: 200) } == 1)   // the audio may have moved on since
        #expect(await updates { state.player.rate = 1.5 } == 1)
        #expect(await updates { state.player.rate = 1.5 } == 0)
        #expect(await updates { state.player.pause() } == 1)
        #expect(center.last?.isPlaying == false)
        #expect(await updates { state.books[1].title += "!" } == 0)
        #expect(await updates { state.page = .library } == 0)
    }

    /// The thumb held in the scrubber moves the audio many times; the system hears of where it is let go.
    @Test func aDragIsOneUpdateAtItsEnd() async {
        let (state, center, _) = watched()
        await playChapter(state, at: 10)
        await settle()
        let count = center.shown.count
        for time in stride(from: 20.0, through: 60, by: 10) {
            state.player.drag(to: time)
            await settle()
        }
        #expect(center.shown.count == count)
        state.player.release(at: 60)
        await settle()
        #expect(center.shown.count == count + 1 && center.last?.elapsed == 60)
        state.player.drag(to: 90)
        state.player.release(at: nil)   // cancelled: the audio stays where the drag took it
        await settle()
        #expect(center.shown.count == count + 2 && center.last?.elapsed == 90)
    }

    // MARK: Commands

    @Test func theCommandsDoWhatThePlayersButtonsDo() async throws {
        let (state, center, _) = watched()
        await playChapter(state)
        let send = try #require(center.onCommand)
        send(.ahead)
        #expect(await eventually { state.player.currentTime == 115 })
        send(.back)
        #expect(await eventually { state.player.currentTime == 100 })
        send(.move(to: 42))
        #expect(await eventually { state.player.currentTime == 42 })
        send(.previous)   // well into it: starts it again
        #expect(await eventually { state.player.currentTime == 0 })
        send(.play)       // plays already
        await settle()
        #expect(state.player.isPlaying)
        send(.toggle)
        #expect(await eventually { !state.player.isPlaying })
        send(.pause)      // paused already
        await settle()
        #expect(!state.player.isPlaying)
        send(.next)
        #expect(await eventually { state.player.item?.chapter?.sectionID != "s05" })
    }

    /// Two presses that come together are one pause, not a pause and a play.
    @Test func pauseTwiceIsOnePause() async throws {
        let state = PreviewData.appState(tab: .chapters)
        let file = tempDir().appending(path: "chapter.m4a")
        try LongSilence.audio.write(to: file)
        defer { state.stopPlayback() }
        let center = FakeCenter(), system = SystemPlayback(state: state, center: center)
        system.start()
        state.player.load(file: file, item: .take("t_x"), title: "")
        let send = try #require(center.onCommand)
        send(.pause)
        send(.pause)
        await settle()
        #expect(!state.player.isPlaying)
        send(.play)
        send(.play)
        await settle()
        #expect(state.player.isPlaying)
    }

    @Test func readLiveNextIsASentence() async throws {
        let (state, center, _) = watched()
        try await readLive(state)
        let (piece, sentence) = (state.live?.current, state.live?.startSentence)
        let send = try #require(center.onCommand)
        send(.ahead)
        send(.move(to: 3))
        await settle()
        #expect(state.live?.current == piece && state.live?.startSentence == sentence)
        send(.next)
        #expect(await eventually { state.live?.current != piece || state.live?.startSentence != sentence })
        #expect(state.player.item == .live(bookID: PreviewData.bookID, sectionID: "s09"))
    }

    // MARK: The real centre's parts (the centre itself is the app's alone)

    /// The system may ask on any thread, and wants an answer at once.
    @Test func whatTheSystemHearsBack() async {
        let sent = Locked<[SystemCommand]>([])
        let relay = CommandRelay { command in sent.withLock { $0.append(command) } }
        func ask(_ command: SystemCommand) async -> MPRemoteCommandHandlerStatus {
            await Task.detached { relay.receive(command) }.value
        }
        #expect(await ask(.toggle) == .noActionableNowPlayingItem)
        relay.info = SystemNowPlaying(title: "T", book: "B", duration: 60, elapsed: 0, rate: 1, isPlaying: true, canSeek: true, hasNext: true)
        #expect(await ask(.play) == .commandFailed)
        #expect(await ask(.previous) == .commandFailed)
        #expect(await ask(.pause) == .success)
        #expect(await ask(.move(to: 7)) == .success)
        #expect(await eventually { sent.value == [.pause, .move(to: 7)] })
        relay.info = nil
        #expect(await ask(.pause) == .noActionableNowPlayingItem)
    }

    @Test func whatTheSystemIsTold() {
        var info = SystemNowPlaying(title: "T", book: "B", duration: 60, elapsed: 12, rate: 1.5, isPlaying: true, canSeek: true)
        let playing = MediaCenter.dictionary(info)
        #expect(playing[MPMediaItemPropertyTitle] as? String == "T")
        #expect(playing[MPMediaItemPropertyArtist] as? String == "B")
        #expect(playing[MPMediaItemPropertyPlaybackDuration] as? Double == 60)
        #expect(playing[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 12)
        #expect(playing[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.5)
        #expect(playing[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1.5)
        #expect(playing[MPNowPlayingInfoPropertyIsLiveStream] as? Bool == false)
        info.isWaiting = true
        let waiting = MediaCenter.dictionary(info)   // its clock stands still, and the speed chosen stays
        #expect(waiting[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
        #expect(waiting[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1.5)
        (info.isPlaying, info.isWaiting) = (false, false)
        #expect(MediaCenter.dictionary(info)[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
        info = SystemNowPlaying(title: "T", book: "B", duration: nil, elapsed: 0, rate: 1, isPlaying: true, isLive: true)
        let live = MediaCenter.dictionary(info)
        #expect(live[MPMediaItemPropertyPlaybackDuration] == nil && live[MPNowPlayingInfoPropertyElapsedPlaybackTime] == nil)
        #expect(live[MPNowPlayingInfoPropertyIsLiveStream] as? Bool == true)
    }

    /// Another copy may be playing on this Mac: only the app itself, opened or at login, takes the keys.
    @Test func onlyTheAppItselfTakesTheMediaKeys() {
        #expect(LaunchIntent.takesMediaKeys(arguments: ["/x/Lectern"], environment: [:]))
        #expect(LaunchIntent.takesMediaKeys(arguments: ["/x/Lectern", "--login"], environment: [:]))
        for flag in SecondLaunch.developmentFlags {
            #expect(!LaunchIntent.takesMediaKeys(arguments: ["/x/Lectern", flag, "/tmp/s"], environment: [:]))
        }
        #expect(!LaunchIntent.takesMediaKeys(arguments: ["/x/Lectern"], environment: ["XCODE_RUNNING_FOR_PREVIEWS": "1"]))
    }
}
