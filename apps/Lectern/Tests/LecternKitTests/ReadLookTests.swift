import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// What you meet on the Read page beside the text itself: the theme that goes with the Mac, one look for all books and the way
/// back, the toolbar that fades, the contents by keyboard, what a greyed choice says.
@Suite("How Read looks")
@MainActor
struct ReadLookTests {
    private static let bookID = PreviewData.bookID
    private static let size = CGSize(width: 1000, height: 556)

    /// The Read page of the demo's book, chapter 3, in a window nobody sees.
    private func page(width: CGFloat = 1000, app: ColorScheme = .light,
                      _ change: (AppState) async throws -> Void = { _ in }) async throws -> (state: AppState, tree: AccessibilityTree) {
        let state = PreviewData.appState(tab: .read)
        await state.openReaderSection("s05", bookID: Self.bookID)
        try await change(state)
        let book = state.selectedBook ?? PreviewData.book
        let view = ReaderView(book: book).environment(state).environment(\.colorScheme, app).frame(height: Self.size.height)
        return (state, AccessibilityTree(view, width: width, height: Self.size.height))
    }

    private func menu(_ state: AppState, pageSize: CGSize = Self.size) throws -> AccessibilityTree {
        let book = try #require(state.selectedBook), section = try #require(state.readerSection(of: book))
        let menu = ReaderAppearancePopover(book: book, document: state.readerDocument(bookID: book.id, sectionID: section.id), maxHeight: 2000,
                                           pageSize: pageSize)
        return AccessibilityTree(menu.environment(state), width: 340, height: 2000)
    }

    private func press(_ element: NSObject) { element.perform(NSSelectorFromString("accessibilityPerformPress")) }

