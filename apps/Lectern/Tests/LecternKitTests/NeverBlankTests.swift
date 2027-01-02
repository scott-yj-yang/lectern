import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// The Read page's Scroll with a long chapter. Its lazy stack guesses at heights: after a jump it could take the window for a
/// place past the last paragraph, build none and stay blank.
@Suite("The Read page never stays blank")
@MainActor
struct NeverBlankTests {
    enum Step { case size(Double), window(CGFloat), by(CGFloat), voice(Int), letGo, elsewhereAndBack, end }

    /// Each went blank every time.
    @Test(arguments: [
        [Step.size(13), .by(-506), .window(1000), .end],
        [.elsewhereAndBack, .size(27), .by(892), .window(600), .voice(64), .letGo, .end],
    ]) func theEndOfALongChapterShows(_ steps: [Step]) async throws {
        let page = try await LongChapter()
        for step in steps {
            try await page.take(step)
            let isThere = try await page.settles { try !page.isBlank() }, (offset, height) = (try page.offset(), try page.height())
            #expect(isThere, "\(step): nothing in sight at \(offset) of \(height)")
        }
        // Not only some text: what you went for.
        func isAtTheEnd() async throws -> Bool {
            try await page.settles { try page.inSight().contains { $0.hasPrefix("Paragraph 119.") || $0.hasPrefix("Next") } }
        }
        var (seen, tries) = (try await isAtTheEnd(), 1)
        while !seen, tries < 4 {   // on a slow Mac the page was still going to its place, and this scroll isn't one by hand, which ends that
            try await page.take(.end)
            #expect(try await page.settles { try !page.isBlank() })
            (seen, tries) = (try await isAtTheEnd(), tries + 1)
        }
        let (labels, offset, height) = (try page.inSight().map { $0.prefix(20) }, try page.offset(), try page.height())
        #expect(seen, "\(labels) at \(offset) of \(height)")
    }

    /// The passage picker's text, in a chapter of 12 paragraphs.
    @Test(arguments: [true, false]) func theEndOfAPickedChapterShows(isNarrower: Bool) async throws {
        let state = PreviewData.appState(), book = PreviewData.book, room = LongChapter.Room()
        let like = try #require(PreviewData.demoTexts["s05"]?.paragraphs.first)
        for section in book.includedSections {
            state.sectionTexts["\(book.id)/\(section.id)"] = SectionText(id: section.id, title: section.title, paragraphs: (0..<12).map { i in
                var paragraph = like
                (paragraph.id, paragraph.text) = ("\(section.id)\(i)", "Paragraph \(i). " + String(repeating: LongChapter.line, count: 1 + (i * 7) % 11))
                return paragraph
            })
        }
        func open() -> PickedChapter {
            PickedChapter(LongChapter.Resized(room: room, content: PassagePicker(book: book, choose: { _ in }, cancel: {}).environment(state)),
                          width: 1000, height: 620)
        }
        func isAtItsPassage(_ page: PickedChapter) async throws -> Bool {
            var (last, looks) = (CGFloat(0), 0)
            return try await page.settles {
                let now = try page.offset()
                (last, looks) = (now, now > 0 && now == last ? looks + 1 : 0)
                return looks > 5
            }
        }
        var (page, tries) = (open(), 1)
        while try await !isAtItsPassage(page), tries < 5 { (page, tries) = (open(), tries + 1) }   // now and then it stays at the top
        if isNarrower { room.width = 760 } else { state.changeReaderPlace(bookID: book.id) { $0.textSize = 13 } }
        #expect(try await page.settles { try !page.isBlank() })
        try page.scroll(to: .infinity)
        #expect(try await page.settles { try !page.isBlank() })
    }

    /// The chapter, not the list beside it.
    private final class PickedChapter: LongList {
        override func column() throws -> NSScrollView {
            try #require(tree.views.compactMap { $0 as? NSScrollView }.filter { $0.documentView != nil }.max { $0.frame.width < $1.frame.width })
        }
    }

