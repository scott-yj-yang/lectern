import Foundation
import Testing
@testable import LecternKit

/// What the Read page highlights while its text isn't the one the voice reads: the chapter was rendered, or rendered
/// again, while it played.
@Suite("The highlight stays with the voice")
@MainActor
struct ReaderHighlightTests {
    private static let bookID = PreviewData.bookID, key = AppState.readingKey(bookID, "s09")

    /// The words highlighted in `document`: a word, a sentence or a paragraph.
    private static func highlighted(_ state: AppState, in document: ReaderDocument) -> String? {
        guard let cursor = state.readerCursor(for: document) else { return nil }
        let segment = document.segments[cursor.segment]
        switch cursor.highlight {
        case .none: return nil
        case .paragraph: return segment.text
        case .sentence(let i): return segment.sentences[i].text(in: segment.text)
        case .word(let i, _): return segment.words[i].text(in: segment.text)
        }
    }

    /// The demo's chapter 7, not rendered, read live from a sentence of its second paragraph.
    private static func readingLive() async throws -> (AppState, ReaderDocument) {
        let state = PreviewData.appState(tab: .read)
        state.sectionTexts[key] = PreviewData.bigTreesText
        let document = try #require(state.readerDocument(bookID: bookID, sectionID: "s09"))
        await state.playLive(document, from: SentenceRef(segment: 2, sentence: 1))
        return (state, document)
    }

    /// Its render is done: the page shows that text, whose paragraphs may stand in other places (this one read no title),
    /// and the highlight goes on with the voice.
    @Test func aChapterRenderedWhileItIsReadLiveKeepsTheHighlight() async throws {
        let (state, live) = try await Self.readingLive()
        let sentences = live.segments[2].sentences.map { $0.text(in: live.segments[2].text) }
        #expect(Self.highlighted(state, in: live) == sentences[1])
        let segments = PreviewData.readerSegments(title: "Chapter 7.", sectionID: "s09", paragraphs: PreviewData.bigTreesText.paragraphs, words: true)
        state.readings[Self.key] = SectionReading(sectionId: "s09", rendered: true, audio: ReadingAudio(file: "/tmp/07.m4a", durationS: 5),
                                                  timing: .words, segments: Array(segments.dropFirst()))
        let page = try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s09"))
        #expect(!page.isLive && page.index(ofParagraph: live.segments[2].paragraphId) == 1)
        #expect(Self.highlighted(state, in: page) == sentences[1])
        #expect(state.isReadAloud(page))   // so the page keeps looking where the voice is
        await state.skipLiveSentence(1)
        #expect(Self.highlighted(state, in: page) == sentences[2])
        await state.togglePlayback()
        #expect(Self.highlighted(state, in: page) == sentences[2] && !state.isReadAloud(page))
    }

    /// Another text of the chapter: the paragraph read isn't in it, so nothing there is highlighted.
    @Test func aTextWithoutTheParagraphReadHighlightsNothing() async throws {
        let (state, _) = try await Self.readingLive()
        state.sectionTexts[Self.key] = SectionText(id: "s09", title: "", paragraphs: PreviewData.bigTreesText.paragraphs.map {
            SectionParagraph(id: $0.id, kind: .text, text: "Short. Shorter.",
                             sentences: [TextSpan(start: 0, end: 6), TextSpan(start: 7, end: 15)])
        })
        let page = try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s09"))
        #expect(state.readerCursor(for: page) == nil)
    }

    /// Chapter b_1/s01, "One. Two. Six.", loaded in the player at 120 s, in its second sentence.
    private static func playing(_ reading: SectionReading) async -> AppState {
        let server = StubServer()
        await server.on("GET /studio/books/b_1/chapters/s01/audio", ranged: LongSilence.audio, contentType: "audio/mp4")
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.readings["b_1/s01"] = reading
        await state.playReader(ReaderDocument(bookID: "b_1", reading: reading), at: 120, autoplay: false)
        return state
    }

    /// A new render's reading comes while the old one's audio plays on: its times are another audio's.
    @Test(arguments: ["j_2", "j_1"])   // rendered again, or only packaged again
    func aNewRenderOfTheChapterPlayingKeepsTheHighlight(_ job: String) async throws {
        let old = PlaybackRoutingTests.reading(jobID: "j_1", starts: [0, 100, 200])
        let state = await Self.playing(old)
        defer { state.stopPlayback() }
        #expect(Self.highlighted(state, in: ReaderDocument(bookID: "b_1", reading: old)) == "Two.")
        state.readings["b_1/s01"] = PlaybackRoutingTests.reading(jobID: job, starts: [0, 150, 300])
        let page = try #require(state.readerDocument(bookID: "b_1", sectionID: "s01"))
        #expect(Self.highlighted(state, in: page) == "Two.")
        await state.playReader(page, at: 120, autoplay: false)   // a click: that render is loaded, and its own times count
        #expect(Self.highlighted(state, in: page) == "One.")
    }

    /// The same render, its words timed since it started: they are highlighted.
    @Test func theWordsTimedMeanwhileAreHighlighted() async throws {
        var reading = PlaybackRoutingTests.reading(jobID: "j_1", starts: [0, 100, 200])
        let state = await Self.playing(reading)
        defer { state.stopPlayback() }
        reading.segments[0].words = reading.segments[0].sentences.map { TextTiming(start: $0.start, end: $0.end - 1, t0: $0.t0, t1: $0.t1) }
        state.readings["b_1/s01"] = reading
        let page = try #require(state.readerDocument(bookID: "b_1", sectionID: "s01"))
        #expect(state.readerCursor(for: page)?.highlight == .word(1, sentence: 1))
    }

    /// The place is found by its paragraph and the offset in it, as finely as this text is timed.
    @Test func aPlaceInAnotherTextOfTheChapter() {
        func document(_ sentences: [Int], words: [Int] = [], text: String = "One two. Six.") -> ReaderDocument {
            func timings(_ starts: [Int]) -> [TextTiming] { starts.map { TextTiming(start: $0, end: $0 + 3, t0: Double($0), t1: Double($0) + 1) } }
            return ReaderDocument(bookID: "b_1", reading: SectionReading(
                sectionId: "s01", rendered: true, audio: ReadingAudio(file: "/tmp/1.m4a", durationS: 20), timing: .words,
                segments: [TakeSegment(paragraphId: "s01.p001", startS: 0, endS: 20, text: text, cues: [], words: timings(words),
                                       sentences: timings(sentences))]))
        }
        let read = document([0, 9], words: [0, 4, 9])
        let word = PlaybackCursor(segment: 0, highlight: .word(2, sentence: 1))
        #expect(document([0, 9], words: [0, 9]).cursor(word, of: read)?.highlight == .word(1, sentence: 1))
        #expect(document([0, 9]).cursor(word, of: read)?.highlight == .sentence(1))
        // This text has no time for the word: its sentence, not the last timed word before it, which is in another one.
        #expect(document([0, 9], words: [0, 4]).cursor(word, of: read)?.highlight == .sentence(1))
        #expect(document([]).cursor(word, of: read)?.highlight == .paragraph)
        #expect(document([0, 9], words: [0, 4, 9]).cursor(PlaybackCursor(segment: 0, highlight: .sentence(1)), of: read)?.highlight == .sentence(1))
        #expect(read.cursor(PlaybackCursor(segment: 0, highlight: .paragraph), of: read)?.highlight == .paragraph)
        #expect(document([0, 9], text: "Two one. Six.").cursor(word, of: read) == nil)
    }
}
