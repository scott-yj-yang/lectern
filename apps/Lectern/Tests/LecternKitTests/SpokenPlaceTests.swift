import Foundation
import Testing
@testable import LecternKit

/// How far the voice is in the text, by what is timed: Pages turn by it.
@Suite("Where the voice is in the text")
struct SpokenPlaceTests {
    /// "One two. " of 8 characters, then a sentence of 40.
    private static let text = "One two. " + String(repeating: "abcd ", count: 7) + "abcd."
    private static let sentences = [TextTiming(start: 0, end: 8, t0: 10, t1: 12), TextTiming(start: 9, end: 49, t0: 13, t1: 23)]

    private static func document(words: [TextTiming] = [], sentences: [TextTiming] = sentences) -> ReaderDocument {
        let segment = TakeSegment(paragraphId: "s01.p001", startS: 10, endS: 24, text: text, cues: [], words: words, sentences: sentences)
        return ReaderDocument(bookID: "b", reading: SectionReading(sectionId: "s01", rendered: true, audio: ReadingAudio(file: "/x.m4a", durationS: 24),
                                                                   timing: .sentences, segments: [segment]))
    }

    private static func offset(_ document: ReaderDocument, at time: Double) -> Int? { document.spokenPlace(at: time)?.offset }

    @Test func asMuchOfTheSentenceIsReadAsOfItsTimeIsOver() {
        let document = Self.document()
        #expect(Self.text.count == 49)
        #expect(Self.offset(document, at: 10) == 0 && Self.offset(document, at: 11) == 4)
        #expect(Self.offset(document, at: 12.5) == 7)     // the pause after it: still at its end
        #expect(Self.offset(document, at: 13) == 9 && Self.offset(document, at: 18) == 29)
        #expect(Self.offset(document, at: 23.9) == 48)    // never past its last character
        #expect(document.spokenPlace(at: 18)?.cursor == document.cursor(at: 18))
    }

    @Test func aTimedWordIsWhereItStarts() {
        let document = Self.document(words: [TextTiming(start: 0, end: 3, t0: 10, t1: 11), TextTiming(start: 4, end: 7, t0: 11, t1: 12)])
        #expect(Self.offset(document, at: 10.9) == 0 && Self.offset(document, at: 11.5) == 4)
    }

    /// Only the paragraph is timed: every sentence has its start.
    @Test func aParagraphIsReadAsAWhole() {
        let document = Self.document(sentences: Self.sentences.map { TextTiming(start: $0.start, end: $0.end, t0: 10, t1: 10) })
        #expect(document.cursor(at: 17)?.highlight == .paragraph)
        #expect(Self.offset(document, at: 10) == 0 && Self.offset(document, at: 17) == 24 && Self.offset(document, at: 24) == 48)
    }

    /// An end that isn't known is where the next one starts.
    @Test func aSentenceWithoutAnEndLastsUntilTheNext() {
        let document = Self.document(sentences: [TextTiming(start: 0, end: 8, t0: 10, t1: 10), TextTiming(start: 9, end: 49, t0: 14, t1: 14)])
        #expect(Self.offset(document, at: 12) == 4 && Self.offset(document, at: 19) == 29)
    }

    /// Read live: the sentence is the text's, its times are the piece's.
    @Test func aPieceReadLive() {
        var session = LiveReadingTests.session()   // from the paragraph's third sentence, in its first piece
        #expect(session.waitingPlace == SpokenPlace(cursor: PlaybackCursor(segment: 1, highlight: .sentence(2)), offset: 136))
        session.ready[2] = LiveAudio(sentences: [TextTiming(start: 0, end: 304, t0: 0, t1: 20)], durationS: 21, file: nil)
        let long = LiveReadingTests.segments[1].sentences[3]
        #expect(session.spokenPlace(piece: 2, time: 0) == SpokenPlace(cursor: PlaybackCursor(segment: 1, highlight: .sentence(3)), offset: long.start))
        #expect(session.spokenPlace(piece: 2, time: 10)?.offset == long.start + (long.end - long.start) / 2)
        #expect(session.spokenPlace(piece: 3, time: 5)?.offset == LiveReadingTests.segments[1].sentences[4].start)   // not here yet
    }

    /// The page shows another text of the chapter than is read: the same characters, where the paragraph is the same.
    @Test func inAnotherRendersText() throws {
        let read = Self.document(), place = try #require(read.spokenPlace(at: 18))
        var page = Self.document(sentences: Self.sentences.map { TextTiming(start: $0.start, end: $0.end, t0: $0.t0 * 2, t1: $0.t1 * 2) })
        #expect(page.spokenPlace(place, of: read) == place)
        page.segments[0].text += "!"
        #expect(page.spokenPlace(place, of: read) == nil)
    }
}
