import AppKit
import SwiftUI
import Testing
import WebKit
@testable import LecternKit

/// A chapter is rendered again while the Read page shows it: the page has the new render's text and times at once, and the
/// player the old one's audio until it goes on in the new one. The lines stay where they are, and what is marked is what the
/// audio in the player says.
@Suite("Rendered again while you read")
@MainActor
struct RenderedAgainTests {
    private typealias Word = ScrollPage.Word
    private static let bookID = PreviewData.bookID, key = AppState.readingKey(bookID, "s05")

    /// The same words by another job, read more slowly: a time in one is another word's in the other.
    private static func again(_ reading: SectionReading) -> SectionReading {
        func later(_ t: Double) -> Double { t * 1.5 + 4 }
        func later(_ timings: [TextTiming]) -> [TextTiming] { timings.map { TextTiming(start: $0.start, end: $0.end, t0: later($0.t0), t1: later($0.t1)) } }
        var new = reading
        new.audio?.jobId = "j_again"
        new.audio?.durationS = later(reading.audio?.durationS ?? 0)
        for i in new.segments.indices {
            (new.segments[i].startS, new.segments[i].endS) = (later(new.segments[i].startS), later(new.segments[i].endS))
            (new.segments[i].words, new.segments[i].sentences) = (later(new.segments[i].words), later(new.segments[i].sentences))
        }
        return new
    }

    /// The page's text now, and what is marked in it.
    private static func marked(_ state: AppState) throws -> (document: ReaderDocument, cursor: PlaybackCursor?) {
        let document = try #require(state.readerDocument(bookID: bookID, sectionID: "s05"))
        return (document, state.readerCursor(for: document))
    }

