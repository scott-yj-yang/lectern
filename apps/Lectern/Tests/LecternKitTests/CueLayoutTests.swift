import Foundation
import SwiftUI
import Testing
@testable import LecternKit

@Suite("Cue layout of a take's text")
struct CueLayoutTests {

    /// 700 characters of Muir; cues at the contract's offsets: line @0, point @211, span 640–660.
    static let text: String = {
        let muir = "Few Yosemite visitors ever see snow avalanches and fewer still know the exhilaration of riding on them. In all my mountaineering I have enjoyed only one avalanche ride, and the start was so sudden and the end came so soon I had but little time to think of the danger that attends this sort of travel, though at such times one thinks fast. "
        var s = muir + muir + muir
        s = String(s.prefix(700))
        return s
    }()

    static let cues = [
        CueMark(kind: .line, name: "with quiet wonder", start: 0, end: 0),
        CueMark(kind: .point, name: "pause", start: 211, end: 211),
        CueMark(kind: .span, name: "emphasis", start: 640, end: 660),
    ]

    static let segments = [
        TakeSegment(paragraphId: "s05.p001", startS: 0.0, endS: 58.0, text: text, cues: cues),
        TakeSegment(paragraphId: "s05.p002", startS: 58.75, endS: 121.3, text: "But I was not to get summit views of any sort that day.", cues: []),
        TakeSegment(paragraphId: "s05.p003", startS: 122.05, endS: 178.2, text: "This was a fine experience.", cues: [CueMark(kind: .point, name: "laughs softly", start: 0, end: 0)]),
    ]

