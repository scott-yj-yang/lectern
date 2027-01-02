import Foundation
import Testing
@testable import LecternKit

/// A rendered chapter whose narrated paragraphs are gone: its text is there and its finished file, but nothing says where in
/// the file a sentence is. It plays that file, and isn't read live as a chapter that was never rendered is.
@Suite("A finished file without its times", .sounding)
@MainActor
struct FinishedFileTests {
    private static let file = AudioPlayer.Item.chapter(bookID: "b_off1", sectionID: "s01")
    private static let route = "GET /studio/books/b_off1/chapters/s01/audio"
    private let server = StubServer()

    /// Chapter 1 on the Read page: no title, and ten paragraphs of two sentences of five characters.
    private func page(remote: Bool = true, rendered: Bool = true) async throws -> (state: AppState, document: ReaderDocument) {
        await server.on("GET /studio/books/b_off1/sections/s01/reading", status: 409, json: #"{"error": {"message": "Its paragraphs are gone."}}"#)
        let paragraphs = (1...10).map {
            SectionParagraph(id: "s01.p0\($0)", kind: .text, text: "Aaaa.Bbbb.", sentences: [TextSpan(start: 0, end: 5), TextSpan(start: 5, end: 10)])
        }
        await server.on("GET /studio/books/b_off1/sections/s01", json: try jsonText(SectionText(id: "s01", title: "", paragraphs: paragraphs)))
        await server.on("POST /studio/books/b_off1/sections/s01/live", status: 503, json: #"{"error": {"message": "Server busy."}}"#)
        if remote { await server.on(Self.route, ranged: LongSilence.audio, contentType: "audio/mp4") } else {
            await server.on(Self.route, bytes: LongSilence.audio, contentType: "audio/mp4")
        }
        let state = AppState(client: remote ? remoteClient(server) : localClient(server), readerMemory: ReaderMemory(defaults: nil))
        var book = offlineBook(rendered: rendered ? ["s01": "j_1"] : [:], durationS: ["s01": LongSilence.seconds])
        (book.sections[0].label, book.sections[0].title) = ("", "")
        state.books = [book]
        (state.selectedBookID, state.page, state.tab) = ("b_off1", .book, .read)
        await state.openReaderSection("s01", bookID: "b_off1")
        return (state, try #require(state.readerDocument(bookID: "b_off1", sectionID: "s01")))
    }

    /// From the sentence clicked, or the paragraph being read, as far into the file as it is into the text. The file here
    /// already is moved in, not fetched again.
    @Test(arguments: [true, false])
    func aClickAndPlayFindTheirPlaceInTheFile(remote: Bool) async throws {
        let (state, document) = try await page(remote: remote)
        defer { state.stopPlayback() }
        #expect(!document.isLive && document.isPlayable && state.offeredPage == document && state.readingProblem(document) == nil)
        state.rememberReaderParagraph("s01.p03", bookID: "b_off1")
        await state.playOrPause()
        #expect(state.player.item == Self.file && state.live == nil && state.alert == nil)
        #expect(await eventually { state.player.isPlaying && state.player.duration > 0 })
        #expect((120..<150).contains(state.player.playbackTime()))
        #expect(state.readerCursor(for: document) == nil)
        let fetched = await server.calls(Self.route)
        if !remote { #expect(fetched == 1) }
        await state.playOrPause()
        await state.playReader(document, segment: 7, target: .sentence(1))
        #expect(state.player.item == Self.file && state.player.isPlaying && (450..<480).contains(state.player.playbackTime()))
        if !remote { #expect(await server.calls(Self.route) == 1) }
        #expect(await server.calls("POST /studio/books/b_off1/sections/s01/live") == 0)
    }

    /// The page doesn't call it a chapter that isn't rendered.
    @Test(arguments: [ReaderLayout.scroll, .pages])
    func thePageSaysWhatAClickDoes(_ layout: ReaderLayout) async throws {
        let (state, _) = try await page()
        defer { state.stopPlayback() }
        state.changeReaderPlace(bookID: "b_off1") { $0.layout = layout }
        let book = try #require(state.selectedBook)
        let tree = AccessibilityTree(ReaderView(book: book).environment(state), height: 600)
        #expect(await eventually { tree.says(PlaybackBarModel.untimed) })
        #expect(!tree.says("hear it read live"))
    }

    /// Rendered while it was read live, its paragraphs gone since: Previous starts the finished file.
    @Test func previousOnItsLiveReadingStartsTheFile() async throws {
        let (state, live) = try await page(rendered: false)
        defer { state.stopPlayback() }
        #expect(live.isLive)
        await state.playReader(live, segment: 2, target: .sentence(0))
        #expect(state.player.item == .live(bookID: "b_off1", sectionID: "s01"))
        state.books = [offlineBook(rendered: ["s01": "j_1"], durationS: ["s01": LongSilence.seconds])]
        await state.playNeighbor(-1)
        #expect(state.player.item == Self.file && state.live == nil)
        #expect(await eventually { state.player.isPlaying && state.player.duration > 0 })
        #expect(state.player.playbackTime() < 30)
    }

    /// The book lists the render that just ended before the chapter's new reading is here: nothing is gone then.
    @Test func justRenderedItWaitsForItsReading() async throws {
        let (state, _) = try await page()
        await server.on("GET /studio/books/b_off1/sections/s01/reading", json: #"{"section_id": "s01", "rendered": false, "segments": []}"#)
        await state.loadReading(bookID: "b_off1", sectionID: "s01")
        #expect(state.readerDocument(bookID: "b_off1", sectionID: "s01")?.isLive == true)
    }

    @Test func neverRenderedItIsReadLive() async throws {
        let (state, document) = try await page(rendered: false)
        defer { state.stopPlayback() }
        #expect(document.isLive)
        await state.playOrPause()
        #expect(state.player.item == .live(bookID: "b_off1", sectionID: "s01"))
    }
}
