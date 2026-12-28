import CoreGraphics
import Foundation
import Testing
@testable import LecternKit

/// Word and sentence timings (round 2): what is being said at a time, where a click plays from,
/// and how A/B keeps the place in the text.
@Suite("Word and sentence timing")
struct TimingTests {

    static let take = try! decodeFixture(Take.self, "take_timed")
    static var paragraph: TakeSegment { take.segments[0] }

    // MARK: Lookup by time

    @Test func lastStartedIsABinarySearchOnT0() {
        let words = Self.paragraph.words
        #expect(TimingLookup.lastStarted(words, at: 0.0) == nil)      // before the first word
        #expect(TimingLookup.lastStarted(words, at: 0.5) == 0)        // exactly at t0
        #expect(TimingLookup.lastStarted(words, at: 0.74) == 0)       // after t1, before the next: still word 0
        #expect(TimingLookup.lastStarted(words, at: 0.76) == 1)
        #expect(TimingLookup.lastStarted(words, at: 6.3) == 14)       // "When"
        #expect(TimingLookup.lastStarted(words, at: 99) == 23)        // after the last word
        #expect(TimingLookup.lastStarted([], at: 1) == nil)
    }

    @Test func lastStartedMatchesALinearScan() {
        let words = Self.paragraph.words
        for step in 0...1100 {
            let t = Double(step) / 100
            let linear = words.lastIndex { $0.t0 <= t + 1e-9 }
            #expect(TimingLookup.lastStarted(words, at: t) == linear, "t = \(t)")
        }
    }

    @Test func sentenceContainingAWord() {
        let p = Self.paragraph
        #expect(TimingLookup.containing(offset: p.words[0].start, in: p.sentences) == 0)
        #expect(TimingLookup.containing(offset: p.words[13].start, in: p.sentences) == 0)  // "minute."
        #expect(TimingLookup.containing(offset: p.words[14].start, in: p.sentences) == 1)  // "When"
        #expect(TimingLookup.containing(offset: 5, in: []) == nil)
    }

    // MARK: Cursor (what the text highlights)

    @Test func cursorHighlightsTheWordAndItsSentence() throws {
        let segments = Self.take.segments
        let c = try #require(PlaybackCursor(segments: segments, time: 6.3))
        #expect(c.segment == 0)
        #expect(c.highlight == .word(14, sentence: 1))
        #expect(c.highlight(forSegment: 0) == .word(14, sentence: 1))
        #expect(c.highlight(forSegment: 1) == TextHighlight.none)
    }

    @Test func cursorBeforeTheFirstWordShowsTheFirstWord() throws {
        let c = try #require(PlaybackCursor(segments: Self.take.segments, time: 0.1))
        #expect(c.highlight == .word(0, sentence: 0))
    }

    @Test func cursorFallsBackToSentencesThenTheParagraph() throws {
        // The second paragraph has sentences only.
        let s = try #require(PlaybackCursor(segments: Self.take.segments, time: 15))
        #expect(s.segment == 1)
        #expect(s.highlight == .sentence(0))
        // An old take: neither words nor sentences.
        let old = try decodeFixture(Take.self, "take")
        let p = try #require(PlaybackCursor(segments: old.segments, time: 30))
        #expect(p.segment == 1)
        #expect(p.highlight == .paragraph)
        #expect(PlaybackCursor(segments: [], time: 1) == nil)
    }

    @Test func cursorStepsThroughChineseOneCharacterAtATime() throws {
        let text = "月亮升起来。"
        let words = (0..<5).map { TextTiming(start: $0, end: $0 + 1, t0: Double($0), t1: Double($0) + 0.8) }
        let segment = TakeSegment(paragraphId: "p", startS: 0, endS: 5, text: text, cues: [], words: words,
                                  sentences: [TextTiming(start: 0, end: 6, t0: 0, t1: 4.8)])
        for (i, character) in "月亮升起来".enumerated() {
            let c = try #require(PlaybackCursor(segments: [segment], time: Double(i) + 0.4))
            #expect(c.highlight == .word(i, sentence: 0))
            #expect(words[i].text(in: text) == String(character))
        }
    }

