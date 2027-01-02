import Foundation
import Observation
import Testing
@testable import LecternKit

/// The persistent player's model: what is playing, whatever page or book shows, and the actions the bar, the menus
/// and the media keys call.
@Suite("Now playing", .sounding)
@MainActor
struct NowPlayingTests {

    // MARK: Helpers

    /// "The Yosemite" (b_off1, s01–s03, all rendered) and another book, which is the selected one.
    private static func books(rendered: [String] = ["s01", "s02", "s03"]) -> [Book] {
        var yosemite = offlineBook(rendered: Dictionary(uniqueKeysWithValues: rendered.map { ($0, "j_1") }))
        yosemite.title = "The Yosemite"
        var other = offlineBook(id: "b_other", rendered: ["s01": "j_9"])
        other.title = "Other"
        return [yosemite, other]
    }

    private static func take(_ id: String = "t_4", book: String = "b_off1", number: Int = 4, name: String? = nil) throws -> Take {
        var take = try decodeFixture(Take.self, "take")
        take.id = id
        take.bookId = book
        take.number = number
        take.name = name
        take.audioUrl = "/studio/takes/\(id)/audio"
        return take
    }

    private static func state(_ client: APIClient) -> AppState {
        let state = AppState(client: client, gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        state.books = books()
        state.selectedBookID = "b_other"
        return state
    }

    /// The Studio's readings and audio for b_off1.
    private static func studio(_ sections: [String] = ["s01", "s02", "s03"]) async throws -> StubServer {
        let server = StubServer()
        for sid in sections {
            await server.on("GET /studio/books/b_off1/sections/\(sid)/reading", json: try readingJSON(sid, "j_1", durationS: LongSilence.seconds))
            await server.on("GET /studio/books/b_off1/chapters/\(sid)/audio", ranged: LongSilence.audio, contentType: "audio/mp4")
        }
        return server
    }

    private static func chapter(_ sid: String, book: String = "b_off1") -> AudioPlayer.Item {
        .chapter(bookID: book, sectionID: sid)
    }

    /// A chapter loaded at `time` without audio.
    private static func show(_ state: AppState, _ item: AudioPlayer.Item, title: String = "Player's title", at time: Double = 0) {
        state.player.showPreview(item: item, title: title, duration: 100, at: time, playing: true)
    }

    /// Going on is off: at the chapter's end ▶ plays it again, and the page stops offering the next one.
    @Test(arguments: ["the player", "the chapter's row"])
    func playAfterAChaptersEndStartsItAgain(_ button: String) async throws {
        let state = Self.state(remoteClient(try await Self.studio()))
        defer { state.stopPlayback() }
        state.setReaderContinues(false)
        await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "1")
        try #require(await eventually { state.player.duration > 0 && state.player.isPlaying })
        state.player.seek(to: state.player.duration)
        #expect(await eventually { state.readerEnded == "b_off1/s01" && !state.player.isPlaying })
        if button == "the player" { await state.togglePlayback() } else {
            await state.toggleChapter(bookID: "b_off1", sectionID: "s01", title: "1")
        }
        #expect(state.player.isPlaying && state.player.currentTime < LongSilence.half)
        #expect(state.readerEnded == nil)
        #expect(state.player.item == Self.chapter("s01"))
    }

    // MARK: What is playing

    @Test func nothingLoadedIsNothingPlaying() {
        #expect(Self.state(remoteClient(StubServer())).nowPlaying == nil)
    }

