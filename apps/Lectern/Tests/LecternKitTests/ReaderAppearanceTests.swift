import AppKit
import CoreText
import SwiftUI
import Testing
@testable import LecternKit

/// How the Read page looks, as the reader chose it: themes, fonts, line spacing, the column's width.
@Suite("The reader's look")
@MainActor
struct ReaderAppearanceTests {

    // MARK: Themes

    @Test(arguments: ReaderTheme.allCases)
    func textIsReadableInEveryTheme(_ theme: ReaderTheme) {
        let colors = theme.colors
        for (name, text) in [("ink", colors.ink), ("secondary", colors.secondary), ("link", colors.link)] {
            #expect(contrast(text, over: colors.page) >= 4.5, "\(name) on the page")
            #expect(contrast(text, over: colors.chrome) >= 4.5, "\(name) on the chrome")
        }
        #expect(contrast(colors.accent, over: colors.page) >= 3 && contrast(colors.accent, over: colors.chrome) >= 3, "symbols")
    }

    @Test func aThemeMatchesTheAppUntilYouPickOne() {
        #expect(ReaderLook(ReaderPlace(), appScheme: .light).theme == .white)
        #expect(ReaderLook(ReaderPlace(), appScheme: .dark).theme == .night)
        #expect(ReaderLook(ReaderPlace(theme: .paper), appScheme: .dark).theme == .paper)
        #expect(ReaderTheme.allCases.filter(\.isDark) == [.grey, .night, .black])
        #expect(ReaderLook(theme: .grey).colorScheme == .dark && ReaderLook(theme: .paper).colorScheme == .light)
    }

    /// A paragraph is drawn again only when its palette's name changes, so no two themes or tints share one.
    @Test func everyThemeAndTintHasItsOwnHighlightPalette() {
        let names = ReaderTheme.allCases.flatMap { theme in HighlightTint.allCases.map { ReaderLook(theme: theme, tint: $0).palette.name } }
        #expect(Set(names).count == ReaderTheme.allCases.count * HighlightTint.allCases.count)
        for theme in ReaderTheme.allCases { #expect(ReaderLook(theme: theme).palette.isDark == theme.isDark) }
    }

    // MARK: What was stored before there was a choice

    @Test func aPlaceStoredBeforeLooksAsItDid() throws {
        func place(_ json: String) throws -> ReaderPlace { try JSONDecoder().decode(ReaderPlace.self, from: Data(json.utf8)) }
        let light = try place(#"{"sectionID":"s05","view":"Text","theme":"Light","textSize":17,"layout":"Scroll"}"#)
        #expect(light == ReaderPlace(sectionID: "s05", theme: .white))
        let dark = try place(#"{"sectionID":"s05","view":"Original","theme":"Dark","textSize":20,"liveVoice":"v_1","layout":"Pages"}"#)
        #expect(dark == ReaderPlace(sectionID: "s05", view: .original, theme: .night, textSize: 20, liveVoice: "v_1", advance: .pagesAtOnce))
        #expect(try place(#"{"theme":"Sepia"}"#).theme == .sepia)
        #expect(try place(#"{"view":"Text","textSize":17}"#).theme == nil)

        // The serif the page had, the same leading, the same column.
        let look = ReaderLook(light, appScheme: .dark)
        let serif = NSFontManager.shared.availableFontFamilies.contains("Iowan Old Style")
            ? "Iowan Old Style" : try #require(Self.system(.serif).familyName)
        #expect(look.nsFont(17, bold: false).familyName == serif)
        #expect(look.lineSpacing == 7 && look.paragraphSpacing == 14 && look.measure == 680)
    }

    /// A newer version's choice, or a damaged one, costs only that choice.
    @Test func anUnknownChoiceIsTheUsualOne() throws {
        let json = #"{"theme":"Sepia","font":"comic","chineseFont":3,"spacing":"airy","width":null,"textSize":20}"#
        #expect(try JSONDecoder().decode(ReaderPlace.self, from: Data(json.utf8)) == ReaderPlace(theme: .sepia, textSize: 20))
        #expect(try JSONDecoder().decode(ReaderPlace.self, from: Data(#"{"theme":"Neon"}"#.utf8)).theme == nil)
    }

    @Test func aNewBookStartsWithTheLastLook() {
        withTestDefaults { defaults in
            let place = ReaderPlace(sectionID: "s05", theme: .black, textSize: 20, liveVoice: "v_1", font: .charter,
                                    chineseFont: .kaiti, spacing: .loose, width: .wide, advance: .pagesSlide, columns: .one)
            ReaderMemory(defaults: defaults).save(place, bookID: "a")
            let again = ReaderMemory(defaults: defaults)
            #expect(again.place(bookID: "a") == place)
            // Everything but the chapter and the voice, which are that book's.
            #expect(again.place(bookID: "b") == ReaderPlace(theme: .black, textSize: 20, font: .charter,
                                                            chineseFont: .kaiti, spacing: .loose, width: .wide, advance: .pagesSlide, columns: .one))
        }
    }

    // MARK: Fonts

    @Test func onlyInstalledFontsAreListed() {
        #expect(ReaderFont.available(["Georgia", "Seravek", "Zapfino"]) == [.newYork, .georgia, .seravek, .sanFrancisco])
        #expect(ReaderFont.available([]) == [.newYork, .sanFrancisco])
        #expect(ChineseFont.available(["Kaiti SC"]) == [.automatic, .kaiti])
        #expect(ChineseFont.available([]) == [.automatic])
        // Iowan Old Style is on every Mac, but not among the families the font manager lists.
        #expect(InstalledFonts.families(among: ["Georgia", "Iowan Old Style", "No Such Family"]) == ["Georgia", "Iowan Old Style"])
        #expect(ReaderFont.installed.contains(.iowan))
    }

    @Test func aFontThatIsGoneFallsBackToTheUsualOne() {
        let place = ReaderPlace(font: .charter, chineseFont: .kaiti)
        let gone = ReaderLook(place, appScheme: .light, fonts: [.newYork], chineseFonts: [.automatic])
        #expect(gone == ReaderLook(theme: .white))
        let here = ReaderLook(place, appScheme: .light, fonts: [.newYork, .charter], chineseFonts: [.automatic, .kaiti])
        #expect(here.font == .charter && here.chineseFont == .kaiti)
    }

    /// Each face draws the Latin letters and the chosen Chinese one the Han between them, in text and in subheadings.
    @Test(arguments: ReaderFont.installed, [false, true])
    func oneFontDrawsMixedText(_ font: ReaderFont, bold: Bool) throws {
        for chinese in ChineseFont.installed {
            let nsFont = ReaderLook(theme: .white, font: font, chineseFont: chinese).nsFont(20, bold: bold)
            let family = try font.family ?? #require(Self.system(font == .newYork ? .serif : .default).familyName)
            #expect(nsFont.familyName == family && nsFont.pointSize == 20)
            let drawn = Self.families(drawing: "a月b", in: nsFont)
            #expect(drawn.first == family && drawn.last == family && drawn.count == 3)
            if let han = chinese.family { #expect(drawn[1] == han, "月 in \(font.title)") }
        }
        let weight = ReaderLook(theme: .white, font: font).nsFont(20, bold: bold).fontDescriptor.symbolicTraits.contains(.bold)
        #expect(weight == bold)
    }

    private static func system(_ design: NSFontDescriptor.SystemDesign) -> NSFont {
        let base = NSFont.systemFont(ofSize: 20)
        return base.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: 20) } ?? base
    }