    // MARK: Clicks

    @Test func clickPlaysFromTheWordElseSentenceElseParagraph() {
        let take = Self.take
        #expect(SeekTarget.time(for: .word(14), in: take.segments[0]) == 6.2)
        #expect(SeekTarget.time(for: .sentence(1), in: take.segments[0]) == 6.2)
        #expect(SeekTarget.time(for: .sentence(0), in: take.segments[1]) == 11.55)
        #expect(SeekTarget.time(for: nil, in: take.segments[1]) == 11.05)
        // Out of range (stale layout): the paragraph start, never a crash.
        #expect(SeekTarget.time(for: .word(99), in: take.segments[0]) == 0)
        #expect(SeekTarget.time(for: .sentence(7), in: take.segments[1]) == 11.05)
    }

    @Test func hitMapFindsTheWordUnderAPoint() {
        // Two lines, 20 pt high, 9 pt apart: "Few visitors ever" / "see it."
        let map = TextHitMap(boxes: [
            .init(rect: CGRect(x: 0, y: 0, width: 30, height: 20), word: 0, sentence: 0, line: 0),
            .init(rect: CGRect(x: 30, y: 0, width: 5, height: 20), word: nil, sentence: 0, line: 0),
            .init(rect: CGRect(x: 35, y: 0, width: 60, height: 20), word: 1, sentence: 0, line: 0),
            .init(rect: CGRect(x: 95, y: 0, width: 5, height: 20), word: nil, sentence: 0, line: 0),
            .init(rect: CGRect(x: 100, y: 0, width: 35, height: 20), word: 2, sentence: 0, line: 0),
            .init(rect: CGRect(x: 0, y: 29, width: 28, height: 20), word: 3, sentence: 0, line: 1),
            .init(rect: CGRect(x: 33, y: 29, width: 22, height: 20), word: 4, sentence: 0, line: 1),
        ])
        #expect(map.target(at: CGPoint(x: 10, y: 10)) == .word(0))
        #expect(map.target(at: CGPoint(x: 50, y: 2)) == .word(1))
        #expect(map.target(at: CGPoint(x: 32, y: 10)) == .word(0))   // the space: nearest word
        #expect(map.target(at: CGPoint(x: 300, y: 10)) == .word(2))  // right of the line
        #expect(map.target(at: CGPoint(x: 40, y: 26)) == .word(4))   // between the lines: nearer the second
        #expect(map.target(at: CGPoint(x: 40, y: 200)) == nil)       // below the text
        #expect(TextHitMap(boxes: []).target(at: .zero) == nil)
    }

    @Test func hitMapFallsBackToSentences() {
        let map = TextHitMap(boxes: [
            .init(rect: CGRect(x: 0, y: 0, width: 80, height: 20), word: nil, sentence: 0, line: 0),
            .init(rect: CGRect(x: 80, y: 0, width: 90, height: 20), word: nil, sentence: 1, line: 0),
            .init(rect: CGRect(x: 0, y: 29, width: 50, height: 20), word: nil, sentence: nil, line: 1),
        ])
        #expect(map.target(at: CGPoint(x: 100, y: 5)) == .sentence(1))
        #expect(map.target(at: CGPoint(x: 10, y: 35)) == nil)
    }

    @Test func hitMapCanPickSentencesOverWords() {
        // The Read page plays from sentences: a click on a word picks its sentence.
        let map = TextHitMap(boxes: [
            .init(rect: CGRect(x: 0, y: 0, width: 40, height: 20), word: 0, sentence: 0, line: 0),
            .init(rect: CGRect(x: 45, y: 0, width: 40, height: 20), word: 1, sentence: 1, line: 0),
            .init(rect: CGRect(x: 0, y: 29, width: 40, height: 20), word: 2, sentence: 1, line: 1),
        ])
        #expect(map.target(at: CGPoint(x: 50, y: 5), granularity: .sentence) == .sentence(1))
        #expect(map.target(at: CGPoint(x: 50, y: 5)) == .word(1))
        #expect(map.target(at: CGPoint(x: 5, y: 35), granularity: .sentence) == .sentence(1))
        // Where a sentence starts (its ▶ goes beside it).
        #expect(map.firstBox(ofSentence: 1)?.rect.minX == 45)
        #expect(map.firstBox(ofSentence: 1)?.line == 0)
        #expect(map.firstBox(ofSentence: 7) == nil)
    }

