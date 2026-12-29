import CoreGraphics
import SwiftUI
import Testing
@testable import LecternKit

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

    /// Chinese is timed by character: a long paragraph is thousands of pieces.
    @Test func aLongChineseParagraphBuildsQuickly() {
        let text = String(repeating: "月亮升起来了他说好。", count: 300)
        let words = text.unicodeScalars.enumerated().filter { $0.element != "。" }.enumerated().map { k, scalar in
            TextTiming(start: scalar.offset, end: scalar.offset + 1, t0: Double(k), t1: Double(k + 1))
        }
        let sentences = (0..<300).map {
            TextTiming(start: $0 * 10, end: $0 * 10 + 10, t0: Double($0 * 9), t1: Double($0 * 9 + 9))
        }
        let segment = TakeSegment(paragraphId: "p", startS: 0, endS: 2700, text: text, cues: [], words: words,
                                  sentences: sentences)
        #expect(text.count == 3000)
        #expect(words.count == 2700)
        let elapsed = ContinuousClock().measure {
            _ = CueText.text(CueLayout.attributed(segment: segment, index: 0, mode: .cues, highlighted: false))
        }
        #expect(elapsed < .milliseconds(250))
    }

    // MARK: The spoken word's box

    @Test func scrollBoxesAHanCharacterTightly() throws {
        for (text, ranges, padding) in [("月亮升起来", [(0, 1), (1, 2), (2, 3)], 0.5),
                                        ("用Python写", [(0, 1), (1, 7), (7, 8)], 0.5),
                                        ("a moon rose", [(0, 1), (2, 6), (7, 11)], 2.5)] {
            let words = ranges.enumerated().map { k, r in TextTiming(start: r.0, end: r.1, t0: Double(k), t1: Double(k + 1)) }
            let segment = TakeSegment(paragraphId: "p", startS: 0, endS: 3, text: text, cues: [], words: words, sentences: [])
            let recorder = TextHitRecorder()
            let view = CueText(attributed: CueLayout.attributed(segment: segment, index: 0, mode: .plain, highlighted: false))
                .textRenderer(CueTextRenderer(highlight: .word(1, sentence: nil), palette: .light, recorder: recorder))
                .padding(10)
                .background(.white)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 4
            let image = try #require(renderer.cgImage)
            let box = try #require(recorder.map.boxes.first { $0.word == 1 })
            let painted = try #require(try markerWidth(image)) / 4
            #expect(abs(painted - (box.rect.width + 2 * padding)) < 0.8, "\(text): \(painted) for \(box.rect.width)")
        }
    }

    @Test func pagesBoxAHanCharacterTightly() throws {
        for (text, range, padding) in [("月亮升起来", (1, 2), 0.5), ("用Python写", (1, 7), 0.5), ("a moon rose", (2, 6), 3.0)] {
            let look = ReaderLook(theme: .white, size: 20)
            let advance = (String(ScalarOffsets.substring(text, range.0, range.1)) as NSString)
                .size(withAttributes: [.font: look.nsFont(20, bold: false)]).width
            let painted = try markerWidthInPages(text, word: range, look: look)
            #expect(abs(painted - (advance + 2 * padding)) < 0.4, "\(text): \(painted) for \(advance)")
        }
    }

    /// The wash of what is read so far ends at the character, not behind the next one.
    @Test func whatIsReadSoFarEndsAtTheCharacter() throws {
        let look = ReaderLook(theme: .white, size: 20, highlight: .readSoFar), text = "月亮升起来"
        let advance = ("月亮" as NSString).size(withAttributes: [.font: look.nsFont(20, bold: false)]).width
        #expect(abs(try markerWidthInPages(text, word: (0, 2), look: look, yellow: 0.08) - (advance + 3.5)) < 0.6, "Pages")

        let words = (0..<5).map { TextTiming(start: $0, end: $0 + 1, t0: Double($0), t1: Double($0 + 1)) }
        let segment = TakeSegment(paragraphId: "p", startS: 0, endS: 5, text: text, cues: [], words: words, sentences: [])
        let scroll = CueText(attributed: CueLayout.attributed(segment: segment, index: 0, mode: .plain, highlighted: false, fonts: look.fonts))
            .textRenderer(CueTextRenderer(highlight: .word(1, sentence: nil), style: .readSoFar, palette: look.palette))
            .padding(10)
            .background(.white)
        let renderer = ImageRenderer(content: scroll)
        renderer.scale = 4
        let image = try #require(renderer.cgImage)
        #expect(abs(try #require(try markerWidth(image, yellow: 0.08)) / 4 - (advance + 3.5)) < 0.8, "Scroll")
    }

    /// How wide (in points) Pages draws the marker of a word of the text.
    private func markerWidthInPages(_ text: String, word: (Int, Int), look: ReaderLook, yellow: CGFloat = 0.4) throws -> CGFloat {
        let segment = TakeSegment(paragraphId: "p", startS: 0, endS: 3, text: text, cues: [],
                                  words: [TextTiming(start: word.0, end: word.1, t0: 0, t1: 3)], sentences: [])
        let canvas = PagedTextCanvas(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        canvas.update(PagedTextRepresentable(
            content: PagedContent(documentID: "d", segments: [segment], titleIndex: nil, label: "", title: "",
                                  look: look, playable: true),
            cursor: PlaybackCursor(segments: [segment], time: 1), following: true, startParagraph: nil, startAtEnd: false,
            events: PagedEvents(tap: { _, _ in }, turned: {}, edge: { _ in }, top: { _ in }, pages: { _ in })))
        // 4 pixels a point, so half a point of padding shows.
        let image = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 800, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        image.size = canvas.bounds.size
        canvas.cacheDisplay(in: canvas.bounds, to: image)
        let drawn = try #require(image.cgImage)
        return try #require(try markerWidth(drawn, yellow: yellow)) * canvas.bounds.width / CGFloat(image.pixelsWide)
    }

    /// A Chinese comma or full stop takes one character's room beside every Latin face (macOS gives it one and a half
    /// beside its own, New York and San Francisco).
    @Test(arguments: [ReaderFont.newYork, .sanFrancisco, .georgia], [ChineseFont.automatic, .kaiti])
    func chinesePunctuationIsOneCharacterWide(_ font: ReaderFont, _ chinese: ChineseFont) throws {
        let look = ReaderLook(theme: .white, size: 17, font: font, chineseFont: chinese)
        let text = "亮，湖。阿"
        let words = [0, 2, 4].map { TextTiming(start: $0, end: $0 + 1, t0: Double($0), t1: Double($0 + 1)) }
        let segment = TakeSegment(paragraphId: "p", startS: 0, endS: 5, text: text, cues: [], words: words, sentences: [])

        let recorder = TextHitRecorder()
        let scroll = CueText(attributed: CueLayout.attributed(segment: segment, index: 0, mode: .plain, highlighted: false, fonts: look.fonts))
            .textRenderer(CueTextRenderer(highlight: .word(0, sentence: nil), palette: .light, recorder: recorder))
        #expect(ImageRenderer(content: scroll).cgImage != nil)
        let boxes = [0, 1, 2].compactMap { word in recorder.map.boxes.first { $0.word == word }?.rect }
        try #require(boxes.count == 3)
        #expect(abs(boxes[1].minX - boxes[0].minX - 34) < 1 && abs(boxes[2].minX - boxes[1].minX - 34) < 1, "Scroll")

        // "亮，湖", 3 points before it and half a point on the full stop's side.
        #expect(abs(try markerWidthInPages(text, word: (0, 3), look: look) - 54.5) < 1, "Pages")
        #expect(Han.kern(for: "a moon, a lake.") == nil)   // other text keeps the font's own spacing
    }

    /// How wide (in pixels) the yellow marker of the spoken word is, or a wash, which is less `yellow`.
    private func markerWidth(_ image: CGImage, yellow: CGFloat = 0.4) throws -> CGFloat? {
        // Copied to sRGB as a whole: asked for one at a time, a million colours took two seconds of the main thread.
        let (width, height) = (image.width, image.height)
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let copy = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        copy.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = try #require(copy.data).bindMemory(to: UInt8.self, capacity: width * height * 4)
        let least = Int(yellow * 255)
        var lo = Int.max, hi = Int.min
        for at in stride(from: 0, to: width * height * 4, by: 4)
        where pixels[at] > 216 && pixels[at + 1] > 178 && Int(pixels[at]) - Int(pixels[at + 2]) > least {
            let x = at / 4 % width
            lo = min(lo, x)
            hi = max(hi, x)
        }
        return lo <= hi ? CGFloat(hi - lo + 1) : nil
    }
}
