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
    private let server = StubServer()
    /// How often the Studio was asked for the reading.
    private let asked = Locked(0)

    /// The chapter playing, with s02 after it. Its stream's own request for the reading waits for `check`, the reload's for
    /// `gate`, the fourth for `fourth`, and the one for s02 for `next`.
    private func streaming(_ check: RequestGate, _ gate: RequestGate, next: RequestGate? = nil,
                           fourth: RequestGate? = nil) async throws -> AppState {
        let (server, asked) = (server, asked)
        await server.on("GET \(Self.route)", ranged: LongSilence.audio, contentType: "audio/mp4")
        await server.on("GET \(Self.readingPath)", json: try PlaybackRoutingTests.json(Self.new))
        await server.on("GET /studio/books/b_1/sections/s02/reading",
                        json: try readingJSON("s02", "j_1").replacingOccurrences(of: "b_off1", with: "b_1"))
        await server.on("GET /studio/books/b_1/chapters/s02/audio", ranged: LongSilence.audio, contentType: "audio/mp4")
        let state = AppState(client: APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()),
                                               transport: { request in
                                                   if request.url?.path == Self.readingPath {
                                                       switch asked.withLock({ $0 += 1; return $0 }) {
                                                       case 1: await check.hold()
                                                       case 2: await gate.hold()
                                                       case 4: await fourth?.hold()
                                                       default: break
                                                       }
                                                   } else if request.url?.path.hasSuffix("/s02/reading") == true { await next?.hold() }
                                                   return try await server.handle(request)
                                               }), readerMemory: ReaderMemory(defaults: nil), offlineBase: tempDir())
        state.books = [offlineBook(id: "b_1", rendered: ["s01": "j_2", "s02": "j_1"])]
        state.readings["b_1/s01"] = Self.old
        await state.playReader(ReaderDocument(bookID: "b_1", reading: Self.old), at: 0)
        try #require(await eventually { await check.held == 1 && state.player.duration > 0 })
        return state
    }

    /// The same, seen to have changed: `gate` holds the new reading.
    private func reloading(_ gate: RequestGate, next: RequestGate? = nil, fourth: RequestGate? = nil,
                           paused: Bool = false) async throws -> AppState {
        let check = RequestGate()
        let state = try await streaming(check, gate, next: next, fourth: fourth)
        if paused { state.player.pause() }
        await check.open()
        try #require(await eventually { await gate.held == 1 })
        return state
    }

    /// The new render is loaded.
    private func reloaded(_ state: AppState) async -> Bool {
        await eventually { state.readerRender?.audio.jobId == "j_2" } && state.player.item == Self.item
    }

    /// The reload has its answer, and has done with it what it does.
    private func answered(_ state: AppState) async -> Bool {
        guard await eventually({ state.readings["b_1/s01"]?.audio?.jobId == "j_2" }) else { return false }
        for _ in 0..<20 { await Task.yield() }
        return true
    }

    @Test(arguments: ["the player", "the chapter's row"])
    func pausedMeanwhileItStaysPaused(_ button: String) async throws {
        let gate = RequestGate()
        let state = try await reloading(gate)
        defer { state.stopPlayback() }
        if button == "the player" { await state.togglePlayback() } else {
            await state.toggleChapter(bookID: "b_1", sectionID: "s01", title: "1")
        }
        #expect(!state.player.isPlaying)
        await gate.open()
        #expect(await reloaded(state))
        #expect(!state.player.isPlaying)
    }

    /// `late`: AVPlayer still says that it is paused when the new reading comes.
    @Test(arguments: [false, true])
    func playedMeanwhileItPlays(late: Bool) async throws {
        let gate = RequestGate()
        let state = try await reloading(gate, paused: true)
        defer { state.stopPlayback() }
        state.player.seek(to: 120)
        await state.togglePlayback()
        if late {
            state.player.player.pause()
            state.player.playedAt += .seconds(60)   // "just after Play" lasts a second, and a busy test run may take longer
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(asked.value == 2)   // one reload is enough
        await gate.open()
        #expect(await reloaded(state))
        #expect(state.player.isPlaying)
    }

    /// Moved to its second sentence, it goes on there, not where the change was seen.
    @Test(arguments: [false, true])
    func movedMeanwhileItGoesOnFromThere(paused: Bool) async throws {
        let gate = RequestGate()
        let state = try await reloading(gate, paused: paused)
        defer { state.stopPlayback() }
        state.player.seek(to: 120)
        await gate.open()
        #expect(await reloaded(state))
        #expect((150..<300).contains(state.player.currentTime))
        #expect(state.player.isPlaying == !paused)
    }

    @Test(arguments: [false, true])
    func anotherSpeedMeanwhileIsOnlyAnotherSpeed(paused: Bool) async throws {
        let gate = RequestGate()
        let state = try await reloading(gate, paused: paused)
        defer { state.stopPlayback() }
        state.player.rate = 1.5
        await gate.open()
        #expect(await reloaded(state))
        #expect(state.player.rate == 1.5 && state.player.isPlaying == !paused)
    }

    /// The old audio comes to its end meanwhile and the next chapter is on its way: that one plays.
    @Test func endedMeanwhileTheNextChapterComes() async throws {
        let gate = RequestGate(), next = RequestGate()
        let state = try await reloading(gate, next: next)
        defer { state.stopPlayback() }
        state.player.seek(to: state.player.duration)
        try #require(await eventually { await next.held == 1 })
        await gate.open()
        try #require(await answered(state))
        await next.open()
        #expect(await eventually { state.player.item == .chapter(bookID: "b_1", sectionID: "s02") && state.player.isPlaying })
    }

    /// The same with going on turned off: it stays over, with the next chapter offered, and Play starts the new render.
    @Test func endedMeanwhileItStaysOver() async throws {
        let gate = RequestGate()
        let state = try await reloading(gate)
        defer { state.stopPlayback() }
        state.setReaderContinues(false)
        state.player.seek(to: state.player.duration)
        try #require(await eventually { state.readerEnded == "b_1/s01" })
        await gate.open()
        try #require(await answered(state))
        let book = state.books[0]
        #expect(state.nextOffered(over: book.sections[0], in: book)?.id == "s02")
        #expect(!state.player.isPlaying && state.player.currentTime >= 600)
        await state.togglePlayback()
        #expect(await reloaded(state))
        #expect(state.player.isPlaying && state.player.currentTime < 150 && state.readerEnded == nil)
    }

    /// Well into the chapter, and back to its start: the new render from its start.
    @Test(arguments: ["previous", "the page"])
    func startedAgainMeanwhileTheNewOneStarts(_ button: String) async throws {
        let gate = RequestGate()
        let state = try await reloading(gate)
        defer { state.stopPlayback() }
        state.player.seek(to: 120)
        if button == "previous" { await state.playNeighbor(-1) } else {
            await state.playReader(ReaderDocument(bookID: "b_1", reading: Self.old), at: 0)
        }
        await gate.open()
        #expect(await reloaded(state))
        #expect(state.player.isPlaying && state.player.currentTime < 150)
    }

    /// AVPlayer stops without a pause, as it may when the output device goes: the new render doesn't start to talk.
    @Test func stoppedByItselfMeanwhileItStaysSilent() async throws {
        let gate = RequestGate()
        let state = try await reloading(gate)
        defer { state.stopPlayback() }
        try #require(await eventually { state.player.currentTime > 1.1 })   // well past its start
        state.player.player.pause()
        await gate.open()
        #expect(await reloaded(state))
        #expect(!state.player.isPlaying && state.player.player.rate == 0)
    }

    /// Another chapter was asked for when the change was seen, or before the new reading came, and then cancelled: the old
    /// stream has no more than its buffer, so what plays the chapter loads its new render.
    @Test(arguments: ["the player", "the chapter's row", "the page", "previous, then play"], ["before the change", "during the reload"])
    func calledOffItIsReloadedOncePlayed(_ button: String, _ asked: String) async throws {
        let (check, gate, next) = (RequestGate(), RequestGate(), RequestGate())
        let state = try await streaming(check, gate, next: next)
        defer { state.stopPlayback() }
        state.player.seek(to: 120)
        if asked == "during the reload" {
            await check.open()
            try #require(await eventually { await gate.held == 1 })
        }
        let other = Task { await state.playNeighbor(1) }
        try #require(await eventually { await next.held == 1 })
        await check.open()
        await gate.open()
        try #require(await eventually { state.staleRender?.isReloading == false })   // the change seen, its reload called off
        await state.togglePlayback()                    // cancels
        await next.open()
        await other.value
        #expect(state.player.item == Self.item && !state.player.isPlaying)
        switch button {
        case "the chapter's row": await state.toggleChapter(bookID: "b_1", sectionID: "s01", title: "1")
        case "the page": await state.playReader(ReaderDocument(bookID: "b_1", reading: Self.old), at: 120)
        case "the player": await state.togglePlayback()
        default:
            await state.playNeighbor(-1)
            await state.togglePlayback()
        }
        #expect(await reloaded(state))
        #expect(state.player.isPlaying)
        let place = state.player.currentTime
        #expect((button == "previous, then play" ? 0..<150 : 150..<300).contains(place), "at \(place)")
    }

    /// The reload called off by the next chapter, and that one cancelled.
    private func calledOff() async throws -> AppState {
        let gate = RequestGate(), next = RequestGate()
        let state = try await reloading(gate, next: next)
        let other = Task { await state.playNeighbor(1) }
        try #require(await eventually { await next.held == 1 })
        await gate.open()
        try #require(await answered(state))
        await state.togglePlayback()
        await next.open()
        await other.value
        return state
    }

    /// What plays instead has nothing to do with it: a chapter read live, paused and played.
    @Test func calledOffItLeavesWhatPlaysInstead() async throws {
        let state = try await calledOff()
        defer { state.stopPlayback() }
        let live = AudioPlayer.Item.live(bookID: "b_1", sectionID: "s03")
        state.player.beginLive(item: live, title: "")
        for _ in 0..<2 { await state.togglePlayback() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(state.player.item == live && state.player.isPlaying)
    }

    /// Its render is gone by the time it is to play: the player says so rather than emptying without a word.
    @Test(arguments: ["not rendered", "its files are missing"])
    func calledOffAndNoLongerRenderedItSaysSo(_ answer: String) async throws {
        let state = try await calledOff()
        defer { state.stopPlayback() }
        if answer == "not rendered" {
            await server.on("GET \(Self.readingPath)", json: #"{"section_id": "s01", "rendered": false, "segments": []}"#)
        } else {
            await server.on("GET \(Self.readingPath)", status: 409, json: #"{"error": {"message": "Its paragraphs are missing."}}"#)
        }
        await state.togglePlayback()
        #expect(await eventually(within: 5) { state.player.item == nil && state.alert != nil })
        #expect(state.alert == (answer == "not rendered" ? "This chapter's audio is no longer on the Studio." : "Its paragraphs are missing."))
    }

    /// Its new reading can't be had when it is to play: the player says so rather than staying silent.
    @Test func calledOffAndPlayedOfflineItSaysSo() async throws {
        let state = try await calledOff()
        defer { state.stopPlayback() }
        state.connection = .unreachable("lost")
        await state.togglePlayback()
        #expect(await eventually { state.player.item == nil && state.alert == AppState.notDownloaded })
    }

    /// Clicked in the text of its new render before the reload has its answer: that render is loaded once, where you clicked.
    @Test func itsNewRenderPlayedMeanwhileStaysWhereItIs() async throws {
        let gate = RequestGate()
        let state = try await reloading(gate)
        defer { state.stopPlayback() }
        await state.playReader(ReaderDocument(bookID: "b_1", reading: Self.new), at: 200)
        await gate.open()
        try #require(await answered(state))
        #expect(state.player.item == Self.item && state.player.isPlaying)
        #expect((200..<300).contains(state.player.currentTime))
    }

    /// Rendered twice while one reading was on its way: where you are is found in the text that plays, not in the first one's.
    @Test func ofTwoRendersMeanwhileTheOnePlayingCounts() async throws {
        let gate = RequestGate(), fourth = RequestGate()
        let state = try await reloading(gate, fourth: fourth)
        defer { state.stopPlayback() }
        let between = PlaybackRoutingTests.reading(jobID: "j_1b", starts: [0, 50, 100])
        await state.playReader(ReaderDocument(bookID: "b_1", reading: between), at: 60)   // its second sentence
        try #require(await eventually { await fourth.held == 1 })                         // changed as well, its reload asks
        await gate.open()
        try #require(await answered(state))
        await fourth.open()
        #expect(await reloaded(state))
        #expect((150..<300).contains(state.player.currentTime))
    }

    @Test func stoppedMeanwhileNothingComes() async throws {
        let gate = RequestGate()
        let state = try await reloading(gate)
        state.stopPlayback()
        await gate.open()
        #expect(await answered(state))
        #expect(state.player.item == nil && !state.player.isPlaying && state.alert == nil)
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

    // MARK: On the Studio's own Mac

    /// The chapter's file is replaced in place, which nobody tells the player: the render's own event does. Paused, the
    /// new one comes with the next Play, wherever it is pressed; playing, it goes on in it at once.
    @Test(arguments: ["the player", "the chapter's row", "nothing"])
    func renderedAgainHereTheNewOnePlays(_ button: String) async throws {
        let file = tempDir().appending(path: "01.m4a")
        try LongSilence.audio.write(to: file)
        func reading(_ reading: SectionReading) async throws {
            var here = reading
            here.audio?.file = file.path
            await server.on("GET \(Self.readingPath)", json: try PlaybackRoutingTests.json(here))
        }
        func job(_ status: JobStatus, _ chapter: ChapterStatus) -> JobSummary {
            JobSummary(id: "j_2", kind: .render, bookId: "b_1", bookTitle: "B", author: nil, status: status, phase: .narrate, phases: [:],
                       progress: 0, createdAt: 1, chapters: [ChapterProgress(sectionId: "s01", title: "1", status: chapter, progress: 0, durationS: nil)])
        }
        let state = AppState(client: localClient(server), readerMemory: ReaderMemory(defaults: nil))
        defer { state.stopPlayback() }
        state.books = [offlineBook(id: "b_1", rendered: ["s01": "j_1"])]
        try await reading(Self.old)
        await state.playChapter(bookID: "b_1", sectionID: "s01", title: "1")
        try #require(state.readerRender?.audio.jobId == "j_1" && state.player.source == .file(URL(fileURLWithPath: file.path)))
        state.player.seek(to: 120)                          // its second sentence
        if button != "nothing" { state.player.pause() }

        state.merge(job(.running, .running))
        try LongSilence.audio.write(to: file, options: .atomic)
        try await reading(Self.new)
        state.merge(job(.running, .done))
        try #require(await answered(state))
        if button != "nothing" {
            #expect(!state.player.isPlaying && state.readerRender?.audio.jobId == "j_1")   // it waits for you
            if button == "the player" { await state.togglePlayback() } else {
                await state.toggleChapter(bookID: "b_1", sectionID: "s01", title: "1")
            }
        }
        #expect(await reloaded(state))
        #expect(state.player.isPlaying)
        #expect((150..<300).contains(state.player.currentTime))
    }
}
