import Accelerate
import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// How what is read is shown: eight styles in six colours, on every theme, however finely the chapter is timed.
@Suite("Highlight styles")
@MainActor
struct HighlightStyleTests {

    // MARK: What a style does to a piece of text

    /// "wash", "fill", "outline", "underline", and the ink when it isn't the page's.
    private static func describe(_ look: PieceLook) -> String {
        let shape: String? = switch look.shape { case .fill: "fill"; case .outline: "outline"; case .underline: "underline"; case nil: nil }
        let ink: String? = switch look.ink { case .normal: nil; case .onMarker: "on marker"; case .tint: "tint"; case .dimmed: "dimmed" }
        return [look.wash ? "wash" : nil, shape, ink].compactMap { $0 }.joined(separator: " ")
    }

    private static func look(_ style: HighlightStyle, word: Int? = nil, sentence: Int?, elsewhere: Bool = false,
                             _ highlight: TextHighlight, playing: Bool = true) -> String {
        describe(style.look(word: word, sentence: sentence, inPlayingParagraph: !elsewhere, highlight: elsewhere ? .none : highlight,
                            playing: playing))
    }

    /// Word 4 of sentence 1 is spoken.
    @Test(arguments: [
        (HighlightStyle.marker, spoken: "wash fill on marker", before: "wash", after: "wash", space: "wash", others: ""),
        (.box, "outline", "", "", "", ""),
        (.underline, "underline", "", "", "", ""),
        (.colour, "tint", "", "", "", ""),
        (.readSoFar, "wash", "wash", "", "", ""),
        (.spotlight, "", "", "", "", "dimmed"),
        (.sentence, "wash", "wash", "wash", "wash", ""),
        (.off, "", "", "", "", ""),
    ])
    func whenWordsAreTimed(_ style: HighlightStyle, spoken: String, before: String, after: String, space: String, others: String) {
        let highlight = TextHighlight.word(4, sentence: 1)
        #expect(Self.look(style, word: 4, sentence: 1, highlight) == spoken)
        #expect(Self.look(style, word: 3, sentence: 1, highlight) == before)
        #expect(Self.look(style, word: 5, sentence: 1, highlight) == after)
        #expect(Self.look(style, sentence: 1, highlight) == space)
        #expect(Self.look(style, word: 2, sentence: 0, highlight) == others, "the sentence before")
        #expect(Self.look(style, word: 6, sentence: 2, highlight) == others, "the sentence after")
        #expect(Self.look(style, word: 4, sentence: 1, elsewhere: true, highlight) == others, "another paragraph")
    }

    @Test(arguments: [
        (HighlightStyle.marker, read: "wash", others: ""), (.box, "outline", ""), (.underline, "underline", ""), (.colour, "tint", ""),
        (.readSoFar, "wash", ""), (.spotlight, "", "dimmed"), (.sentence, "wash", ""), (.off, "", ""),
    ])
    func whenOnlySentencesOrParagraphsAreTimed(_ style: HighlightStyle, read: String, others: String) {
        #expect(Self.look(style, sentence: 1, .sentence(1)) == read)
        #expect(Self.look(style, sentence: 0, .sentence(1)) == others)
        #expect(Self.look(style, sentence: 1, elsewhere: true, .sentence(1)) == others)
        #expect(Self.look(style, sentence: 0, .paragraph) == read)
        #expect(Self.look(style, sentence: nil, .paragraph) == read)
        #expect(Self.look(style, sentence: 0, elsewhere: true, .paragraph) == others)
    }

    /// Paused, all of the page is readable, and the spotlight still says where the voice stopped.
    @Test func nothingIsDimmedWhileNothingPlays() {
        for highlight in [TextHighlight.word(4, sentence: 1), .sentence(1), .paragraph] {
            #expect(Self.look(.spotlight, word: 4, sentence: 1, highlight, playing: false) == "wash")
            for style in HighlightStyle.allCases {
                #expect(!Self.look(style, word: 0, sentence: 0, highlight, playing: false).contains("dimmed"))
                #expect(Self.look(style, sentence: 0, elsewhere: true, highlight, playing: false) == "")
            }
        }
        for style in HighlightStyle.allCases {   // nothing loaded
            #expect(style.look(word: 1, sentence: 0, inPlayingParagraph: false, highlight: .none, playing: false) == PieceLook())
        }
    }

