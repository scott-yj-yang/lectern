import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// The Read page's Text view in Scroll, in a window nobody sees: which words are at its top.
@Suite("The reader's place in Scroll")
@MainActor
struct ReaderScrollTests {

    /// Part-way through a paragraph, another size, font, spacing or width leaves the line you were reading on top. Chapter
    /// 3's first paragraph is much taller than the window, its third one lower than it.
    @Test func anotherLookKeepsTheLineOnTop() async throws {
        let page = try await ScrollPage()
        func keeps(_ paragraph: Int, _ down: Double, _ looks: [(inout ReaderPlace) -> Void]) async throws {
            try await page.scroll(to: paragraph, down: down)
            let start = try page.top()
            #expect(start.segment == paragraph && start.word > 20)
            for (n, look) in looks.enumerated() {
                page.change(look)
                var lines = 0
                let kept = try await page.settles {
                    lines = try page.lines(to: start)
                    return abs(lines) <= 1
                }
                #expect(kept, "paragraph \(paragraph), look \(n): the words that were on top are \(lines) lines from there")
            }
        }
        try await keeps(1, 0.35, [{ $0.textSize = 18 }, { $0.textSize = 30 }])
        // Less than a window of it left, so its end comes into view.
        try await keeps(1, 0.85, [{ $0.textSize = 17; $0.font = .georgia; $0.spacing = .loose; $0.width = .narrow }])
        // Been there, gone back to the start and there again: the paragraph is where it was.
        try await page.scroll(to: 3, down: 0.5)
        try await page.scroll(to: 0)
        try await keeps(3, 0.5, [{ $0.textSize = 13 }])

        // Above the first paragraph there is no line to keep: the heading stays where it is.
        #expect(try await page.opens { true })   // done with the look before
        try await page.scroll(to: 60)
        page.change { $0.textSize = 24 }
        #expect(try await page.settles { try page.offset() == 60 })
    }

    /// The window gets narrower or wider than the column, or the contents come beside it: the line on top stays there.
    @Test func anotherWidthOfTheWindowKeepsTheLineOnTop() async throws {
        let page = try await ScrollPage(still: true)
        try await page.scroll(to: 1, down: 0.5)
        let start = try page.top()
        #expect(start.segment == 1 && start.word > 20)
        for width in [600.0, 760, 520] {
            page.resize(to: width)
            var lines = 0
            let kept = try await page.settles {
                lines = try page.lines(to: start)
                return abs(lines) <= 1
            }
            #expect(kept, "\(width) points: the words that were on top are \(lines) lines from there")
        }
        // While the page follows the voice, its word stays in the window.
        await ScrollPage.Start(state: page.state, document: page.document).reads(.init(segment: 1, word: 300))
        #expect(try await page.settles { try page.shows(.init(segment: 1, word: 300)) })
        page.resize(to: 760)
        #expect(try await page.settles { try page.shows(.init(segment: 1, word: 300)) })
    }

    /// Where no word is timed the line on top is known to its first character all the same, so that Pages open on it.
    @Test(arguments: [0.2, 0.55, 0.9]) func theLineOnTopIsKnownWithoutTimedWords(down: Double) async throws {
        let page = try await ScrollPage { $0.forgetWords() }
        try await page.scroll(to: 1, down: down)
        let top = try page.top(), first = page.document.segments[1].words[top.word].start
        #expect(page.state.readerMemory.opening(bookID: PreviewData.bookID, sectionID: "s05")?.character == first)
    }