    private static func render(_ state: AppState) throws { state.readings[key] = again(try #require(state.readings[key])) }

    /// The player goes on in the new render, as `refreshReading` has it do.
    private static func goOn(_ state: AppState, from old: ReaderDocument) async {
        await state.reloadChangedChapter(bookID: bookID, sectionID: "s05", at: state.player.playbackTime(), from: old)
    }

    @Test(arguments: [(AdvanceMode.scrollWithVoice, true), (.scrollByScreen, false)])
    func theTextStaysWhereItIs(_ advance: AdvanceMode, playing: Bool) async throws {
        let page = try await ScrollPage(still: true) { start in
            start.state.changeReaderPlace(bookID: Self.bookID) { $0.advance = advance }
            await start.reads(Word(segment: 1, word: 400), autoplay: playing)
        }
        #expect(try await page.opens { try page.shows(Word(segment: 1, word: 400)) })
        // Further down in the window: a page that opened here would have it higher up.
        let word = Word(segment: 1, word: advance == .scrollByScreen ? 460 : 410)
        page.voice(at: word)
        #expect(try await page.settles { try page.shows(word) })
        try await keepsItsLines(page, word)
        #expect(page.state.player.isPlaying == playing)
    }

    /// You are reading elsewhere in the chapter than the voice.
    @Test func scrolledAwayItStaysThere() async throws {
        let page = try await ScrollPage(still: true) { await $0.reads(Word(segment: 1, word: 0)) }
        #expect(try await page.opens { try page.shows(Word(segment: 1, word: 0)) })
        page.state.readerFollow.userScrolled()
        try await page.scroll(to: 3, down: 0.4)
        try await keepsItsLines(page, Word(segment: 1, word: 0))
        #expect(!page.state.readerFollow.isFollowing)
    }

    private func keepsItsLines(_ page: ScrollPage, _ word: Word) async throws {
        let top = try page.top(), before = try #require(try page.line(of: top)).minY
        let sentence = try #require(try Self.marked(page.state).cursor?.sentence)
        func stays(_ what: Comment) async throws {
            var y: CGFloat?
            for _ in 0..<5 {   // as long as a page takes to open, and at no time elsewhere
                _ = page.tree.views
                try await Task.sleep(for: .milliseconds(250))
                y = try page.line(of: top)?.minY
                guard let y, abs(y - before) < 1 else { break }
            }
            #expect(y.map { abs($0 - before) < 1 } == true, "\(what): the line on top was at \(before), and is at \(y ?? .nan)")
            let (document, cursor) = try Self.marked(page.state)
            #expect(document.audio?.jobId == "j_again" && cursor?.sentence == sentence, what)
        }
        try Self.render(page.state)
        try await stays("the old audio")
        await Self.goOn(page.state, from: page.document)
        #expect(page.state.readerRender?.audio.jobId == "j_again")
        try await stays("the new one")   // from the sentence's start
    }

    /// Pages: the ones that show stay, at the voice or where you turned to.
    @Test(arguments: [(false, true), (true, false)])
    func thePagesStay(turned: Bool, playing: Bool) async throws {
        let word = Word(segment: 6, word: 200)
        let page = try await ScrollPage(still: true) { start in
            start.state.changeReaderPlace(bookID: Self.bookID) { $0.advance = .pagesAtOnce }
            await start.reads(word, autoplay: playing)
        }
        #expect(try await page.opens { page.pagesShow(word) })
        let canvas = try #require(page.canvas)
        if turned { canvas.keyDown(with: try #require(.key(123))) }
        let shown = page.pages, sentence = try #require(try Self.marked(page.state).cursor?.sentence)
        #expect(try await page.settles { page.pagesShow(word) == !turned && page.state.readerFollow.isFollowing == !turned })
        func stay(_ what: Comment) async throws {
            #expect(try await page.staysOnPages(shown), what)
            let marked = try Self.marked(page.state).cursor?.sentence
            #expect(page.canvas === canvas && marked == sentence, what)
        }
        try Self.render(page.state)
        try await stay("the old audio")
        await Self.goOn(page.state, from: page.document)
        try await stay("the new one")
        #expect(page.state.player.isPlaying == playing)
    }

    /// The book's own page, in each style (one page for all of them: web pages are dear in a full run): it isn't scrolled,
    /// and its mark stays on the sentence, or paragraph, read.
    @Test(arguments: [false, true]) func theBooksOwnPageStays(playing: Bool) async throws {
        let state = PreviewData.appState(tab: .read)
        await state.openReaderSection("s05", bookID: Self.bookID)
        let old = try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s05")), reading = try #require(state.readings[Self.key])
        state.changeReaderPlace(bookID: Self.bookID) { $0.view = .original }
        await state.playReader(old, at: old.segments[3].sentences[1].t0 + 0.1, autoplay: playing)
        let tree = AccessibilityTree(ReaderView(book: PreviewData.book).environment(state).environment(\._accessibilityReduceMotion, true)
            .frame(height: 556), width: 1000, height: 556)
        var web: BookWebView?
        #expect(await eventually { web = tree.views.lazy.compactMap { $0 as? BookWebView }.first; return web?.isLoadingPage == false })
        let page = try #require(web)
        /// How far down it is, what is marked, and whether the rest is dimmed.
        func shown() async throws -> String {
            _ = tree.views
            try await Task.sleep(for: .milliseconds(300))   // ten times a second it hears of the voice
            return try #require(try await page.callAsyncJavaScript("""
                const now = [...document.querySelectorAll(".lectern-now")].map((e) => e.textContent).join("").replace(/\\s+/g, " ");
                return [Math.round(scrollY), document.body.classList.contains("lectern-spotlight"), now].join(" ");
                """, arguments: [:], in: nil, contentWorld: .world(name: ReaderPageScript.worldName)) as? String)
        }
        let sentence = old.segments[3].sentences[1].text(in: old.segments[3].text)
        for (n, style) in HighlightStyle.allCases.enumerated() {
            state.changeReaderPlace(bookID: Self.bookID) { $0.highlight = style }
            let before = try await shown(), old = try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s05"))
            #expect(before.hasSuffix(" \(style == .spotlight && playing) \(sentence)"), "\(style): \(before)")
            var new = n.isMultiple(of: 2) ? Self.again(reading) : reading
            new.audio?.jobId = "j_\(style)"
            state.readings[Self.key] = new
            #expect(try await shown() == before, "\(style), the old audio")
            await Self.goOn(state, from: old)
            #expect(state.readerRender?.audio.jobId == "j_\(style)")
            #expect(try await shown() == before, "\(style), the new one")
        }
        #expect(tree.views.contains { $0 === page } && state.player.isPlaying == playing)
    }

    /// Another text is another page: it opens at your place in it.
    @Test func thePageIsBuiltForItsWords() throws {
        let reading = PreviewData.reading(bookID: Self.bookID, sectionID: "s05")
        func id(_ change: (inout SectionReading) -> Void = { _ in }) -> String {
            var other = reading
            change(&other)
            return ReaderDocument(bookID: Self.bookID, reading: other).textID
        }
        #expect(id() == id { $0 = Self.again($0) })
        #expect(id() != id { $0.segments.removeFirst() })   // read without its title
        #expect(id() != id { $0.segments[2].text += "." })
        #expect(id() != id { $0.segments[1].kind = .subheading })
        #expect(id() != id { $0.sectionId = "s07" })
        // Read live until its render came: the same words.
        let live = ReaderDocument(bookID: Self.bookID, text: PreviewData.bigTreesText, title: "Chapter 7.")
        let segments = PreviewData.readerSegments(title: "Chapter 7.", sectionID: "s09", paragraphs: PreviewData.bigTreesText.paragraphs, words: true)
        let rendered = ReaderDocument(bookID: Self.bookID, reading: SectionReading(
            sectionId: "s09", rendered: true, audio: ReadingAudio(file: "/tmp/07.m4a", durationS: 5), timing: .words, segments: segments))
        #expect(live.id != rendered.id && live.textID == rendered.textID)
    }
}

private extension ScrollPage {
    /// The page had time to be laid out anew, and shows the same pages.
    func staysOnPages(_ shown: String?) async throws -> Bool {
        for _ in 0..<6 {
            _ = tree.views
            try await Task.sleep(for: .milliseconds(100))
            guard shown != nil, pages == shown else { return false }
        }
        return true
    }
}
