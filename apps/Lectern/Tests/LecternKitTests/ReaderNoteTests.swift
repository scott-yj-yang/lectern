import SwiftUI
import Testing
@testable import LecternKit

/// The small note under a chapter's heading in Scroll ("Timing the words…", "Not rendered yet…") goes when there is nothing more
/// to say, and comes when there is: the lines you are reading stay where they are.
@Suite("The note under the heading")
@MainActor
struct ReaderNoteTests {
    private typealias Word = ScrollPage.Word
    private static let bookID = PreviewData.bookID, key = AppState.readingKey(bookID, "s05")

    /// What makes the note go.
    enum Change: CaseIterable { case timed, rendered }
    enum Voice: CaseIterable { case none, paused, leftBehind }

    /// The chapter as it is before its words are timed, or before it is rendered.
    private static func before(_ change: Change, _ reading: SectionReading) -> SectionReading {
        guard change == .timed else { return SectionReading(sectionId: "s05", rendered: false, audio: nil, timing: .paragraphs, segments: []) }
        var coarse = reading
        (coarse.timing, coarse.aligning) = (.paragraphs, true)
        for i in coarse.segments.indices { coarse.segments[i].words = [] }
        return coarse
    }

    private static func note(_ change: Change) -> String { change == .timed ? "Timing the words" : "Not rendered yet" }

    /// How far a line has moved once the page had time to be laid out anew; nil: it isn't built any more.
    private func moved(_ page: ScrollPage, _ word: Word, from before: CGFloat) async throws -> CGFloat? {
        for _ in 0..<3 {
            _ = page.tree.views
            try await Task.sleep(for: .milliseconds(150))
        }
        return try page.line(of: word).map { $0.minY - before }
    }

    /// The words are timed, or the chapter you hear live is rendered, while you read further down in it.
    @Test(arguments: Change.allCases, Voice.allCases) func theLinesStayWhenItGoes(_ change: Change, _ voice: Voice) async throws {
        // Near the heading, and further down in the chapter.
        let word = change == .timed ? Word(segment: 1, word: 300) : Word(segment: 6, word: 200)
        var full: SectionReading?
        let page = try await ScrollPage(still: true) { start in
            full = start.state.readings[Self.key]
            start.state.readings[Self.key] = full.map { Self.before(change, $0) }
            guard voice != .none, let shown = start.state.readerDocument(bookID: Self.bookID, sectionID: "s05") else { return }
            if change == .timed {
                await start.reads(word, autoplay: false)
            } else {
                let sentence = start.document.segments[word.segment].sentences.lastIndex { $0.start <= start.document.segments[word.segment].words[word.word].start }
                await start.state.playLive(shown, from: SentenceRef(segment: word.segment, sentence: sentence ?? 0))
                start.state.player.pause()
            }
        }
        let state = page.state, shown = try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s05"))
        #expect(shown.textID == page.document.textID && shown.isLive == (change == .rendered))
        #expect(try await page.opens { true })
        if voice == .none { #expect(page.tree.says(Self.note(change))) }
        if voice == .leftBehind { state.readerFollow.userScrolled() }
        if voice == .none || voice == .leftBehind {
            try await page.scroll(to: 0)
            try await page.scroll(to: word.segment == 1 ? 3 : 1, down: 0.4)
        }
        #expect(try await page.settles { true })
        let top = try page.top(), before = try #require(try page.line(of: top)).minY
        // A render's words are timed after it, so then the note only says something else first.
        for reading in (change == .rendered ? [full.map { Self.before(.timed, $0) }] : []) + [full] {
            state.readings[Self.key] = reading
            let moved = try await moved(page, top, from: before)
            if voice == .none || voice == .leftBehind || change == .rendered {
                #expect(moved.map { abs($0) < 1 } == true, "the line on top has moved by \(moved ?? .nan) points")
            }
            if voice == .paused { #expect(try page.shows(word), "the voice's line is out of the window") }
            #expect(!page.tree.says(Self.note(change)))
        }
    }

    /// The chapter's audio can't be had any more, say, and the note says so. It is under the heading, in room that was there.
    @Test(arguments: [0, 40, 200, 1700]) func theLinesStayWhenOneComes(_ y: Double) async throws {
        let page = try await ScrollPage(still: true), state = page.state
        #expect(try await page.opens { true })
        try await page.scroll(to: y)
        #expect(try await page.settles { true })
        let top = try page.top(), before = try #require(try page.line(of: top)).minY
        state.readings[Self.key] = state.readings[Self.key].map { Self.before(.timed, $0) }
        let moved = try await moved(page, top, from: before)
        #expect(moved.map { abs($0) < 1 } == true, "the line on top has moved by \(moved ?? .nan) points")
        try await page.scroll(to: 0)
        #expect(await eventually { page.tree.says(Self.note(.timed)) })
    }
}