    /// The family CoreText draws each run with.
    private static func families(drawing text: String, in font: NSFont) -> [String] {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        return (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap {
            ((CTRunGetAttributes($0) as NSDictionary)[kCTFontAttributeName] as? NSFont)?.familyName
        }
    }

    // MARK: Layout

    @Test func onlyWhatMovesTheTextLaysItOutAgain() {
        let look = ReaderLook(theme: .white, size: 17)
        for theme in ReaderTheme.allCases {
            #expect(ReaderLook(theme: theme, size: 17).layoutKey == look.layoutKey)
        }
        #expect(ReaderLook(theme: .night, size: 17) != look)
        for other in [ReaderLook(theme: .white, size: 18), ReaderLook(theme: .white, size: 17, font: .georgia),
                      ReaderLook(theme: .white, size: 17, chineseFont: .kaiti), ReaderLook(theme: .white, size: 17, spacing: .loose),
                      ReaderLook(theme: .white, size: 17, width: .narrow)] {
            #expect(other.layoutKey != look.layoutKey)
        }
    }

    @Test func spacingAndWidth() {
        #expect(ReaderSpacing.allCases.map { ReaderLook(theme: .white, size: 20, spacing: $0).lineSpacing } == [6, 8, 12])
        // Between two paragraphs there is clearly more room than between two lines.
        for spacing in ReaderSpacing.allCases {
            let look = ReaderLook(theme: .white, spacing: spacing)
            #expect(look.paragraphSpacing >= look.lineSpacing * 1.6, "\(spacing)")
        }
        #expect(ReaderWidth.allCases.map { ReaderLook(theme: .white, width: $0).measure } == [560, 680, 840])
        // Pages stop at the column's width too.
        let wide = PageGeometry(viewport: CGSize(width: 2400, height: 900), textSize: 17, measure: ReaderWidth.wide.points)
        #expect(wide.pageSize.width == 840)
    }

    // MARK: Scroll

    /// Larger text moves everything down; the paragraph you were reading is still on top.
    @Test func anotherSizeKeepsYourPlaceInTheColumn() async throws {
        let state = PreviewData.appState(tab: .read)
        let bookID = PreviewData.bookID
        state.changeReaderPlace(bookID: bookID) { $0.textSize = 13 }
        await state.loadReader(bookID: bookID, sectionID: "s05")
        state.rememberReaderParagraph("s05.p004", bookID: bookID)
        let page = AccessibilityTree(ReaderView(book: PreviewData.book).environment(state), width: 700, height: 500)
        try await Task.sleep(for: .milliseconds(600))   // opened at that paragraph
        #expect(page.count > 0)
        #expect(state.readerMemory.paragraph(bookID: bookID) == "s05.p004")
        for size in [30.0, 13] {
            state.changeReaderPlace(bookID: bookID) { $0.textSize = size }
            try await Task.sleep(for: .milliseconds(600))
            #expect(page.count > 0)
            #expect(state.readerMemory.paragraph(bookID: bookID) == "s05.p004", "at \(size) pt")
        }
    }

    // MARK: Pages

    /// A heading isn't the last line of a page: it goes on to the next, where its text is.
    @Test func aHeadingStaysWithItsText() async throws {
        for before in 1...12 {
            let pages = TestPages(paragraphs: before + 4, heading: before)
            pages.show(ReaderLook(theme: .white, size: 17))
            for _ in 0..<8 {
                let lines = pages.text.split(separator: "\n").map(String.init)
                #expect(lines.last?.hasPrefix("Heading") != true, "after \(before) paragraphs")
                if lines.contains(where: { $0.hasPrefix("Heading") }) { break }
                pages.turn()
            }
            #expect(pages.text.contains("Heading"), "after \(before) paragraphs")
        }
    }

    /// Another colour is drawn on the pages as they are; another font, size, spacing or width lays them out again.
    @Test func aThemeRepaintsThePagesWithoutLayingThemOut() async throws {
        let pages = TestPages()
        pages.show(ReaderLook(theme: .white, size: 20))
        let laidOut = await pages.reports()
        #expect(laidOut > 0)
        #expect(try pages.darkestAndLightest().darkest < 0.2)

        pages.show(ReaderLook(theme: .black, size: 20))
        #expect(await pages.reports() == laidOut)
        let (darkest, lightest) = try pages.darkestAndLightest()
        #expect(darkest == 0 && lightest > 0.6)   // light ink on black

        for look in [ReaderLook(theme: .black, size: 20, spacing: .loose), ReaderLook(theme: .black, size: 20, font: .georgia, spacing: .loose)] {
            let before = await pages.reports()
            pages.show(look)
            #expect(await pages.reports() > before)
        }
    }

    /// Larger text while the voice reads: the page shown is still the one with the sentence being read.
    @Test func anotherSizeKeepsTheVoiceOnThePage() async throws {
        let pages = TestPages(paragraphs: 40)
        let look = ReaderLook(theme: .white, size: 13)
        let cursor = PlaybackCursor(segments: pages.segments, time: 30.5)   // near the end of the page it is on
        pages.show(look, cursor: cursor)
        for size in [30.0, 13] {
            pages.show(ReaderLook(theme: .white, size: size), cursor: cursor)
            #expect(pages.text.contains("Paragraph 30 "), "at \(size) pt")
        }
    }
}

/// The Pages view on made-up paragraphs, a second each, in no window.
@MainActor
private final class TestPages {
    let segments: [TakeSegment]
    private let canvas = PagedTextCanvas(frame: NSRect(x: 0, y: 0, width: 420, height: 400))
    private var count = 0

