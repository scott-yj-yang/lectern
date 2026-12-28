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
        try await page.scroll(to: 60)
        page.change { $0.textSize = 24 }
        #expect(try await page.settles { try page.offset() == 60 })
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
    }
}

/// Chapter 3 of the demo's book in a window as small as it gets.
@MainActor
private final class ScrollPage {
    struct Word: Equatable { var segment: Int; var word: Int }

    private let state = PreviewData.appState(tab: .read)
    private let bookID = PreviewData.bookID
    private let tree: AccessibilityTree
    private let segments: [TakeSegment]

    init() async throws {
        state.readerShowsContents = false
        state.changeReaderPlace(bookID: bookID) { $0.theme = .white; $0.textSize = 17 }
        await state.loadReader(bookID: bookID, sectionID: "s05")
        segments = try #require(state.readerDocument(bookID: bookID, sectionID: "s05")).segments
        tree = AccessibilityTree(ReaderView(book: PreviewData.book).environment(state).frame(height: 520), width: 760, height: 520)
    }

    func change(_ look: (inout ReaderPlace) -> Void) { state.changeReaderPlace(bookID: bookID, look) }

    /// Whether this is so once the page had time to lay the text out and go to its place.
    func settles(_ condition: () throws -> Bool) async throws -> Bool {
        _ = tree.count
        try await Task.sleep(for: .milliseconds(400))
        return try await polls(condition)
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
            if state.readerMemory.paragraph(bookID: bookID) == segments[segment].paragraphId { return true }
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

    /// Where a paragraph is, from the window's top down; nil: it isn't built.
    private func frame(_ segment: Int) throws -> CGRect? {
        let text = segments[segment].text.prefix(40)
        guard let element = tree.element(where: { $0.hasPrefix(text) }) else { return nil }
        let column = try column(), frame = AccessibilityTree.frame(element)
        let top = try #require(column.window).convertToScreen(column.convert(column.bounds, to: nil)).maxY
        return CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
    }

    /// Where a paragraph's words are: the same text laid out once more, as wide.
    private func map(_ segment: Int, _ frame: CGRect) throws -> TextHitMap {
        let look = ReaderLook(state.readerPlace(bookID: bookID), appScheme: .light), recorder = TextHitRecorder()
        let text = CueText(attributed: CueLayout.attributed(segment: segments[segment], index: segment, mode: .plain, highlighted: false,
                                                            fonts: look.fonts), spacing: look.lineSpacing)
            .textRenderer(CueTextRenderer(palette: look.palette, recorder: recorder))
            .frame(width: frame.width - ReaderLook.gutter)
        let height = try #require(ImageRenderer(content: text).nsImage).size.height
        #expect(abs(height - frame.height) < 1, "not the lines the page has")
        return recorder.map
    }

    private func column() throws -> NSScrollView {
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