    /// `scrollTo` lays a point of a paragraph on the same point of the window, so a paragraph as tall as the window goes
    /// to one place only, whatever the point: another one has to take the window to the line.
    @Test func aParagraphAsTallAsTheWindowKeepsItsLineToo() throws {
        let layout = ChapterTextLayout()
        layout.frames = [1: CGRect(x: 0, y: 100, width: 600, height: 500), 2: CGRect(x: 0, y: 620, width: 600, height: 80)]
        layout.heights = [1: 500, 2: 80]
        layout.top = 350
        layout.settled = ReaderLook(theme: .white).layoutKey
        layout.findLine(in: ReaderLook(theme: .black))   // the same lines in another colour
        let line = try #require(layout.line)
        #expect(line == ChapterTextLayout.Line(segment: 1, fraction: 0.5))
        let move = try #require(layout.move(to: line, viewport: 500))
        // The window's top, where SwiftUI puts it for this anchor.
        let (frame, height) = (try #require(layout.frames[move.segment]), try #require(layout.heights[move.segment]))
        #expect(abs(frame.maxY - height + move.anchor.y * (height - 500) - 350) < 0.01)
        #expect(layout.isDone(move, viewport: 500))
        layout.top = 340
        #expect(!layout.isDone(move, viewport: 500))
        // By the nearest one that will do, not by a taller one far off; and once that is gone, so is the window.
        layout.frames[3] = CGRect(x: 0, y: 5000, width: 600, height: 3000)
        layout.heights[3] = 3000
        #expect(layout.move(toTop: 350, viewport: 500)?.segment == 2 && layout.move(toTop: 6000, viewport: 500)?.segment == 3)
        layout.frames[2] = nil
        #expect(layout.isDone(move, viewport: 500))
        // At the text's end a line further down can't get on top.
        #expect(layout.isOnTop(line, end: 340) && !layout.isOnTop(line, end: 400))
    }

    /// The lines move once for another width, whichever paragraph says so first, and not for one that is only built or moved.
    @Test func anotherWidthMovesTheLinesOnce() {
        let layout = ChapterTextLayout(), look = ReaderLook(theme: .white)
        var told: [Int] = []
        layout.wrapped = { told.append($0) }
        func place(_ segment: Int, y: CGFloat, height: CGFloat = 100, column: CGFloat) {
            layout.place(segment, .init(frame: CGRect(x: 0, y: y, width: 600, height: height), column: column))
        }
        for (i, y) in [(1, 0), (2, 120), (3, 240)] as [(Int, CGFloat)] { place(i, y: y, column: 700) }
        place(3, y: 260, column: 700)
        layout.disappeared(1)
        #expect(told == [] && layout.wraps == 0)
        layout.top = 130
        layout.settled = look.layoutKey
        layout.findLine(in: look)
        let line = layout.line
        #expect(line == ChapterTextLayout.Line(segment: 2, fraction: 0.1))
        // Narrower: paragraph 3 says so first. Until the page is back at its line, none is remembered.
        place(3, y: 400, height: 150, column: 500)
        place(2, y: 150, height: 200, column: 500)
        layout.findLine(in: look)
        #expect(told == [1] && layout.settled == nil && layout.line == line)
        // The first one is built again, and a new one.
        layout.appeared(1)
        #expect(layout.frames[1] == nil)
        place(1, y: 0, height: 140, column: 500)
        place(4, y: 570, column: 500)
        #expect(told == [1])
        place(2, y: 120, column: 700)
        #expect(told == [1, 2])
    }

    /// Which line and paragraph the page remembers, by how much of the first one is left in the window.
    @Test func theParagraphReadIsTheFirstWithMoreThanABitLeft() throws {
        let layout = ChapterTextLayout(), look = ReaderLook(theme: .white)
        layout.frames = [1: CGRect(x: 0, y: 100, width: 600, height: 6000), 2: CGRect(x: 0, y: 6120, width: 600, height: 80)]
        layout.viewport = 500
        layout.settled = look.layoutKey
        var seen: [Int] = []
        layout.moved = { seen += [$0.segment, $1] }
        // Over it; in the middle of more than ten windows of text; its last lines; its last few points; the next one.
        for top in [40, 3100, 6000, 6080, 6110] as [CGFloat] {
            layout.top = top
            layout.findLine(in: look)
        }
        #expect(seen == [1, 1, 1, 1, 1, 1, 1, 2, 2, 2])
    }

    @Test func thePlaceIsTheLineOnTopUntilThePageGoesElsewhere() throws {
        let memory = ReaderMemory(defaults: nil), line = ReaderSpot(paragraphID: "s05.p001", fraction: 0.97)
        memory.saveSpot(line, reading: "s05.p002", bookID: "a")
        #expect(memory.opening(bookID: "a", sectionID: "s05") == line)          // Scroll and Pages open there
        #expect(memory.paragraph(bookID: "a") == "s05.p002")                    // Play starts there
        memory.saveParagraph("s05.p002", bookID: "a")
        #expect(memory.opening(bookID: "a", sectionID: "s05") == line)
        #expect(memory.opening(bookID: "a", sectionID: "s07") == nil && memory.opening(bookID: "b", sectionID: "s05") == nil)
        memory.saveSpot(line, bookID: "a")                                      // Pages opened there and turned nothing
        #expect(memory.paragraph(bookID: "a") == "s05.p002")
        memory.saveParagraph("s05.p004", bookID: "a")                           // say in the Original view
        #expect(memory.opening(bookID: "a", sectionID: "s05") == ReaderSpot(paragraphID: "s05.p004"))
        memory.saveSpot(line, bookID: "a")
        memory.forget(bookID: "a")
        #expect(memory.opening(bookID: "a", sectionID: "s05") == nil)
    }

    /// With the heading in view the place is the chapter's start: Play begins with the title, and the page opens on it.
    @Test func theHeadingIsAPlaceToo() async throws {
        let state = PreviewData.appState(tab: .read)
        await state.loadReader(bookID: PreviewData.bookID, sectionID: "s05")
        let document = try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s05"))
        func place(_ segment: Int, _ fraction: CGFloat, word: Int? = nil) -> ReaderSpot? {
            document.place(at: .init(segment: segment, fraction: fraction), word: word, reading: segment)?.spot
        }
        #expect(document.place(at: .init(segment: 1, fraction: -0.1), word: 0, reading: 1)?.paragraphID == "s05.title")
        #expect(place(1, -0.1) == ReaderSpot(paragraphID: "s05.title"))
        #expect(place(2, -0.1) == ReaderSpot(paragraphID: "s05.p002"))
        #expect(place(1, 0.5, word: 300) == ReaderSpot(paragraphID: "s05.p001", fraction: 0.5, character: document.segments[1].words[300].start))
        #expect(place(99, 0) == nil)
    }
}

/// Chapter 3 of the demo's book in a window as small as it gets.
@MainActor
final class ScrollPage {
    struct Word: Equatable { var segment: Int; var word: Int }