    // MARK: Colours

    private typealias RGB = (r: Double, g: Double, b: Double)

    /// A colour as it shows over an opaque one.
    private static func over(_ page: RGB, _ color: Color) -> RGB {
        let c = color.resolve(in: EnvironmentValues()), a = Double(c.opacity)
        return (Double(c.red) * a + page.r * (1 - a), Double(c.green) * a + page.g * (1 - a), Double(c.blue) * a + page.b * (1 - a))
    }

    private static func hex(_ c: RGB) -> UInt32 {
        [c.r, c.g, c.b].reduce(0) { $0 << 8 | UInt32(($1 * 255).rounded()) }
    }

    @Test(arguments: ReaderTheme.allCases, HighlightTint.allCases)
    func everyHighlightIsReadable(_ theme: ReaderTheme, _ tint: HighlightTint) {
        let look = ReaderLook(theme: theme, tint: tint), palette = look.palette
        let page = Self.over((0, 0, 0), look.background), ink = theme.colors.ink
        func ratio(_ text: Color, on ground: RGB) -> Double { contrast(Self.hex(Self.over(ground, text)), over: Self.hex(ground)) }

        for wash in [palette.sentence, palette.paragraph, tint.shades(on: theme).original.color] {
            let washed = Self.over(page, wash)
            #expect(contrast(ink, over: Self.hex(washed)) >= 4.5, "washed text")
            #expect(Self.hex(washed) != Self.hex(page))
            #expect(ratio(palette.wordInk, on: Self.over(washed, palette.word)) >= 4.5, "the marked word")
        }
        #expect(ratio(palette.tint, on: page) >= 4.5, "coloured text, lines")
        let dimmed = contrast(ink, over: theme.colors.page, opacity: palette.dimmed)
        #expect(dimmed >= 4.5 && dimmed < 4.8, "dimmed text: \(dimmed)")
    }

    /// The marker's ink is black on all of them, and lines and coloured text take the deep one only on a light page.
    @Test func eachTintHasABrightAndADeepColour() {
        for tint in HighlightTint.allCases {
            #expect(contrast(0x000000, over: tint.bright) >= 4.5)
            #expect(ReaderLook(theme: .white, tint: tint).palette.tint == Color(hex: tint.deep))
            #expect(ReaderLook(theme: .night, tint: tint).palette.tint == Color(hex: tint.bright))
        }
        #expect(Set(HighlightTint.allCases.map(\.bright)).count == 6 && Set(HighlightTint.allCases.map(\.deep)).count == 6)
    }

    // MARK: What is remembered

    @Test func aBookWithoutAChoiceKeepsTheYellowMarker() throws {
        let stored = #"{"sectionID":"s05","view":"Text","theme":"Sepia","textSize":18,"layout":"Pages","chineseFont":"automatic","#
            + #""spacing":"normal","width":"normal"}"#
        let place = try JSONDecoder().decode(ReaderPlace.self, from: Data(stored.utf8))
        #expect(place == ReaderPlace(sectionID: "s05", theme: .sepia, textSize: 18, layout: .pages))
        #expect(place.highlight == .marker && place.tint == .yellow)
        // The colours it had: amber on Sepia.
        let palette = ReaderLook(place, appScheme: .light).palette
        #expect(palette.word == Color(hex: 0xF0BE48, opacity: 0.9) && palette.sentence == Color(hex: 0xE2A93B, opacity: 0.22))
        #expect(palette.wordInk == .black)
        #expect(TimedTextStyle.tune.highlight == .marker)

        let odd = #"{"theme":"Sepia","highlight":"fireworks","tint":7}"#
        #expect(try JSONDecoder().decode(ReaderPlace.self, from: Data(odd.utf8)) == ReaderPlace(theme: .sepia))
    }

    @Test func aChoiceIsKeptAndANewBookStartsWithIt() {
        let memory = ReaderMemory(defaults: nil)
        memory.save(ReaderPlace(sectionID: "s05", highlight: .readSoFar, tint: .green), bookID: "a")
        #expect(memory.place(bookID: "a") == ReaderPlace(sectionID: "s05", highlight: .readSoFar, tint: .green))
        #expect(memory.place(bookID: "b") == ReaderPlace(highlight: .readSoFar, tint: .green))
        let look = ReaderLook(memory.place(bookID: "b"), appScheme: .light)
        #expect(look.highlight == .readSoFar && look.tint == .green && look.textStyle.highlight == .readSoFar)
    }

