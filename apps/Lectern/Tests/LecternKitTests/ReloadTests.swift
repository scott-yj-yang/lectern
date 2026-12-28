import Foundation
import Testing
@testable import LecternKit

/// A chapter streams and the Studio has rendered it again: until the new reading is here the old audio sounds on, and what
/// you press in that time counts.
@Suite("Reloading a changed chapter")
@MainActor
struct ReloadTests {
    private nonisolated static let route = "/studio/books/b_1/chapters/s01/audio", readingPath = "/studio/books/b_1/sections/s01/reading"
    private static let item = AudioPlayer.Item.chapter(bookID: "b_1", sectionID: "s01")
    private static let old = PlaybackRoutingTests.reading(jobID: "j_1", starts: [0, 100, 200])
    private static let new = PlaybackRoutingTests.reading(jobID: "j_2", starts: [0, 150, 300])

    /// The chapter playing, seen to have changed; `gate` holds the reload's request for the new reading (the first one is
    /// the stream's own check, the third the new stream's), `next` the one for the chapter after it.
    private func reloading(_ gate: RequestGate, next: RequestGate? = nil, paused: Bool = false) async throws -> (AppState, StubServer) {
        let (server, asked, check) = (StubServer(), Locked(0), RequestGate())
        await server.on("GET \(Self.route)", ranged: LongSilence.audio, contentType: "audio/mp4")
        await server.on("GET \(Self.readingPath)", json: try PlaybackRoutingTests.json(Self.new))
        let state = AppState(client: APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()),
                                               transport: { request in
                                                   if request.url?.path == Self.readingPath {
                                                       switch asked.withLock({ $0 += 1; return $0 }) {
                                                       case 1: await check.hold()
                                                       case 2: await gate.hold()
                                                       default: break
                                                       }
                                                   } else if request.url?.path.hasSuffix("/s02/reading") == true { await next?.hold() }
                                                   return try await server.handle(request)
                                               }), readerMemory: ReaderMemory(defaults: nil))
        state.readings["b_1/s01"] = Self.old
        await state.playReader(ReaderDocument(bookID: "b_1", reading: Self.old), at: 0)
        try #require(await eventually { await check.held == 1 })
        if paused { state.player.pause() }
        await check.open()
        try #require(await eventually { await gate.held == 1 })
        return (state, server)
    }

    /// The new render is loaded: its stream asks too.
    private func reloaded(_ state: AppState, _ server: StubServer) async -> Bool {
        await eventually { await server.calls("GET \(Self.readingPath)") == 3 }
            && state.player.item == Self.item && state.readings["b_1/s01"]?.audio?.jobId == "j_2"
    }

    @Test(arguments: ["the player", "the chapter's row"])
    func pausedMeanwhileItStaysPaused(_ button: String) async throws {
        let gate = RequestGate()
        let (state, server) = try await reloading(gate)
        defer { state.stopPlayback() }
        if button == "the player" { await state.togglePlayback() } else {
            await state.toggleChapter(bookID: "b_1", sectionID: "s01", title: "1")
        }
        #expect(!state.player.isPlaying)
        await gate.open()
        #expect(await reloaded(state, server))
        #expect(!state.player.isPlaying)
    }

    @Test func playedMeanwhileItPlays() async throws {
        let gate = RequestGate()
        let (state, server) = try await reloading(gate, paused: true)
        defer { state.stopPlayback() }
        await state.togglePlayback()
        await gate.open()
        #expect(await reloaded(state, server))
        #expect(state.player.isPlaying)
    }

    /// Moved to its second sentence, it goes on there, not where the change was seen.
    @Test(arguments: [false, true])
    func movedMeanwhileItGoesOnFromThere(paused: Bool) async throws {
        let gate = RequestGate()
        let (state, server) = try await reloading(gate, paused: paused)
        defer { state.stopPlayback() }
        state.player.seek(to: 120)
        await gate.open()
        #expect(await reloaded(state, server))
        #expect((150..<300).contains(state.player.currentTime))
        #expect(state.player.isPlaying == !paused)
    }

    @Test(arguments: [false, true])
    func anotherSpeedMeanwhileIsOnlyAnotherSpeed(paused: Bool) async throws {
        let gate = RequestGate()
        let (state, server) = try await reloading(gate, paused: paused)
        defer { state.stopPlayback() }
        state.player.rate = 1.5
        await gate.open()
        #expect(await reloaded(state, server))
        #expect(state.player.rate == 1.5 && state.player.isPlaying == !paused)
    }

    /// The old audio comes to its end meanwhile and the next chapter is on its way: that one plays.
    @Test func endedMeanwhileTheNextChapterComes() async throws {
        let gate = RequestGate(), next = RequestGate()
        let (state, server) = try await reloading(gate, next: next)
        defer { state.stopPlayback() }
        state.books = [offlineBook(id: "b_1", rendered: ["s01": "j_2", "s02": "j_1"])]
        await server.on("GET /studio/books/b_1/sections/s02/reading",
                        json: try readingJSON("s02", "j_1").replacingOccurrences(of: "b_off1", with: "b_1"))
        await server.on("GET /studio/books/b_1/chapters/s02/audio", ranged: LongSilence.audio, contentType: "audio/mp4")
        state.player.didEnd()
        try #require(await eventually { await next.held == 1 })
        await gate.open()
        try #require(await eventually { state.readings["b_1/s01"] != nil })
        for _ in 0..<20 { await Task.yield() }
        await next.open()
        #expect(await eventually { state.player.item == .chapter(bookID: "b_1", sectionID: "s02") && state.player.isPlaying })
    }

    @Test func stoppedMeanwhileNothingComes() async throws {
        let gate = RequestGate()
        let (state, server) = try await reloading(gate)
        state.stopPlayback()
        await gate.open()
        #expect(await eventually { state.readings["b_1/s01"] != nil })
        try await Task.sleep(for: .milliseconds(50))
        #expect(state.player.item == nil && !state.player.isPlaying && state.alert == nil)
        #expect(await server.calls("GET \(Self.readingPath)") == 2)
    }

    /// Its stream cut off by the change before the new reading is here: nobody paused it, so it plays on.
    @Test func cutOffMeanwhileItPlaysOn() async throws {
        let (server, gate, longer) = (StubServer(), RequestGate(), try m4a(seconds: 3, amplitude: 0))
        await server.on("GET \(Self.route)", ranged: try m4a(seconds: 2, amplitude: 0), contentType: "audio/mp4")
        await server.on("GET \(Self.readingPath)", json: try PlaybackRoutingTests.json(Self.new))
        await server.onRequest { server, _ in
            if server.calls("GET \(Self.route)") == 2 { server.replaceRanged("GET \(Self.route)", bytes: longer) }
        }
        let state = AppState(client: gatedClient(server, holding: Self.readingPath, gate: gate), readerMemory: ReaderMemory(defaults: nil))
        defer { state.stopPlayback() }
        state.readings["b_1/s01"] = Self.old
        await state.playReader(ReaderDocument(bookID: "b_1", reading: Self.old), at: 0)
        try #require(await eventually { !state.player.isPlaying })
        let calls = await server.calls("GET \(Self.route)")
        await gate.open()
        #expect(await eventually { await server.calls("GET \(Self.route)") > calls && state.player.isPlaying })
        #expect(state.player.item == Self.item && state.alert == nil)
    }
}
