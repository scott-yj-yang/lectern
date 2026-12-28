import CoreGraphics
import Foundation
import Testing
@testable import LecternKit

/// Pages (chapter-to-chapter round): the Read page's Text view laid out in pages like Apple Books:
/// one or two pages to a spread, turning them, following the voice, where a click lands.
@Suite("Pages")
struct PaginationTests {

    // MARK: Fitting the window

    @Test func twoPagesSideBySideWhenTheWindowIsWideEnough() {
        let wide = PageGeometry(viewport: CGSize(width: 990, height: 600), textSize: 17)
        #expect(wide.columns == 2)
        #expect(wide.pageRects.count == 2)
        #expect(wide.pageRects[0].width == wide.pageRects[1].width && wide.pageRects[0].maxX < wide.pageRects[1].minX)
        #expect(wide.pageRects[0].width >= PageGeometry.minPageWidth(textSize: 17))
        #expect(abs((wide.pageRects[0].minX - 0) - (990 - wide.pageRects[1].maxX)) < 1)   // centered
        let narrow = PageGeometry(viewport: CGSize(width: 700, height: 600), textSize: 17)
        #expect(narrow.columns == 1 && narrow.pageRects.count == 1)
        #expect(narrow.pageRects[0].width <= ReaderWidth.normal.points)
        // Larger text needs wider pages: the same window shows one.
        #expect(PageGeometry(viewport: CGSize(width: 990, height: 600), textSize: 27).columns == 1)
        // Very wide: pages stop at the reading measure.
        let huge = PageGeometry(viewport: CGSize(width: 2400, height: 900), textSize: 17)
        #expect(huge.columns == 2 && huge.pageRects[0].width == ReaderWidth.normal.points)
        #expect(huge.pageSize == huge.pageRects[0].size && huge.pageSize.height < 900)
    }

    /// The window as small as it gets, without the contents.
    @Test(arguments: [(13.0, 2), (17, 2), (30, 1)])
    func twoPagesOnlyWhereWantedAndWideEnough(size: Double, fits: Int) {
        let window = CGSize(width: 1000, height: 600)
        for (wanted, count) in [(ReaderColumns.two, fits), (.one, 1)] {
            let g = PageGeometry(viewport: window, textSize: size, columns: wanted)
            #expect(g.columns == count && g.pageRects.count == count)
            #expect(g.pageRects.allSatisfy { $0.width >= PageGeometry.minPageWidth(textSize: size) && $0.width <= ReaderWidth.normal.points })
            #expect(g.pageRects.allSatisfy { CGRect(origin: .zero, size: window).contains($0) })
            #expect(abs(g.pageRects[0].minX - (1000 - g.pageRects[count - 1].maxX)) <= 1)   // in the middle
        }
    }

    // MARK: Turning

    @Test func turningGoesASpreadAtATimeAndSaysWhenItRunsOut() {
        var t = PageTurner(pageCount: 5, columns: 2)
        #expect(t.pages == 0..<2 && t.isFirstSpread && !t.isLastSpread)
        #expect(t.turn(-1) == .beforeStart && t.first == 0)
        #expect(t.turn(1) == .turned && t.pages == 2..<4)
        #expect(t.turn(1) == .turned && t.pages == 4..<5 && t.isLastSpread)
        #expect(t.turn(1) == .pastEnd && t.first == 4)
        var one = PageTurner(pageCount: 3, columns: 1, showing: 2)
        #expect(one.pages == 2..<3)
        #expect(one.turn(-1) == .turned && one.pages == 1..<2)
    }

    @Test func showingAPageShowsItsSpread() {
        var t = PageTurner(pageCount: 9, columns: 2)
        t.show(page: 5)
        #expect(t.pages == 4..<6 && t.shows(page: 5) && !t.shows(page: 6))
        t.show(page: 99)
        #expect(t.pages == 8..<9)
        t.show(page: -3)
        #expect(t.first == 0)
        t.show(lastSpread: true)
        #expect(t.isLastSpread)
    }

    @Test func aNewLayoutKeepsThePageYouWereOn() {
        var t = PageTurner(pageCount: 10, columns: 2, showing: 7)
        t.relayout(pageCount: 14, columns: 1, keeping: 9)        // the window got narrower
        #expect(t.pages == 9..<10 && t.columns == 1)
        t.relayout(pageCount: 6, columns: 2, keeping: 5)
        #expect(t.pages == 4..<6)
        t.relayout(pageCount: 0, columns: 2, keeping: 3)
        #expect(t.first == 0 && t.pages == 0..<0)
    }

