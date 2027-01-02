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

    /// "wash", "fill", "outline", "underline", "hairline", and the ink when it isn't the page's.
    private static func describe(_ look: PieceLook) -> String {
        let shape: String? = switch look.shape { case .fill: "fill"; case .outline: "outline"; case .underline: "underline"; case .hairline: "hairline"; case nil: nil }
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
        (.colour, "hairline tint", "", "", "", ""),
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
        (HighlightStyle.marker, read: "wash", others: ""), (.box, "outline", ""), (.underline, "underline", ""), (.colour, "hairline tint", ""),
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

    /// "CHAPTER 3" over the title: on the page in its own quiet colour, and readable on the wash while the title is read.
    @Test(arguments: ReaderTheme.allCases)
    func theChapterLabelIsReadableWhileTheTitleIsRead(_ theme: ReaderTheme) throws {
        let section = BookSection(id: "s", index: 3, label: "Chapter 3", title: "Snow", kind: .chapter, include: true, words: 9, estAudioS: 3)
        func label(_ look: ReaderLook, isRead: Bool) throws -> Double {
            let voice = look.heading(isRead: isRead, playing: false)
            let renderer = ImageRenderer(content: ReaderChapterHeader(section: section, look: look, playable: true, playing: isRead, voice: voice) {}
                .frame(width: 200).background(look.background))
            renderer.scale = 2
            // 36 points above the band, 8 in it, then the label.
            let line = try #require(renderer.cgImage?.cropping(to: CGRect(x: 0, y: 45 * 2, width: 200 * 2, height: 11 * 2)))
            let page = Self.over((0, 0, 0), look.background)
            return try Self.contrastOfText(in: Picture(line).rows, on: voice.wash ? Self.over(page, look.palette.sentence) : page)
        }
        for look in HighlightTint.allCases.map({ ReaderLook(theme: theme, tint: $0) }) + [ReaderLook(theme: theme, highlight: .spotlight, tint: .pink)] {
            let ratio = try label(look, isRead: true)
            #expect(ratio >= 4.5, "\(look.highlight), \(look.tint): \(ratio)")
        }
        let quiet = try label(ReaderLook(theme: theme), isRead: false)
        #expect(quiet >= 4.4 && quiet < contrast(theme.colors.ink, over: theme.colors.page) - 1, "not read: \(quiet)")
    }

    /// A chapter without a title has its label read, and washed, in Pages.
    @Test func aLabelReadAsTheHeadingOfPagesIsReadable() throws {
        let look = ReaderLook(theme: .grey, size: 24, tint: .green)
        let rows = try Self.picture(Self.canvas(look, Self.segments, cursor: Self.cursor(), titleIndex: 0, label: "Chapter 3")).rows
        let label = Array(rows.prefix(rows.count * 60 / 340)), ground = Self.over(Self.over((0, 0, 0), look.background), look.palette.sentence)
        #expect(Self.contrastOfText(in: label, on: ground) >= 4.5)
    }

    /// The label belongs to the heading: a spotlight on the title doesn't dim it, as in Scroll.
    @Test func aSpotlightOnTheTitleOfPagesLeavesItsLabel() throws {
        func label(_ cursor: PlaybackCursor?) throws -> [Float] {
            let picture = try Self.picture(Self.canvas(ReaderLook(theme: .white, size: 24, highlight: .spotlight), Self.segments, cursor: cursor,
                                                       titleIndex: 0, title: "Fruit", label: "Chapter 3"))
            return Array(picture.values.prefix(picture.values.count * 65 / 340))
        }
        let quiet = try label(nil), other = PlaybackCursor(segments: Self.segments, time: 9.5)
        #expect(try label(Self.cursor()) == quiet)
        #expect(try label(other) != quiet)
    }

    /// The runs of rows with a long line of the tint in them.
    private static func lines(_ picture: Picture, of tint: Color, atLeast points: Int) -> Int {
        let ink = over((1, 1, 1), tint), scale = max(1, picture.width / 400)
        var count = 0, wasLine = false
        for row in picture.rows {
            var longest = 0, run = 0
            for c in row {
                run = abs(c.r - ink.r) + abs(c.g - ink.g) + abs(c.b - ink.b) < 0.12 ? run + 1 : 0
                longest = max(longest, run)
            }
            if longest >= points * scale, !wasLine { count += 1 }
            wasLine = longest >= points * scale
        }
        return count
    }

    /// A title of several lines is underlined line by line in Scroll, and has one frame around all of it in Pages.
    @Test func aTitleOfSeveralLinesIsMarkedAsOne() throws {
        let title = "Of all the Snow-Storms that Ever Came over the Valley"
        let section = BookSection(id: "s", index: 3, label: "", title: title, kind: .chapter, include: true, words: 9, estAudioS: 3)
        let underline = ReaderLook(theme: .white, highlight: .underline, tint: .blue), box = ReaderLook(theme: .white, highlight: .box, tint: .blue)
        let header = ReaderChapterHeader(section: section, look: underline, playable: true, playing: true, voice: underline.heading(isRead: true, playing: true)) {}
        let scroll = try Picture(#require(ImageRenderer(content: header.frame(width: 400).background(underline.background)).cgImage))
        #expect(Self.lines(scroll, of: underline.palette.tint, atLeast: 60) >= 2)
        let pages = try Self.picture(Self.canvas(box, Self.segments, cursor: Self.cursor(), titleIndex: 0, title: title))
        #expect(Self.lines(pages, of: box.palette.tint, atLeast: 100) == 2)
    }

    /// The most contrast a picture has with what is behind its text.
    private static func contrastOfText(in rows: [[RGB]], on ground: RGB) -> Double {
        Set(rows.joined().map(hex)).map { contrast($0, over: hex(ground)) }.max() ?? 0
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

    /// The word isn't told by its colour alone: on Sepia the six are at most 2.1 times as light as the brown of the text, whatever
    /// they are, for they also have to be read on the page. Its line stands out from the page on every theme.
    @Test(arguments: ReaderTheme.allCases) func colourIsMoreThanAColour(_ theme: ReaderTheme) throws {
        for tint in HighlightTint.allCases {
            let look = ReaderLook(theme: theme, highlight: .colour, tint: tint), page = Self.hex(Self.over((0, 0, 0), look.background))
            #expect(contrast(tint.line(on: theme), over: page) >= 4.5)
            if theme == .sepia { #expect(contrast(tint.line(on: theme), over: theme.colors.ink) < 2.2) }
            let scroll = try Self.scroll(look, cursor: Self.cursor()), pages = try Self.picture(Self.canvas(look, Self.segments, cursor: Self.cursor()))
            #expect(Self.lines(scroll, of: look.palette.tint, atLeast: 30) == 1, "\(tint), Scroll")
            #expect(Self.lines(pages, of: look.palette.tint, atLeast: 30) == 1, "\(tint), Pages")
        }
        #expect(ReaderPageStyle.css(ReaderLook(theme: theme, highlight: .colour), isChinese: false).contains("text-decoration: underline 1px"))
    }

    // MARK: What is remembered

    @Test func aBookWithoutAChoiceKeepsTheYellowMarker() throws {
        let stored = #"{"sectionID":"s05","view":"Text","theme":"Sepia","textSize":18,"layout":"Pages","chineseFont":"automatic","#
            + #""spacing":"normal","width":"normal"}"#
        let place = try JSONDecoder().decode(ReaderPlace.self, from: Data(stored.utf8))
        #expect(place == ReaderPlace(sectionID: "s05", theme: .sepia, textSize: 18, advance: .pagesAtOnce))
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

    // MARK: Emoji, and the end of a line

    /// An emoji has colours of its own: the ink of the style, which was laid over all of it, left a patch.
    @Test(arguments: [HighlightStyle.colour, .marker], [ReaderTheme.white, .night]) func anEmojiKeepsItsColours(_ style: HighlightStyle, _ theme: ReaderTheme) throws {
        let text = "One 🍎 pear.", word = TextTiming(start: 4, end: 5, t0: 1, t1: 2)
        let segments = [TakeSegment(paragraphId: "p", startS: 0, endS: 3, text: text, cues: [],
                                    words: [TextTiming(start: 0, end: 3, t0: 0, t1: 1), word, TextTiming(start: 6, end: 10, t0: 2, t1: 3)],
                                    sentences: [TextTiming(start: 0, end: 11, t0: 0, t1: 3)])]
        func red(_ picture: Picture) -> Int { picture.rows.joined().filter { $0.r > 0.7 && $0.g < 0.4 && $0.b < 0.4 }.count }
        func look(_ style: HighlightStyle) -> ReaderLook { ReaderLook(theme: theme, size: 24, highlight: style, tint: .blue) }
        let cursor = PlaybackCursor(segments: segments, time: 1.5)
        #expect(cursor?.highlight == .word(1, sentence: 0))
        for (name, drawn, plain) in [("Scroll", try Self.scroll(look(style), segments, cursor: cursor), try Self.scroll(look(.off), segments, cursor: cursor)),
                                     ("Pages", try Self.picture(Self.canvas(look(style), segments, cursor: cursor)),
                                      try Self.picture(Self.canvas(look(.off), segments, cursor: cursor)))] {
            #expect(red(plain) > 60, "\(name): there is no apple")
            #expect(Double(red(drawn)) > Double(red(plain)) * 0.9, "\(name): \(red(drawn)) of \(red(plain))")
        }
    }

    /// Where a sentence goes on over a line's end, its line under the words stops with the last word, not a space further.
    @Test func theHighlightEndsWithTheLinesLastWord() throws {
        let text = "Plum apple fig banana lemon cherry orange mango quince melon pear and another plum."
        let sentence = TextTiming(start: 0, end: text.count, t0: 0, t1: 9)
        let segments = [TakeSegment(paragraphId: "p", startS: 0, endS: 9, text: text, cues: [], words: [], sentences: [sentence])]
        for style in [HighlightStyle.underline, .colour] {
            let look = ReaderLook(theme: .white, size: 24, highlight: style, tint: .blue), tint = Self.over((1, 1, 1), look.palette.tint)
            let rows = try Self.scroll(look, segments, cursor: PlaybackCursor(segments: segments, time: 1)).rows
            func isTint(_ c: RGB) -> Bool { abs(c.r - tint.r) + abs(c.g - tint.g) + abs(c.b - tint.b) < 0.12 }
            var seen = 0
            for (y, row) in rows.enumerated() where y > 24 {
                let run = row.split(omittingEmptySubsequences: true) { !isTint($0) }.max { $0.count < $1.count }
                guard let run, run.count >= 60, !isTint(rows[y - 1][run.startIndex]) else { continue }
                seen += 1
                // The last column with a letter in it, above the line.
                let last = try #require(row.indices.last { x in rows[(y - 20)..<(y - 2)].contains { $0[x].g < 0.6 } })
                #expect(run.endIndex - 1 - last <= 2, "\(style), line \(seen): \(run.endIndex - 1 - last) too far")
            }
            #expect(seen >= 3, "\(style): \(seen) lines")
        }
    }

    // MARK: Chinese lines

    /// As far apart in Pages as in Scroll, whichever font: TextKit gave them the height of the Chinese font.
    @Test(arguments: [17.0, 24]) func chineseLinesAreAsFarApartInPages(_ size: Double) throws {
        let text = String(repeating: "天还没有亮湖面上起了一层薄雾", count: 9)   // a line is full of them
        let segments = [TakeSegment(paragraphId: "p", startS: 0, endS: 9, text: text, cues: [], words: [], sentences: [])]
        /// From the first line of text to the last, and how many there are.
        func lines(_ picture: Picture, scale: Double) -> (span: Double, count: Int) {
            let inked = picture.rows.map { row in row.filter { $0.g < 0.5 }.count > 20 }
            let starts = inked.indices.filter { inked[$0] && ($0 == 0 || !inked[($0 - 1)...($0 - 1)].contains(true)) }
            // A character can have a gap in it: the next line begins at least a size further.
            let lines = starts.reduce(into: [Int]()) { found, y in if found.last.map({ Double(y - $0) > size * scale }) ?? true { found.append(y) } }
            return (Double((lines.last ?? 0) - (lines.first ?? 0)) / scale, lines.count)
        }
        for font in ReaderFont.installed {
            for chinese in [ChineseFont.automatic, .songti] where ChineseFont.installed.contains(chinese) {
                let look = ReaderLook(theme: .white, size: size, font: font, chineseFont: chinese)
                let scroll = lines(try Self.scroll(look, segments, cursor: nil), scale: 1)
                let picture = try Self.picture(Self.canvas(look, segments, cursor: nil)), pages = lines(picture, scale: Double(picture.width) / 400)
                let (a, b) = (scroll.span / Double(scroll.count - 1), pages.span / Double(pages.count - 1))
                #expect(scroll.count > 3 && pages.count > 3 && abs(a - b) < 0.3, "\(font), \(chinese): \(a) in Scroll, \(b) in Pages")
            }
        }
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
            var values = [Float](repeating: 0, count: bytes.count)
            vDSP_vfltu8(bytes, 1, &values, 1, vDSP_Length(bytes.count))   // `vDSP.integerToFloatingPoint` takes ten times as long
            self.values = values
        }

        var rows: [[RGB]] {
            func share(_ i: Int) -> Double { Double(values[i]) / 255 }
            // With its types written out: in one expression, the compiler on GitHub's Mac gave up on it.
            return stride(from: 0, to: values.count, by: width * 4).map { (row: Int) -> [RGB] in
                stride(from: row, to: row + width * 4, by: 4).map { (i: Int) -> RGB in (share(i), share(i + 1), share(i + 2)) }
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
                               titleIndex: Int? = nil, title: String = "", label: String = "", slides: Bool = false,
                               pages: @escaping (PagesInfo) -> Void = { _ in }) -> PagedTextCanvas {
        canvas.update(PagedTextRepresentable(
            content: PagedContent(documentID: "d", segments: segments, titleIndex: titleIndex, label: label, title: title, look: look, playable: true),
            cursor: cursor, playing: playing, following: true, startParagraph: nil, startAtEnd: false,
            events: PagedEvents(tap: { _, _ in }, turned: {}, edge: { _ in }, top: { _ in }, pages: pages), slides: slides))
        return canvas
    }

    private static func picture(_ canvas: PagedTextCanvas) throws -> Picture {
        let image = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: image)
        return try Picture(#require(image.cgImage))
    }

    /// The player goes on in the old audio for a moment: each style marks the same word in the new render's text, in both layouts.
    @Test func aChapterRenderedAgainIsMarkedAsBefore() async throws {
        let state = PreviewData.appState(tab: .read), key = AppState.readingKey(PreviewData.bookID, "s05")
        await state.openReaderSection("s05", bookID: PreviewData.bookID)
        func marked() throws -> (segments: [TakeSegment], cursor: PlaybackCursor) {
            let document = try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s05"))
            var cursor = try #require(state.readerCursor(for: document))
            let segment = document.segments[cursor.segment]
            cursor.segment = 0   // only the paragraph the voice is in
            return ([segment], cursor)
        }
        let document = try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s05"))
        await state.playReader(document, at: document.segments[1].words[3].t0 + 0.01)
        let before = try marked()
        state.readings[key] = RenderedAgainTests.again(try #require(state.readings[key]))
        let after = try marked()
        #expect(before.cursor == after.cursor && before.cursor.highlight.word == 3 && before.segments != after.segments)
        for style in HighlightStyle.allCases {
            let look = ReaderLook(theme: .white, highlight: style)
            let scroll = try Self.scroll(look, before.segments, cursor: before.cursor)
            #expect(try Self.scroll(look, after.segments, cursor: after.cursor) == scroll, "\(style), Scroll")
            #expect(try (Self.scroll(look, after.segments, cursor: nil) != scroll) == (style != .off), "\(style), Scroll")
            let pages = try Self.picture(Self.canvas(look, before.segments, cursor: before.cursor))
            #expect(try Self.picture(Self.canvas(look, after.segments, cursor: after.cursor)) == pages, "\(style), Pages")
            #expect(try (Self.picture(Self.canvas(look, after.segments, cursor: nil)) != pages) == (style != .off), "\(style), Pages")
        }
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

    // MARK: Over a page break

    /// Three sentences in one paragraph, a second a word: a short one, one that goes on over the first page's end, another.
    private static let long: [TakeSegment] = {
        let text = "Plum apple fig. Banana " + Array(repeating: "lemon cherry orange mango", count: 16).joined(separator: " ")
            + ". Quince " + Array(repeating: "melon", count: 12).joined(separator: " ") + "."
        var (words, sentences) = PreviewData.timings(text, from: 0, to: 1)
        for i in words.indices { (words[i].t0, words[i].t1) = (Double(i), Double(i + 1)) }
        return [TakeSegment(paragraphId: "p", startS: 0, endS: Double(words.count), text: text, cues: [], words: words, sentences: sentences)]
    }()

    private static func reads(_ word: Int) -> PlaybackCursor { PlaybackCursor(segment: 0, highlight: .word(word, sentence: 1)) }

    /// The first word of the second page.
    private static func firstOverThePage(_ look: ReaderLook) throws -> Int {
        let shown = try #require(canvas(look, long, cursor: reads(3)).accessibilityValue() as? String)
        let count = shown.split(whereSeparator: \.isWhitespace).count
        #expect(count > 10 && count < 60, "the sentence goes on over the page")
        return count
    }

    /// The page turns in the middle of the sentence, and what is drawn on the next one is what a page opened there has: the
    /// rest of the sentence, and in a spotlight only that. The words after it don't slide the page again.
    @Test(arguments: HighlightStyle.allCases) func theHighlightGoesOnOverThePage(_ style: HighlightStyle) throws {
        let look = ReaderLook(theme: .white, highlight: style, tint: .blue), next = try Self.firstOverThePage(look)
        let canvas = PagedTextCanvas(frame: NSRect(x: 0, y: 0, width: 400, height: 340))
        canvas.wantsLayer = true
        func push() -> CAAnimation? { canvas.layer?.animation(forKey: kCATransition) }
        _ = Self.canvas(look, Self.long, cursor: Self.reads(next - 1), on: canvas, slides: true)
        let before = try Self.picture(canvas)
        #expect(push() == nil)
        _ = Self.canvas(look, Self.long, cursor: Self.reads(next), on: canvas, slides: true)
        #expect(push() != nil)
        let first = try Self.picture(canvas)
        #expect(try first != before && first == Self.picture(Self.canvas(look, Self.long, cursor: Self.reads(next))))
        // While it slides the voice goes on.
        canvas.layer?.removeAllAnimations()
        _ = Self.canvas(look, Self.long, cursor: Self.reads(next + 1), on: canvas, slides: true)
        #expect(push() == nil)
        let second = try Self.picture(canvas)
        #expect(try second == Self.picture(Self.canvas(look, Self.long, cursor: Self.reads(next + 1))))
        #expect((second != first) == [.marker, .box, .underline, .colour, .readSoFar].contains(style))

        guard style == .spotlight else { return }
        /// Whether text in some points of the page's height has its full ink.
        func isBright(_ picture: Picture, _ points: Range<Int>) -> Bool {
            let rows = picture.rows, scale = rows.count / 340
            return rows[(points.lowerBound * scale)..<(points.upperBound * scale)].joined().contains { $0.g < 0.2 }
        }
        #expect(isBright(first, 40..<120) && !isBright(first, 200..<270), "the rest of the sentence, and not the one after it")
        let last = PlaybackCursor(segment: 0, highlight: .word(Self.long[0].words.count - 1, sentence: 2))
        let after = try Self.picture(Self.canvas(look, Self.long, cursor: last, on: canvas))
        #expect(!isBright(after, 40..<120) && isBright(after, 200..<270), "then the other way round")
    }

    /// The pointer is on the sentence when the page turns in the middle of it: the rest of it, on the next page, isn't what
    /// it points at.
    @Test(arguments: [HighlightStyle.underline, .spotlight], ["the voice", "a key"])
    func aTurnLetsGoOfThePointedSentence(_ style: HighlightStyle, by turner: String) throws {
        let look = ReaderLook(theme: .white, highlight: style), next = try Self.firstOverThePage(look), pointer = Pointer()
        // The second has no pointer on it.
        let windows = [CoverableWindow.make(width: 400, height: 340), CoverableWindow.make(width: 400, height: 340)]
        let canvases = windows.map { window in
            let canvas = PagedTextCanvas(frame: NSRect(x: 0, y: 0, width: 400, height: 340))
            window.contentView = canvas
            return canvas
        }
        canvases[0].pointer = pointer.rest
        // With a key, paused at the sentence before: a spotlight then dims nothing, and the sentence pointed at is lit.
        let byKey = turner == "a key"
        let start = byKey ? PlaybackCursor(segment: 0, highlight: .word(0, sentence: 0)) : Self.reads(next - 1)
        for canvas in canvases { _ = Self.canvas(look, Self.long, cursor: start, playing: !byKey, on: canvas) }
        #expect(try Self.picture(canvases[0]) == Self.picture(canvases[1]))
        pointer.place.x = 1
        canvases[0].mouseMoved(with: try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: NSPoint(x: 100, y: 340 - 140), modifierFlags: [], timestamp: 0, windowNumber: windows[0].windowNumber,
            context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        #expect(try Self.picture(canvases[0]) != Self.picture(canvases[1]), "pointed at")
        for canvas in canvases {
            if byKey { canvas.keyDown(with: try #require(.key(124))) } else { _ = Self.canvas(look, Self.long, cursor: Self.reads(next), on: canvas) }
        }
        #expect(try Self.picture(canvases[0]) == Self.picture(canvases[1]))
    }

    // MARK: A pointer left where it is

    /// The mouse, as a test moves it.
    @MainActor private final class Pointer {
        var place = CGPoint.zero
        lazy var rest = PointerRest(limit: .milliseconds(60)) { [unowned self] in place }
    }

    /// The pointer may lie on a sentence for a whole chapter: it stays lit only as long as you point at it.
    @Test func aRestingPointerLetsGo() async {
        let pointer = Pointer(), rest = pointer.rest
        #expect(rest.isPointing())
        #expect(await rest.rested())
        rest.letGo()
        #expect(!rest.isPointing(), "the page scrolled under it")
        pointer.place.x = 1
        #expect(rest.isPointing())
        // One that moves on isn't resting: its time starts anew with each movement.
        var moves = [ContinuousClock.now]
        let end = Task { await rest.rested() ? ContinuousClock.now : nil }
        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(25))
            moves.append(.now)
            pointer.place.x += 1
            _ = rest.isPointing()
        }
        let rested = await end.value
        #expect(rested.map { end in moves.last { $0 < end }!.duration(to: end) >= .milliseconds(60) } == true)
        // On the ▶ in the margin, which is there to be clicked, it may rest.
        rest.isHeld = true
        var isDone = false
        let held = Task { defer { isDone = true }; return await rest.rested() }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!isDone)
        rest.isHeld = false
        #expect(await held.value)
        let cancelled = Task { await PointerRest(limit: .seconds(60)).rested() }
        cancelled.cancel()
        #expect(await !cancelled.value)
    }

    /// In Pages, with the page's own events.
    @Test(arguments: [HighlightStyle.spotlight, .marker])
    func theSentenceUnderARestingPointerIsLetGoInPages(_ style: HighlightStyle) async throws {
        let look = ReaderLook(theme: .white, highlight: style), pointer = Pointer()
        let (window, other) = (CoverableWindow.make(width: 400, height: 340), CoverableWindow.make(width: 400, height: 340))
        let canvases = [window, other].map { window in
            let canvas = PagedTextCanvas(frame: NSRect(x: 0, y: 0, width: 400, height: 340))
            window.contentView = canvas
            return canvas
        }
        let canvas = canvases[0]
        canvas.pointer = pointer.rest
        /// The page now, and as it is with no pointer on it.
        func update(playing: Bool) throws -> Picture {
            for canvas in canvases { _ = Self.canvas(look, Self.segments, cursor: Self.cursor(), playing: playing, on: canvas) }
            return try Self.picture(canvases[1])
        }
        func event(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
            pointer.place.x = x
            return try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 340 - 52), modifierFlags: [], timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        }
        // "Plum apple fig." is pointed at, the sentence after it is read. Paused it stays.
        let paused = try update(playing: false)
        #expect(try Self.picture(canvas) == paused)
        canvas.mouseMoved(with: try event(.mouseMoved, x: 70))
        #expect(try Self.picture(canvas) != paused)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try Self.picture(canvas) != paused)
        // The voice starts.
        let plain = try update(playing: true)
        #expect(await eventually(within: 5) { (try? Self.picture(canvas)) == plain })
        // Moved, it shows again, until it rests or a click plays from it.
        canvas.mouseMoved(with: try event(.mouseMoved, x: 72))
        #expect(try Self.picture(canvas) != plain)
        #expect(await eventually(within: 5) { (try? Self.picture(canvas)) == plain })
        canvas.mouseMoved(with: try event(.mouseMoved, x: 74))
        #expect(try Self.picture(canvas) != plain)
        canvas.mouseUp(with: try event(.leftMouseUp, x: 74))
        #expect(try Self.picture(canvas) == plain)
    }

    /// Not where something lies over the pages, as the contents do: the tracking area hears of the pointer there too.
    @Test func aSentenceUnderTheContentsIsNotPointedAt() throws {
        let window = CoverableWindow.make(width: 400, height: 340), pointer = Pointer()
        let canvas = PagedTextCanvas(frame: NSRect(x: 0, y: 0, width: 400, height: 340)), over = NSView(frame: canvas.frame)
        window.contentView = NSView(frame: canvas.frame)
        window.contentView?.addSubview(canvas)
        window.contentView?.addSubview(over)
        canvas.pointer = pointer.rest
        _ = Self.canvas(ReaderLook(theme: .white, highlight: .spotlight), Self.segments, cursor: Self.cursor(), playing: false, on: canvas)
        let plain = try Self.picture(canvas)
        func moves(x: CGFloat) throws {
            pointer.place.x = x
            canvas.mouseMoved(with: try #require(NSEvent.mouseEvent(
                with: .mouseMoved, location: NSPoint(x: x, y: 340 - 52), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        }
        try moves(x: 70)
        #expect(try Self.picture(canvas) == plain)
        over.removeFromSuperview()
        try moves(x: 72)
        #expect(try Self.picture(canvas) != plain)
    }

    /// And in Scroll. (A click can't be sent to a SwiftUI text without a window on screen.)
    @Test func theSentenceUnderARestingPointerIsLetGoInScroll() async throws {
        let look = ReaderLook(theme: .white, highlight: .spotlight), pointer = Pointer(), recorder = TextHitRecorder()
        func paragraph(playing: Bool, pointer: PointerRest) -> some View {
            TimedParagraph(sourceID: "d", index: 0, segment: Self.segments[0], mode: .plain, style: look.textStyle,
                           highlight: Self.cursor().highlight(forSegment: 0), playing: playing, recorder: recorder, pointer: pointer) { _ in }
                .frame(width: 400, height: 200, alignment: .topLeading)
                .background(look.background)
        }
        let window = CoverableWindow.make(width: 400, height: 200)
        let host = NSHostingView(rootView: paragraph(playing: false, pointer: pointer.rest))
        window.contentView = host
        func picture() throws -> Picture {
            host.layoutSubtreeIfNeeded()
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            return try Picture(#require(image.cgImage))
        }
        /// The pointer on "Plum apple fig.", as AppKit tells the view.
        func point(x: CGFloat, enters: Bool = false) throws {
            pointer.place.x = x
            let (place, time) = (NSPoint(x: x, y: 190), ProcessInfo.processInfo.systemUptime)
            if enters {
                host.updateTrackingAreas()
                let area = try #require(host.trackingAreas.first)
                host.mouseEntered(with: try #require(NSEvent.enterExitEvent(
                    with: .mouseEntered, location: place, modifierFlags: [], timestamp: time, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil)))
            }
            host.mouseMoved(with: try #require(NSEvent.mouseEvent(
                with: .mouseMoved, location: place, modifierFlags: [], timestamp: time, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0)))
        }
        // Paused it stays.
        let paused = try picture()
        try point(x: 60, enters: true)
        #expect(await eventually(within: 5) { (try? picture()) != paused })
        let hovered = try picture()
        try await Task.sleep(for: .milliseconds(200))
        #expect(try picture() == hovered)
        // The voice starts: it goes, and is back with the next movement, not with the text scrolling under the pointer.
        host.rootView = paragraph(playing: true, pointer: pointer.rest)
        #expect(await eventually(within: 5) { !pointer.rest.isPointing() })
        host.rootView = paragraph(playing: false, pointer: pointer.rest)
        #expect(await eventually(within: 5) { (try? picture()) == paused })
        try point(x: 60)
        try await Task.sleep(for: .milliseconds(50))
        #expect(try picture() == paused)
        try point(x: 62)
        #expect(await eventually(within: 5) { (try? picture()) == hovered })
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