    @Test func sentencesWithTheirParagraphsTimesHighlightTheParagraph() throws {
        // A chapter timed only by paragraphs: every sentence starts with its paragraph.
        let reading = try decodeFixture(SectionReading.self, "reading_paragraphs")
        let c = try #require(PlaybackCursor(segments: reading.segments, time: 20))
        #expect(c.segment == 1)
        #expect(c.highlight == .paragraph)
        #expect(c.sentence == nil)
        // A click on a sentence plays from its paragraph's start.
        #expect(SeekTarget.time(for: .sentence(1), in: reading.segments[1]) == reading.segments[1].startS)
        // Sentence-timed: the sentence.
        let timed = try decodeFixture(SectionReading.self, "reading_sentences")
        let s = try #require(PlaybackCursor(segments: timed.segments, time: 20))
        #expect(s.highlight == .sentence(1))
        #expect(s.sentence == SentenceRef(segment: 1, sentence: 1))
    }

    @Test func sentenceRefsAreInReadingOrder() {
        let refs = [SentenceRef(segment: 2, sentence: 0), SentenceRef(segment: 0, sentence: 3), SentenceRef(segment: 0, sentence: 1)]
        #expect(refs.sorted() == [SentenceRef(segment: 0, sentence: 1), SentenceRef(segment: 0, sentence: 3),
                                  SentenceRef(segment: 2, sentence: 0)])
        let run = SentenceRef(segment: 0, sentence: 2)...SentenceRef(segment: 1, sentence: 0)
        #expect(run.contains(SentenceRef(segment: 0, sentence: 9)))
        #expect(!run.contains(SentenceRef(segment: 1, sentence: 1)))
    }

    // MARK: Following the voice

    @Test func followCentersANewParagraphAndStepsThroughTallOnes() throws {
        let segments = Self.take.segments
        let c = try #require(PlaybackCursor(segments: segments, time: 6.3))   // word 14, sentence 1
        // Fits the window: centered once, when it starts.
        #expect(TextFollow.move(for: c, in: segments[0], height: 200, viewport: 600, newParagraph: true)?.anchor == .center)
        #expect(TextFollow.move(for: c, in: segments[0], height: 200, viewport: 600, newParagraph: false) == nil)
        // Taller than the window: the spoken word's place in the paragraph.
        let tall = try #require(TextFollow.move(for: c, in: segments[0], height: 900, viewport: 600, newParagraph: false))
        let fraction = Double(segments[0].words[14].start) / Double(segments[0].text.unicodeScalars.count)
        #expect(abs(tall.anchor.y - fraction) < 1e-9)
        // Its first and last words too are in the window, however tall it is.
        for (word, y) in [(0, 72), (segments[0].words.count - 1, 540)] as [(Int, CGFloat)] {
            let cursor = PlaybackCursor(segment: 0, highlight: .word(word, sentence: nil))
            let anchor = try #require(TextFollow.move(for: cursor, in: segments[0], height: 9000, viewport: 600, newParagraph: false)).anchor.y
            let down = CGFloat(segments[0].words[word].start) / CGFloat(segments[0].text.unicodeScalars.count) * 9000
            #expect(abs(down - anchor * (9000 - 600) - y) < 0.01)
        }
        #expect(TextFollow.Key(c) == TextFollow.Key(try #require(PlaybackCursor(segments: segments, time: 6.6))))
    }

    // MARK: Unicode scalar offsets (Python str indices)

    @Test func scalarOffsetsMapToStringIndices() {
        let text = "the cañon 🌲 as if by enchantment."   // ñ precomposed; 🌲 is one scalar, two UTF-16 units
        let i = ScalarOffsets.index(14, in: text)
        #expect(String(text[..<i]) == "the cañon 🌲 as")
        #expect(ScalarOffsets.offset(of: i, in: text) == 14)
        #expect(ScalarOffsets.substring(text, 4, 9) == "cañon")
        #expect(ScalarOffsets.substring(text, 10, 11) == "🌲")
        #expect(ScalarOffsets.index(-3, in: text) == text.startIndex)   // clamped
        #expect(ScalarOffsets.index(999, in: text) == text.endIndex)
        #expect(ScalarOffsets.substring(text, 30, 5).isEmpty)
    }

    @Test func combiningMarksCountAsTheirOwnScalars() {
        let text = "cafe\u{301} noir"   // "café" with a combining accent: 5 scalars, 4 characters
        #expect(text.count == 9)
        #expect(ScalarOffsets.substring(text, 0, 5) == "cafe\u{301}")
        #expect(ScalarOffsets.substring(text, 6, 10) == "noir")
        #expect(TextTiming(start: 6, end: 10, t0: 0, t1: 1).text(in: text) == "noir")
    }

    @Test func wordTimingsCoverTheirWords() {
        let p = Self.paragraph
        #expect(p.words[0].text(in: p.text) == "The")
        #expect(p.words[13].text(in: p.text) == "minute.")
        #expect(p.sentences[1].text(in: p.text) == "When the avalanche started I threw myself on my back.")
        let cañon = Self.take.segments[1].text
        #expect(TextTiming(start: 38, end: 43, t0: 0, t1: 0).text(in: cañon) == "cañon")
    }

    // MARK: A/B keeps the place

    static func twin(of take: Take, id: String, scale: Double, words: Bool = true, sentences: Bool = true) -> Take {
        var t = take
        t.id = id
        t.durationS = take.durationS.map { $0 * scale }
        t.segments = take.segments.map { s in
            func scaled(_ x: [TextTiming]) -> [TextTiming] { x.map { TextTiming(start: $0.start, end: $0.end, t0: $0.t0 * scale, t1: $0.t1 * scale) } }
            return TakeSegment(paragraphId: s.paragraphId, startS: s.startS * scale, endS: s.endS * scale, text: s.text, cues: s.cues,
                               kind: s.kind, words: words ? scaled(s.words) : [], sentences: sentences ? scaled(s.sentences) : [])
        }
        return t
    }

    @Test func abWithWordsJumpsToTheSameWord() {
        let a = Self.take
        let b = Self.twin(of: a, id: "t_b", scale: 1.3)
        let t = 6.3   // inside word 14 ("When", 6.2–6.51)
        let mapped = ABMapping.time(in: b, from: a, at: t)
        let w = b.segments[0].words[14]
        #expect(mapped >= w.t0 && mapped <= w.t1)
        #expect(TimingLookup.lastStarted(b.segments[0].words, at: mapped) == 14)
    }

    @Test func abWithSentencesOnlyKeepsTheSentence() {
        let a = Self.twin(of: Self.take, id: "t_a", scale: 1, words: false)
        let b = Self.twin(of: Self.take, id: "t_b", scale: 0.8, words: false)
        let mapped = ABMapping.time(in: b, from: a, at: 7.0)   // second sentence of paragraph 1
        #expect(TimingLookup.lastStarted(b.segments[0].sentences, at: mapped) == 1)
    }

    @Test func abWithoutTimingsUsesTheParagraphThenTheDuration() {
        let a = Self.twin(of: Self.take, id: "t_a", scale: 1, words: false, sentences: false)
        let b = Self.twin(of: Self.take, id: "t_b", scale: 2, words: false, sentences: false)
        #expect(abs(ABMapping.time(in: b, from: a, at: 5.15) - 10.3) < 0.001)   // halfway through ¶ 1
        var other = b
        other.segments = []   // nothing to match: same fraction of the duration
        #expect(abs(ABMapping.time(in: other, from: a, at: 10.7) - 21.4) < 0.001)
    }

    @Test func abWhenOnlyOneTakeHasWordsUsesSentences() {
        let a = Self.take
        let b = Self.twin(of: a, id: "t_b", scale: 1.5, words: false)
        let mapped = ABMapping.time(in: b, from: a, at: 6.3)
        #expect(TimingLookup.lastStarted(b.segments[0].sentences, at: mapped) == 1)
    }
}