    // MARK: What the layout tells

    private let look = ReaderLook(theme: .white)

    private func layout(_ frames: [Int: CGRect], top: CGFloat) -> ChapterTextLayout {
        let layout = ChapterTextLayout()
        (layout.viewport, layout.contentHeight, layout.top, layout.frames, layout.settled) = (500, 10_000, top, frames, look.layoutKey)
        return layout
    }

    private func row(_ y: CGFloat, height: CGFloat = 200) -> CGRect { CGRect(x: 0, y: y, width: 600, height: height) }

    @Test func whatIsInTheWindowIsWhatIsBuiltThere() {
        let layout = layout([8: row(900), 9: row(1100)], top: 1000)
        #expect(!layout.isBlank)
        layout.top = 5000   // what is built is far off
        #expect(layout.isBlank)
        layout.frames = [:]
        #expect(layout.isBlank)
        layout.ends[.footer] = row(5300)   // where it was, and no longer built
        #expect(layout.isBlank)
        layout.appeared(.footer)
        #expect(!layout.isBlank)
        layout.disappeared(.footer)
        #expect(layout.isBlank)
        layout.viewport = 0   // not laid out yet
        #expect(!layout.isBlank)
    }

    /// Blank, or on its way back, the page has no line to remember: the one you read stays.
    @Test func aBlankPageKeepsTheLine() {
        let layout = layout([8: row(900)], top: 1000), line = ChapterTextLayout.Line(segment: 8, fraction: 0.5)
        var told: [Int] = []
        layout.moved = { line, _ in told.append(line.segment) }
        layout.findLine(in: look)
        #expect(layout.line == line && layout.isAtItsLine && told == [8])
        layout.frames = [30: row(4000)]   // built below the window, as rows are for a moment
        layout.findLine(in: look)
        #expect(layout.line == line && told == [8])
        layout.holdsLine = true
        layout.frames = [1: row(900)]
        layout.findLine(in: look)
        #expect(layout.line == line && told == [8])
        layout.settled = look.layoutKey   // the page is at its place
        layout.findLine(in: look)
        #expect(layout.line?.segment == 1 && told == [8, 1])
    }

    /// You are where you were unless you scrolled: also where the text has become too short for it.
    @Test func whetherYouScrolled() {
        let layout = layout([8: row(900)], top: 1000)
        #expect(!layout.isAtItsLine)
        layout.findLine(in: look)
        layout.top = 1300
        #expect(!layout.isAtItsLine && layout.guess(among: 1..<101) == 14)
        layout.top = 700
        #expect(!layout.isAtItsLine)
        layout.isAtEnd = true
        #expect(layout.isAtItsLine)
        layout.top = 20_000
        #expect(layout.guess(among: 1..<101) == 100)
    }

