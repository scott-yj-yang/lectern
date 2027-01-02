import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// How the Read page goes on: by scrolling with the voice or a screen at a time, or by turning pages.
@Suite("How the page advances")
@MainActor
struct AdvanceModeTests {
    typealias Word = ScrollPage.Word

    // MARK: The choice

    @Test func aPlaceStoredBeforeAdvancesAsItDid() throws {
        func place(_ json: String) throws -> ReaderPlace { try JSONDecoder().decode(ReaderPlace.self, from: Data(json.utf8)) }
        let stored = """
        {"sectionID":"s05","view":"Text","theme":"White","textSize":17,"layout":"%@","chineseFont":"automatic","spacing":"normal","width":"normal"}
        """
        #expect(try place(String(format: stored, "Scroll")) == ReaderPlace(sectionID: "s05", theme: .white, advance: .scrollWithVoice, columns: .two))
        #expect(try place(String(format: stored, "Pages")) == ReaderPlace(sectionID: "s05", theme: .white, advance: .pagesAtOnce, columns: .two))
        #expect(try place(#"{"textSize":17}"#).advance == .scrollWithVoice)
        // A newer version's choice costs only that choice.
        #expect(try place(#"{"advance":"teleport","columns":"three","layout":"Pages","textSize":20}"#) == ReaderPlace(textSize: 20, advance: .pagesAtOnce))
        #expect(try place(#"{"advance":"pagesSlide","layout":"Scroll"}"#).advance == .pagesSlide)
    }

    @Test(arguments: AdvanceMode.allCases) func theChoiceIsStored(_ advance: AdvanceMode) throws {
        let place = ReaderPlace(advance: advance, columns: .one)
        #expect(try JSONDecoder().decode(ReaderPlace.self, from: JSONEncoder().encode(place)) == place)
    }

    @Test func scrollOrPagesKeepsTheFinerChoice() {
        var place = ReaderPlace(advance: .pagesSlide)
        place.layout = .pages
        #expect(place.advance == .pagesSlide && place.showsPages(hasOriginalPages: false))
        place.layout = .scroll
        #expect(place.advance == .scrollWithVoice)
        place.advance = .scrollByScreen
        place.layout = .scroll
        #expect(place.advance == .scrollByScreen && place.layout == .scroll)
        place.layout = .pages
        #expect(place.advance == .pagesAtOnce)
    }

    // MARK: When a screen moves

