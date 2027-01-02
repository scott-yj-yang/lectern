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
}