    private func play(_ sectionID: String, on state: AppState) async throws {
        await state.loadReader(bookID: Self.bookID, sectionID: sectionID)
        await state.playReader(try #require(state.readerDocument(bookID: Self.bookID, sectionID: sectionID)), at: 20)
    }

    // MARK: The theme that goes with the Mac

    /// It is the first of them, chosen until another one is, and the way back to it changes nothing else.
    @Test func theThemeCanGoWithTheMacAgain() async throws {
        let (state, _) = try await page { $0.changeReaderPlace(bookID: Self.bookID) { ($0.textSize, $0.highlight) = (22, .box) } }
        let menu = try menu(state), look = state.readerPlace(bookID: Self.bookID)
        let auto = try #require(await menu.find("Auto"))
        #expect(AccessibilityTree.isSelected(auto) && AccessibilityTree.frame(auto).height >= 28)
        #expect(ReaderTheme.allCases.allSatisfy { menu.element($0.rawValue).map(AccessibilityTree.isSelected) == false })
        let white = try #require(menu.element("White"))
        #expect(AccessibilityTree.frame(auto).maxX <= AccessibilityTree.frame(white).minX)

        press(white)
        #expect(state.readerPlace(bookID: Self.bookID).theme == .white)
        #expect(await eventually { menu.element("Auto").map(AccessibilityTree.isSelected) == false && menu.element("White").map(AccessibilityTree.isSelected) == true })
        press(try #require(menu.element("Auto")))
        #expect(state.readerPlace(bookID: Self.bookID) == look)
        #expect(await eventually { menu.element("Auto").map(AccessibilityTree.isSelected) == true && menu.says("your Mac's light or dark") })
        // And so for a book opened for the first time.
        #expect(state.readerPlace(bookID: "another").theme == nil)
    }

    /// A theme picked before there was this choice stays, White too, and a look that never named one goes with the Mac.
    @Test func oldLooksKeepTheThemeTheyHave() throws {
        func theme(_ json: String, _ app: ColorScheme) throws -> ReaderTheme {
            ReaderLook(try JSONDecoder().decode(ReaderPlace.self, from: Data(json.utf8)), appScheme: app).theme
        }
        for (app, usual) in [(ColorScheme.light, ReaderTheme.white), (.dark, .night)] {
            #expect(try theme(#"{"theme":"White","textSize":17}"#, app) == .white)
            #expect(try theme(#"{"theme":"Light"}"#, app) == .white)
            #expect(try theme(#"{"theme":"Sepia"}"#, app) == .sepia)
            #expect(try theme(#"{"textSize":20,"highlight":"box"}"#, app) == usual)
        }
    }

    // MARK: One look for all books, and the way back

    /// The menu says beforehand how many looks go, and offers them back for a while, also when it was closed and opened again.
    /// What you did in a book meanwhile stays: the chapter you went to, another look you gave it.
    @Test func aLookForAllBooksCanBeTakenBack() async throws {
        let ids = PreviewData.books.map(\.id).filter { $0 != Self.bookID }
        let (state, _) = try await page { state in
            state.changeReaderPlace(bookID: ids[0]) { ($0.sectionID, $0.theme, $0.highlight, $0.liveVoice) = ("s02", .sepia, .box, "v_1") }
            state.changeReaderPlace(bookID: ids[1]) { ($0.textSize, $0.view) = (24, .original) }
            state.changeReaderPlace(bookID: ids[2]) { ($0.theme, $0.advance) = (.grey, .pagesSlide) }
            state.changeReaderPlace(bookID: Self.bookID) { ($0.theme, $0.tint) = (.black, .pink) }
        }
        let before = ids.prefix(3).map { state.readerPlace(bookID: $0) }, menu = try menu(state)
        #expect(await eventually { menu.says("3 other books have their own look") })
        #expect(menu.element("Undo") == nil)
        press(try #require(menu.element("Use for all books")))
        #expect(await menu.find("Undo") != nil)
        #expect(menu.says("Used for all books") && !menu.says("have their own look"))
        #expect(ids.allSatisfy { state.readerPlace(bookID: $0).theme == .black })

        state.changeReaderPlace(bookID: ids[0]) { $0.sectionID = "s03" }
        state.changeReaderPlace(bookID: ids[2]) { $0.theme = .white }
        let again = try self.menu(state)
        let undo = try #require(await again.find("Undo"))
        #expect(AccessibilityTree.frame(undo).height >= 28)
        press(undo)
        var first = before[0]
        first.sectionID = "s03"
        #expect(state.readerPlace(bookID: ids[0]) == first && state.readerPlace(bookID: ids[1]) == before[1])
        #expect(state.readerPlace(bookID: ids[2]).theme == .white, "its own look since")
        #expect(state.readerPlace(bookID: Self.bookID).theme == .black)
        for id in ids.prefix(3) { #expect(state.readerMemory.place(bookID: id) == state.readerPlace(bookID: id)) }
        #expect(await eventually { again.element("Undo") == nil && again.says("3 other books have their own look") })
    }

    /// Undo is offered for a while only.
    @Test func theLooksCanBeHadBackForAWhile() async throws {
        let state = PreviewData.appState(tab: .read), other = PreviewData.books[1].id
        state.changeReaderPlace(bookID: other) { $0.theme = .sepia }
        state.changeReaderPlace(bookID: Self.bookID) { $0.theme = .black }
        state.useReaderLookForAllBooks(of: Self.bookID, undo: .milliseconds(50))
        #expect(state.readerLooksBefore != nil)
        #expect(await eventually { state.readerLooksBefore == nil })
        state.takeBackReaderLooks()
        #expect(state.readerPlace(bookID: other).theme == .black)
        #expect(AppState.undoesLooksFor >= .seconds(60))
    }

    /// As stored on the Mac: also for books that aren't open, and for new ones.
    @Test func theStoredLooksComeBackExactly() {
        withTestDefaults { defaults in
            let memory = ReaderMemory(defaults: defaults)
            let a = ReaderPlace(sectionID: "s02", view: .original, theme: .white, liveVoice: "v_1", highlight: .box)
            let b = ReaderPlace(sectionID: "s07", textSize: 24, chineseFont: .kaiti, advance: .pagesSlide, columns: .one)
            memory.save(ReaderPlace(theme: .sepia), bookID: "c")
            memory.save(a, bookID: "a")
            memory.save(b, bookID: "b")   // the last one: new books look like it
            let state = AppState(preview: true, readerMemory: memory)
            state.useReaderLookForAllBooks(of: "c")
            #expect(ReaderMemory(defaults: defaults).place(bookID: "new").theme == .sepia)
            state.changeReaderPlace(bookID: "opened since") { $0.sectionID = "s01" }
            state.takeBackReaderLooks()
            let again = ReaderMemory(defaults: defaults)
            #expect(again.place(bookID: "a") == a && again.place(bookID: "b") == b && again.place(bookID: "c") == ReaderPlace(theme: .sepia))
            #expect(again.place(bookID: "new") == b.look && again.place(bookID: "opened since").look == b.look)
        }
    }

    /// Nothing to replace: the button is off, and the line says why.
    @Test func whereEveryBookHasTheLookThereIsNothingToGive() async throws {
        let (state, _) = try await page { $0.changeReaderPlace(bookID: Self.bookID) { $0.theme = .paper } }
        let menu = try menu(state)
        #expect(await eventually { menu.says("All your books have this look") })
        #expect(!AccessibilityTree.isEnabled(try #require(menu.element("Use for all books"))))
        state.changeReaderPlace(bookID: PreviewData.books[1].id) { $0.theme = .grey }
        #expect(await eventually { menu.says("1 other book has its own look") })
        #expect(AccessibilityTree.isEnabled(try #require(menu.element("Use for all books"))))
    }

    // MARK: The toolbar that fades

    /// How much ink there is in a strip of the page, from nothing (0) to its full ink (1). `y`: from the window's top down.
    private func ink(_ y: Range<CGFloat>, of tree: AccessibilityTree, in look: ReaderLook) throws -> Double {
        let host = try #require(tree.views.first)
        let strip = NSRect(x: 0, y: host.isFlipped ? y.lowerBound : host.bounds.height - y.upperBound, width: host.bounds.width, height: y.upperBound - y.lowerBound)
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: strip))
        host.cacheDisplay(in: strip, to: image)
        func green(_ hex: UInt32) -> Double { Double(hex >> 8 & 0xFF) / 255 }
        let (page, full) = (green(look.colors.page), green(look.colors.ink))
        var most = 0.0
        for x in 0..<image.pixelsWide {
            for y in 0..<image.pixelsHigh {
                guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                most = max(most, abs(Double(c.greenComponent) - page) / abs(full - page))
            }
        }
        return most
    }

    /// Where the toolbar was there is no edge to see, so no line of text is cut off at one: it softens out. No line moves for
    /// the toolbar, when it goes or when it comes back.
    @Test(arguments: [ReaderTheme.paper, .night], [AdvanceMode.scrollWithVoice, .scrollByScreen])
    func theTextSoftensOutWhereTheToolbarWas(_ theme: ReaderTheme, _ advance: AdvanceMode) async throws {
        let page = try await ScrollPage { start in
            start.state.setReaderFadesToolbar(false)
            start.state.changeReaderPlace(bookID: Self.bookID) { ($0.theme, $0.advance) = (theme, advance) }
            await start.reads(.init(segment: 1, word: 5), autoplay: true)
        }
        let state = page.state, look = ReaderLook(theme: theme)
        #expect(try await page.opens { true })
        state.readerFollow.userScrolled()
        // A line is cut through at the toolbar's lower edge.
        let edge: Range<CGFloat> = 45..<48, below: Range<CGFloat> = 70..<110
        var y: CGFloat = 200
        while try ink(edge, of: page.tree, in: look) < 0.7, y < 300 {
            y += 4
            try await page.scroll(to: y)
        }
        #expect(try ink(edge, of: page.tree, in: look) > 0.7 && ink(below, of: page.tree, in: look) > 0.7)
        let top = try page.top(), line = try page.line(of: top)
        state.setReaderFadesToolbar(true)
        #expect(await eventually { (try? ink(0..<44, of: page.tree, in: look)).map { $0 < 0.05 } == true },
                "the toolbar goes: playing \(state.player.isPlaying) at \(state.player.currentTime) of \(state.player.duration)")
        #expect(await eventually { (try? ink(edge, of: page.tree, in: look)).map { $0 < 0.3 } == true }, "the line is still cut off")
        #expect(try ink(below, of: page.tree, in: look) > 0.7)
        #expect(try page.line(of: top) == line && page.offset() == y)
        state.setReaderFadesToolbar(false)
        #expect(await eventually { (try? ink(edge, of: page.tree, in: look)).map { $0 > 0.7 } == true }, "the toolbar is back")
        #expect(try page.line(of: top) == line && page.offset() == y)
    }

    /// On the Grey theme the chosen one of Text and Original was fainter on its raised half than the other one beside it.
    @Test(arguments: ReaderTheme.allCases, ReaderViewMode.allCases)
    func theChosenViewIsReadable(_ theme: ReaderTheme, _ view: ReaderViewMode) async throws {
        let (_, page) = try await page { $0.changeReaderPlace(bookID: Self.bookID) { ($0.theme, $0.view) = (theme, view) } }
        let (colors, fill) = try page.drawing(of: try #require(await page.find(view.rawValue)))
        let best = Set(colors).map { contrast($0, over: fill) }.max() ?? 0
        #expect(best >= 4.5, "\(best)")
    }

    // MARK: The end of a chapter

    /// The voice stopped there. What goes on listening says so, and isn't the card in the text once more, which only opens the
    /// next chapter.
    @Test(arguments: ReaderLayout.allCases) func theChaptersEndOffersTwoThings(_ layout: ReaderLayout) async throws {
        let (state, page) = try await page { state in
            state.setReaderContinues(false)
            state.changeReaderPlace(bookID: Self.bookID) { $0.layout = layout }
            let chapter = try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s05"))
            await state.playReader(chapter, at: 0, autoplay: false)
            await state.continueReading(after: try #require(chapter.item))
        }
        let next = try #require(state.nextOffered(over: PreviewData.sections[3], in: PreviewData.book))
        let play = try #require(await page.first { $0 == "Play next: \(next.shortTitle)" })
        #expect(AccessibilityTree.frame(play).height >= 28)
        press(play)
        #expect(await eventually { state.readerPlace(bookID: Self.bookID).sectionID == next.id && state.nowPlaying != nil })
    }

    // MARK: Keys

    private func key(_ characters: String, _ code: UInt16, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, characters: characters,
                                      charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// The book's own page has the keys as soon as it shows, as the text has, also in the next chapter.
    @Test func theKeysWorkInOriginalAtOnce() async throws {
        let (state, page) = try await page { $0.changeReaderPlace(bookID: Self.bookID) { $0.view = .original } }
        let window = try #require(page.views.first?.window)
        var web: BookWebView? { page.views.lazy.compactMap { $0 as? BookWebView }.first }
        #expect(await eventually { web != nil && window.firstResponder === web })
        #expect(await eventually { web?.isLoadingPage == false })
        func y() async throws -> Double {
            let y = try await web?.callAsyncJavaScript("return window.scrollY", arguments: [:], in: nil, contentWorld: .world(name: ReaderPageScript.worldName))
            return try #require(y as? NSNumber).doubleValue
        }
        let before = try await y()
        window.sendEvent(try key("\u{F72D}", 121, in: window))   // Page Down
        #expect(await eventually { (try? await y()).map { $0 > before } == true })
        let first = web
        await state.openReaderSection("s06", bookID: Self.bookID)
        #expect(await eventually { web != nil && web !== first && window.firstResponder === web })
    }

    /// The contents have the keyboard while they lie over the page, and VoiceOver nothing under them; then the page has both again.
    @Test(arguments: ReaderLayout.allCases) func theContentsAreWalkedWithTheKeys(_ layout: ReaderLayout) async throws {
        let (state, page) = try await page { $0.changeReaderPlace(bookID: Self.bookID) { $0.layout = layout } }
        let window = try #require(page.views.first?.window)
        func pageHasTheKeys() -> Bool { _ = page.count; return window.firstResponder is ScrollKeysView || window.firstResponder is PagedTextCanvas }
        func showsText() -> Bool { page.element { $0.contains("solemnly swirling") } != nil || page.says("solemnly swirling") }
        #expect(await eventually { pageHasTheKeys() && showsText() })

        state.toggleReaderContents()
        #expect(await page.first { $0.contains("The Approach") } != nil)
        #expect(await eventually { !pageHasTheKeys() && !showsText() })
        // Chapter 3 is open: three up is what comes before chapter 1, one down from there chapter 1.
        for (characters, code) in [("\u{F700}", 126), ("\u{F700}", 126), ("\u{F700}", 126), ("\u{F701}", 125), ("\r", 36)] as [(String, UInt16)] {
            window.sendEvent(try key(characters, code, in: window))
            _ = page.count
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(await eventually { !state.readerShowsContents && state.readerPlace(bookID: Self.bookID).sectionID == "s03" })
        #expect(await eventually { pageHasTheKeys() })

        state.toggleReaderContents()
        #expect(await eventually { !pageHasTheKeys() })
        window.sendEvent(try key("\u{1B}", 53, in: window))
        #expect(await eventually { !state.readerShowsContents && pageHasTheKeys() })
    }

    // MARK: What a greyed choice says

    /// Beside the control, not only in its tooltip.
    @Test func aGreyedChoiceSaysWhy() async throws {
        let (state, _) = try await page()
        let scroll = try menu(state)
        #expect(await eventually { scroll.says("Only in Pages") && !scroll.says("Fills the window") })
        state.changeReaderPlace(bookID: Self.bookID) { ($0.advance, $0.highlight) = (.pagesAtOnce, .off) }
        let pages = try menu(state, pageSize: CGSize(width: 1240, height: 556))   // two of them, no wider for any width
        #expect(await eventually { pages.says("Fills the window") && !pages.says("Only in Pages") })
        #expect(pages.says("Off marks nothing, so there is no colour to choose"))
        state.changeReaderPlace(bookID: Self.bookID) { $0.highlight = .spotlight }
        #expect(await eventually { pages.says("Spotlight has its colour only while paused") })
        state.changeReaderPlace(bookID: Self.bookID) { $0.highlight = .marker }
        #expect(await eventually { !pages.says("no colour to choose") && !pages.says("only while paused") })
    }

    // MARK: A chapter that can't be had

    /// The service answers, but not for this chapter: the page says why and can ask again, where it only had a wheel that turned.
    @Test(arguments: [500, 404]) func aChapterThatCantBeLoadedSaysWhy(_ status: Int) async throws {
        let server = StubServer(), path = "GET /studio/books/b_off1/sections/s02"
        await server.on("\(path)/reading", status: status, json: #"{"detail":"No such chapter"}"#)
        await server.on(path, sequence: [.json(#"{"detail":"The chapter's text is missing"}"#, status: status),
                                         .json(#"{"id":"s02","title":"Chapter 2","paragraphs":[{"id":"s02.p001","kind":"text","text":"Here it is."}]}"#)])
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        (state.connection, state.books, state.selectedBookID) = (.live, [offlineBook(rendered: [:])], "b_off1")
        (state.page, state.tab) = (.book, .read)
        state.changeReaderPlace(bookID: "b_off1") { $0.sectionID = "s02" }
        let page = AccessibilityTree(ReaderView(book: state.books[0]).environment(state).frame(height: 556), width: 1000, height: 556)
        #expect(await eventually { page.says("The chapter couldn't be loaded") && page.says("The chapter's text is missing") })
        let again = try #require(page.element("Try again"))
        #expect(AccessibilityTree.frame(again).height >= 28)
        press(again)
        #expect(await eventually { page.says("Here it is.") && !page.says("couldn't be loaded") })
    }
}