    @Test func aScreenMovesOnceTheVoiceLeavesIt() {
        func offset(_ top: CGFloat, height: CGFloat = 24, at y: CGFloat = 1000) -> CGFloat? {
            ScreenAdvance.offset(spoken: CGRect(x: 40, y: top, width: 600, height: height), visible: CGRect(x: 0, y: y, width: 700, height: 500),
                                 contentHeight: 5000, line: 24)
        }
        for top in [1003, 1200, 1473] as [CGFloat] { #expect(offset(top) == nil) }   // in view, with its highlight to the last point
        #expect(offset(1474) == 1450)        // cut off at the foot
        #expect(offset(1002) == 978)         // and at the top
        #expect(offset(2000) == 1976)        // below
        #expect(offset(990) == 966)          // cut off at the top
        #expect(offset(300) == 276)          // above
        #expect(offset(10) == 0)
        // The last screen: as far as the text goes, and then it stays.
        #expect(offset(4900) == 4500)
        #expect(offset(4990, height: 60, at: 4500) == nil)
        // Larger text: the whole line before stays in view.
        #expect(ScreenAdvance.margin(line: 20) == 24 && ScreenAdvance.margin(line: 49) == 49)
        #expect(ScreenAdvance.offset(spoken: CGRect(x: 0, y: 2000, width: 600, height: 36), visible: CGRect(x: 0, y: 1000, width: 700, height: 500),
                                     contentHeight: 5000, line: 49) == 1951)
        // A line taller than the window: its start, and it stays there.
        #expect(offset(2000, height: 600) == 1976)
        #expect(offset(2000, height: 600, at: 1976) == nil)
        // Text shorter than the window has nowhere to go.
        #expect(ScreenAdvance.offset(spoken: CGRect(x: 0, y: 480, width: 10, height: 24), visible: CGRect(x: 0, y: 0, width: 700, height: 500),
                                     contentHeight: 400, line: 24) == nil)
    }

    @Test func aPageOnItsWayIsJudgedByWhereItGoes() {
        var course = ScrollCourse()
        let now = Date(timeIntervalSinceReferenceDate: 0)
        #expect(course.top(from: 40, at: now) == 40)
        course.start(to: 500, from: 40, duration: 0.35, at: now)
        #expect(course.top(from: 60, at: now + 0.2) == 500)
        #expect(course.top(from: 480, at: now + 1) == 480)   // done: where the page is
        #expect(course.top(from: 40, at: now + 1) == 500)    // it hasn't heard of it yet
        course.stop()
        #expect(course.top(from: 60, at: now + 0.2) == 60 && course.top(from: 40, at: now + 1) == 40)
    }

    // MARK: Scrolling a screen at a time

    @Test func theTextKeepsStillUntilTheVoiceLeavesTheWindow() async throws {
        let page = try await ScrollPage(still: true) { start in
            start.state.changeReaderPlace(bookID: PreviewData.bookID) { $0.advance = .scrollByScreen }
            await start.reads(Word(segment: 1, word: 0))
        }
        #expect(try await page.opens { try page.shows(Word(segment: 1, word: 0)) })
        let margin = ScreenAdvance.margin(line: page.lineHeight)
        #expect(margin > 24)
        for _ in 0..<2 {
            let last = try page.lastWord(in: 1)
            page.voice(at: last)
            #expect(try await page.staysPut(), "at the last word in the window")
            let next = Word(segment: 1, word: last.word + 1)
            page.voice(at: next)
            #expect(try await page.settles { try abs((page.line(of: next)?.minY ?? 0) - margin) < 1 }, "on top")
            page.voice(at: Word(segment: 1, word: next.word + 30))
            #expect(try await page.staysPut())
        }
    }

    /// An underline is under the letters, and a wash reaches past them: a line that just fits in the window doesn't show
    /// where the voice is.
    @Test func theLineIsInViewWithItsUnderline() async throws {
        let page = try await ScrollPage(still: true) { start in
            start.state.changeReaderPlace(bookID: PreviewData.bookID) { ($0.advance, $0.highlight) = (.scrollByScreen, .underline) }
            await start.reads(Word(segment: 1, word: 0))
        }
        #expect(try await page.opens { try page.shows(Word(segment: 1, word: 0)) })
        for (room, moves) in [(4, false), (1, true)] as [(CGFloat, Bool)] {
            let last = try page.lastWord(in: 1), line = try #require(try page.line(of: last))
            try await page.scroll(to: page.offset() + line.maxY + room - page.height())
            #expect(try abs(page.height() - (page.line(of: last)?.maxY ?? 0) - room) < 0.6)
            page.voice(at: Word(segment: 1, word: moves ? last.word : last.word - 1))   // another word of the line each time
            if moves {
                #expect(try await page.settles { try abs((page.line(of: last)?.minY ?? 0) - ScreenAdvance.margin(line: page.lineHeight)) < 1 }, "\(room) points under it")
            } else {
                #expect(try await page.staysPut(), "\(room) points under it")
            }
        }
    }

    @Test(arguments: [AdvanceMode.scrollWithVoice, .scrollByScreen])
    func aPageYouScrolledStaysUntilYouGoBackToTheVoice(_ advance: AdvanceMode) async throws {
        let page = try await ScrollPage(still: true) { start in
            start.state.changeReaderPlace(bookID: PreviewData.bookID) { $0.advance = advance }
            await start.reads(Word(segment: 1, word: 0))
        }
        #expect(try await page.opens { try page.shows(Word(segment: 1, word: 0)) })
        page.state.readerFollow.userScrolled()
        let far = Word(segment: 6, word: 300)   // in another paragraph taller than the window
        page.voice(at: far)
        #expect(try await page.staysPut())
        #expect(try !page.shows(far))
        page.state.readerFollow.follow()   // Back to playing
        #expect(try await page.settles { try page.shows(far) })
    }

    /// Paused, a click far off in the scrubber: the word there is in the window, wherever it is in its paragraph, and though
    /// that one isn't built yet.
    @Test(arguments: [AdvanceMode.scrollWithVoice, .scrollByScreen])
    func aJumpWhilePausedShowsTheWord(_ advance: AdvanceMode) async throws {
        let page = try await ScrollPage(still: true) { start in
            start.state.changeReaderPlace(bookID: PreviewData.bookID) { $0.advance = advance; $0.textSize = 30 }
            await start.reads(Word(segment: 1, word: 0))
        }
        #expect(try await page.opens { try page.shows(Word(segment: 1, word: 0)) })
        // From paragraph 3 back to 1 the page before once came back: a scroll asked for again after the jump.
        for (segment, part) in [(6, 0.97), (1, 0.97), (3, 0.6), (1, 0.03), (6, 0)] {
            let word = Word(segment: segment, word: Int(Double(page.document.segments[segment].words.count) * part))
            page.voice(at: word)
            #expect(try await page.settles { try page.shows(word) }, "\(part) of paragraph \(segment)")
        }
    }

    // MARK: Opening

    /// Chapter 3's first paragraph is taller than the window: the page opens at the word, not at the paragraph.
    @Test(arguments: [AdvanceMode.scrollWithVoice, .scrollByScreen], [0.75, 0])
    func aChapterOpensAtTheVoiceInATallParagraph(_ advance: AdvanceMode, _ part: Double) async throws {
        var word = Word(segment: 1, word: 0)
        let page = try await ScrollPage { start in
            start.state.changeReaderPlace(bookID: PreviewData.bookID) { $0.advance = advance }
            word.word = Int(Double(start.document.segments[1].words.count) * part)
            await start.reads(word)
        }
        #expect(try await page.settles { try page.shows(word) })
    }

    /// The voice is where you are once the page has opened at it: stopped there, Play goes on from here, not from where you were
    /// the last time.
    @Test(arguments: [AdvanceMode.scrollWithVoice, .scrollByScreen, .pagesAtOnce])
    func aPageOpenedAtTheVoiceRemembersIt(_ advance: AdvanceMode) async throws {
        let page = try await ScrollPage(still: true) { start in
            start.state.changeReaderPlace(bookID: PreviewData.bookID) { $0.advance = advance }
            start.state.rememberReaderParagraph("s05.p001", bookID: PreviewData.bookID)
            await start.reads(Word(segment: 6, word: 200))
        }
        let isThere = try await page.settles { page.state.readerMemory.paragraph(bookID: PreviewData.bookID) == "s05.p006" }
        #expect(isThere, "\(page.state.readerMemory.paragraph(bookID: PreviewData.bookID) ?? "nothing")")
    }

    /// Another size moves every line, and the page is still at the word read.
    @Test(arguments: [AdvanceMode.scrollWithVoice, .scrollByScreen])
    func anotherSizeKeepsTheVoiceInTheWindow(_ advance: AdvanceMode) async throws {
        let word = Word(segment: 6, word: 200)
        let page = try await ScrollPage(still: true) { start in
            start.state.changeReaderPlace(bookID: PreviewData.bookID) { $0.advance = advance }
            await start.reads(word)
        }
        #expect(try await page.settles { try page.shows(word) })
        for size in [30.0, 13] {
            page.change { $0.textSize = size }
            #expect(try await page.settles { try page.shows(word) }, "at \(size) pt")
        }
    }

    /// While the app is too busy to lay the page out, it moves for no scroll: the page asks again.
    @Test(arguments: [nil, .scrollWithVoice, .scrollByScreen] as [AdvanceMode?])
    func aPageLaidOutLateStillGetsToItsPlace(voice: AdvanceMode?) async throws {
        let word = voice == nil ? Word(segment: 3, word: 0) : Word(segment: 1, word: 450)
        let page = try await ScrollPage { start in
            guard let voice else { return start.state.rememberReaderParagraph(start.document.segments[3].paragraphId, bookID: PreviewData.bookID) }
            start.state.changeReaderPlace(bookID: PreviewData.bookID) { $0.advance = voice }
            await start.reads(word)
        }
        for _ in 0..<4 {
            await Task.yield()
            usleep(130_000)
        }
        #expect(try await page.settles { try voice == nil ? page.line(of: word) != nil && page.top() == word : page.shows(word) })
    }

    /// Part-way through a tall paragraph, nothing playing: Pages open at the line on top, and Scroll goes back to it. Also
    /// where little of the paragraph is left, and in one more than ten windows tall.
    @Test(arguments: [(17, .normal, 0.6), (30, .normal, 0.93), (30, .loose, 0.5)] as [(Double, ReaderSpacing, Double)])
    func anotherModeKeepsYourPlace(size: Double, spacing: ReaderSpacing, down: Double) async throws {
        let page = try await ScrollPage { start in
            start.state.changeReaderPlace(bookID: PreviewData.bookID) {
                $0.textSize = size
                $0.spacing = spacing
                if spacing == .loose { $0.width = .narrow }
            }
        }
        try await page.scroll(to: 1, down: down)
        let start = try page.top()
        page.change { $0.advance = .scrollByScreen }
        #expect(try await page.staysPut())
        for advance in [AdvanceMode.pagesAtOnce, .pagesSlide] {
            page.change { $0.advance = advance }
            #expect(try await page.settles { page.pagesShow(start) }, "\(advance)")
            page.change { $0.columns = .one }
            #expect(try await page.settles { page.pagesShow(start) }, "\(advance)")
        }
        page.change { $0.advance = .scrollWithVoice }
        #expect(try await page.settles { try page.pages == nil && abs(page.lines(to: start)) <= 1 })
    }

    // MARK: Keys

    @Test func theKeysThatScroll() throws {
        func step(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [.function, .numericPad]) -> ScrollStep? {
            NSEvent.key(code, modifiers).flatMap(ScrollStep.init)
        }
        #expect([126, 125, 116, 121].map { step($0) } == [.lines(-1), .lines(1), .window(-1), .window(1)])
        #expect(step(49, []) == nil && step(123) == nil)
        #expect(step(125, [.function, .numericPad, .command]) == nil)
        #expect(ScrollStep.lines(-1).distance(line: 25, viewport: 500) == -50)
        #expect(ScrollStep.window(1).distance(line: 25, viewport: 500) == 450)
        #expect(ScrollStep.window(1).distance(line: 60, viewport: 100) == 60)   // on, however small the window
    }

    @Test(arguments: [AdvanceMode.scrollWithVoice, .scrollByScreen])
    func theKeysScrollWithoutAClickFirst(_ advance: AdvanceMode) async throws {
        let page = try await ScrollPage(still: true) { start in
            start.state.changeReaderPlace(bookID: PreviewData.bookID) { $0.advance = advance }
            await start.reads(Word(segment: 1, word: 0))
        }
        #expect(try await page.opens { try page.window().firstResponder is ScrollKeysView })
        let window = try page.window(), start = try page.offset()
        func press(_ code: UInt16) async throws -> CGFloat {
            let before = try page.offset()
            window.sendEvent(try #require(.key(code, [.function, .numericPad], in: window)))
            #expect(try await page.settles { try page.offset() != before }, "key \(code)")
            return try page.offset() - before
        }
        if start == 0 {   // no further up: the page still follows the voice
            window.sendEvent(try #require(.key(116, [.function, .numericPad], in: window)))
            #expect(try await page.staysPut())
        }
        #expect(page.state.readerFollow.isFollowing)
        let down = try await press(125)
        #expect(down > 20 && down < 100)
        #expect(!page.state.readerFollow.isFollowing)
        #expect(try await abs(press(126) + down) < 25)   // less than a line: see `staysPut`
        let far = try await press(121)
        #expect(try far > page.height() * 0.8 && far < page.height())
        #expect(try await abs(press(116) + far) < 25)
        // Space isn't the page's.
        let after = Listener()
        window.nextResponder = after
        window.sendEvent(try #require(.key(49, in: window)))
        #expect(after.keys == [49])
        #expect(try await page.staysPut())
    }

    /// A pointer left on the text lights nothing that the keys bring under it, until it moves.
    @Test func theKeysLetGoOfAPointerThatRests() async throws {
        let state = PreviewData.appState(tab: .read), book = PreviewData.book
        await state.loadReader(bookID: book.id, sectionID: "s05")
        let document = try #require(state.readerDocument(bookID: book.id, sectionID: "s05")), section = try #require(book.sections.first { $0.id == "s05" })
        var place = CGPoint(x: 100, y: 100)
        let pointer = PointerRest { place }
        let tree = AccessibilityTree(ReaderTextView(book: book, section: section, document: document, look: ReaderLook(theme: .white), pointer: pointer)
            .environment(state).environment(\._accessibilityReduceMotion, true).frame(height: 520), width: 760, height: 520)
        #expect(pointer.isPointing())
        let keys = try #require(tree.views.lazy.compactMap { $0 as? ScrollKeysView }.first)
        #expect(await eventually {
            _ = tree.views   // the page is laid out first: before that there is nowhere to go
            NSEvent.key(125, [.function, .numericPad]).map(keys.keyDown)
            return !state.readerFollow.isFollowing
        })
        #expect(!pointer.isPointing())
        place.x += 1
        #expect(pointer.isPointing())
    }

    /// The app is busy between two keys, so the page doesn't know yet where the first one took it: the second goes on from
    /// there all the same, and the ones back undo them.
    @Test func aKeyGoesOnFromTheOneBeforeInABusyApp() async throws {
        let page = try await ScrollPage(still: true)
        #expect(try await page.opens { try page.window().firstResponder is ScrollKeysView })
        let window = try page.window(), start = try page.offset(), step = try page.height() - 2 * page.lineHeight
        func press(_ code: UInt16) throws {
            for _ in 0..<2 {
                window.sendEvent(try #require(.key(code, [.function, .numericPad], in: window)))
                usleep(250_000)
            }
        }
        var by: CGFloat = 0
        try press(121)
        #expect(try await page.settles { by = try page.offset() - start; return abs(by - 2 * step) < 2 }, "\(by) points, not \(2 * step)")
        try press(116)
        #expect(try await page.settles { by = try page.offset() - start; return abs(by) < 2 }, "\(by) points away")
    }

    /// A key while the page is still going to its place: it stays where the key took it.
    @Test func aKeyIsNotTakenBackByThePageThatOpens() async throws {
        let page = try await ScrollPage(still: true) { start in
            start.state.rememberReaderParagraph(start.document.segments[3].paragraphId, bookID: PreviewData.bookID)
        }
        let window = try page.window()
        #expect(await eventually { _ = page.tree.views; return ((try? page.offset()) ?? 0) > 0 })   // on its way
        #expect(await eventually { window.firstResponder is ScrollKeysView })
        let before = try page.offset()
        window.sendEvent(try #require(.key(121, [.function, .numericPad], in: window)))
        #expect(await eventually { _ = page.tree.views; return ((try? page.offset()) ?? 0) - before > 300 })
        let there = try page.top()
        for _ in 0..<4 { _ = try await page.staysPut() }
        #expect(try abs(page.lines(to: there)) <= 1)   // not by the offset: the paragraphs above are measured meanwhile
    }

    @Test func aClickInTheTextBringsTheKeysBack() async throws {
        let page = try await ScrollPage()
        #expect(try await page.settles { try page.window().firstResponder is ScrollKeysView })
        let window = try page.window()
        func click(at point: CGPoint) throws {
            NSApplication.shared.sendEvent(try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        window.makeFirstResponder(nil)
        try click(at: CGPoint(x: 300, y: 515))   // the toolbar
        #expect(window.firstResponder === window)
        try click(at: CGPoint(x: 300, y: 200))
        #expect(window.firstResponder is ScrollKeysView)
    }

    /// Books walked through with ↓ in the sidebar: the page that shows meanwhile leaves it the keys.
    @Test func aPageDoesNotTakeTheKeysFromTypingOrAList() throws {
        let down = try #require(NSEvent.key(125, [.function, .numericPad])), menu = try #require(NSEvent.key(19, .command))
        let list = NSTableView(), text = NSTextView()
        // Nothing has them, or the page before (turned past its end with a key).
        for responder in [nil, CoverableWindow.make(), PagedTextCanvas(), ScrollKeysView()] as [NSResponder?] {
            #expect(PageFocus.mayTake(from: responder, event: down))
        }
        #expect(!PageFocus.mayTake(from: list, event: down) && !PageFocus.mayTake(from: NSView(), event: down))
        #expect(PageFocus.mayTake(from: list, event: menu) && PageFocus.mayTake(from: list, event: nil))
        #expect(!PageFocus.mayTake(from: text, event: nil))
        text.isEditable = false
        #expect(PageFocus.mayTake(from: text, event: nil))
    }

    /// Behind the text there is nothing to see: Tab goes past it, for what has the keyboard shows it.
    @Test func tabGoesPastTheTextsKeys() {
        let window = CoverableWindow.make(), keys = ScrollKeysView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.shows = true
        window.contentView = keys
        #expect(keys.acceptsFirstResponder && !keys.canBecomeKeyView)
    }

    private final class Listener: NSResponder {
        var keys: [UInt16] = []
        override func keyDown(with event: NSEvent) { keys.append(event.keyCode) }
    }

    // MARK: Pages

    @Test func aSentenceThatGoesOnOverThePageTurnsItAtTheWord() throws {
        let pages = TestSpreads()
        pages.show(word: 0)
        let last = try #require(pages.words.last)
        #expect(pages.words.first == 0 && last > 40 && last < 300)
        pages.show(word: last)
        #expect(pages.words.first == 0)
        pages.show(word: last + 1)
        #expect(pages.words.first == last + 1)
        pages.show(word: last)
        #expect(pages.words.first == 0)   // played from there again
        pages.show(word: last + 1, following: false)
        #expect(pages.words.first == 0)   // you turned the pages yourself
        // Only the sentence is timed: its start stays in view.
        pages.show(word: nil)
        #expect(pages.words.first == 0)
    }

    /// Only its sentence is timed: the page turns once as much of it is read as stands on the page, and not before.
    @Test func aSentenceWithoutTimedWordsTurnsThePageAsItIsRead() throws {
        let pages = TestSpreads()
        pages.show(word: nil, offset: 0)
        let last = try #require(pages.words.last)
        pages.show(word: nil, offset: pages.start(of: last))
        #expect(pages.words.first == 0)
        pages.show(word: nil, offset: pages.start(of: last + 1), slides: true)
        #expect(pages.words.first == last + 1)
        #expect(pages.push()?.subtype == .fromRight)
        pages.resize(width: 660, height: 300)
        #expect(pages.words.contains(last + 1))
        pages.show(word: nil, offset: 0)
        let now = try #require(pages.words.last)
        #expect(pages.words.first == 0)                                            // played from there again
        pages.show(word: nil, offset: pages.start(of: now + 1), following: false)
        #expect(pages.words.first == 0)                                            // you turned the pages yourself
    }

    /// The same on the Read page, in a chapter whose words aren't timed yet.
    @Test func thePageTurnsInsideASentenceOfAChapterTimedBySentences() async throws {
        let page = try await ScrollPage(still: true) { start in
            start.state.changeReaderPlace(bookID: PreviewData.bookID) { $0.advance = .pagesAtOnce; $0.textSize = 30 }
            start.forgetWords()
            await start.reads(Word(segment: 1, word: 0))
        }
        #expect(try await page.opens { page.pages != nil })
        let segment = page.document.segments[1], canvas = try #require(page.canvas)
        func shows(_ timing: TextTiming, end: Bool) -> Bool {
            let text = timing.text(in: segment.text)
            return page.pages?.contains(end ? text.suffix(12) : text.prefix(12)) == true
        }
        // Turned page by page, until one ends inside a sentence.
        var crossing: TextTiming?
        for _ in 0..<12 where crossing == nil {
            crossing = segment.sentences.last { shows($0, end: false) && !shows($0, end: true) && $0.end - $0.start > 40 }
            if crossing == nil { canvas.keyDown(with: try #require(.key(124))) }
        }
        let sentence = try #require(crossing)
        page.state.readerFollow.follow()
        page.state.player.seek(to: sentence.t0 + 0.01)
        #expect(try await page.settles { shows(sentence, end: false) && !shows(sentence, end: true) })
        page.state.player.seek(to: sentence.t1 - 0.01)
        #expect(try await page.settles { shows(sentence, end: true) })
    }

    @Test func pagesThatSlideAreSlidInTheDirectionOfTheTurn() throws {
        let pages = TestSpreads()
        pages.show(word: 0, slides: true)
        #expect(pages.push() == nil)   // it opens
        let last = try #require(pages.words.last)
        let turns: [(name: String, forward: Bool, turn: () throws -> Void)] = [
            ("→", true, { try pages.press(124) }), ("←", false, { try pages.press(123) }),
            ("a swipe", true, { try pages.swipe(-40) }), ("a swipe back", false, { try pages.swipe(40) }),
            ("a click in the margin", true, { try pages.click(x: 640) }), ("a click left", false, { try pages.click(x: 5) }),
            ("the voice", true, { pages.show(word: last + 1, slides: true) }), ("the voice, back", false, { pages.show(word: 0, slides: true) }),
        ]
        for (name, forward, turn) in turns {
            let before = pages.words.first
            try turn()
            #expect(pages.words.first != before, "\(name)")
            let push = try #require(pages.push(), "\(name)")
            #expect(push.type == .push && push.subtype == (forward ? .fromRight : .fromLeft) && push.duration == 0.28, "\(name)")
        }
        // Two turns at once: both count.
        try pages.press(124)
        let second = try #require(pages.words.last) + 1
        try pages.press(124)
        #expect(pages.words.first != 0 && pages.push() != nil)
        try pages.press(123)
        try pages.press(124)
        #expect(pages.words.first == second)
    }

    /// Held, a key turns page after page: a slide would begin anew with each.
    @Test func aKeyHeldDownTurnsAtOnce() throws {
        let pages = TestSpreads()
        pages.show(word: 0, slides: true)
        try pages.press(124)
        #expect(pages.push() != nil)
        let before = try #require(pages.words.first)
        try pages.press(124, held: true)
        #expect(try #require(pages.words.first) > before && pages.push() == nil)
    }

    /// Another window size while the voice reads: its page, not the one that was turned to last.
    @Test func anotherWindowSizeKeepsTheVoicesPage() throws {
        let pages = TestSpreads()
        pages.show(word: 0)
        let word = try #require(pages.words.last)
        pages.show(word: word)
        pages.resize(width: 660, height: 200)
        #expect(pages.words.contains(word), "\(pages.words.first ?? -1) to \(pages.words.last ?? -1), not \(word)")
        pages.show(word: word, following: false)
        try pages.press(123)
        let first = try #require(pages.words.first)
        pages.resize(width: 660, height: 240)
        #expect(pages.words.contains(first))   // turned by hand: that page
    }

    @Test func pagesOnlySlideWhenTurned() throws {
        let pages = TestSpreads()
        pages.show(word: 0)
        let last = try #require(pages.words.last)
        try pages.press(124)
        pages.show(word: 0)
        pages.show(word: last + 1)
        #expect(pages.words.first == last + 1 && pages.push() == nil)   // at once
        // Larger text while the voice reads: the voice's page, wherever it is now, with no slide.
        pages.show(word: last + 1, size: 27, slides: true)
        #expect(pages.words.contains(last + 1) && pages.push() == nil)
    }

    /// Turned before the page was ever drawn: it slides all the same.
    @Test func theFirstTurnSlidesToo() async throws {
        let page = try await ScrollPage { start in start.state.changeReaderPlace(bookID: PreviewData.bookID) { $0.advance = .pagesSlide } }
        let canvas = try #require(page.canvas), before = page.pages
        canvas.keyDown(with: try #require(.key(124)))
        #expect(page.pages != before && canvas.layer?.animation(forKey: kCATransition) != nil)
    }

    /// The pages that slide out don't go over the contents beside them, and Reduce Motion stops them.
    @Test func thePagesSlideInsideTheirFrame() async throws {
        for still in [false, true] {
            let page = try await ScrollPage(still: still) { start in
                start.state.changeReaderPlace(bookID: PreviewData.bookID) { $0.advance = .pagesSlide }
            }
            #expect(try await page.opens { try page.window().firstResponder === page.canvas })
            let canvas = try #require(page.canvas), before = page.pages
            canvas.keyDown(with: try #require(.key(124)))
            let slides = canvas.layer?.animation(forKey: kCATransition) != nil
            #expect(page.pages != before && slides == !still, "still: \(still), slides: \(slides), in \(canvas.bounds)")
            let clips = try await page.settles {
                sequence(first: canvas.layer) { $0?.superlayer }.dropFirst()
                    .contains { $0?.masksToBounds == true && $0?.bounds.size == canvas.bounds.size }
            }
            #expect(clips)
        }
    }

    @Test func oneOrTwoColumnsKeepThePlace() throws {
        let pages = TestSpreads(width: 1000)
        pages.show(word: nil, following: false, columns: .one)
        for _ in 0..<3 { try pages.press(124) }   // the second page of a spread
        let place = pages.words, first = try #require(place.first)
        for _ in 0..<3 {
            pages.show(word: nil, following: false, columns: .two)
            #expect(pages.words.contains(first) && pages.words != place)
            pages.show(word: nil, following: false, columns: .one)
            #expect(pages.words == place)
        }
        // While the voice reads, its page.
        let word = try #require(place.last)
        pages.show(word: word, columns: .one)
        pages.show(word: word, columns: .two)
        #expect(pages.words.contains(word))
        let next = try #require(pages.words.last) + 1
        pages.show(word: next, columns: .two)
        #expect(pages.words.first == next)
    }
}

extension NSEvent {
    @MainActor static func key(_ code: UInt16, _ modifiers: ModifierFlags = [], held: Bool = false, in window: NSWindow? = nil) -> NSEvent? {
        keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 1, windowNumber: window?.windowNumber ?? 0,
                 context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: held, keyCode: code)
    }
}

extension ScrollPage {
    /// From one line to the next.
    var lineHeight: CGFloat { ReaderLook(state.readerPlace(bookID: PreviewData.bookID), appScheme: .light).lineHeight }

    func window() throws -> NSWindow { try #require(tree.views.first?.window) }

    /// Whether the pages show a word: with some before it or after it, for a page may break there.
    func pagesShow(_ word: Word) -> Bool {
        let segment = document.segments[word.segment], words = segment.words
        return [(word.word - 4, word.word), (word.word, word.word + 4)].contains { first, last in
            words.indices.contains(first) && words.indices.contains(last)
                && pages?.contains(ScalarOffsets.substring(segment.text, words[first].start, words[last].end)) == true
        }
    }

    /// The Pages view, when it shows, and its text.
    var canvas: PagedTextCanvas? { tree.views.compactMap { $0 as? PagedTextCanvas }.first }
    var pages: String? { canvas?.accessibilityValue() as? String }

    /// The page had time to move, and the line on top is where it was. (Not the offset: it changes by some points when
    /// paragraphs above are laid out, and the text stays where it is.)
    func staysPut() async throws -> Bool {
        let word = try top(), before = try line(of: word)
        _ = tree.views   // lays the page out
        try await Task.sleep(for: .milliseconds(300))
        guard let before, let after = try line(of: word) else { return false }
        return abs(after.minY - before.minY) < 1
    }
}

/// The Pages view on one long sentence of numbers, a second each, in no window.
@MainActor
private final class TestSpreads {
    private let segment: TakeSegment
    private let canvas: PagedTextCanvas

    init(width: CGFloat = 660, words count: Int = 1500) {
        var (text, words): (String, [TextTiming]) = ("", [])
        for i in 0..<count {
            let start = text.count
            text += "\(i)"
            words.append(TextTiming(start: start, end: text.count, t0: Double(i), t1: Double(i + 1)))
            text += " "
        }
        segment = TakeSegment(paragraphId: "p", startS: 0, endS: Double(count), text: text, cues: [], words: words,
                              sentences: [TextTiming(start: 0, end: text.count, t0: 0, t1: Double(count))])
        canvas = PagedTextCanvas(frame: NSRect(x: 0, y: 0, width: width, height: 400))
    }

    /// The voice at a word (nil: at the sentence, which is all that is timed).
    func show(word: Int?, offset: Int? = nil, following: Bool = true, size: Double = 17, columns: ReaderColumns = .two, slides: Bool = false) {
        let highlight: TextHighlight = word.map { .word($0, sentence: 0) } ?? .sentence(0)
        canvas.update(PagedTextRepresentable(
            content: PagedContent(documentID: "d", segments: [segment], label: "", title: "", look: ReaderLook(theme: .white, size: size),
                                  playable: true, columns: columns),
            cursor: PlaybackCursor(segment: 0, highlight: highlight), offset: offset, following: following, startAtEnd: false,
            events: PagedEvents(tap: { _, _ in }, turned: {}, edge: { _ in }, top: { _ in }, pages: { _ in }), slides: slides))
    }

    func start(of word: Int) -> Int { segment.words[word].start }

    /// The numbers on the pages shown.
    var words: [Int] { (canvas.accessibilityValue() as? String ?? "").split(whereSeparator: \.isWhitespace).compactMap { Int($0) } }

    /// The slide that began since this was last asked.
    func push() -> CATransition? {
        defer { canvas.layer?.removeAllAnimations() }
        return canvas.layer?.animation(forKey: kCATransition) as? CATransition
    }

    func press(_ code: UInt16, held: Bool = false) throws { canvas.keyDown(with: try #require(.key(code, held: held))) }

    func resize(width: CGFloat, height: CGFloat) { canvas.setFrameSize(NSSize(width: width, height: height)) }

    func click(x: CGFloat) throws {
        // In no window, a point of the window is the view's from its lower left corner.
        canvas.mouseUp(with: try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: CGPoint(x: x, y: 200), modifierFlags: [], timestamp: 0,
                                                              windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    }

    func swipe(_ dx: CGFloat) throws {
        for phase in [(CGScrollPhase.began, dx), (.ended, 0)] {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: Int32(phase.1), wheel3: 0))
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.0.rawValue))
            canvas.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        }
    }
}