    // MARK: Drawn again when it changes, and not laid out again

    @Test func anotherStyleIsDrawnAgain() {
        let marker = CueTextRenderer(highlight: .sentence(0), palette: .light)
        #expect(marker == CueTextRenderer(highlight: .sentence(0), palette: .light))
        #expect(marker != CueTextRenderer(highlight: .sentence(0), style: .box, palette: .light))
        #expect(marker != CueTextRenderer(highlight: .sentence(0), playing: true, palette: .light))
        #expect(marker != CueTextRenderer(highlight: .sentence(0), palette: ReaderLook(theme: .white, tint: .green).palette))
        #expect(ReaderLook(theme: .white, highlight: .box).textStyle != ReaderLook(theme: .white).textStyle)

        let recorder = TextHitRecorder()
        func paragraph(playing: Bool) -> TimedParagraph {
            TimedParagraph(sourceID: "d", index: 0, segment: Self.segments[0], mode: .plain, style: .tune, highlight: .none, playing: playing,
                           recorder: recorder) { _ in }
        }
        #expect(paragraph(playing: true) == paragraph(playing: true) && paragraph(playing: true) != paragraph(playing: false))

        for look in [ReaderLook(theme: .white, highlight: .box), ReaderLook(theme: .white, tint: .pink)] {
            #expect(look != ReaderLook(theme: .white) && look.layoutKey == ReaderLook(theme: .white).layoutKey)
        }
    }

    // MARK: The pictures

    /// Two paragraphs of two sentences, timed by words; "cherry" is spoken at 5 s.
    private static let segments: [TakeSegment] = ["Plum apple fig. Banana lemon cherry orange mango.", "Quince melon. Another pear."].enumerated().map { i, text in
        let start = Double(i * 8)
        let (words, sentences) = PreviewData.timings(text, from: start, to: start + (i == 0 ? 8 : 4))
        return TakeSegment(paragraphId: "p\(i)", startS: start, endS: start + 8, text: text, cues: [], words: words, sentences: sentences)
    }

    private static func cursor(_ segments: [TakeSegment] = segments) -> PlaybackCursor { PlaybackCursor(segments: segments, time: 5)! }

    /// What is timed: words, or only sentences, or only paragraphs.
    private static let timings: [[TakeSegment]] = [segments, segments.map { segment in
        var segment = segment
        segment.words = []
        return segment
    }, segments.map { segment in
        var segment = segment
        (segment.words, segment.sentences) = ([], segment.sentences.map { TextTiming(start: $0.start, end: $0.end, t0: segment.startS, t1: segment.endS) })
        return segment
    }]

    /// A picture's pixels, in sRGB. The same view drawn twice can differ by a shade or two in a pixel, so equal is close.
    private struct Picture: Equatable {
        let width: Int
        /// Four a pixel, 0 to 255.
        let values: [Float]

        init(_ image: CGImage) throws {
            width = image.width
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try #require(CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                                 bytesPerRow: image.width * 4, space: sRGB,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            values = vDSP.integerToFloatingPoint(bytes, floatingPointType: Float.self)
        }

        var rows: [[RGB]] {
            stride(from: 0, to: values.count, by: width * 4).map { row in
                stride(from: row, to: row + width * 4, by: 4).map { (Double(values[$0]) / 255, Double(values[$0 + 1]) / 255, Double(values[$0 + 2]) / 255) }
            }
        }

        static func == (a: Picture, b: Picture) -> Bool {
            a.width == b.width && a.values.count == b.values.count && vDSP.maximumMagnitude(vDSP.subtract(a.values, b.values)) <= 4
        }

        /// The darkest ink in it.
        var darkest: Double { rows.joined().map(\.g).min() ?? 1 }
    }

