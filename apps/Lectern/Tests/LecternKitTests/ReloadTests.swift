import Foundation
import Testing
@testable import LecternKit

/// Where the bytes asked for begin.
private func rangeStart(_ request: URLRequest) -> Int {
    request.value(forHTTPHeaderField: "Range").flatMap { Int($0.split(whereSeparator: { "=-".contains($0) })[1]) } ?? 0
}

private extension AppState {
    var isUnreachable: Bool { if case .unreachable = connection { true } else { false } }
}

/// A chapter streams and the Studio has rendered it again: until the new reading is here the old audio sounds on, and what
/// you press in that time counts.
@Suite("Reloading a changed chapter", .sounding)
@MainActor
struct ReloadTests {
    private nonisolated static let route = "/studio/books/b_1/chapters/s01/audio", readingPath = "/studio/books/b_1/sections/s01/reading"
    private static let item = AudioPlayer.Item.chapter(bookID: "b_1", sectionID: "s01")
    private static let old = PlaybackRoutingTests.reading(jobID: "j_1", starts: [0, 100, 200])
    private static let new = PlaybackRoutingTests.reading(jobID: "j_2", starts: [0, 150, 300])
    private let server = StubServer()
    /// The chapter's file, on the Studio's own Mac.
    private let file = tempDir().appending(path: "01.m4a")
    /// How often the Studio was asked for the reading.
    private let asked = Locked(0)

