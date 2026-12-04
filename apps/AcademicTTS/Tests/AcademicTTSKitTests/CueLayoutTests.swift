import Foundation
import SwiftUI
import Testing
@testable import AcademicTTSKit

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

    @Test func abSwitchKeepsTheSamePlaceInTheText() {
        let a = PreviewData.takes[0]  // Take 3
        let b = PreviewData.takes[1]  // Take 2, a little slower
        let seg = a.segments[1]
        let t = seg.startS + (seg.endS - seg.startS) / 2
        let mapped = ABMapping.time(in: b, from: a, at: t)
        let other = b.segments[1]
        #expect(abs(mapped - (other.startS + (other.endS - other.startS) / 2)) < 0.001)
    }

    @Test func renderEstimateUsesThePlanConstants() {
        // words × 0.39 s/word of audio; synthesis at RTF 0.58; enrichment ≈ words / 3,600 min.
        let e = RenderEstimate(words: 60_584)
        #expect(abs(e.audioS - 23_627.76) < 0.01)
        #expect(abs(e.renderS - (23_627.76 * 0.58 + 60_584.0 / 3_600 * 60)) < 0.01)
    }
}