    /// The first paragraph, or the second when `other`, as Scroll draws it.
    private static func scroll(_ look: ReaderLook, _ segments: [TakeSegment] = segments, other: Bool = false, cursor: PlaybackCursor?,
                               hovered: TextTarget? = nil, playing: Bool = true) throws -> Picture {
        let i = other ? 1 : 0, style = look.textStyle
        let text = CueText(attributed: CueLayout.attributed(segment: segments[i], index: i, mode: .plain, highlighted: false, fonts: style.fonts),
                           spacing: style.lineSpacing)
            .textRenderer(CueTextRenderer(highlight: cursor?.highlight(forSegment: i) ?? .none, style: style.highlight, playing: playing,
                                          hovered: hovered, palette: look.palette))
            .foregroundStyle(look.ink)
            .frame(width: 240)
            .padding(10)
            .background(look.background)
        return try Picture(#require(ImageRenderer(content: text).cgImage))
    }

    private static func canvas(_ look: ReaderLook, _ segments: [TakeSegment], cursor: PlaybackCursor?, playing: Bool = true,
                               on canvas: PagedTextCanvas = PagedTextCanvas(frame: NSRect(x: 0, y: 0, width: 400, height: 340)),
                               titleIndex: Int? = nil, title: String = "", pages: @escaping (PagesInfo) -> Void = { _ in }) -> PagedTextCanvas {
        canvas.update(PagedTextRepresentable(
            content: PagedContent(documentID: "d", segments: segments, titleIndex: titleIndex, label: "", title: title, look: look, playable: true),
            cursor: cursor, playing: playing, following: true, startParagraph: nil, startAtEnd: false,
            events: PagedEvents(tap: { _, _ in }, turned: {}, edge: { _ in }, top: { _ in }, pages: pages)))
        return canvas
    }

    private static func picture(_ canvas: PagedTextCanvas) throws -> Picture {
        let image = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: image)
        return try Picture(#require(image.cgImage))
    }

    /// However finely the chapter is timed, each style but Off shows where the voice is, in both layouts.
    @Test(arguments: [ReaderTheme.white, .night], [0, 1, 2])
    func everyStyleShowsWhereTheVoiceIs(_ theme: ReaderTheme, timing: Int) throws {
        let segments = Self.timings[timing], cursor = Self.cursor(segments)
        #expect((cursor.highlight.word != nil, cursor.highlight.sentence != nil) == [(true, true), (false, true), (false, false)][timing])
        var scrolls: [HighlightStyle: [Picture]] = [:], pages: [HighlightStyle: Picture] = [:]
        for style in HighlightStyle.allCases {
            let look = ReaderLook(theme: theme, highlight: style, tint: .blue)
            // Both paragraphs: a spotlight shows on the ones that aren't read.
            scrolls[style] = try [Self.scroll(look, segments, cursor: cursor), Self.scroll(look, segments, other: true, cursor: cursor)]
            pages[style] = try Self.picture(Self.canvas(look, segments, cursor: cursor))
        }
        let plain = ReaderLook(theme: theme, tint: .blue)
        #expect(try scrolls[.off] == [Self.scroll(plain, segments, cursor: nil), Self.scroll(plain, segments, other: true, cursor: nil)])
        #expect(try pages[.off] == Self.picture(Self.canvas(plain, segments, cursor: nil)))
        // Each its own: with sentences only, the marker and "read so far" wash the sentence too.
        let same: Set<HighlightStyle> = timing == 0 ? [] : [.marker, .readSoFar]
        #expect(Self.different(Array(scrolls.values)) == 8 - same.count, "Scroll")
        #expect(Self.different(Array(pages.values)) == 8 - same.count, "Pages")
    }

    /// How many of them don't look like another.
    private static func different<T: Equatable>(_ all: [T]) -> Int {
        all.reduce(into: [T]()) { found, one in if !found.contains(one) { found.append(one) } }.count
    }

    /// The word on the marker was light on yellow in Pages on a dark theme.
    @Test(arguments: [ReaderTheme.grey, .night, .black], [HighlightTint.yellow, .purple])
    func theMarkedWordIsDarkInBothLayouts(_ theme: ReaderTheme, _ tint: HighlightTint) throws {
        let look = ReaderLook(theme: theme, size: 20, tint: tint), bright = Self.over((0, 0, 0), Color(hex: tint == .yellow ? 0xFFD60A : tint.bright))
        for (name, picture) in [("Scroll", try Self.scroll(look, cursor: Self.cursor())),
                                ("Pages", try Self.picture(Self.canvas(look, Self.segments, cursor: Self.cursor())))] {
            let pixels = picture.rows
            func isMarker(_ c: RGB) -> Bool { abs(c.r - bright.r) + abs(c.g - bright.g) + abs(c.b - bright.b) < 0.06 }
            // Inside the marker's middle row, only the marker and its ink.
            let rows = pixels.enumerated().map { y, row in (y: y, xs: row.indices.filter { isMarker(row[$0]) }) }.filter { $0.xs.count > 8 }
            let middle = try #require(rows.isEmpty ? nil : rows[rows.count / 2], "\(name): no marker")
            let word = pixels[middle.y][middle.xs.first!...middle.xs.last!]
            #expect(word.allSatisfy { $0.g <= bright.g + 0.03 && $0.r <= bright.r + 0.03 && $0.b <= bright.b + 0.03 }, "\(name): light ink")
            #expect(word.contains { $0.r + $0.g + $0.b < 0.6 }, "\(name): no dark ink")
        }
    }

    @Test func aSpotlightDimsTheOtherParagraphsWhileItPlays() throws {
        let look = ReaderLook(theme: .white, size: 24, highlight: .spotlight)
        #expect(try Self.scroll(look, other: true, cursor: Self.cursor()).darkest > 0.35)
        #expect(try Self.scroll(look, cursor: Self.cursor()).darkest < 0.2)
        #expect(try Self.scroll(look, other: true, cursor: Self.cursor(), playing: false).darkest < 0.2)
        #expect(try Self.scroll(look, other: true, cursor: Self.cursor(), hovered: .sentence(0)).darkest < 0.2)   // what you point at
    }

    /// Pages takes back the inks of the sentence before, and another style or colour doesn't lay the chapter out again.
    @Test func theInksOfPagesMoveWithTheVoice() async throws {
        for style in HighlightStyle.allCases {
            let look = ReaderLook(theme: .night, highlight: style, tint: .pink)
            let canvas = Self.canvas(look, Self.segments, cursor: PlaybackCursor(segments: Self.segments, time: 0.5))
            for time in [5, 9.5] { _ = Self.canvas(look, Self.segments, cursor: PlaybackCursor(segments: Self.segments, time: time), on: canvas) }
            let fresh = Self.canvas(look, Self.segments, cursor: PlaybackCursor(segments: Self.segments, time: 9.5))
            #expect(try Self.picture(canvas) == Self.picture(fresh), "\(style)")
            _ = Self.canvas(look, Self.segments, cursor: nil, playing: false, on: canvas)
            #expect(try Self.picture(canvas) == Self.picture(Self.canvas(look, Self.segments, cursor: nil)), "\(style), stopped")
        }
        var layouts = 0
        let canvas = Self.canvas(ReaderLook(theme: .white), Self.segments, cursor: Self.cursor(), pages: { _ in layouts += 1 })
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        let before = layouts
        for look in [ReaderLook(theme: .white, highlight: .colour), ReaderLook(theme: .white, highlight: .colour, tint: .green)] {
            _ = Self.canvas(look, Self.segments, cursor: Self.cursor(), on: canvas, pages: { _ in layouts += 1 })
            #expect(try Self.picture(canvas) == Self.picture(Self.canvas(look, Self.segments, cursor: Self.cursor())))
        }
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(before > 0 && layouts == before)
    }

    /// The heading isn't what the narrator says word by word ("Chapter 3. Snow-Storms."), so it is marked as a whole.
    @Test func theHeadingReadInPagesIsWashedNotMarked() throws {
        let look = ReaderLook(theme: .white)
        let picture = try Self.picture(Self.canvas(look, Self.segments, cursor: Self.cursor(), titleIndex: 0, title: "Fruit"))
        let marker = Self.over((1, 1, 1), look.palette.word)
        #expect(!picture.rows.joined().contains { abs($0.b - marker.b) < 0.05 && $0.r > 0.9 })
        #expect(try picture != Self.picture(Self.canvas(look, Self.segments, cursor: nil, titleIndex: 0, title: "Fruit")))
    }

    /// The sentence you point at shows, also when it is the one being read, unless the style colours all of it already.
    @Test func hoverShowsInEveryStyle() throws {
        for style in HighlightStyle.allCases {
            let look = ReaderLook(theme: .white, highlight: style)
            let still = try Self.scroll(look, cursor: Self.cursor())
            #expect(try (Self.scroll(look, cursor: Self.cursor(), hovered: .sentence(1)) != still) == ![.marker, .sentence].contains(style), "\(style)")
            #expect(try Self.scroll(look, cursor: Self.cursor(), hovered: .sentence(0)) != still, "\(style)")
        }
    }
}