    /// Told once nothing has moved for a moment, a few times at most, and when it is over; not while the page goes to its place.
    @Test func theLayoutTellsThatNothingIsThere() async {
        let layout = layout([8: row(900)], top: 1000)
        var told: [String] = []
        layout.blank = { told.append($1 ? "over" : "\($0)") }
        layout.changed()
        layout.settled = nil
        layout.disappeared(8)
        try? await Task.sleep(for: .milliseconds(400))
        #expect(told == [])
        layout.settled = look.layoutKey
        #expect(await eventually { told == ["1", "2", "3", "4", "5", "6"] })
        layout.frames = [20: row(1100)]
        layout.changed()
        #expect(await eventually { told.last == "over" })
        // A height that goes on changing doesn't keep it from looking.
        layout.disappeared(20)
        for _ in 0..<60 where told.last != "1" {
            layout.contentHeight += 5
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(told.last == "1")
    }

    // MARK: The way back

    /// From a blank page to the line that was on top, and nothing on the way there is remembered as your place.
    @Test func itGoesBackToTheLineThatWasOnTop() async throws {
        let layout = layout([30: row(3000, height: 100)], top: 3050), list = LongList(Rows(layout: layout), width: 400, height: 500)
        layout.findLine(in: look)
        try list.scroll(to: 3050)
        layout.disappeared(30)   // blank now, whatever this list shows
        #expect(try await list.settles { try list.offset() == 3000 } && layout.holdsLine)
        layout.frames = [30: row(3000, height: 100)]
        layout.heights = [30: 100]
        layout.changed()
        #expect(try await list.settles { try list.offset() == 3050 } && !layout.holdsLine)
        #expect(layout.line == .init(segment: 30, fraction: 0.5))
    }

    /// A list with 100 points for each paragraph, 0 to 60, that takes its blank pages from a layout.
    private struct Rows: View {
        let layout: ChapterTextLayout

        var body: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) { ForEach(0...60, id: \.self) { Text("Paragraph \($0)").frame(height: 100).id($0) } }
                }
                .neverBlank(layout, paragraphs: 1..<61, proxy: proxy)
            }
        }
    }
}

/// Chapter 3 of the demo's book with 120 paragraphs, each of them one line to a dozen.
@MainActor
final class LongChapter: LongList {
    let state: AppState
    private let room: Room
    static let line = "The valley is narrow here and the river runs fast over the stones in the early light of the morning. "
    private let bookID = PreviewData.bookID

    @Observable final class Room { var width: CGFloat = 1000 }

    struct Resized<Content: View>: View {
        let room: Room
        let content: Content
        var body: some View { content.frame(width: room.width) }
    }

    init() async throws {
        let state = PreviewData.appState(tab: .read), room = Room()
        (self.state, self.room) = (state, room)
        state.changeReaderPlace(bookID: bookID) { ($0.theme, $0.textSize, $0.sectionID) = (.white, 17, "s05") }
        for (id, count) in [("s05", 120), ("s07", 40)] { state.readings[AppState.readingKey(bookID, id)] = Self.reading(id, count) }
        await state.loadReader(bookID: bookID, sectionID: "s05")
        super.init(Resized(room: room, content: ReaderView(book: PreviewData.book).environment(state)).environment(\._accessibilityReduceMotion, true),
                   width: 1000, height: 700)
    }

    static func reading(_ id: String, _ count: Int) -> SectionReading {
        let paragraphs = (0..<count).map { i in
            SectionParagraph(id: "\(id).p\(i)", kind: i % 23 == 17 ? .subheading : .text,
                             text: i % 23 == 17 ? "Part \(i)" : "Paragraph \(i). " + String(repeating: line, count: 1 + (i * 7) % 11))
        }
        let segments = PreviewData.readerSegments(title: "Chapter. \(id).", sectionID: id, paragraphs: paragraphs, words: true)
        return SectionReading(sectionId: id, rendered: true, audio: ReadingAudio(file: id, url: "/\(id)", durationS: segments.last?.endS ?? 0, jobId: "j"),
                              timing: .words, segments: segments)
    }

    func take(_ step: NeverBlankTests.Step) async throws {
        switch step {
        case .size(let size): state.changeReaderPlace(bookID: bookID) { $0.textSize = size }
        case .window(let width): room.width = width
        case .by(let y): try scroll(to: offset() + y)
        case .voice(let paragraph):
            let document = try #require(state.readerDocument(bookID: bookID, sectionID: "s05"))
            await state.playReader(document, at: document.segments[paragraph].startS + 0.5, autoplay: false)
        case .letGo: state.readerFollow.userScrolled()
        case .elsewhereAndBack:
            state.changeReaderPlace(bookID: bookID) { $0.sectionID = "s07" }
            #expect(try await settles { try !isBlank() })
            state.changeReaderPlace(bookID: bookID) { $0.sectionID = "s05" }
        case .end: try scroll(to: .infinity)
        }
    }
}
