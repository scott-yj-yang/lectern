import Foundation
import Testing
@testable import LecternKit

/// A chapter read live: a click in its text while the Studio is gone, and the buttons for the sentence before and after.
extension NowPlayingTests {
    private static let pieces = "POST /studio/books/b_off1/sections/s01/live"

    /// Chapter 1 read live from its title: what is asked for first is here, and the voice stays in each piece.
    private func readingLive(_ server: StubServer, from ref: SentenceRef = SentenceRef(segment: 0, sentence: 0)) async throws -> (AppState, ReaderDocument) {
        await server.on(Self.pieces, json: Self.sounding(secondUntil: LongSilence.half))
        let (state, _) = try offlineAppState(server)
        state.books = Self.books(rendered: [])
        state.sectionTexts["b_off1/s01"] = Self.text("s01", paragraphs: 8)
        let document = try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01"))
        await state.playLive(document, from: ref)
        try #require(await eventually { state.liveRequests.isEmpty && state.player.queuedPieces.count == 3 && state.player.isPlaying })
        return (state, document)
    }

    private static func lose(_ server: StubServer, _ state: AppState) async {
        await server.failAll(URLError(.cannotConnectToHost))
        state.connection = .unreachable("lost")
    }

    /// The sentences that came before it went still play, where you click them; one that would have to be read now says so, and
    /// leaves the voice where it is.
    @Test func aClickWhenTheStudioIsGonePlaysWhatIsHere() async throws {
        let server = StubServer()
        let (state, document) = try await readingLive(server)
        defer { state.stopPlayback() }
        await Self.lose(server, state)
        let here = SentenceRef(segment: 2, sentence: 1)
        await state.playReader(document, segment: here.segment, target: .sentence(here.sentence))
        #expect(await eventually { !state.player.isStarved && state.player.isPlaying && Self.sentence(state) == here })
        #expect(state.alert == nil)
        let queue = state.player.queuedPieces
        await state.playReader(document, segment: 7, target: .sentence(0))
        #expect(state.player.queuedPieces == queue && state.player.isPlaying && Self.sentence(state) == here)
        #expect(state.alert == AppState.needsStudioToRead)
    }

    /// A sentence ahead couldn't be read: paused and played again, the voice goes on where it was, and it is asked for again.
    @Test func playGoesOnWhereItWasWhenAPieceAheadFailed() async throws {
        let server = StubServer()
        let (state, _) = try await readingLive(server)
        defer { state.stopPlayback() }
        state.live?.failure = "Server busy."
        state.player.seek(to: LongSilence.half)
        await state.playOrPause()
        #expect(!state.player.isPlaying)
        await state.playOrPause()
        #expect(state.player.isPlaying && state.live?.failure == nil)
        #expect(state.player.livePosition().map { $0.piece == 0 && $0.time >= LongSilence.half - 1 } == true)
    }

    // MARK: The sentence before and after

    /// Paused, or stopped by macOS (the headphones go): another sentence is only chosen. Nothing sounds and nothing is asked
    /// for, and Play reads on from there.
    @Test(arguments: ["paused", "stopped by the Mac"], [1, -1, 4])
    func anotherSentenceOfAPausedChapterWaitsForPlay(_ stopped: String, _ steps: Int) async throws {
        let server = StubServer()
        let (state, _) = try await readingLive(server, from: SentenceRef(segment: 2, sentence: 1))
        defer { state.stopPlayback() }
        try #require(await eventually { Self.sentence(state) == SentenceRef(segment: 2, sentence: 1) })
        if stopped == "paused" { await state.playOrPause() } else {
            try #require(await eventually {
                if state.player.player.rate != 0 { state.player.player.pause() }
                return state.player.player.rate == 0 && state.player.player.timeControlStatus == .paused
            })
            state.player.tick(state.player.playbackTime(), rate: 0)
        }
        try #require(state.playButton == .paused)
        let before = await server.requests.count, voice = state.live?.voice
        for _ in 0..<abs(steps) { await state.skipLiveSentence(steps.signum()) }
        let there = SentenceRef(segment: steps == 4 ? 3 : 2, sentence: steps == 1 ? 2 : steps == -1 ? 0 : 2)
        #expect(Self.sentence(state) == there && state.live?.voice == voice)
        #expect(state.playButton == .paused && !state.player.isPlaying && state.player.player.rate == 0)
        #expect(await server.requests.count == before && state.liveRequests.isEmpty)
        await state.playOrPause()
        #expect(await eventually { state.player.isPlaying && !state.player.isStarved && Self.sentence(state) == there })
    }

    /// Over, and then a sentence back: Play reads that one, and not the whole chapter again.
    @Test func aSentenceBackFromTheEndIsWherePlayGoesOn() async throws {
        let server = StubServer()
        let last = SentenceRef(segment: 8, sentence: 0)
        await server.on(Self.pieces, json: Self.sounding(secondUntil: LongSilence.half))
        let state = Self.state(remoteClient(server))
        defer { state.stopPlayback() }
        state.setReaderContinues(false)
        state.books = Self.books(rendered: [])
        state.sectionTexts["b_off1/s01"] = Self.text("s01", paragraphs: 8)
        await state.playLive(try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01")), from: last)
        try #require(await eventually { !state.player.isStarved && state.player.isPlaying })
        state.player.endPlayingPiece()
        try #require(await eventually { state.readerEnded == "b_off1/s01" })
        await state.skipLiveSentence(-1)
        #expect(!state.player.isPlaying && state.readerEnded == nil)
        let there = try #require(Self.sentence(state))
        #expect(there.segment >= 7)
        await state.playOrPause()
        #expect(await eventually { state.player.isPlaying && !state.player.isStarved && Self.sentence(state) == there })
    }
}