    let state = PreviewData.appState(tab: .read)
    let document: ReaderDocument
    let tree: AccessibilityTree
    private let bookID = PreviewData.bookID
    private let room = Room()
    private var segments: [TakeSegment] { document.segments }

    /// `still`: with Reduce Motion, as a window nobody sees doesn't animate; else without, whatever this Mac has. `before`: what happens before the page opens.
    init(still: Bool = false, before: (ScrollPage.Start) async -> Void = { _ in }) async throws {
        state.changeReaderPlace(bookID: bookID) { $0.theme = .white; $0.textSize = 17 }
        await state.loadReader(bookID: bookID, sectionID: "s05")
        document = try #require(state.readerDocument(bookID: bookID, sectionID: "s05"))
        await before(Start(state: state, document: document))
        let page = Resized(room: room, content: ReaderView(book: PreviewData.book).environment(state)).frame(height: 520)
        tree = AccessibilityTree(page.environment(\._accessibilityReduceMotion, still), width: 760, height: 520)
        // This makes SwiftUI build every paragraph, whose heights are a guess until then. Asked for later, in a busy app, it would
        // take the page away from the place it had opened at.
        _ = tree.leaves
    }

    @MainActor struct Start {
        let state: AppState
        let document: ReaderDocument

        /// The voice is at a word. Paused: while it plays the page is drawn 30 times a second, for as long as the test waits.
        func reads(_ word: Word, autoplay: Bool = false) async {
            await state.playReader(document, at: document.segments[word.segment].words[word.word].t0 + 0.01, autoplay: autoplay)
        }

