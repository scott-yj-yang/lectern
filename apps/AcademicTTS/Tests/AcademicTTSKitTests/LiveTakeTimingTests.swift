import Foundation
import Testing
@testable import AcademicTTSKit

/// A real take from the service (Take 24, the avalanche passage, word timings from the forced
/// aligner): it decodes, and playback lands on the words the service timed — including words
/// with "ñ" and a curly apostrophe, where scalar offsets and Swift string indices differ.
@Suite("A real take's word timings")
struct LiveTakeTimingTests {
    private func take() throws -> Take { try decodeFixture(Take.self, "live_take_words") }

    @Test func decodesEveryWordAndSentence() throws {
        let take = try take()
        #expect(take.name == "Expr 0 · sentence pause 0.6 s")
        #expect(take.segments.map(\.words.count) == [5, 468])
        #expect(take.segments.map(\.sentences.count) == [1, 18])
        #expect(take.settings.advanced.sentencePauseS == 0.6)
    }

    /// Times are the midpoints of words the service timed (Python slices of the same text).
    @Test(arguments: [
        (2.92, 0, "Few"), (25.24, 57, "at"), (46.28, 111, "cañon"), (60.32, 150, "three"),
        (93.69, 237, "cañon"), (121.37, 302, "cañon"), (191.38, 454, "Elijah’s"), (197.34, 467, "exciting."),
    ])
    func playbackLandsOnTheTimedWord(time: Double, index: Int, word: String) throws {
        let take = try take()
        let cursor = try #require(PlaybackCursor(segments: take.segments, time: time))
        #expect(cursor.segment == 1)
        #expect(cursor.highlight.word == index)
        let segment = take.segments[1]
        #expect(segment.words[index].text(in: segment.text) == word)
    }

    @Test func clickingAWordPlaysFromItsStart() throws {
        let segment = try take().segments[1]
        let target = TextTarget.word(237)
        #expect(SeekTarget.time(for: target, in: segment) == segment.words[237].t0)
    }

    @Test func wordsKnowTheirSentence() throws {
        let take = try take()
        let cursor = try #require(PlaybackCursor(segments: take.segments, time: 25.24))
        #expect(cursor.highlight.sentence == 1)        // "In all my mountaineering …" (chars 104–338)
    }
}