    /// The chapter playing, with s02 after it. Its stream's own request for the reading waits for `check`, the reload's for
    /// `gate`, the fourth for `fourth`, and the one for s02 for `next`. `late`: holds the audio but its first piece and its
    /// last, where the file's index is.
    private func streaming(_ check: RequestGate, _ gate: RequestGate, next: RequestGate? = nil, fourth: RequestGate? = nil,
                           _ old: SectionReading = old, audio: Data = LongSilence.audio, late: RequestGate? = nil) async throws -> AppState {
        let (server, asked, piece) = (server, asked, Int(RangePlan.streamChunk))
        let rest = piece..<max(piece, audio.count - piece)
        await server.on("GET \(Self.route)", ranged: audio, contentType: "audio/mp4")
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
                                                   if let late, request.url?.path == Self.route, rest.contains(rangeStart(request)) { await late.hold() }
                                                   return try await server.handle(request)
                                               }), readerMemory: ReaderMemory(defaults: nil), offlineBase: tempDir())
        state.books = [offlineBook(id: "b_1", rendered: ["s01": "j_2", "s02": "j_1"])]
        state.readings["b_1/s01"] = old
        await state.playReader(ReaderDocument(bookID: "b_1", reading: old), at: 0)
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

    /// It plays, or with `playing` false is paused. The app knows at once which it is meant to do. Paused and played again,
    /// AVPlayer can read a rate of 0 for a moment (seen in GitHub's logs), and a tick of the clock just then says paused.
    private func plays(_ state: AppState, _ playing: Bool = true) async -> Bool {
        guard state.player.isMeantToPlay == playing else { return false }
        return await eventually { state.player.isPlaying == playing }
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
        #expect(await plays(state))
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
        #expect(await plays(state, !paused))
    }

    @Test(arguments: [false, true])
    func anotherSpeedMeanwhileIsOnlyAnotherSpeed(paused: Bool) async throws {
        let gate = RequestGate()
        let state = try await reloading(gate, paused: paused)
        defer { state.stopPlayback() }
        state.player.rate = 1.5
        await gate.open()
        #expect(await reloaded(state))
        #expect(await plays(state, !paused))
        #expect(state.player.rate == 1.5)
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
        #expect(await plays(state))
        #expect(state.player.currentTime < 150 && state.readerEnded == nil)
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
        #expect(await plays(state))
        #expect(state.player.currentTime < 150)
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
        #expect(await plays(state))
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

    /// Nobody answers, and the old stream has no more than its buffer: once that is played, the chapter says so rather than
    /// staying silent, and keeps its place. The next Play once the Studio is back goes on there in the new render.
    @Test(arguments: ["played on", "played again"], ["the rest never comes", "the rest fails"])
    func unansweredAndPlayedOutItSaysSo(_ how: String, _ rest: String) async throws {
        let (check, gate, late, noise) = (RequestGate(), RequestGate(), RequestGate(), await Task.detached { noiseThenSilence }.value)
        // Its second sentence begins in the noise, of which only the first four seconds come.
        let old = PlaybackRoutingTests.reading(jobID: "j_1", starts: [0, 1, 200])
        let state = try await streaming(check, gate, old, audio: noise, late: late)
        defer { state.stopPlayback() }
        state.player.rate = 2
        state.player.seek(to: 2)
        if how == "played again" { state.player.pause() }
        await check.open()
        try #require(await eventually { await gate.held == 1 })
        await server.failAll(URLError(.cannotConnectToHost))
        await gate.open()
        try #require(await eventually { state.staleRender?.isReloading == false })
        if how == "played again" { await state.togglePlayback() }
        #expect(state.player.isPlaying && state.alert == nil)
        if rest == "the rest fails" { await late.open() }
        #expect(await eventually { state.alert == AppState.notDownloaded })
        #expect(state.player.item == Self.item && !state.player.isPlaying && state.playButton == .paused)
        #expect((2..<200).contains(state.player.currentTime))
        await late.open()
        await server.recover()
        state.handle(.connection(.live))
        await state.togglePlayback()
        #expect(await reloaded(state))
        #expect(await plays(state))
        #expect((150..<300).contains(state.player.currentTime))
    }

    /// The Studio is gone as the change is seen: the old audio plays on, or stays paused, where it is, and nobody says that
    /// it is gone. The next Play once the Studio is back loads the new render.
    @Test(arguments: [false, true])
    func unansweredItGoesOnInTheOldOne(paused: Bool) async throws {
        let gate = RequestGate()
        let state = try await reloading(gate, paused: paused)
        defer { state.stopPlayback() }
        state.player.seek(to: 120)
        await server.failAll(URLError(.cannotConnectToHost))
        await gate.open()
        try #require(await eventually { state.staleRender?.isReloading != true && state.isOffline })
        #expect(state.player.item == Self.item && state.player.isPlaying == !paused)
        #expect((120..<200).contains(state.player.currentTime))
        #expect(state.readings["b_1/s01"]?.isPlayable == true && state.readingProblems["b_1/s01"] == nil)
        #expect(state.alert == nil)
        await server.recover()
        state.handle(.connection(.live))
        if !paused { await state.togglePlayback() }
        await state.togglePlayback()
        #expect(await reloaded(state))
        #expect(await plays(state))
        #expect((150..<300).contains(state.player.currentTime))
    }

    /// The Studio is back after that: the chapter's page has its new reading by itself, also when it was opened again
    /// meanwhile and had nothing to show. Playing, the chapter goes on in the new render; paused, once it is played.
    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func unansweredItsPageComesBackWithTheStudio(paused: Bool, openedMeanwhile: Bool) async throws {
        let gate = RequestGate()
        let state = try await reloading(gate, paused: paused)
        defer { state.stopPlayback() }
        state.player.seek(to: 120)
        await server.failAll(URLError(.cannotConnectToHost))
        await gate.open()
        try #require(await eventually { state.staleRender?.isReloading != true && state.isOffline })
        if openedMeanwhile {
            await state.openReaderSection("s02", bookID: "b_1")
            await state.openReaderSection("s01", bookID: "b_1")
            #expect(state.readings["b_1/s01"]?.isPlayable == false && state.readingProblems["b_1/s01"] == AppState.notDownloaded)
        }
        #expect(state.player.item == Self.item && state.player.isPlaying == !paused)
        await server.recover()
        state.handle(.connection(.live))
        #expect(await eventually(within: 20) { state.readings["b_1/s01"]?.audio?.jobId == "j_2" })
        #expect(state.readingProblems["b_1/s01"] == nil && state.alert == nil)
        if paused {
            #expect(state.readerRender?.audio.jobId == "j_1" && !state.player.isPlaying && state.player.currentTime == 120)
            await state.togglePlayback()
        }
        #expect(await reloaded(state))
        #expect(await plays(state))
        #expect((150..<300).contains(state.player.currentTime))
    }

    /// Moved while paused to where nothing of the old stream has come: it says nothing until it is played, and then stays
    /// there. (AVPlayer says that it plays.)
    @Test func unansweredWithNothingToPlayThereItSaysSoOncePlayed() async throws {
        // In the middle of the noise (14 s): its first four seconds come (`late`), and its last three with the silence after it.
        let place = 8.0
        let (check, gate, late, noise) = (RequestGate(), RequestGate(), RequestGate(), await Task.detached { noiseThenSilence }.value)
        let state = try await streaming(check, gate, audio: noise, late: late)
        defer { state.stopPlayback() }
        state.player.pause()
        state.player.seek(to: place)
        await check.open()
        try #require(await eventually { await gate.held == 1 })
        await server.failAll(URLError(.cannotConnectToHost))
        await gate.open()
        try #require(await eventually { state.staleRender?.isReloading == false })
        try await Task.sleep(for: .seconds(2.5))   // longer than the old stream is watched for
        let loaded = state.player.player.currentItem?.loadedTimeRanges.map(\.timeRangeValue) ?? []
        try #require(!loaded.contains { $0.duration.seconds > 0 && $0.end.seconds > place }, "Something has come: \(loaded)")
        #expect(state.player.item == Self.item && !state.player.isPlaying && state.alert == nil)
        await state.togglePlayback()
        #expect(await eventually { state.alert == AppState.notDownloaded })
        #expect(state.player.item == Self.item && !state.player.isPlaying && state.player.currentTime == place, "at \(state.player.currentTime)")
        await late.open()
    }

    /// Clicked in the text of its new render before the reload has its answer: that render is loaded once, where you clicked.
    @Test func itsNewRenderPlayedMeanwhileStaysWhereItIs() async throws {
        let gate = RequestGate()
        let state = try await reloading(gate)
        defer { state.stopPlayback() }
        await state.playReader(ReaderDocument(bookID: "b_1", reading: Self.new), at: 200)
        await gate.open()
        try #require(await answered(state))
        #expect(await plays(state))
        #expect(state.player.item == Self.item)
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
        let (server, gate) = (StubServer(), RequestGate())
        await server.on("GET \(Self.route)", ranged: try m4a(seconds: 2, amplitude: 0), contentType: "audio/mp4")
        await server.on("GET \(Self.readingPath)", json: try PlaybackRoutingTests.json(Self.new))
        await server.onRequest { server, _ in
            if server.calls("GET \(Self.route)") == 2 { server.replaceRanged("GET \(Self.route)", bytes: LongSilence.audio) }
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
        let state = try await renderedAgainHere(paused: button != "nothing")
        defer { state.stopPlayback() }
        if button != "nothing" {
            #expect(!state.player.isPlaying && state.readerRender?.audio.jobId == "j_1")   // it waits for you
            if button == "the player" { await state.togglePlayback() } else {
                await state.toggleChapter(bookID: "b_1", sectionID: "s01", title: "1")
            }
        }
        #expect(await reloaded(state))
        #expect(await plays(state))
        #expect((150..<300).contains(state.player.currentTime))
    }

    /// Paused in its second sentence, the page has the new render's times by now, the player the old one's: 120 s is the
    /// first sentence there.
    @Test func pausedInTheOldRenderItsSentenceStaysMarked() async throws {
        let state = try await renderedAgainHere(paused: true)
        defer { state.stopPlayback() }
        let page = try #require(state.readerDocument(bookID: "b_1", sectionID: "s01"))
        #expect(page.audio?.jobId == "j_2" && state.player.currentTime == 120)
        #expect(state.readerCursor(for: page)?.sentence == SentenceRef(segment: 0, sentence: 1))
        await state.togglePlayback()
        try #require(await reloaded(state))
        #expect(state.readerCursor(for: page)?.sentence == SentenceRef(segment: 0, sentence: 1))   // now by its own times
    }

    /// Its text couldn't be had, so its file plays alone. Rendered again, the new one comes all the same: now, or with the
    /// next Play, at the sentence as far into it as the old one had come (half of it: the second one).
    @Test(arguments: [false, true], ["its paragraphs are gone", "an error"])
    func aFileWithoutItsTextMakesWayToo(paused: Bool, _ why: String) async throws {
        let state = try await renderedAgainHere(paused: paused, without: why)
        defer { state.stopPlayback() }
        if paused {
            try #require(await eventually { state.readings["b_1/s01"]?.audio?.jobId == "j_2" })
            #expect(!state.player.isPlaying && state.player.currentTime == LongSilence.half)
            await state.togglePlayback()
        }
        #expect(await reloaded(state))
        #expect(state.player.isPlaying && state.alert == nil)
        #expect((150..<300).contains(state.player.currentTime))
    }

    /// Until then its times say nothing of the file that plays: the page marks no sentence rather than a wrong one. Those of
    /// the render that plays do, once the text is there.
    @Test func aFileWithoutItsTextMarksOnlyItsOwnSentences() async throws {
        let state = try await renderedAgainHere(paused: true, without: "its paragraphs are gone")
        defer { state.stopPlayback() }
        try #require(await eventually { state.readings["b_1/s01"]?.audio?.jobId == "j_2" })
        #expect(state.readerCursor(for: ReaderDocument(bookID: "b_1", reading: Self.new)) == nil)
        #expect(state.readerCursor(for: ReaderDocument(bookID: "b_1", reading: Self.old))?.sentence == SentenceRef(segment: 0, sentence: 2))
    }

    /// Nobody answers as ▶ is pressed: the old file plays, and the next ▶ asks again.
    @Test(arguments: ["no answer", "an error"])
    func unansweredHereTheOldOnePlays(_ what: String) async throws {
        let state = try await renderedAgainHere(paused: true)
        defer { state.stopPlayback() }
        if what == "an error" {
            await server.on("GET \(Self.readingPath)", status: 500, json: #"{"error": {"message": "It broke."}}"#)
        } else {
            await server.failAll(URLError(.cannotConnectToHost))
        }
        await state.togglePlayback()
        try #require(await eventually { state.staleRender?.isReloading == false && (what == "an error" ? state.alert != nil : state.isUnreachable) })
        #expect(state.player.item == Self.item && state.player.isPlaying && state.readerRender?.audio.jobId == "j_1")
        #expect((120..<200).contains(state.player.currentTime))
        #expect(state.readings["b_1/s01"]?.isPlayable == true)
        #expect(state.alert == (what == "an error" ? "It broke." : nil))
        await state.togglePlayback()
        #expect(!state.player.isPlaying)
        await server.recover()
        try await served(Self.new)
        await state.togglePlayback()
        #expect(await reloaded(state))
        #expect(await plays(state))
        #expect((150..<300).contains(state.player.currentTime))
    }

    /// The service here was stopped when the new one should have come: back while the old one plays, it comes without another
    /// ▶. `missed`: what nobody answered.
    @Test(arguments: ["the reload", "the render's end"])
    func theServiceBackTheNewOneComes(_ missed: String) async throws {
        let state = try await playsHere(paused: missed == "the reload")
        defer { state.stopPlayback() }
        if missed == "the reload" {
            try await renderAgain(state)
            try #require(await answered(state))
            await server.failAll(URLError(.cannotConnectToHost))
            await state.togglePlayback()
            try #require(await eventually { state.staleRender?.isReloading == false && state.isUnreachable })
        } else {
            await server.failAll(URLError(.cannotConnectToHost))
            try await renderAgain(state)
            try #require(await eventually { state.isUnreachable })
        }
        #expect(state.player.item == Self.item && state.player.isPlaying && state.readerRender?.audio.jobId == "j_1")
        await server.recover()
        state.handle(.connection(.live))
        #expect(await reloaded(state))
        #expect(state.player.isPlaying && (150..<300).contains(state.player.currentTime))
    }

    private func served(_ reading: SectionReading) async throws {
        var here = reading
        here.audio?.file = file.path
        await server.on("GET \(Self.readingPath)", json: try PlaybackRoutingTests.json(here))
    }

    /// The chapter plays from its file on this Mac, or is paused, at 120 s, in its second sentence, and is rendered again.
    /// `without`: why its reading can't be had; its file plays alone then, half of it.
    private func renderedAgainHere(paused: Bool, without why: String? = nil) async throws -> AppState {
        let state = try await playsHere(paused: paused, without: why)
        try await renderAgain(state)
        try #require(await answered(state))
        return state
    }

    private func playsHere(paused: Bool, without why: String? = nil) async throws -> AppState {
        try LongSilence.audio.write(to: file)
        let state = AppState(client: localClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.books = [offlineBook(id: "b_1", rendered: ["s01": "j_1"])]
        await server.on("GET /studio/books/b_1", json: try jsonText(state.books[0]))   // read again at a render's end
        if let why {
            await server.on("GET \(Self.readingPath)", status: why == "an error" ? 500 : 409, json: #"{"error": {"message": "Gone."}}"#)
            await server.on("GET \(Self.route)", bytes: LongSilence.audio, contentType: "audio/mp4")
        } else { try await served(Self.old) }
        await state.playChapter(bookID: "b_1", sectionID: "s01", title: "1")
        if why == nil {
            try #require(state.readerRender?.audio.jobId == "j_1" && state.player.source == .file(URL(fileURLWithPath: file.path)))
        }
        try #require(await eventually { state.player.duration > 0 && state.player.isPlaying })
        state.player.seek(to: why == nil ? 120 : LongSilence.half)
        if paused { state.player.pause() }
        return state
    }

    private func renderAgain(_ state: AppState) async throws {
        func job(_ status: JobStatus, _ chapter: ChapterStatus) -> JobSummary {
            JobSummary(id: "j_2", kind: .render, bookId: "b_1", bookTitle: "B", author: nil, status: status, phase: .narrate, phases: [:],
                       progress: 0, createdAt: 1, chapters: [ChapterProgress(sectionId: "s01", title: "1", status: chapter, progress: 0, durationS: nil)])
        }
        state.merge(job(.running, .running))
        try LongSilence.audio.write(to: file, options: .atomic)
        try await served(Self.new)
        state.merge(job(.running, .done))
    }
}