    /// `heading`: the paragraph that is one.
    init(paragraphs: Int = 3, heading: Int? = nil) {
        segments = (0..<paragraphs).map { i in
            let text = i == heading ? "Heading" : "Paragraph \(i) is long enough to take more than one line of a page this narrow."
            return TakeSegment(paragraphId: "p\(i)", startS: Double(i), endS: Double(i + 1), text: text, cues: [], kind: i == heading ? .subheading : .text,
                               sentences: [TextTiming(start: 0, end: text.count, t0: Double(i), t1: Double(i + 1))])
        }
    }

    func turn() { if let next = NSEvent.key(124) { canvas.keyDown(with: next) } }

    func show(_ look: ReaderLook, cursor: PlaybackCursor? = nil) {
        canvas.update(PagedTextRepresentable(
            content: PagedContent(documentID: "d", segments: segments, titleIndex: nil, label: "", title: "", look: look, playable: true),
            cursor: cursor, following: true, startParagraph: nil, startAtEnd: false,
            events: PagedEvents(tap: { _, _ in }, turned: {}, edge: { _ in }, top: { _ in }, pages: { [weak self] _ in self?.count += 1 })))
    }

    /// How often the pages were counted: once for each time they are laid out (or turned).
    func reports() async -> Int {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        return count
    }

    /// The text of the pages shown.
    var text: String { canvas.accessibilityValue() as? String ?? "" }

    /// The luminance of the darkest and the lightest pixel drawn (every other one is looked at).
    func darkestAndLightest() throws -> (darkest: CGFloat, lightest: CGFloat) {
        let image = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: image)
        var (darkest, lightest): (CGFloat, CGFloat) = (1, 0)
        for x in stride(from: 0, to: image.pixelsWide, by: 2) {
            for y in stride(from: 0, to: image.pixelsHigh, by: 2) {
                guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                (darkest, lightest) = (min(darkest, c.greenComponent), max(lightest, c.greenComponent))
            }
        }
        return (darkest, lightest)
    }
}