        /// The chapter as it is before its words are timed.
        func forgetWords() {
            let key = AppState.readingKey(document.bookID, document.sectionID)
            for i in document.segments.indices { state.readings[key]?.segments[i].words = [] }
            state.readings[key]?.timing = .sentences
        }
    }

    /// How wide the window is, up to what it was made with.
    @Observable final class Room { var width: CGFloat = 760 }

    private struct Resized<Content: View>: View {
        let room: Room
        let content: Content
        var body: some View { content.frame(width: room.width) }
    }

    func resize(to width: CGFloat) { room.width = width }

    /// The voice comes to a word, wherever the page is.
    func voice(at word: Word) { state.player.seek(to: segments[word.segment].words[word.word].t0 + 0.01) }

    /// Where a word's line is, from the window's top down; nil: its paragraph isn't built.
    func line(of word: Word) throws -> CGRect? {
        guard let frame = try frame(word.segment) else { return nil }
        let map = try map(word.segment, frame)
        let line = try #require(map.boxes.first { $0.word == word.word }).line
        return map.boxes.filter { $0.line == line }.reduce(CGRect.null) { $0.union($1.rect) }.offsetBy(dx: 0, dy: frame.minY)
    }

    /// The last word on the last line of a paragraph that is all in the window, with its highlight.
    func lastWord(in segment: Int) throws -> Word {
        let frame = try #require(try frame(segment)), height = try height()
        let shown = try map(segment, frame).boxes.filter { $0.rect.maxY + frame.minY + ScreenAdvance.reach <= height }
        return Word(segment: segment, word: try #require(shown.compactMap(\.word).max()))
    }

    func shows(_ word: Word) throws -> Bool {
        guard let line = try line(of: word) else { return false }
        return try line.minY >= 0 && line.maxY <= height()
    }

    func height() throws -> CGFloat { try column().contentView.bounds.height }

    func change(_ look: (inout ReaderPlace) -> Void) { state.changeReaderPlace(bookID: bookID, look) }

    /// Whether this is so once the page had time to lay the text out and go to its place.
    func settles(_ condition: () throws -> Bool) async throws -> Bool {
        _ = tree.leaves
        try await Task.sleep(for: .milliseconds(400))
        return try await polls(condition)
    }

    /// Whether this is so once the page has opened. Until then it goes to its place by itself, eight times at most: this
    /// waits as often, and longer each time.
    func opens(_ condition: () throws -> Bool) async throws -> Bool {
        for _ in 0..<10 {
            _ = tree.views   // lays the page out
            try await Task.sleep(for: .milliseconds(150))
        }
        return try await settles(condition)
    }

    /// Scrolls until this much of a paragraph is above the window, and the page has seen it: it only looks where you are
    /// once it has opened.
    func scroll(to segment: Int, down fraction: Double) async throws {
        let there = try await polls {
            guard let frame = try frame(segment) else {   // paragraphs are only built near the window
                try scroll(by: column().frame.height)
                return false
            }
            let by = frame.minY + frame.height * fraction
            if abs(by) >= 1 { try scroll(by: by); return false }
            if let seen = state.readerMemory.opening(bookID: bookID, sectionID: document.sectionID),
               seen.paragraphID == segments[segment].paragraphId, abs(seen.fraction - fraction) * frame.height < 2 { return true }
            try scroll(by: -offset())
            return false
        }
        #expect(there, "paragraph \(segment) doesn't get there")
    }

    func scroll(to y: CGFloat) async throws {
        let there = try await polls {
            if try offset() == y { return true }
            try scroll(by: y - offset())
            return false
        }
        #expect(there, "the page doesn't get to \(y)")
    }

    func offset() throws -> CGFloat { try column().contentView.bounds.minY }

    /// The first word of the window's first line.
    func top() throws -> Word {
        for segment in segments.indices.dropFirst() {
            guard let frame = try frame(segment), frame.maxY > 0 else { continue }
            let map = try map(segment, frame), line = try topLine(map, frame)
            return Word(segment: segment, word: try #require(map.boxes.filter { $0.line == line }.compactMap(\.word).min()))
        }
        throw Lost(what: "no paragraph is in the window")
    }

    /// How many lines under the window's first one a word is.
    func lines(to word: Word) throws -> Int {
        guard let frame = try frame(word.segment) else { throw Lost(what: "paragraph \(word.segment) isn't there") }
        let map = try map(word.segment, frame)
        return try #require(map.boxes.first { $0.word == word.word }).line - topLine(map, frame)
    }

    private struct Lost: Error { let what: String }

    private func topLine(_ map: TextHitMap, _ frame: CGRect) throws -> Int {
        let lines = map.boxes.filter { $0.word != nil }
        return try #require(lines.filter { $0.rect.midY > -frame.minY }.map(\.line).min() ?? lines.map(\.line).max())
    }

    /// What each element on the page says, asked once: for its label SwiftUI lays a paragraph's text out again, which takes
    /// a long one 50 ms, and many times that on a slow Mac, while every other test waits.
    private var labels: [NSObject: String] = [:]

    private func label(_ element: NSObject) -> String {
        if let known = labels[element] { return known }
        let label = AccessibilityTree.label(element)
        labels[element] = label
        return label
    }

    /// Where a paragraph is, from the window's top down; nil: it isn't built.
    private func frame(_ segment: Int) throws -> CGRect? {
        let text = segments[segment].text.prefix(40), column = try column()
        guard let element = tree.leaves.first(where: { label($0).hasPrefix(text) }) else { return nil }
        let frame = AccessibilityTree.frame(element)
        let top = try #require(column.window).convertToScreen(column.convert(column.bounds, to: nil)).maxY
        return CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
    }

    /// The paragraphs laid out for `map`: a long one takes a while.
    private var maps: [(segment: Int, width: CGFloat, look: ReaderLook, map: TextHitMap)] = []

    /// Where a paragraph's words are: the same text laid out once more, as wide.
    private func map(_ segment: Int, _ frame: CGRect) throws -> TextHitMap {
        let look = ReaderLook(state.readerPlace(bookID: bookID), appScheme: .light), recorder = TextHitRecorder()
        if let known = maps.first(where: { $0.segment == segment && $0.width == frame.width && $0.look == look }) { return known.map }
        let text = CueText(attributed: CueLayout.attributed(segment: segments[segment], index: segment, mode: .plain, highlighted: false,
                                                            fonts: look.fonts), spacing: look.lineSpacing)
            .textRenderer(CueTextRenderer(palette: look.palette, recorder: recorder))
            .frame(width: frame.width - ReaderLook.gutter)
        let height = try #require(ImageRenderer(content: text).nsImage).size.height
        #expect(abs(height - frame.height) < 1, "not the lines the page has")
        maps.append((segment, frame.width, look, recorder.map))
        return recorder.map
    }

    func column() throws -> NSScrollView {
        try #require(tree.views.compactMap { $0 as? NSScrollView }.first { ($0.documentView?.frame.height ?? 0) > $0.frame.height })
    }

    private func scroll(by dy: CGFloat) throws {
        let column = try column()
        column.contentView.scroll(to: CGPoint(x: 0, y: try offset() + dy))
        column.reflectScrolledClipView(column.contentView)
    }

    private func polls(_ condition: () throws -> Bool) async throws -> Bool {
        for _ in 0..<100 {
            if try condition() { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
}