    @Test func thePageTurnsWhenTheSentenceReadMovesOffIt() {
        let t = PageTurner(pageCount: 9, columns: 2, showing: 2)
        #expect(PageFollow.page(toShow: 3, turner: t, following: true) == nil)   // still on the spread
        #expect(PageFollow.page(toShow: 4, turner: t, following: true) == 4)
        #expect(PageFollow.page(toShow: 1, turner: t, following: true) == 1)     // went back
        #expect(PageFollow.page(toShow: 4, turner: t, following: false) == nil)  // you turned pages yourself
        #expect(PageFollow.page(toShow: nil, turner: t, following: true) == nil)
    }

    @Test func thePageGoesByTheWordWhereWordsAreTimed() throws {
        let map = PagedTextMap(segments: Self.segments, titleIndex: 0, label: "Chapter 3", title: "Snow-Storms")
        let text = map.text as NSString
        func at(_ time: Double, _ segments: [TakeSegment] = Self.segments) throws -> Int? {
            PageFollow.character(of: try #require(PlaybackCursor(segments: segments, time: time)), in: map)
        }
        #expect(try at(4.1) == text.range(of: "Then").location)
        #expect(try at(0.5) == text.range(of: "Snow-Storms").location)
        #expect(try at(7.5) == text.range(of: "Avalanches").location)
        var sentences = Self.segments
        sentences[1].words = []
        #expect(try at(4.1, sentences) == text.range(of: "🏔").location)
        sentences[1].sentences = []
        #expect(try at(4.1, sentences) == text.range(of: "“Go!”").location)
    }

    @Test func aPlaceIsFoundAgainInThePagedText() throws {
        let map = PagedTextMap(segments: Self.segments, titleIndex: 0, label: "Chapter 3", title: "Snow-Storms")
        let text = map.text as NSString
        for word in ["“Go!”", "said", "Then", "Avalanches"] {
            let location = text.range(of: word).location
            let spot = try #require(map.spot(at: location))
            #expect(map.character(at: spot) == location, "\(word)")
        }
        #expect(map.spot(at: text.range(of: "Then").location)?.paragraphID == "s05.p001")
        #expect(map.spot(at: 2) == ReaderSpot(paragraphID: "s05.title"))   // the label over the title
        #expect(map.character(at: ReaderSpot(paragraphID: "s05.p002", fraction: 1)) == text.length - 1)
        #expect(map.character(at: ReaderSpot(paragraphID: "s06.p001")) == nil)
        let start = try #require(map.character(at: ReaderSpot(paragraphID: "s05.p002")))
        #expect(map.character(at: ReaderSpot(paragraphID: "s05.p002", fraction: 1, character: 3)) == start + 3)   // the line's own
        // A heading that isn't read: what comes under it.
        let unread = PagedTextMap(segments: Array(Self.segments.dropFirst()), titleIndex: nil, label: "", title: "Snow-Storms")
        #expect(unread.spot(at: 3) == ReaderSpot(paragraphID: "s05.p001"))
    }

    @Test func clicksInTheMarginsTurnPages() {
        #expect(PageMargins.zone(x: 10, width: 1000) == .previous)
        #expect(PageMargins.zone(x: 995, width: 1000) == .next)
        #expect(PageMargins.zone(x: 500, width: 1000) == .text)
        let g = PageGeometry(viewport: CGSize(width: 990, height: 600), textSize: 17)
        #expect(PageMargins.zone(x: g.pageRects[0].minX - 4, width: 990, pages: g.pageRects) == .previous)
        #expect(PageMargins.zone(x: g.pageRects[1].maxX + 4, width: 990, pages: g.pageRects) == .next)
        #expect(PageMargins.zone(x: g.pageRects[0].midX, width: 990, pages: g.pageRects) == .text)
    }

    // MARK: Where things are in the paged text

    static let segments: [TakeSegment] = [
        TakeSegment(paragraphId: "s05.title", startS: 0, endS: 1, text: "Chapter 3. Snow-Storms.", cues: [], kind: .heading,
                    sentences: [TextTiming(start: 0, end: 23, t0: 0, t1: 1)]),
        // "“Go!” he said. 🏔 Then on." — curly quotes are one scalar and one UTF-16 unit; 🏔 is one scalar, two units.
        TakeSegment(paragraphId: "s05.p001", startS: 2, endS: 6, text: "“Go!” he said. 🏔 Then on.", cues: [], kind: .text,
                    words: [TextTiming(start: 0, end: 5, t0: 2, t1: 2.4), TextTiming(start: 17, end: 21, t0: 4, t1: 4.4)],
                    sentences: [TextTiming(start: 0, end: 14, t0: 2, t1: 3), TextTiming(start: 15, end: 25, t0: 3.5, t1: 6)]),
        TakeSegment(paragraphId: "s05.p002", startS: 7, endS: 8, text: "Avalanches", cues: [], kind: .subheading,
                    sentences: [TextTiming(start: 0, end: 10, t0: 7, t1: 8)]),
    ]

    @Test func paragraphsAndSentencesAreFoundInThePagedText() throws {
        let map = PagedTextMap(segments: Self.segments, titleIndex: 0, label: "Chapter 3", title: "Snow-Storms")
        let text = map.text as NSString
        #expect(map.text.hasPrefix("Chapter 3\nSnow-Storms\n“Go!” he said."))
        let title = try #require(map.sentenceRange(segment: 0, sentence: 0))
        #expect(text.substring(with: title) == "Snow-Storms")                  // the spoken title is the heading
        #expect(text.substring(with: try #require(map.sentenceRange(segment: 1, sentence: 0))) == "“Go!” he said.")
        #expect(text.substring(with: try #require(map.sentenceRange(segment: 1, sentence: 1))) == "🏔 Then on.")
        #expect(text.substring(with: try #require(map.wordRange(segment: 1, word: 1))) == "Then")
        #expect(text.substring(with: try #require(map.sentenceRange(segment: 2, sentence: 0))) == "Avalanches")
        #expect(map.sentenceRange(segment: 1, sentence: 5) == nil)
        #expect(map.paragraphRange(segment: 1).map { text.substring(with: $0) } == "“Go!” he said. 🏔 Then on.")
        // A click's character, back to its sentence.
        let then = text.range(of: "Then").location
        #expect(map.target(at: then) == SentenceRef(segment: 1, sentence: 1))
        #expect(map.target(at: text.range(of: "said").location) == SentenceRef(segment: 1, sentence: 0))
        #expect(map.target(at: text.range(of: "Storms").location) == SentenceRef(segment: 0, sentence: 0))
        #expect(map.target(at: 2) == nil)                                        // the label isn't read
        #expect(map.segment(at: then) == 1)
    }

    @Test func withoutATitleSegmentTheHeadingIsOnlyShown() {
        let map = PagedTextMap(segments: Array(Self.segments.dropFirst()), titleIndex: nil, label: "", title: "Snow-Storms")
        #expect(map.text.hasPrefix("Snow-Storms\n“Go!”"))
        #expect(map.target(at: 3) == nil)
        #expect(map.paragraphRange(segment: 0).map { (map.text as NSString).substring(with: $0) } == "“Go!” he said. 🏔 Then on.")
    }

    @Test func theLayoutIsRemembered() throws {
        var place = ReaderPlace(sectionID: "s05")
        #expect(place.layout == .scroll)
        place.layout = .pages
        let data = try JSONEncoder().encode(place)
        #expect(try JSONDecoder().decode(ReaderPlace.self, from: data).layout == .pages)
        let old = Data(#"{"sectionID": "s05", "view": "Text", "textSize": 17}"#.utf8)
        #expect(try JSONDecoder().decode(ReaderPlace.self, from: old).layout == .scroll)
        let memory = ReaderMemory(defaults: nil)
        memory.save(place, bookID: "b1")
        #expect(memory.place(bookID: "b2").layout == .pages)                     // the last look carries over
    }

    @Test func pagesAreForTheTextViewTheOriginalScrolls() {
        var place = ReaderPlace(sectionID: "s05", view: .text, advance: .pagesAtOnce)
        #expect(place.showsPages(hasOriginalPages: true))
        place.view = .original
        #expect(!place.showsPages(hasOriginalPages: true))
        #expect(place.showsPages(hasOriginalPages: false))                         // a PDF shows the text
        place.layout = .scroll
        #expect(!place.showsPages(hasOriginalPages: false))
    }
}