    @Test func aChapterOfAnotherBookThanTheSelectedOne() {
        let state = Self.state(remoteClient(StubServer()))
        Self.show(state, Self.chapter("s02"))
        #expect(state.nowPlaying == NowPlaying(kind: .chapter(sectionID: "s02"), bookID: "b_off1", title: "Ch. 2",
                                               subtitle: "The Yosemite", isLoading: false, canSeek: true,
                                               previous: "s01", next: "s03")
            .titled(state.books[0].sections[1].shortTitle))
    }

    @Test func aLiveChapterCannotSeek() {
        let state = Self.state(remoteClient(StubServer()))
        state.player.showPreview(item: .live(bookID: "b_off1", sectionID: "s01"), title: "x", duration: 4, at: 1, playing: true)
        let now = state.nowPlaying
        #expect(now?.kind == .live(sectionID: "s01"))
        #expect(now?.title == state.books[0].sections[0].shortTitle)
        #expect(now?.subtitle == "The Yosemite")
        #expect(now?.canSeek == false && now?.isLoading == false)
        #expect(now?.previous == nil && now?.next == "s02")
    }

    @Test func aTakeOfAnotherBookThanTheSelectedOne() throws {
        let state = Self.state(remoteClient(StubServer()))
        let take = try Self.take(name: "Warmer")
        state.takes["b_off1"] = [take]
        state.player.showPreview(take: take, at: 0, playing: true)
        #expect(state.nowPlaying == NowPlaying(kind: .take(id: "t_4"), bookID: "b_off1", title: "Warmer",
                                               subtitle: "The Yosemite, take 4", isLoading: false, canSeek: true,
                                               previous: nil, next: nil))
    }

    @Test func aVoicesSampleSaysWhoseItIsAndInWhichLanguage() throws {
        let state = Self.state(remoteClient(StubServer()))
        state.voiceLibrary = try decodeFixture(VoiceLibrary.self, "voices")
        func show(_ id: String, _ language: VoiceLanguage) -> NowPlaying? {
            Self.show(state, .sample(id: id, language: language))
            return state.nowPlaying
        }
        let now = try #require(show("drama3-2008", .english))
        #expect(now == NowPlaying(kind: .sample(id: "drama3-2008", language: .english), bookID: nil, title: "Voice 2008",
                                  subtitle: "Sample in English", isLoading: false, canSeek: true, previous: nil, next: nil))
        #expect(now.canSkip && !now.canPlayPrevious && !now.canPlayNext)
        let candidate = show("zh-d3001", .chinese)
        #expect(candidate?.title == "Voice 3001" && candidate?.subtitle == "Sample in Mandarin")
        #expect(show("gone", .english)?.title == "Player's title")
        #expect(state.canReturnToPlaying)   // to the Voices page
    }

    @Test func aSectionOrBookThatIsGoneKeepsThePlayersTitle() {
        let state = Self.state(remoteClient(StubServer()))
        Self.show(state, Self.chapter("s99"))
        #expect(state.nowPlaying?.title == "Player's title")
        #expect(state.nowPlaying?.subtitle == "The Yosemite")
        #expect(state.nowPlaying?.previous == nil && state.nowPlaying?.next == nil)
        Self.show(state, Self.chapter("s01", book: "b_gone"))
        #expect(state.nowPlaying?.title == "Player's title")
        #expect(state.nowPlaying?.subtitle == "")
        #expect(state.nowPlaying?.bookID == "b_gone")
        #expect(state.nowPlaying?.previous == nil && state.nowPlaying?.next == nil)
    }

    /// Page bodies read `nowPlaying`: the 10 Hz position must not redraw them.
    @Test func thePositionDoesNotChangeWhatIsPlaying() {
        let state = Self.state(remoteClient(StubServer()))
        Self.show(state, Self.chapter("s02"))
        let changed = Locked(false)
        withObservationTracking { _ = state.nowPlaying } onChange: { changed.withLock { $0 = true } }
        state.player.seek(to: 42)
        state.player.pause()
        #expect(!changed.value)
        state.player.stop()
        #expect(changed.value)
    }

    @Test func offlineOnlyStoredChaptersAreNeighbours() throws {
        let (state, _) = try offlineAppState()
        state.setWorkOffline(true)
        Self.show(state, Self.chapter("s01"))
        #expect(state.nowPlaying?.previous == nil && state.nowPlaying?.next == nil)   // s02 and s03 aren't stored
        Self.show(state, Self.chapter("s02"))
        #expect(state.nowPlaying?.previous == "s01" && state.nowPlaying?.next == nil)
    }

    // MARK: Starting a chapter from a list

    @Test func aChapterFromAListGoesOnLikeTheReadPagesWithoutBecomingReading() async throws {
        let server = try await Self.studio()
        let state = Self.state(remoteClient(server))
        defer { state.stopPlayback() }
        state.libraryInfo = LibraryInfo(items: [LibraryItem(key: "b_off1", kind: "book", title: "The Yosemite")])
        state.readerFollow.userScrolled()
        await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "Listed")
        #expect(state.player.item == Self.chapter("s01"))
        #expect(state.readerItem == Self.chapter("s01"))
        #expect(state.readerRender?.item == Self.chapter("s01"))
        #expect(state.readerRender?.audio.jobId == "j_1")
        #expect(state.readerFollow.isFollowing)
        #expect(state.nowPlaying?.isLoading == false)
        await state.continueReading(after: Self.chapter("s01"))
        #expect(state.player.item == Self.chapter("s02"))
        await state.playNeighbor(1)
        await state.playNeighbor(-1)
        await state.playNeighbor(-1)
        #expect(state.player.item == Self.chapter("s01"))
        try await Task.sleep(for: .milliseconds(50))
        #expect(await Self.patches(server) == 0)   // no status sent: not Reading
    }

    @Test func aChapterWhoseReadingCannotBeLoadedPlaysItsFileAndStillGoesOn() async throws {
        let server = try await Self.studio()
        await server.on("GET /studio/books/b_off1/sections/s01/reading", status: 409,
                        json: #"{"error":{"message":"This chapter's narrated paragraphs are missing."}}"#)
        let state = Self.state(remoteClient(server))
        defer { state.stopPlayback() }
        await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "Ch. 1")
        #expect(state.player.item == Self.chapter("s01"))
        #expect(state.player.source == .stream(path: "/studio/books/b_off1/chapters/s01/audio"))
        #expect(state.readerItem == Self.chapter("s01"))
        #expect(state.live == nil)
        await state.continueReading(after: Self.chapter("s01"))
        #expect(state.player.item == Self.chapter("s02"))
    }

    // MARK: Loading, and the last click

    @Test func aChapterAskedForIsLoadingUntilItIsThere() async throws {
        let server = try await Self.studio()
        let gate = RequestGate()
        let state = Self.state(gatedClient(server, holding: "/studio/books/b_off1/sections/s02/reading", gate: gate))
        defer { state.stopPlayback() }
        let click = Task { await state.playChapter(bookID: "b_off1", sectionID: "s02", title: "Listed") }
        #expect(await eventually { await gate.held == 1 })
        #expect(state.nowPlaying?.isLoading == true && state.nowPlaying?.canSeek == false)
        #expect(state.nowPlaying?.kind == .chapter(sectionID: "s02"))
        #expect(state.nowPlaying?.title == state.books[0].sections[1].shortTitle)
        await gate.open()
        await click.value
        #expect(state.nowPlaying?.isLoading == false && state.nowPlaying?.canSeek == true)
    }

    /// Asked for just after Play, when AVPlayer hasn't said yet that it plays: what plays is silent all the same.
    @Test func nothingSoundsWhileTheNextChapterLoads() async throws {
        let server = try await Self.studio()
        let gate = RequestGate()
        let state = Self.state(gatedClient(server, holding: "/studio/books/b_off1/sections/s02/reading", gate: gate))
        defer { state.stopPlayback() }
        await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "1")
        try #require(state.player.player.rate == 1)
        state.player.tick(0, rate: 0)
        let next = Task.immediate { await state.playNeighbor(1) }
        #expect(state.nowPlaying?.isLoading == true && state.player.player.rate == 0)
        await gate.open()
        await next.value
        #expect(state.player.item == Self.chapter("s02") && state.player.player.rate == 1)
    }

    @Test func ofTwoChaptersClickedTheLastPlaysWhicheverLoadsFirst() async throws {
        let server = try await Self.studio()
        let gate = RequestGate()
        let state = Self.state(gatedClient(server, holding: "/studio/books/b_off1/sections/s01/reading", gate: gate))
        defer { state.stopPlayback() }
        let first = Task { await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "1") }
        #expect(await eventually { await gate.held == 1 })
        await state.playChapter(bookID: "b_off1", sectionID: "s02", title: "2")
        #expect(state.player.item == Self.chapter("s02"))
        await gate.open()
        await first.value
        #expect(state.player.item == Self.chapter("s02") && state.readerItem == Self.chapter("s02"))
        #expect(state.nowPlaying?.kind == .chapter(sectionID: "s02") && state.nowPlaying?.isLoading == false)
    }

    /// A local client whose takes are downloaded, the first one held by `gate`.
    private func gatedTakes(_ gate: RequestGate) async throws -> (AppState, Take, Take) {
        let server = StubServer()
        let (one, two) = (try Self.take("t_1", number: 1), try Self.take("t_2", number: 2))
        for take in [one, two] { await server.on("GET \(take.audioUrl!)", bytes: LongSilence.audio, contentType: "audio/mp4") }
        await server.on("DELETE /studio/takes/t_1", json: "{}")
        await server.on("DELETE /studio/books/b_off1", json: "{}")
        await server.on("DELETE /studio/books/b_other", json: "{}")
        let held = one.audioUrl!
        let client = APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: tempDir().appending(path: "api.token"),
                               transport: { request in
                                   if request.url?.path == held { await gate.hold() }
                                   return try await server.handle(request)
                               })
        let state = Self.state(client)
        state.takes["b_off1"] = [one, two]
        return (state, one, two)
    }

    @Test func ofTwoTakesClickedTheLastPlaysWhicheverLoadsFirst() async throws {
        let gate = RequestGate()
        let (state, one, two) = try await gatedTakes(gate)
        defer { state.stopPlayback() }
        let first = Task { await state.play(take: one) }
        #expect(await eventually { await gate.held == 1 })
        #expect(state.nowPlaying?.kind == .take(id: "t_1") && state.nowPlaying?.isLoading == true)
        #expect(state.nowPlaying?.title == "Take 1" && state.nowPlaying?.subtitle == "The Yosemite, take 1")
        await state.play(take: two)
        #expect(state.player.takeID == "t_2")
        await gate.open()
        await first.value
        #expect(state.player.takeID == "t_2" && state.nowPlaying?.isLoading == false)
    }

    @Test func playOrPauseWhileLoadingCancels() async throws {
        let gate = RequestGate()
        let (state, one, _) = try await gatedTakes(gate)
        defer { state.stopPlayback() }
        let click = Task { await state.play(take: one) }
        #expect(await eventually { await gate.held == 1 })
        await state.togglePlayback()
        #expect(state.nowPlaying == nil)
        await gate.open()
        await click.value
        #expect(state.player.item == nil)
    }

    @Test(arguments: ["stop", "delete the take", "delete the book", "another service"])
    func whatWasAskedForIsDropped(by action: String) async throws {
        let gate = RequestGate()
        let (state, one, _) = try await gatedTakes(gate)
        defer { state.stopPlayback() }
        let click = Task { await state.play(take: one) }
        #expect(await eventually { await gate.held == 1 })
        switch action {
        case "stop": state.stopPlayback()
        case "delete the take": await state.deleteTake(one)
        case "delete the book": await state.deleteBook("b_off1")
        default: state.adopt(localClient(StubServer()))
        }
        #expect(state.nowPlaying == nil)
        await gate.open()
        await click.value
        #expect(state.player.item == nil && state.nowPlaying == nil)
        #expect(state.alert == nil)
    }

    // MARK: Live reading

    /// b_off1 with s01 read live, its pieces held by `gate`.
    private func readingLive(_ gate: RequestGate) async throws -> AppState {
        let server = try await Self.studio(["s02"])
        try await server.on("POST /studio/books/b_off1/sections/s01/live", fixture: "live_piece")
        let state = Self.state(gatedClient(server, holding: "/studio/books/b_off1/sections/s01/live", gate: gate))
        state.books = Self.books(rendered: ["s02", "s03"])
        state.sectionTexts["b_off1/s01"] = SectionText(id: "s01", title: "One", paragraphs: [
            SectionParagraph(id: "s01.p001", kind: .text, text: "One sentence. Two sentences. Three sentences.")])
        let document = try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01"))
        Task { await state.playReader(document, segment: 0, target: nil) }
        #expect(await eventually { await gate.held >= 1 })
        #expect(state.live != nil)
        return state
    }

    @Test(arguments: ["a chapter", "a take"])
    func startingSomethingElseStopsLiveReading(_ what: String) async throws {
        let gate = RequestGate()
        let state = try await readingLive(gate)
        defer { state.stopPlayback() }
        let requests = Array(state.liveRequests.values)
        #expect(!requests.isEmpty)
        if what == "a chapter" {
            await state.playChapter(bookID: "b_off1", sectionID: "s02", title: "2")
            #expect(state.player.item == Self.chapter("s02"))
        } else {
            let take = try Self.take()
            await state.play(take: take)
            #expect(state.player.takeID == "t_4")
        }
        #expect(state.live == nil && state.liveRequests.isEmpty)
        #expect(requests.filter { !$0.isCancelled }.isEmpty)
        await gate.open()
    }

    @Test func workingOfflineStopsLiveReading() async throws {
        let server = StubServer()
        try await server.on("POST /studio/books/b_off1/sections/s02/live", fixture: "live_piece")
        let (state, _) = try offlineAppState(server)
        defer { state.stopPlayback() }
        state.books = Self.books(rendered: ["s01"])
        state.sectionTexts["b_off1/s02"] = SectionText(id: "s02", title: "Two", paragraphs: [
            SectionParagraph(id: "s02.p001", kind: .text, text: "One sentence.")])
        let document = try #require(state.readerDocument(bookID: "b_off1", sectionID: "s02"))
        await state.playReader(document, segment: 0, target: nil)
        #expect(state.player.item?.isLive == true)
        state.setWorkOffline(true)
        #expect(state.live == nil && state.player.item == nil && state.nowPlaying == nil)
    }

    @Test func playOrPauseAsksAgainForAFailedLivePiece() async throws {
        let server = StubServer()
        await server.on("POST /studio/books/b_off1/sections/s01/live", status: 503,
                        json: #"{"error": {"message": "Server busy."}}"#)
        let state = Self.state(remoteClient(server))
        defer { state.stopPlayback() }
        state.books = Self.books(rendered: [])
        state.sectionTexts["b_off1/s01"] = SectionText(id: "s01", title: "One", paragraphs: [
            SectionParagraph(id: "s01.p001", kind: .text, text: "One sentence.")])
        let document = try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01"))
        await state.playReader(document, segment: 0, target: nil)
        #expect(state.live?.failure == "Server busy.")
        try await server.on("POST /studio/books/b_off1/sections/s01/live", fixture: "live_piece")
        await state.togglePlayback()
        #expect(state.live?.failure == nil)
    }

    /// While a piece still sounds, pause pauses, though one ahead of it couldn't be read; play then asks for it again.
    @Test func pauseStillPausesWhenALivePieceAheadFailed() async throws {
        let state = PreviewData.appState(tab: .read)
        state.sectionTexts["\(PreviewData.bookID)/s09"] = PreviewData.bigTreesText
        let document = try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s09"))
        await state.playReader(document, segment: 1, target: nil)
        #expect(state.player.isPlaying && !state.player.isStarved)
        state.live?.failure = "Server busy."
        await state.togglePlayback()
        #expect(!state.player.isPlaying)
        #expect(state.live?.failure == "Server busy.")
        await state.togglePlayback()
        #expect(state.player.isPlaying && state.live?.failure == nil)
    }

    @Test func skippingALiveChapterStepsASentence() async throws {
        let state = PreviewData.appState(tab: .read)
        state.sectionTexts["\(PreviewData.bookID)/s09"] = PreviewData.bigTreesText
        let document = try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s09"))
        await state.playLive(document, from: SentenceRef(segment: 1, sentence: 0))
        let before = try #require(state.readerCursor(for: document)?.sentence)
        state.skip(by: 15)
        #expect(await eventually { state.readerCursor(for: document)?.sentence == SentenceRef(segment: 1, sentence: before.sentence + 1) })
        state.skip(by: -15)
        #expect(await eventually { state.readerCursor(for: document)?.sentence == before })
    }

    @Test func skippingAChapterMovesInTime() {
        let state = Self.state(remoteClient(StubServer()))
        Self.show(state, Self.chapter("s01"), at: 40)
        state.skip(by: 15)
        #expect(state.player.currentTime == 55)
        state.skip(by: -100)
        #expect(state.player.currentTime == 0)
    }

    @Test func playOrPausePausesAndResumes() async throws {
        let take = try Self.take()
        let state = Self.state(localClient(StubServer()))
        defer { state.stopPlayback() }
        let file = tempDir().appending(path: "t_4.m4a")
        try LongSilence.audio.write(to: file)
        state.audioFiles[take.id] = file
        await state.play(take: take)
        #expect(state.player.isPlaying)
        await state.togglePlayback()
        #expect(!state.player.isPlaying)
        await state.togglePlayback()
        #expect(state.player.isPlaying)
        state.stopPlayback()
        #expect(state.player.item == nil && state.nowPlaying == nil)
        await state.togglePlayback()
        #expect(state.player.item == nil)
    }

    // MARK: Previous and next

    /// The demo book, playing a rendered chapter from a list at `time`.
    private func demo(_ sectionID: String, at time: Double) async -> AppState {
        let state = PreviewData.appState(tab: .chapters)
        await state.playChapter(bookID: PreviewData.bookID, sectionID: sectionID, title: sectionID)
        state.player.seek(to: time)
        return state
    }

    @Test func previousRestartsMoreThanThreeSecondsIn() async {
        let state = await demo("s05", at: 3.5)
        await state.playNeighbor(-1)
        #expect(state.player.item == Self.chapter("s05", book: PreviewData.bookID))
        #expect(state.player.currentTime == 0)
    }

    @Test func previousWithinThreeSecondsPlaysTheOneBefore() async {
        let state = await demo("s05", at: 3)
        // The demo has no reading for ch. 2: give it one.
        let segments = PreviewData.readerSegments(title: "Chapter 2.", sectionID: "s04",
                                                  paragraphs: [SectionParagraph(id: "s04.p001", kind: .text, text: "Short.")], words: true)
        state.readings[AppState.readingKey(PreviewData.bookID, "s04")] = SectionReading(
            sectionId: "s04", rendered: true, audio: ReadingAudio(file: "/tmp/02.m4a", durationS: 5), timing: .words, segments: segments)
        await state.playNeighbor(-1)
        #expect(state.player.item?.chapter?.sectionID == "s04")
    }

    @Test func previousWithNothingBeforeRestarts() async {
        let state = await demo("s03", at: 1)
        state.books[0].sections[0].include = false
        state.books[0].sections[1].include = false
        await state.playNeighbor(-1)
        #expect(state.player.item?.chapter?.sectionID == "s03")
        #expect(state.player.currentTime == 0)
    }

    @Test func nextAndPreviousSkipLeftOutChaptersAndReadUnrenderedOnesLive() async throws {
        let state = await demo("s03", at: 0)
        let i = try #require(state.books[0].sections.firstIndex { $0.id == "s04" })
        state.books[0].sections[i].include = false
        await state.playNeighbor(1)
        #expect(state.player.item?.chapter?.sectionID == "s05")
        await state.playNeighbor(-1)
        #expect(state.player.item?.chapter?.sectionID == "s03")
        state.sectionTexts["\(PreviewData.bookID)/s09"] = PreviewData.bigTreesText
        Self.show(state, Self.chapter("s10", book: PreviewData.bookID))
        await state.playNeighbor(-1)
        #expect(state.player.item == .live(bookID: PreviewData.bookID, sectionID: "s09"))
    }

    @Test func aStaleEndOfChapterDoesNotReplaceALaterClick() async throws {
        let state = await demo("s03", at: 0)
        let take = try Self.take(book: PreviewData.bookID)
        await state.play(take: take)
        await state.continueReading(after: Self.chapter("s03", book: PreviewData.bookID))
        #expect(state.player.takeID == "t_4")
    }

    // MARK: Return to what is playing

    @Test func returningToAPlayingChapterFromHome() async {
        let state = PreviewData.appState(tab: .chapters)
        await state.playChapter(bookID: PreviewData.bookID, sectionID: "s05", title: "3")
        state.goHome()
        state.books.append(offlineBook(id: "b_other", rendered: [:]))
        state.selectedBookID = "b_other"
        state.changeReaderPlace(bookID: PreviewData.bookID) { $0.sectionID = "s03" }
        state.readerFollow.userScrolled()
        await state.returnToPlaying()
        #expect(state.selectedBookID == PreviewData.bookID)
        #expect(state.page == .book && state.tab == .read)
        #expect(state.readerPlace(bookID: PreviewData.bookID).sectionID == "s05")
        #expect(state.readerFollow.isFollowing)
    }

    @Test func returningToAPlayingTake() async throws {
        let state = Self.state(remoteClient(StubServer()))
        let take = try Self.take()
        state.takes["b_off1"] = [take]
        state.player.showPreview(take: take, at: 0, playing: true)
        state.connection = .unreachable("off")   // nothing is read again: the take as it is
        state.goHome()
        await state.returnToPlaying()
        #expect(state.selectedBookID == "b_off1")
        #expect(state.page == .book && state.tab == .tune)
        #expect(state.shownTake(bookID: "b_off1")?.id == "t_4")
    }

    /// The connection is lost while a book that isn't stored plays: there is no page to go to, so nothing moves.
    @Test(arguments: ["chapter", "live", "take"])
    func whatHasNoBookLeftIsNotGoneTo(playing: String) async throws {
        let state = PreviewData.appState(tab: .chapters)
        switch playing {
        case "chapter": state.player.showPreview(item: Self.chapter("s05", book: PreviewData.bookID), title: "3", duration: 729, at: 100, playing: true)
        case "live": state.player.showPreview(item: Self.live("s05", book: PreviewData.bookID), title: "3", duration: 9, at: 1, playing: true)
        default: state.player.showPreview(take: try #require(state.takes(for: PreviewData.bookID).first), at: 0, playing: true)
        }
        #expect(state.canReturnToPlaying)
        state.goHome()
        state.books = []
        state.selectedBookID = nil
        #expect(!state.canReturnToPlaying)
        await state.returnToPlaying()
        #expect(state.page == .home && state.tab == .chapters)
        #expect(state.selectedBookID == nil)
    }

    // MARK: Deleting

    @Test(arguments: ["chapter", "take"])
    func deletingThePlayingBookStopsIt(_ what: String) async throws {
        let server = StubServer()
        await server.on("DELETE /studio/books/b_off1", json: "{}")
        await server.on("DELETE /studio/books/b_other", json: "{}")
        let state = Self.state(localClient(server))
        defer { state.stopPlayback() }
        if what == "take" {
            let take = try Self.take()
            state.takes["b_off1"] = [take]
            state.player.showPreview(take: take, at: 0, playing: true)
        } else {
            Self.show(state, Self.chapter("s01"))
        }
        await state.deleteBook("b_other")
        #expect(state.player.item != nil)
        await state.deleteBook("b_off1")
        #expect(state.player.item == nil && state.nowPlaying == nil)
    }

    @Test func deletingThePlayingTakeStopsIt() async throws {
        let server = StubServer()
        await server.on("DELETE /studio/takes/t_4", json: "{}")
        let state = Self.state(localClient(server))
        defer { state.stopPlayback() }
        let take = try Self.take()
        state.takes["b_off1"] = [take]
        state.player.showPreview(take: take, at: 0, playing: true)
        await state.deleteTake(take)
        #expect(state.player.item == nil && state.nowPlaying == nil)
    }

    /// What is loading is another book's: deleting the loaded one stops it and leaves the other coming.
    @Test func deletingTheLoadedBookWhileAnotherLoadsStopsOnlyTheLoadedOne() async throws {
        let gate = RequestGate()
        let (state, one, _) = try await gatedTakes(gate)
        defer { state.stopPlayback() }
        Self.show(state, Self.chapter("s01", book: "b_other"))
        let click = Task { await state.play(take: one) }
        #expect(await eventually { await gate.held == 1 })
        await state.deleteBook("b_other")
        #expect(state.player.item == nil)
        #expect(state.nowPlaying?.kind == .take(id: "t_1") && state.nowPlaying?.isLoading == true)
        await gate.open()
        await click.value
        #expect(state.player.takeID == "t_1")
    }

    // MARK: A/B

    @Test(arguments: ["switch", "toggle"])
    func abUsesThePlayingTakesBookNotTheSelectedOne(_ how: String) async throws {
        let state = Self.state(remoteClient(StubServer()))
        let (a, b) = (try Self.take("t_1", number: 1), try Self.take("t_2", number: 2))
        state.takes["b_off1"] = [a, b]
        state.comparison.set(a, as: .a)
        state.comparison.set(b, as: .b)
        state.player.showPreview(take: a, at: 0, playing: false)
        if how == "switch" { await state.switchAB(to: .b) } else { await state.toggleABSide() }
        #expect(state.player.takeID == "t_2")
    }

    // MARK: Speed

    @Test func theSpeedIsRememberedAcrossLaunches() {
        withTestDefaults { defaults in
            let state = AppState(preview: true, readerMemory: ReaderMemory(defaults: defaults))
            #expect(state.player.rate == 1)
            state.player.rate = 1.75
            #expect(AppState(preview: true, readerMemory: ReaderMemory(defaults: defaults)).player.rate == 1.75)
            #expect(defaults.double(forKey: "reader.rate") == 1.75)
            defaults.set(3.0, forKey: "reader.rate")
            #expect(AppState(preview: true, readerMemory: ReaderMemory(defaults: defaults)).player.rate == 1)
            #expect(AudioPlayer.rates == [0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2])
        }
    }

    // MARK: Fix round 1

    private static func patches(_ server: StubServer) async -> Int {
        await server.requests.filter { $0.httpMethod == "PATCH" }.count
    }

    private static func listsTheYosemite(_ state: AppState) {
        state.libraryInfo = LibraryInfo(items: [LibraryItem(key: "b_off1", kind: "book", title: "The Yosemite")])
    }

    @Test(arguments: ["chapter row", "take's text", "take's button"])
    func aClickOnWhatIsLoadedBeatsAnOlderClickStillLoading(_ what: String) async throws {
        let server = try await Self.studio()
        let take = try Self.take()
        let gate = RequestGate()
        let state = Self.state(gatedClient(server, holding: "/studio/books/b_off1/sections/s02/reading", gate: gate))
        defer { state.stopPlayback() }
        state.takes["b_off1"] = [take]
        if what == "chapter row" {
            await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "1")
        } else {
            let file = tempDir().appending(path: "t_4.m4a")
            try LongSilence.audio.write(to: file)
            state.player.load(file: file, item: .take(take.id), title: "Take 4")
        }
        let loaded = state.player.item
        let pending = Task { await state.playChapter(bookID: "b_off1", sectionID: "s02", title: "2") }
        #expect(await eventually { await gate.held == 1 })
        switch what {
        case "chapter row": await state.toggleChapter(bookID: "b_off1", sectionID: "s01", title: "1")
        case "take's text": await state.playTake(take, from: 2)
        default: await state.toggleTake(take)
        }
        await gate.open()
        await pending.value
        #expect(state.player.item == loaded)
        #expect(state.player.isPlaying)
        #expect(state.nowPlaying?.isLoading == false)
    }

    @Test func goingOnFromTheReadPageMarksTheBookReading() async throws {
        let server = try await Self.studio()
        let state = Self.state(remoteClient(server))
        defer { state.stopPlayback() }
        Self.listsTheYosemite(state)
        await state.loadReading(bookID: "b_off1", sectionID: "s01")
        await state.playReader(try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01")), at: 0)
        #expect(await eventually { await Self.patches(server) == 1 })
        await state.continueReading(after: Self.chapter("s01"))
        #expect(await eventually { await Self.patches(server) == 2 })
    }

    @Test func aLivePieceAskedForAgainAfterAListStartStillDoesNotMark() async throws {
        let server = try await Self.studio(["s01"])
        await server.on("POST /studio/books/b_off1/sections/s02/live", status: 503,
                        json: #"{"error": {"message": "Server busy."}}"#)
        let state = Self.state(remoteClient(server))
        defer { state.stopPlayback() }
        state.books = Self.books(rendered: ["s01"])
        Self.listsTheYosemite(state)
        state.sectionTexts["b_off1/s02"] = SectionText(id: "s02", title: "Two", paragraphs: [
            SectionParagraph(id: "s02.p001", kind: .text, text: "One sentence. Two sentences.")])
        await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "1")
        await state.playNeighbor(1)
        #expect(state.live?.failure == "Server busy.")
        try await server.on("POST /studio/books/b_off1/sections/s02/live", fixture: "live_piece")
        await state.togglePlayback()
        #expect(state.live?.failure == nil)
        await state.skipLiveSentence(1)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await Self.patches(server) == 0)
    }

    // MARK: Fix round 2

    @Test(arguments: ["next", "previous"])
    func pressingNextWhileAListChapterLoadsStillDoesNotMark(_ how: String) async throws {
        let server = try await Self.studio()
        let gate = RequestGate()
        let state = Self.state(gatedClient(server, holding: "/studio/books/b_off1/sections/s02/reading", gate: gate))
        defer { state.stopPlayback() }
        Self.listsTheYosemite(state)
        let listed = Task { await state.playChapter(bookID: "b_off1", sectionID: "s02", title: "2") }
        #expect(await eventually { await gate.held == 1 })
        await state.playNeighbor(how == "next" ? 1 : -1)
        await gate.open()
        await listed.value
        #expect(state.player.item == Self.chapter(how == "next" ? "s03" : "s01"))
        try await Task.sleep(for: .milliseconds(50))
        #expect(await Self.patches(server) == 0)
    }

    /// Next, pressed again before the chapter is here: the Read page goes along with one you read there, not with one from a list.
    @Test(arguments: [true, false]) func pressingNextWhileAChapterLoadsTakesThePageAlongOnlyWhenYouReadIt(_ isRead: Bool) async throws {
        let server = try await Self.studio()
        let gate = RequestGate()
        let state = Self.state(gatedClient(server, holding: "/studio/books/b_off1/sections/s02/reading", gate: gate))
        defer { state.stopPlayback() }
        await state.loadReading(bookID: "b_off1", sectionID: "s01")
        await state.playReader(try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01")), at: 0)
        state.changeReaderPlace(bookID: "b_off1") { $0.sectionID = isRead ? "s01" : "s02" }
        let first = Task {
            if isRead { await state.playNeighbor(1) } else { await state.playChapter(bookID: "b_off1", sectionID: "s02", title: "2") }
        }
        #expect(await eventually { await gate.held == 1 })
        await state.playNeighbor(1)
        await gate.open()
        await first.value
        #expect(state.player.item == Self.chapter("s03"))
        #expect(state.readerPlace(bookID: "b_off1").sectionID == (isRead ? "s03" : "s02"))
    }

    /// This Mac's own service, holding one chapter's audio (nil: none) while the app fetches it.
    private static func slow(_ held: Locked<String?>, _ server: StubServer, _ gate: RequestGate) -> AppState {
        state(APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: tempDir().appending(path: "api.token"),
                        transport: { request in
                            if let sid = held.value, request.url?.path == "/studio/books/b_off1/chapters/\(sid)/audio" { await gate.hold() }
                            return try await server.handle(request)
                        }))
    }

    /// Started on the Read page, and Next pressed before its audio is here: the page goes along, as it does once it plays.
    @Test func pressingNextWhileTheChapterYouStartedLoadsTakesThePageAlong() async throws {
        let server = StubServer()
        for sid in ["s01", "s02"] {
            await server.on("GET /studio/books/b_off1/sections/\(sid)/reading", json: try readingJSON(sid, "j_1", durationS: LongSilence.seconds))
            await server.on("GET /studio/books/b_off1/chapters/\(sid)/audio", bytes: LongSilence.audio, contentType: "audio/mp4")
        }
        let gate = RequestGate()
        let state = Self.slow(Locked("s01"), server, gate)
        defer { state.stopPlayback() }
        await state.loadReading(bookID: "b_off1", sectionID: "s01")
        state.changeReaderPlace(bookID: "b_off1") { $0.sectionID = "s01" }
        let document = try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01"))
        let click = Task { await state.playReader(document, at: 0) }
        try #require(await eventually { await gate.held == 1 })
        await state.playNeighbor(1)
        await gate.open()
        await click.value
        #expect(state.player.item == Self.chapter("s02"))
        #expect(state.readerPlace(bookID: "b_off1").sectionID == "s02")
    }

    /// Play Chapter in a list, for the chapter you read along with (rendered again by now), or Next: when its audio doesn't
    /// come, the old playback is still there, and your place still goes with it.
    @Test(arguments: ["play chapter", "next"], ["cancelled", "failed"])
    func aStartThatLoadsNothingLeavesYourPlaceWithTheVoice(_ start: String, _ how: String) async throws {
        let server = StubServer()
        for sid in ["s01", "s02"] {
            await server.on("GET /studio/books/b_off1/sections/\(sid)/reading", json: try readingJSON(sid, "j_1", durationS: LongSilence.seconds))
        }
        await server.on("GET /studio/books/b_off1/chapters/s01/audio", bytes: LongSilence.audio, contentType: "audio/mp4")
        let (gate, held) = (RequestGate(), Locked<String?>(nil))
        let state = Self.slow(held, server, gate)
        defer { state.stopPlayback() }
        await state.loadReading(bookID: "b_off1", sectionID: "s01")
        let book = try #require(state.book(id: "b_off1"))
        state.changeReaderPlace(bookID: "b_off1") { $0.sectionID = "s01" }
        await state.playReader(try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01")), at: 0)
        try #require(state.readPageGoesOn(from: "s01", in: book))
        await server.on("GET /studio/books/b_off1/sections/s01/reading", json: try readingJSON("s01", "j_2", durationS: LongSilence.seconds))
        for sid in ["s01", "s02"] { await server.on("GET /studio/books/b_off1/chapters/\(sid)/audio", status: 404, json: "{}") }
        held.withLock { $0 = start == "next" ? "s02" : "s01" }
        let click = Task {
            if start == "next" { await state.playNeighbor(1) } else { await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "1") }
        }
        try #require(await eventually { await gate.held == 1 })
        if how == "cancelled" { await state.togglePlayback() }
        await gate.open()
        await click.value
        state.changeReaderPlace(bookID: "b_off1") { $0.sectionID = "s01" }
        #expect(state.player.item == Self.chapter("s01") && state.pendingPlayback == nil)
        #expect(state.readPageGoesOn(from: "s01", in: book))
    }

    @Test(arguments: ["loads", "play pressed"])
    func theOfferedNextChapterShowsAsLoadingAndPlayDropsIt(_ how: String) async throws {
        let server = try await Self.studio()
        let gate = RequestGate()
        let state = Self.state(gatedClient(server, holding: "/studio/books/b_off1/sections/s02/reading", gate: gate))
        defer { state.stopPlayback() }
        Self.listsTheYosemite(state)
        await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "1")
        let offered = Task { await state.playOffered("s02", bookID: "b_off1") }
        #expect(await eventually { await gate.held == 1 })
        #expect(state.nowPlaying?.kind == .chapter(sectionID: "s02"))
        #expect(state.nowPlaying?.isLoading == true)
        if how == "play pressed" { await state.togglePlayback() }
        await gate.open()
        await offered.value
        #expect(state.player.item == Self.chapter(how == "loads" ? "s02" : "s01"))
        #expect(state.nowPlaying?.isLoading == false)
        if how == "loads" { #expect(await eventually { await Self.patches(server) == 1 }) }   // a start on the Read page
    }

    /// Offline, s01 and s03 stored (s02 not).
    private func offlineWithTwoStored() throws -> AppState {
        let (state, store) = try offlineAppState()
        try store.write(LongSilence.audio, "chapters/s01.m4a", bookID: "b_off1")
        try store.write(LongSilence.audio, "chapters/s03.m4a", bookID: "b_off1")
        try store.write(encoded(offlineReading("s01", jobID: "j_1", durationS: LongSilence.seconds)), "chapters/s01.reading.json", bookID: "b_off1")
        try store.write(encoded(offlineReading("s03", jobID: "j_1", durationS: LongSilence.seconds)), "chapters/s03.reading.json", bookID: "b_off1")
        try store.write(encoded(offlineBook(rendered: ["s01": "j_1", "s02": "j_1", "s03": "j_1"])), "book.json", bookID: "b_off1")
        let chapter = OfflineChapter(jobId: "j_1", bytes: Int64(LongSilence.audio.count), durationS: LongSilence.seconds, timing: .words, downloadedAt: 1)
        try store.saveManifest(OfflineManifest(bookId: "b_off1", source: "epub", downloadedAt: 1, pages: [:],
                                               chapters: ["s01": chapter, "s03": chapter]))
        state.setWorkOffline(true)
        return state
    }

    @Test(arguments: ["chapter's end", "next"])
    func offlineGoingOnAndNextTakeTheNextStoredChapter(_ how: String) async throws {
        let state = try offlineWithTwoStored()
        defer { state.stopPlayback() }
        let book = try #require(state.book(id: "b_off1"))
        #expect(state.chapterToGoOnTo(after: "s01", in: book)?.id == "s03")
        #expect(state.chapterToOffer(after: "s01", in: book)?.id == "s03")
        #expect(state.chapterToOffer(after: "s03", in: book) == nil)
        await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "1")
        #expect(state.player.item == Self.chapter("s01"))
        if how == "next" { await state.playNeighbor(1) } else { await state.continueReading(after: Self.chapter("s01")) }
        #expect(state.player.item == Self.chapter("s03"))
        await state.playNeighbor(1)
        #expect(state.player.item == Self.chapter("s03"))
    }

    @Test(arguments: ["chapter's end", "next", "previous", "the Next pill"])
    func aRenderedChapterWithoutItsParagraphsPlaysItsFile(_ how: String) async throws {
        let server = try await Self.studio()
        for sid in ["s01", "s02"] {
            await server.on("GET /studio/books/b_off1/sections/\(sid)/reading", status: 409,
                            json: #"{"error":{"message":"This chapter's narrated paragraphs are missing."}}"#)
            await server.on("GET /studio/books/b_off1/sections/\(sid)",
                            json: #"{"id":"\#(sid)","title":"t","paragraphs":[{"id":"\#(sid).p001","kind":"text","text":"One."}]}"#)
        }
        let state = Self.state(remoteClient(server))
        defer { state.stopPlayback() }
        let (from, to) = how == "previous" ? ("s02", "s01") : ("s01", "s02")
        await state.playChapter(bookID: "b_off1", sectionID: from, title: "x")
        switch how {
        case "chapter's end": await state.continueReading(after: Self.chapter(from))
        case "next": await state.playNeighbor(1)
        case "previous": await state.playNeighbor(-1)
        default: await state.playOffered(to, bookID: "b_off1")
        }
        #expect(state.player.item == Self.chapter(to))
        #expect(state.player.source == .stream(path: "/studio/books/b_off1/chapters/\(to)/audio"))
        #expect(state.readerItem == Self.chapter(to))
        #expect(state.live == nil && state.alert == nil)
    }

    @Test func aLiveChaptersEndGoingToOneWithoutItsParagraphsEndsLiveReading() async throws {
        let server = try await Self.studio()
        await server.on("GET /studio/books/b_off1/sections/s02/reading", status: 409, json: #"{"error":{"message":"Gone."}}"#)
        try await server.on("POST /studio/books/b_off1/sections/s01/live", fixture: "live_piece")
        let state = Self.state(remoteClient(server))
        defer { state.stopPlayback() }
        state.books = Self.books(rendered: ["s02"])
        state.sectionTexts["b_off1/s01"] = SectionText(id: "s01", title: "One", paragraphs: [
            SectionParagraph(id: "s01.p001", kind: .text, text: "One sentence.")])
        await state.playReader(try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01")), segment: 0, target: nil)
        #expect(state.live != nil)
        await state.continueReading(after: .live(bookID: "b_off1", sectionID: "s01"))
        #expect(state.player.item == Self.chapter("s02"))
        #expect(state.live == nil && state.liveRequests.isEmpty)
    }

    @Test func deletingABookWhileItGoesOnStopsItsNextChapter() async throws {
        let server = try await Self.studio()
        await server.on("DELETE /studio/books/b_off1", json: "{}")
        let gate = RequestGate()
        let state = Self.state(gatedClient(server, holding: "/studio/books/b_off1/sections/s02/reading", gate: gate))
        defer { state.stopPlayback() }
        await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "1")
        let goingOn = Task { await state.continueReading(after: Self.chapter("s01")) }
        #expect(await eventually { await gate.held == 1 })
        await state.deleteBook("b_off1")
        await gate.open()
        await goingOn.value
        #expect(state.player.item == nil && state.nowPlaying == nil)
    }

    @Test func deletingAnotherBookLeavesTheGoingOnAlone() async throws {
        let server = try await Self.studio()
        await server.on("DELETE /studio/books/b_other", json: "{}")
        let gate = RequestGate()
        let state = Self.state(gatedClient(server, holding: "/studio/books/b_off1/sections/s02/reading", gate: gate))
        defer { state.stopPlayback() }
        await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "1")
        let goingOn = Task { await state.continueReading(after: Self.chapter("s01")) }
        #expect(await eventually { await gate.held == 1 })
        await state.deleteBook("b_other")
        await gate.open()
        await goingOn.value
        #expect(state.player.item == Self.chapter("s02"))
    }

    @Test(arguments: ["cancelled", "failed"])
    func aClickThatLoadsNothingLeavesTheChapterGoingOn(_ how: String) async throws {
        let server = StubServer()
        for sid in ["s01", "s02"] {
            await server.on("GET /studio/books/b_off1/sections/\(sid)/reading", json: try readingJSON(sid, "j_1", durationS: LongSilence.seconds))
        }
        await server.on("GET /studio/books/b_off1/chapters/s01/audio", bytes: LongSilence.audio, contentType: "audio/mp4")
        let gate = RequestGate()
        let held = "/studio/books/b_off1/chapters/s02/audio"   // unstubbed: 404
        let state = Self.state(APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: tempDir().appending(path: "api.token"),
                                         transport: { request in
                                             if request.url?.path == held { await gate.hold() }
                                             return try await server.handle(request)
                                         }))
        defer { state.stopPlayback() }
        for sid in ["s01", "s02"] { await state.loadReading(bookID: "b_off1", sectionID: sid) }
        await state.playReader(try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01")), at: 0)
        let next = try #require(state.readerDocument(bookID: "b_off1", sectionID: "s02"))
        let click = Task { await state.playReader(next, at: 0) }
        #expect(await eventually { await gate.held == 1 })
        #expect(state.readerItem == Self.chapter("s01"))
        if how == "cancelled" { await state.togglePlayback() }
        await gate.open()
        await click.value
        #expect(state.player.item == Self.chapter("s01"))
        #expect(state.readerItem == Self.chapter("s01"))
    }

    @Test func previousOnALiveChapterRenderedMeanwhilePlaysTheRenderFromItsStart() async throws {
        let server = try await Self.studio()
        try await server.on("POST /studio/books/b_off1/sections/s01/live", fixture: "live_piece")
        let state = Self.state(remoteClient(server))
        defer { state.stopPlayback() }
        state.books = Self.books(rendered: [])
        state.sectionTexts["b_off1/s01"] = SectionText(id: "s01", title: "One", paragraphs: [
            SectionParagraph(id: "s01.p001", kind: .text, text: "One sentence.")])
        await state.playReader(try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01")), segment: 0, target: nil)
        state.books = Self.books()
        await state.loadReading(bookID: "b_off1", sectionID: "s01")
        await state.playNeighbor(-1)
        #expect(state.player.item == Self.chapter("s01"))
        #expect(state.live == nil)
    }

    @Test func playAfterAFinishedLiveChapterStartsItAgain() async throws {
        let server = StubServer()
        try await server.on("POST /studio/books/b_off1/sections/s01/live", fixture: "live_piece")
        let state = Self.state(remoteClient(server))
        defer { state.stopPlayback() }
        state.books = Self.books(rendered: [])
        state.setReaderContinues(false)
        state.sectionTexts["b_off1/s01"] = SectionText(id: "s01", title: "One", paragraphs: [
            SectionParagraph(id: "s01.p001", kind: .text, text: "One sentence.")])
        let document = try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01"))
        await state.playReader(document, segment: 0, target: nil)
        #expect(await eventually {          // each piece ends as it comes: the chapter is soon over
            state.player.endPlayingPiece()
            return state.readerEnded != nil
        })
        #expect(!state.player.isPlaying)
        await state.togglePlayback()
        #expect(state.player.queuedPieces.first == 0)
        #expect(state.readerEnded == nil && state.player.isPlaying)
    }

    @Test(arguments: ["plays", "superseded", "neither"])
    func aListClickSaysAReadingErrorOnlyWhenNothingPlays(_ how: String) async throws {
        let server = try await Self.studio()
        await server.on("GET /studio/books/b_off1/sections/s01/reading", status: 500, json: #"{"error":{"message":"Broken."}}"#)
        if how == "neither" {
            await server.on("GET /studio/books/b_off1/chapters/s01/audio", status: 500, json: #"{"error":{"message":"No file."}}"#)
        }
        let gate = RequestGate()
        let held = "/studio/books/b_off1/sections/s01/reading"
        let state = Self.state(APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: tempDir().appending(path: "api.token"),
                                         transport: { request in
                                             if request.url?.path == held { await gate.hold() }
                                             return try await server.handle(request)
                                         }))
        defer { state.stopPlayback() }
        let click = Task { await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "1") }
        #expect(await eventually { await gate.held == 1 })
        if how == "superseded" { state.stopPlayback() }
        await gate.open()
        await click.value
        switch how {
        case "neither": #expect(state.alert == "No file.")
        case "plays":
            #expect(state.player.item == Self.chapter("s01"))
            #expect(state.alert == nil)
        default: #expect(state.alert == nil && state.player.item == nil)
        }
    }

    // MARK: Between two chapters

    /// A piece read live that sounds for ten minutes (the fixture's can't be played, so it ends as it comes).
    private static let soundingPiece = sounding(secondUntil: 6)

    /// Its first and third sentence take three seconds, its second lasts from the third second until `end`.
    private static func sounding(secondUntil end: Double) -> String {
        #"""
        {"paragraph_id": "s01.p001", "format": "m4a", "voice": "drama3-narrator", "duration_s": \#(LongSilence.seconds),
         "sentences": [{"start": 0, "end": 4, "t0": 0, "t1": 3}, {"start": 5, "end": 9, "t0": 3, "t1": \#(end)},
                       {"start": 10, "end": 16, "t0": \#(end), "t1": \#(end + 3)}], "audio": "\#(LongSilence.audio.base64EncodedString())"}
        """#
    }

    /// Paragraphs of three sentences.
    private static func text(_ sid: String, paragraphs: Int = 3) -> SectionText {
        SectionText(id: sid, title: "", paragraphs: (1...paragraphs).map {
            SectionParagraph(id: "\(sid).p00\($0)", kind: .text, text: "One. Two. Three.",
                             sentences: [TextSpan(start: 0, end: 4), TextSpan(start: 5, end: 9), TextSpan(start: 10, end: 16)])
        })
    }

    private static func live(_ sid: String, book: String = "b_off1") -> AudioPlayer.Item { .live(bookID: book, sectionID: sid) }

    /// The app at this Mac's Studio or another's, with the requests to `path` held by `gate`.
    private static func state(_ server: StubServer, holding path: String, gate: RequestGate, remote: Bool) -> AppState {
        guard !remote else { return state(gatedClient(server, holding: path, gate: gate)) }
        return state(APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: tempDir().appending(path: "api.token"),
                               transport: { request in
                                   if request.url?.path == path { await gate.hold() }
                                   return try await server.handle(request)
                               }))
    }

    /// s01, started on the Read page, has come to its end and s02 is on its way: `gate` holds its reading, or (`file`, on
    /// the Studio's own Mac) its audio. `ended`, `next`: "live" or "rendered".
    private func betweenChapters(_ ended: String, _ next: String, _ gate: RequestGate,
                                 file: Bool = false) async throws -> (AppState, StubServer) {
        let rendered = ["s01": ended, "s02": next, "s03": "rendered"].filter { $0.value == "rendered" }.map(\.key)
        let server = try await Self.studio(rendered)
        for sid in ["s01", "s02"] where !rendered.contains(sid) {
            await server.on("GET /studio/books/b_off1/sections/\(sid)/reading",
                            json: #"{"section_id": "\#(sid)", "rendered": false, "segments": []}"#)
            await server.on("POST /studio/books/b_off1/sections/\(sid)/live", json: Self.soundingPiece)
        }
        let state = Self.state(server, holding: "/studio/books/b_off1/" + (file ? "chapters/s02/audio" : "sections/s02/reading"),
                               gate: gate, remote: !file)
        state.books = Self.books(rendered: rendered)
        Self.listsTheYosemite(state)
        for sid in ["s01", "s02"] { state.sectionTexts["b_off1/\(sid)"] = Self.text(sid) }
        await state.loadReading(bookID: "b_off1", sectionID: "s01")
        let document = try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01"))
        if ended == "live" {   // from its last paragraph
            await state.playReader(document, segment: document.segments.count - 1, target: nil)
            try #require(await eventually { !state.player.isStarved })
            state.player.endPlayingPiece()
        } else {
            await state.playReader(document, at: 0)
            try #require(await eventually { state.player.duration > 0 && state.player.isPlaying })
            state.player.seek(to: state.player.duration)
        }
        try #require(await eventually { await gate.held == 1 })
        return (state, server)
    }

    /// Nothing pressed: the player shows what is coming, and it starts. The page doesn't offer what is already coming.
    @Test(arguments: ["live", "rendered"], ["live", "rendered"])
    func betweenTwoChaptersTheNextShowsAsLoadingAndStarts(_ ended: String, _ next: String) async throws {
        let gate = RequestGate()
        let (state, server) = try await betweenChapters(ended, next, gate)
        defer { state.stopPlayback() }
        let book = state.books[0], item = next == "live" ? Self.live("s02") : Self.chapter("s02")
        #expect(state.nowPlaying?.kind == (next == "live" ? .live(sectionID: "s02") : .chapter(sectionID: "s02")))
        #expect(state.nowPlaying?.title == book.sections[1].shortTitle)
        #expect(state.nowPlaying?.isLoading == true && state.playButton == .loading)
        #expect(state.nextOffered(over: book.sections[0], in: book) == nil)
        #expect(await eventually { await Self.patches(server) == 1 })   // s01's start
        await gate.open()
        #expect(await eventually { state.player.item == item && state.nowPlaying?.isLoading == false })
        #expect(state.player.isPlaying && state.readerEnded == nil)
        #expect(state.readerPlace(bookID: "b_off1").sectionID == "s02")
        #expect(await eventually { await Self.patches(server) == 2 })   // and s02's
    }

    /// Started from a list, the going on doesn't mark the book Reading, whatever is pressed meanwhile.
    @Test(arguments: ["nothing", "next"])
    func betweenTwoChaptersOfAListNothingIsMarked(_ pressed: String) async throws {
        let server = try await Self.studio()
        let gate = RequestGate()
        let state = Self.state(server, holding: "/studio/books/b_off1/sections/s02/reading", gate: gate, remote: true)
        defer { state.stopPlayback() }
        Self.listsTheYosemite(state)
        await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "1")
        let goingOn = Task { await state.continueReading(after: Self.chapter("s01")) }
        #expect(await eventually { await gate.held == 1 })
        let press = pressed == "next" ? Task { await state.playNeighbor(1) } : nil
        #expect(await eventually(within: 10) { pressed == "nothing" || state.player.item == Self.chapter("s03") })   // after the one coming
        await gate.open()
        await goingOn.value
        await press?.value
        #expect(state.player.item == Self.chapter(pressed == "next" ? "s03" : "s02"))
        try await Task.sleep(for: .milliseconds(50))
        #expect(await Self.patches(server) == 0)
    }

    @Test(arguments: ["live", "rendered"])
    func playBetweenTwoChaptersCancelsThenPlaysTheFinishedOneAgain(_ ended: String) async throws {
        let gate = RequestGate()
        let (state, server) = try await betweenChapters(ended, ended, gate)
        defer { state.stopPlayback() }
        let book = state.books[0], item = ended == "live" ? Self.live("s01") : Self.chapter("s01")
        let pieces = "POST /studio/books/b_off1/sections/s01/live", asked = await server.calls(pieces)
        await state.playOrPause()
        #expect(state.player.item == item && !state.player.isPlaying)
        #expect(state.nowPlaying?.isLoading == false && state.playButton == .paused)
        #expect(state.nextOffered(over: book.sections[0], in: book)?.id == "s02")
        await gate.open()
        #expect(await eventually { await server.calls("GET /studio/books/b_off1/sections/s02/reading") == 1 })
        try await Task.sleep(for: .milliseconds(50))   // the answer starts nothing
        #expect(state.player.item == item && !state.player.isPlaying)
        #expect(await Self.patches(server) == 1)
        await state.playOrPause()
        #expect(state.player.item == item && state.player.isPlaying && state.readerEnded == nil)
        if ended == "live" {
            #expect(await server.calls(pieces) > asked)
            #expect(await eventually { state.player.queuedPieces.first == 0 && !state.player.isStarved })
        } else {
            #expect(state.player.currentTime < LongSilence.half)
        }
    }

    /// The next chapter's audio has to be downloaded first: until it is here, the finished one is what Play goes back to.
    @Test(arguments: ["live", "rendered"])
    func playWhileTheNextChaptersAudioComesGoesBackToTheFinishedOne(_ ended: String) async throws {
        let gate = RequestGate()
        let (state, _) = try await betweenChapters(ended, "rendered", gate, file: true)
        defer { state.stopPlayback() }
        let book = state.books[0], item = ended == "live" ? Self.live("s01") : Self.chapter("s01")
        #expect(state.nowPlaying?.kind == .chapter(sectionID: "s02") && state.nowPlaying?.isLoading == true)
        await state.playOrPause()
        #expect(state.player.item == item && !state.player.isPlaying && state.nowPlaying?.isLoading == false)
        #expect(state.nextOffered(over: book.sections[0], in: book)?.id == "s02")
        await gate.open()
        await state.playOrPause()
        #expect(await eventually { state.player.item == item && state.player.isPlaying && !state.player.isStarved })
        #expect(state.player.currentTime < LongSilence.half && state.readerEnded == nil)
    }

    @Test(arguments: ["live", "rendered"])
    func aChapterChosenBetweenTwoChaptersWins(_ ended: String) async throws {
        let gate = RequestGate()
        let (state, server) = try await betweenChapters(ended, ended, gate)
        defer { state.stopPlayback() }
        await state.playChapter(bookID: "b_off1", sectionID: "s03", title: "3")
        #expect(state.player.item == Self.chapter("s03") && state.readerEnded == nil)
        await gate.open()
        #expect(await eventually { await server.calls("GET /studio/books/b_off1/sections/s02/reading") == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(state.player.item == Self.chapter("s03") && state.nowPlaying?.isLoading == false)
        #expect(state.live == nil)
    }

    /// The voice menu shows while the next chapter is on its way: the voice is that one's.
    @Test func aVoiceChosenBetweenTwoLiveChaptersReadsTheNext() async throws {
        let gate = RequestGate()
        let (state, server) = try await betweenChapters("live", "live", gate)
        defer { state.stopPlayback() }
        await state.setLiveVoice("drama3-other", bookID: "b_off1")
        #expect(state.nowPlaying?.kind == .live(sectionID: "s02") && state.nowPlaying?.isLoading == true)
        await gate.open()
        #expect(await eventually { state.player.item == Self.live("s02") && !state.player.isStarved })
        #expect(state.live?.requestedVoice == "drama3-other")
        let asked = await server.requests.first { $0.url?.path == "/studio/books/b_off1/sections/s02/live" }
        #expect(bodyJSON(asked)?["voice"] as? String == "drama3-other")
    }

    /// The next chapter's first piece is read ahead, and is still on its way when another voice is chosen: nothing of the
    /// next chapter sounds in the old one.
    @Test func aPieceReadAheadInTheOldVoiceIsNotPlayed() async throws {
        let server = try await Self.studio([])
        let next = "/studio/books/b_off1/sections/s02/live", gate = RequestGate()
        for sid in ["s01", "s02"] {
            await server.on("GET /studio/books/b_off1/sections/\(sid)/reading",
                            json: #"{"section_id": "\#(sid)", "rendered": false, "segments": []}"#)
            await server.on("POST /studio/books/b_off1/sections/\(sid)/live", json: Self.soundingPiece)
        }
        let state = Self.state(gatedClient(server, holding: next, gate: gate))
        defer { state.stopPlayback() }
        state.books = Self.books(rendered: [])
        for sid in ["s01", "s02"] { state.sectionTexts["b_off1/\(sid)"] = Self.text(sid) }
        await state.playReader(try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01")), segment: 0, target: nil)
        let session = try #require(state.live)
        let ahead = Task { await state.readNextChapterAhead(after: session) }
        try #require(await eventually { await gate.held == 1 })
        await state.setLiveVoice("drama3-other", bookID: "b_off1")
        await gate.open()
        await ahead.value
        await state.playNeighbor(1)
        try #require(await eventually { state.player.item == Self.live("s02") && !state.player.isStarved })
        #expect(state.live?.requestedVoice == "drama3-other")
        // Its first piece was asked for again, in the voice chosen.
        let first = await server.requests.filter { $0.url?.path == next }.compactMap(bodyJSON).filter { $0["paragraph_id"] as? String == "s02.title" }
        #expect(first.map { $0["voice"] as? String } == [nil, "drama3-other"])
    }

    /// The chapter that ended was still being asked for its page's text: that request's end isn't the end of the next one's.
    @Test func goingOnIsARequestOfItsOwn() async throws {
        let server = try await Self.studio(["s01", "s02"])
        await server.on("GET /studio/books/b_off1/sections/s01/reading", status: 409, json: #"{"error":{"message":"Gone."}}"#)
        await server.on("GET /studio/books/b_off1/sections/s01",
                        json: #"{"id":"s01","title":"t","paragraphs":[{"id":"s01.p001","kind":"text","text":"One."}]}"#)
        let text = RequestGate(), next = RequestGate()
        let state = Self.state(APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()),
                                         transport: { request in
                                             switch request.url?.path {
                                             case "/studio/books/b_off1/sections/s01": await text.hold()
                                             case "/studio/books/b_off1/sections/s02/reading": await next.hold()
                                             default: break
                                             }
                                             return try await server.handle(request)
                                         }))
        defer { state.stopPlayback() }
        let first = Task { await state.playOffered("s01", bookID: "b_off1") }
        try #require(await eventually { await text.held == 1 && state.player.item == Self.chapter("s01") })
        let goingOn = Task { await state.continueReading(after: Self.chapter("s01")) }
        try #require(await eventually { await next.held == 1 })
        await text.open()
        await first.value
        #expect(state.nowPlaying?.kind == .chapter(sectionID: "s02") && state.nowPlaying?.isLoading == true)
        await next.open()
        await goingOn.value
        #expect(state.player.item == Self.chapter("s02") && state.nowPlaying?.isLoading == false)
    }

    /// The Studio goes while a chapter that isn't rendered is on its way: Drama 3 is there, so the finished one stays.
    @Test func theStudioGoneBetweenTwoChaptersLeavesTheFinishedOne() async throws {
        let server = try await Self.studio(["s01"])
        let gate = RequestGate()
        let (state, store) = try offlineAppState(client: gatedClient(server, holding: "/studio/books/b_off1/sections/s02/reading", gate: gate))
        defer { state.stopPlayback() }
        try store.write(encoded(Self.text("s02")), "sections/s02.json", bookID: "b_off1")
        state.books = Self.books(rendered: ["s01"])
        state.connection = .live
        await state.playChapter(bookID: "b_off1", sectionID: "s01", title: "1")
        let goingOn = Task { await state.continueReading(after: Self.chapter("s01")) }
        #expect(await eventually { await gate.held == 1 })
        state.connection = .unreachable("lost")
        await gate.open()
        await goingOn.value
        #expect(state.player.item == Self.chapter("s01") && state.live == nil)
        #expect(state.nowPlaying?.isLoading == false && state.alert == AppState.notDownloaded)
    }

    // MARK: A live chapter that ends with nothing to say

    /// s01 (not rendered) read live from `paragraph`; its last paragraph, the second, has no audio (a piece with nothing
    /// to say), and its answer waits for `gate`. s02 is rendered.
    private func endingSilently(from paragraph: Int, goesOn: Bool = true, _ gate: RequestGate) async throws -> AppState {
        let server = try await Self.studio(["s02"])
        let pieces = "POST /studio/books/b_off1/sections/s01/live"
        await server.on(pieces, json: Self.soundingPiece)
        await server.on(pieces + "/silent", json: #"{"paragraph_id": "s01.p002", "sentences": [], "audio": ""}"#)
        let state = Self.state(APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()),
                                         transport: { request in
                                             var request = request
                                             if bodyJSON(request)?["paragraph_id"] as? String == "s01.p002" {
                                                 await gate.hold()
                                                 request.url?.append(path: "silent")
                                             }
                                             return try await server.handle(request)
                                         }))
        state.books = Self.books(rendered: ["s02", "s03"])
        state.setReaderContinues(goesOn)
        state.sectionTexts["b_off1/s01"] = Self.text("s01", paragraphs: 2)
        let document = try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01"))
        let segment = try #require(document.segments.firstIndex { $0.paragraphId == "s01.p00\(paragraph)" })
        await state.playReader(document, segment: segment, target: nil)
        return state
    }

    /// Whether the silent piece is here before the voice comes to it, comes after that, or is the one clicked.
    @Test(arguments: ["here before", "comes after", "clicked"], [true, false])
    func aLiveChapterEndsAfterASilentLastPiece(_ silence: String, goesOn: Bool) async throws {
        let gate = RequestGate()
        if silence != "comes after" { await gate.open() }
        let state = try await endingSilently(from: silence == "clicked" ? 2 : 1, goesOn: goesOn, gate)
        defer { state.stopPlayback() }
        if silence != "clicked" {
            try #require(await eventually { !state.player.isStarved && (silence == "comes after" || state.live?.ready.count == 2) })
            state.player.endPlayingPiece()
            if silence == "comes after" {
                #expect(state.player.isPlaying && state.player.isStarved && state.readerEnded == nil)   // it waits
                await gate.open()
            }
        }
        if goesOn {
            #expect(await eventually(within: 10) { state.player.item == Self.chapter("s02") && state.player.isPlaying })
        } else {
            #expect(await eventually(within: 10) { state.readerEnded == "b_off1/s01" })
            #expect(state.player.item == Self.live("s01") && !state.player.isPlaying && state.playButton == .paused)
        }
    }

    /// Paused while that piece is awaited, the chapter ends when Play is pressed, not by itself.
    @Test func pausedBeforeASilentLastPieceTheChapterEndsOnPlay() async throws {
        let gate = RequestGate()
        let state = try await endingSilently(from: 1, gate)
        defer { state.stopPlayback() }
        try #require(await eventually { !state.player.isStarved })
        state.player.endPlayingPiece()
        await state.playOrPause()
        #expect(!state.player.isPlaying)
        await gate.open()
        try #require(await eventually { state.live?.ready.count == 2 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(state.player.item == Self.live("s01") && !state.player.isPlaying && state.readerEnded == nil)
        await state.playOrPause()
        #expect(await eventually(within: 10) { state.player.item == Self.chapter("s02") && state.player.isPlaying })
    }

    /// Paused in its last moment, the news of the end comes after the pause: the chapter isn't over, and Play reads its
    /// last piece again.
    @Test func pausedAsItEndsALiveChapterIsNotOver() async throws {
        let server = try await Self.studio(["s02"])
        await server.on("POST /studio/books/b_off1/sections/s01/live", json: Self.soundingPiece)
        let state = Self.state(remoteClient(server))
        defer { state.stopPlayback() }
        state.books = Self.books(rendered: ["s02", "s03"])
        state.sectionTexts["b_off1/s01"] = Self.text("s01", paragraphs: 2)
        let document = try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01"))
        await state.playReader(document, segment: document.segments.count - 1, target: nil)
        try #require(await eventually { !state.player.isStarved })
        let last = state.player.queuedPieces
        await state.playOrPause()
        state.player.endPlayingPiece()
        try await Task.sleep(for: .milliseconds(100))
        #expect(state.player.item == Self.live("s01") && state.nowPlaying?.isLoading == false && state.readerEnded == nil)
        #expect(state.playButton == .paused)
        await state.playOrPause()
        #expect(await eventually { state.player.queuedPieces == last && state.player.player.rate == 1 })
        #expect(state.player.item == Self.live("s01") && state.player.isPlaying)
    }

    // MARK: Another voice for a chapter that isn't being read

    /// While the player shows ▶, choosing a voice starts nothing and asks the Studio for nothing. Play then reads on in it,
    /// from the sentence it had come to.
    @Test(arguments: ["paused", "stopped by the Mac", "a piece refused"])
    func anotherVoiceWaitsForPlay(_ stopped: String) async throws {
        let server = StubServer()
        let pieces = "/studio/books/b_off1/sections/s01/live"
        // A long second sentence: the voice is still in it when another test has kept the main thread from looking for seconds.
        let piece = Self.sounding(secondUntil: LongSilence.half)
        await server.on("POST " + pieces, json: piece)
        if stopped == "a piece refused" { await server.on("POST " + pieces, status: 503, json: #"{"error": {"message": "Server busy."}}"#) }
        let state = Self.state(remoteClient(server))
        defer { state.stopPlayback() }
        state.books = Self.books(rendered: [])
        state.sectionTexts["b_off1/s01"] = Self.text("s01")
        let place = SentenceRef(segment: 2, sentence: 1)
        await state.playLive(try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01")), from: place)
        if stopped == "a piece refused" {
            try #require(state.live?.failure == "Server busy.")
            await server.on("POST " + pieces, json: piece)
        } else {
            try #require(await eventually { state.liveRequests.isEmpty && state.player.isPlaying && Self.sentence(state) == place })
            if stopped == "paused" { await state.playOrPause() } else {   // as when the headphones go
                // Just started, AVPlayer goes back to its rate for a moment: it has stopped once it says so itself.
                try #require(await eventually {
                    if state.player.player.rate != 0 { state.player.player.pause() }
                    try? await Task.sleep(for: .milliseconds(200))
                    return state.player.player.rate == 0 && state.player.player.timeControlStatus == .paused
                })
                state.player.tick(state.player.playbackTime(), rate: 0)
            }
        }
        #expect(state.playButton == .paused)
        let before = await server.requests.count
        for voice in ["drama3-2008", "drama3-other"] { await state.setLiveVoice(voice, bookID: "b_off1") }
        try await Task.sleep(for: .milliseconds(50))
        #expect(state.playButton == .paused && !state.player.isPlaying && state.player.player.rate == 0)
        #expect(state.player.item == Self.live("s01") && Self.sentence(state) == place)
        #expect(await server.requests.count == before && state.liveRequests.isEmpty)
        await state.playOrPause()
        #expect(await eventually { state.player.isPlaying && !state.player.isStarved && Self.sentence(state) == place })
        let asked = await server.requests.dropFirst(before).filter { $0.url?.path == pieces }.map(bodyJSON)
        #expect(asked.contains { $0?["paragraph_id"] as? String == "s01.p002" })
        #expect(asked.allSatisfy { $0?["voice"] as? String == "drama3-other" })
    }

    /// Its end stays its end: the next one is still offered, and Play starts it again, in the new voice.
    @Test func anotherVoiceAfterALiveChaptersEndLeavesItEnded() async throws {
        let server = StubServer()
        await server.on("POST /studio/books/b_off1/sections/s01/live", json: Self.soundingPiece)
        let state = Self.state(remoteClient(server))
        defer { state.stopPlayback() }
        state.books = Self.books(rendered: ["s02", "s03"])
        state.setReaderContinues(false)
        state.sectionTexts["b_off1/s01"] = Self.text("s01")
        await state.playReader(try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01")), segment: 3, target: nil)
        try #require(await eventually { !state.player.isStarved })
        state.player.endPlayingPiece()
        try #require(await eventually { state.readerEnded == "b_off1/s01" })
        await state.setLiveVoice("drama3-other", bookID: "b_off1")
        let book = state.books[0]
        #expect(!state.player.isPlaying && state.nextOffered(over: book.sections[0], in: book)?.id == "s02")
        await state.playOrPause()
        #expect(state.player.isPlaying && state.live?.current == 0 && state.live?.requestedVoice == "drama3-other")
    }

    // MARK: A chapter read live whose text is another by now

    /// The sentence read live, or waited for.
    private static func sentence(_ state: AppState) -> SentenceRef? {
        let position = state.player.livePosition()
        return (position.flatMap { state.live?.cursor(piece: $0.piece, time: $0.time) } ?? state.live?.waitingCursor)?.sentence
    }

    /// The sentence buttons and the voice stay on, so they work, in the text the reading began with: another one has
    /// other paragraphs (without its book, not even the spoken title), where its places mean nothing.
    @Test(arguments: ["rendered meanwhile", "another text", "its book no longer listed"])
    func aLiveChapterGoesOnInTheTextItBeganWith(_ what: String) async throws {
        let state = PreviewData.appState(tab: .read)
        let id = PreviewData.bookID, key = AppState.readingKey(id, "s09")
        state.sectionTexts[key] = PreviewData.bigTreesText
        let document = try #require(state.readerDocument(bookID: id, sectionID: "s09"))
        let last = document.segments.count - 1
        await state.playLive(document, from: SentenceRef(segment: last, sentence: 0))
        let (item, title) = (state.player.item, state.player.title)
        let short = SectionParagraph(id: "s09.p001", kind: .text, text: "Short.")
        switch what {
        case "rendered meanwhile":
            let segments = PreviewData.readerSegments(title: "Chapter 7.", sectionID: "s09", paragraphs: [short], words: true)
            state.readings[key] = SectionReading(sectionId: "s09", rendered: true, audio: ReadingAudio(file: "/tmp/07.m4a", durationS: 5),
                                                 timing: .words, segments: segments)
            #expect(state.readerDocument(bookID: id, sectionID: "s09")?.isLive == false)
        case "another text": state.sectionTexts[key] = SectionText(id: "s09", title: "", paragraphs: [short])
        default: state.books.removeAll { $0.id == id }
        }
        #expect(state.nowPlaying?.canSkip == true)
        await state.skipLiveSentence(1)
        #expect(Self.sentence(state) == SentenceRef(segment: last, sentence: 1))
        await state.skipLiveSentence(-1)
        await state.skipLiveSentence(-1)
        let before = SentenceRef(segment: last - 1, sentence: document.segments[last - 1].sentences.count - 1)
        #expect(Self.sentence(state) == before)
        await state.setLiveVoice("drama3-2008", bookID: id)
        #expect(state.live?.requestedVoice == "drama3-2008" && Self.sentence(state) == before)
        #expect(state.player.item == item && state.player.title == title && state.player.isPlaying)
    }

    /// s01 read live from its first paragraph, the pieces after it refused; then its render is done and its reading loaded.
    private func refusedThenRendered() async throws -> (AppState, StubServer) {
        let server = try await Self.studio()
        await server.on("DELETE /studio/books/b_off1", json: "{}")
        await server.on("POST /studio/books/b_off1/sections/s01/live",
                        sequence: [.json(Self.soundingPiece), .json(#"{"error": {"message": "Server busy."}}"#, status: 503)])
        let state = Self.state(remoteClient(server))
        state.books = Self.books(rendered: [])
        state.sectionTexts["b_off1/s01"] = Self.text("s01")
        await state.playReader(try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01")), segment: 1, target: nil)
        try #require(await eventually { state.live?.failure == "Server busy." })
        state.books = Self.books()
        await state.loadReading(bookID: "b_off1", sectionID: "s01")
        try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01")?.isLive == false)
        return (state, server)
    }

    @Test func aRefusedPieceOfAChapterRenderedMeanwhileIsAskedForAgain() async throws {
        let (state, server) = try await refusedThenRendered()
        defer { state.stopPlayback() }
        state.player.endPlayingPiece()
        #expect(state.playButton == .paused && state.player.isStarved)
        await server.on("POST /studio/books/b_off1/sections/s01/live", json: Self.soundingPiece)
        await state.playOrPause()
        #expect(state.live?.failure == nil && state.playButton == .playing)
        #expect(await eventually(within: 10) { state.player.queuedPieces.first == 2 && !state.player.isStarved })   // the second paragraph
        #expect(state.player.item == Self.live("s01") && state.player.isPlaying)
    }

    /// Its book deleted, there is nothing left to skip in, to read in another voice or to ask for again.
    @Test func aDeletedBooksLiveChapterStaysSilent() async throws {
        let (state, server) = try await refusedThenRendered()
        let pieces = "POST /studio/books/b_off1/sections/s01/live"
        await state.deleteBook("b_off1")
        let asked = await server.calls(pieces)
        await state.skipLiveSentence(1)
        await state.setLiveVoice("drama3-other", bookID: "b_off1")
        await state.togglePlayback()
        #expect(state.live == nil && state.player.item == nil && state.nowPlaying == nil && state.liveRequests.isEmpty)
        #expect(await server.calls(pieces) == asked)
    }
}

private extension NowPlaying {
    func titled(_ title: String) -> NowPlaying {
        var copy = self
        copy.title = title
        return copy
    }
}
