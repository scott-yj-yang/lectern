import CoreGraphics
import SwiftUI
import Testing
@testable import AcademicTTSKit

/// The Tune text laid out for real (ImageRenderer): every word is drawn and lands in the hit map
/// the clicks use.
@Suite("Rendering the take text")
@MainActor
struct TextRenderingTests {

    private func render(_ segment: TakeSegment, highlight: TextHighlight, width: CGFloat = 600) -> TextHitMap {
        let recorder = TextHitRecorder()
        let view = CueText(attributed: CueLayout.attributed(segment: segment, index: 0, mode: .cues, highlighted: false))
            .textRenderer(CueTextRenderer(highlight: highlight, palette: HighlightPalette(.light), recorder: recorder))
            .frame(width: width)
        let renderer = ImageRenderer(content: view)
        #expect(renderer.nsImage != nil)
        return recorder.map
    }

    /// 500 words is ~1,000 pieces: one interpolation of that many overflows the formatter and the
    /// paragraph silently disappears.
    @Test func aLongParagraphDrawsEveryWord() throws {
        let text = (0..<500).map { $0 % 40 == 39 ? "word\($0)." : "word\($0)" }.joined(separator: " ")
        let (words, sentences) = PreviewData.timings(text, from: 0, to: 190)
        let segment = TakeSegment(paragraphId: "p", startS: 0, endS: 190, text: text, cues: [], words: words, sentences: sentences)
        let map = render(segment, highlight: .word(250, sentence: 6))
        #expect(Set(map.boxes.compactMap(\.word)) == Set(0..<500))
        #expect(Set(map.boxes.map(\.line)).count > 20)
        let box = try #require(map.boxes.first { $0.word == 250 })
        #expect(map.target(at: CGPoint(x: box.rect.midX, y: box.rect.midY)) == .word(250))
    }

    @Test func clicksFindWordsAroundCuePills() throws {
        let take = try decodeFixture(Take.self, "take_timed")
        let segment = take.segments[0]   // a pause pill sits before "When" (word 14)
        let map = render(segment, highlight: .none, width: 420)
        for i in [0, 13, 14, 23] {
            let box = try #require(map.boxes.first { $0.word == i }, "word \(i)")
            #expect(map.target(at: CGPoint(x: box.rect.midX, y: box.rect.midY)) == .word(i))
        }
    }

    @Test func aTakeWithoutTimingsHasNoWordBoxes() throws {
        let take = try decodeFixture(Take.self, "take")
        let map = render(take.segments[0], highlight: .paragraph)
        #expect(!map.boxes.isEmpty)
        #expect(map.boxes.allSatisfy { $0.word == nil && $0.sentence == nil })
        #expect(map.target(at: CGPoint(x: 20, y: 10)) == nil)   // → the paragraph start
    }
}