    private func scalarPrefix(_ s: String, _ n: Int) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.prefix(n)))
    }

    /// The book text that precedes each pill (inserted runs removed).
    private func bookTextBeforePills(_ attributed: AttributedString) -> [(CuePill, String)] {
        var out: [(CuePill, String)] = []
        var book = ""
        for run in attributed.runs {
            let piece = String(attributed[run.range].characters)
            if let pill = run[CuePillKey.self] {
                if out.last?.0 != pill { out.append((pill, book)) }
            } else if run[InsertedTextKey.self] != true {
                book += piece
            }
        }
        return out
    }

    @Test func cuePillsInsertedAtOffsets() {
        let a = CueLayout.attributed(segment: Self.segments[0], index: 0, mode: .cues, highlighted: false)
        let found = bookTextBeforePills(a)
        #expect(found.map(\.0.offset) == [0, 211, 640])
        #expect(found.map(\.0.name) == ["with quiet wonder", "pause", "emphasis"])
        #expect(found.map(\.0.style) == [.line, .pause, .spanLabel])
        // line and point pills sit exactly at their offsets in the unchanged book text
        #expect(found[0].1 == scalarPrefix(Self.text, 0))
        #expect(found[1].1 == scalarPrefix(Self.text, 211))
        // the span's label follows the span (superscript after "…", like the mockup)
        #expect(found[2].1 == scalarPrefix(Self.text, 660))
    }

    @Test func spanGetsUnderlineAttribute() {
        let a = CueLayout.attributed(segment: Self.segments[0], index: 0, mode: .cues, highlighted: false)
        var underlined = ""
        for run in a.runs where run[AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] != nil {
            underlined += String(a[run.range].characters)
            #expect(run[SpanCueKey.self] == "emphasis")
        }
        let expected = String(String.UnicodeScalarView(Self.text.unicodeScalars.dropFirst(640).prefix(20)))
        #expect(underlined == expected)
    }

    @Test func highlightRangeForTimeIsSegment2() {
        #expect(CueLayout.segmentIndex(at: 61.0, in: Self.segments) == 1)
        let a = CueLayout.attributed(Self.segments, mode: .cues, highlighted: CueLayout.segmentIndex(at: 61.0, in: Self.segments))
        var now = ""
        for run in a.runs where run[NowPlayingKey.self] == true && run[InsertedTextKey.self] != true {
            now += String(a[run.range].characters)
        }
        #expect(now == Self.segments[1].text)
    }

    @Test func segmentIndexEdges() {
        #expect(CueLayout.segmentIndex(at: 0, in: Self.segments) == 0)
        #expect(CueLayout.segmentIndex(at: 58.3, in: Self.segments) == 0)  // in the gap: still the last one started
        #expect(CueLayout.segmentIndex(at: 500, in: Self.segments) == 2)
        #expect(CueLayout.segmentIndex(at: 1, in: []) == nil)
    }

    @Test func bookTextNeverChanges() {
        for mode in TextMode.allCases {
            let a = CueLayout.attributed(Self.segments, mode: mode, highlighted: 1)
            #expect(CueLayout.bookText(of: a) == Self.segments.map(\.text).joined(), "mode \(mode)")
        }
    }

    @Test func plainModeHasNoPillsOrUnderline() {
        let a = CueLayout.attributed(Self.segments, mode: .plain, highlighted: nil)
        #expect(CueLayout.pills(in: a).isEmpty)
        #expect(a.runs.allSatisfy { $0[AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] == nil })
        #expect(String(a.characters) == Self.segments.map(\.text).joined(separator: "\n\n"))
    }

    @Test func changesModeShowsWhatDrama3Reads() {
        #expect(CueLayout.ttsMarkup(Self.segments[2]) == "[laughs softly] This was a fine experience.")
        let markup = CueLayout.ttsMarkup(Self.segments[0])
        #expect(markup.hasPrefix("[with quiet wonder] Few Yosemite"))
        #expect(markup.contains("[pause] "))
        let span = String(String.UnicodeScalarView(Self.text.unicodeScalars.dropFirst(640).prefix(20)))
        #expect(markup.contains("<emphasis>\(span)</emphasis>"))
    }

    @Test func offsetsCountUnicodeScalarsLikePython() {
        // "cañon" (precomposed ñ) and an emoji: Python str indices count code points.
        let text = "the cañon 🌲 as if by enchantment."
        let start = 14  // len("the cañon 🌲 as") in Python
        let seg = TakeSegment(paragraphId: "p", startS: 0, endS: 1, text: text,
                              cues: [CueMark(kind: .point, name: "pause", start: start, end: start)])
        let found = bookTextBeforePills(CueLayout.attributed(segment: seg, index: 0, mode: .cues, highlighted: false))
        #expect(found.first?.1 == "the cañon 🌲 as")
    }

    @Test func invalidOffsetsAreIgnoredNotFatal() {
        let seg = TakeSegment(paragraphId: "p", startS: 0, endS: 1, text: "Short text.",
                              cues: [CueMark(kind: .point, name: "pause", start: 999, end: 999),
                                     CueMark(kind: .span, name: "emphasis", start: 8, end: 4)])
        let a = CueLayout.attributed(segment: seg, index: 0, mode: .cues, highlighted: false)
        #expect(CueLayout.pills(in: a).isEmpty)
        #expect(CueLayout.bookText(of: a) == "Short text.")
    }

    @Test func cueColorsFollowTheMockup() {
        #expect(CueStyle(CueMark(kind: .line, name: "solemnly", start: 0, end: 0)) == .line)
        #expect(CueStyle(CueMark(kind: .point, name: "pause", start: 0, end: 0)) == .pause)
        #expect(CueStyle(CueMark(kind: .point, name: "long pause", start: 0, end: 0)) == .pause)
        #expect(CueStyle(CueMark(kind: .point, name: "laughs softly", start: 0, end: 0)) == .vocal)
        #expect(CueStyle(CueMark(kind: .span, name: "emphasis", start: 0, end: 1)) == .span)
        #expect(CueStyle.line.tint == Tint.purple)
        #expect(CueStyle.vocal.tint == Tint.orange)
        #expect(CueStyle.span.tint == Tint.blue)
    }

    @Test func abSwitchKeepsTheSamePlaceInTheText() throws {
        let a = try decodeFixture(Take.self, "take")  // no word timings: same fraction of the paragraph
        var b = a
        b.id = "t_slower"
        b.segments = a.segments.map {
            TakeSegment(paragraphId: $0.paragraphId, startS: $0.startS * 1.045, endS: $0.endS * 1.045, text: $0.text, cues: $0.cues)
        }
        let seg = a.segments[1]
        let t = seg.startS + (seg.endS - seg.startS) / 2
        let mapped = ABMapping.time(in: b, from: a, at: t)
        let other = b.segments[1]
        #expect(abs(mapped - (other.startS + (other.endS - other.startS) / 2)) < 0.001)
    }

    /// Round 2: every word (and sentence) of the book text is its own piece, so the renderer can
    /// highlight it and a click can find it; the book text and the pills don't move.
    @Test func wordsAndSentencesAreMarkedOnTheBookText() throws {
        let seg = try decodeFixture(Take.self, "take_timed").segments[0]
        for mode in TextMode.allCases {
            let a = CueLayout.attributed(segment: seg, index: 0, mode: mode, highlighted: false)
            var words: [Int: String] = [:]
            var sentences: [Int: String] = [:]
            for run in a.runs where run[InsertedTextKey.self] != true {
                let piece = String(a[run.range].characters)
                if let w = run[WordIndexKey.self] { words[w, default: ""] += piece }
                if let s = run[SentenceIndexKey.self] { sentences[s, default: ""] += piece }
            }
            #expect(words.count == seg.words.count, "mode \(mode)")
            for (i, w) in seg.words.enumerated() { #expect(words[i] == w.text(in: seg.text), "word \(i), mode \(mode)") }
            #expect(sentences[0] == seg.sentences[0].text(in: seg.text))
            #expect(sentences[1] == seg.sentences[1].text(in: seg.text))
            #expect(CueLayout.bookText(of: a) == seg.text, "mode \(mode)")
        }
        let cued = CueLayout.attributed(segment: seg, index: 0, mode: .cues, highlighted: false)
        let found = bookTextBeforePills(cued)
        #expect(found.map(\.0.offset) == [80])
        #expect(found.first?.1 == scalarPrefix(seg.text, 80))
    }

    @Test func outOfRangeTimingsAreClampedNotFatal() {
        let seg = TakeSegment(paragraphId: "p", startS: 0, endS: 1, text: "Short text.", cues: [],
                              words: [TextTiming(start: 0, end: 5, t0: 0, t1: 0.3), TextTiming(start: 6, end: 40, t0: 0.4, t1: 0.9),
                                      TextTiming(start: 9, end: 3, t0: 0.95, t1: 1)])
        let a = CueLayout.attributed(segment: seg, index: 0, mode: .plain, highlighted: false)
        #expect(CueLayout.bookText(of: a) == "Short text.")
        let marked = a.runs.compactMap { run in run[WordIndexKey.self].map { ($0, String(a[run.range].characters)) } }
        #expect(marked.map(\.0) == [0, 1])
        #expect(marked.map(\.1) == ["Short", "text."])
    }

    @Test func renderEstimateUsesThePlanConstants() {
        // 117 words a minute of audio, 183 characters in Chinese; synthesis at RTF 0.58; enrichment ≈ words / 3,600 min.
        let e = RenderEstimate(words: 58_500)
        #expect(abs(e.audioS - 30_000) < 0.01)
        #expect(abs(e.renderS - (30_000 * 0.58 + 58_500.0 / 3_600 * 60)) < 0.01)
        #expect(abs(RenderEstimate(words: 183, language: .chinese).audioS - 60) < 0.01)
    }
}
