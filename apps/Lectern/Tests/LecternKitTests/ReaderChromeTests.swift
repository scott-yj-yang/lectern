import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// What stands round the text on the Read page: the library beside it, its toolbar, the contents and the Aa menu.
@Suite("Round the text")
@MainActor
struct ReaderChromeTests {
    private static let bookID = PreviewData.bookID

    // MARK: The library's sidebar

    /// Walks through pages as the window does; `sidebar` is what shows.
    private struct Library {
        var memory = SidebarMemory()
        var sidebar = NavigationSplitViewVisibility.all

        mutating func goes(reading: Bool, keepOpen: Bool = false) {
            sidebar = memory.entered(reading: reading, current: sidebar, keepOpen: keepOpen)
        }
    }

    @Test func readingHidesTheLibraryAndLeavingBringsItBack() {
        var library = Library()
        for _ in 0..<2 {   // Read, Home, Read again
            library.goes(reading: true)
            #expect(library.sidebar == .detailOnly)
            library.goes(reading: true)   // another book
            #expect(library.sidebar == .detailOnly)
            library.goes(reading: false)
            #expect(library.sidebar == .all)
            library.goes(reading: false)
            #expect(library.sidebar == .all)
        }
    }

    @Test func aLibraryThatWasHiddenStaysHidden() {
        var library = Library(sidebar: .detailOnly)
        library.goes(reading: true)
        library.goes(reading: false)
        #expect(library.sidebar == .detailOnly)
    }

    @Test(arguments: [NavigationSplitViewVisibility.all, .detailOnly])
    func aLibraryOpenedByHandWhileReadingStays(before: NavigationSplitViewVisibility) {
        var library = Library(sidebar: before)
        library.goes(reading: true)
        library.sidebar = .doubleColumn   // its button, or ⌃⌘S
        library.goes(reading: true)       // another book chosen in it
        #expect(library.sidebar == .doubleColumn)
        library.goes(reading: false)
        #expect(library.sidebar == .doubleColumn)
        library.goes(reading: true)       // reading starts without it again
        #expect(library.sidebar == .detailOnly)
    }

    @Test func aLibraryKeptOpenIsLeftAlone() {
        var library = Library()
        library.goes(reading: true, keepOpen: true)
        #expect(library.sidebar == .all)
        library.sidebar = .detailOnly   // hidden by hand
        library.goes(reading: false, keepOpen: true)
        #expect(library.sidebar == .detailOnly)
    }

    /// The ⋯ menu's switch works at once.
    @Test func keepingTheLibraryOpenShowsIt() {
        var library = Library()
        library.goes(reading: true)
        library.sidebar = library.memory.keeps(open: true, current: library.sidebar)
        #expect(library.sidebar == .all)
        library.sidebar = library.memory.keeps(open: false, current: library.sidebar)
        #expect(library.sidebar == .detailOnly)
        library.goes(reading: false)
        #expect(library.sidebar == .all)
    }

    /// The window says how the sidebar stands once it has changed it, however long that takes. Read, another page and Read within
    /// a moment: what it says first is the change before.
    @Test func whatTheWindowSaysAfterAChangeIsNotYourDoing() {
        var library = Library()
        func says(_ shown: NavigationSplitViewVisibility) { library.sidebar = library.memory.told(shown) }
        says(.detailOnly)   // closed by hand
        #expect(library.sidebar == .detailOnly)
        says(.all)
        library.goes(reading: true)
        library.goes(reading: false)
        library.goes(reading: true)
        for shown in [NavigationSplitViewVisibility.all, .detailOnly] {
            says(shown)
            #expect(library.sidebar == .detailOnly)
        }
        says(.all)   // opened by hand
        #expect(library.sidebar == .all)
        library.goes(reading: false)
        says(.detailOnly)   // nothing was changed on leaving, so this is you too
        #expect(library.sidebar == .detailOnly)
    }

    // MARK: The toolbar steps back

    @Test func theToolbarHidesOnlyWhilePlayingAndLeftAlone() {
        func shows(playing: Bool = true, idle: Bool = true, pointerInside: Bool = false, popoverOpen: Bool = false, drawerOpen: Bool = false,
                   focusInside: Bool = false, reduceMotion: Bool = false, voiceOver: Bool = false, offersAction: Bool = false, fades: Bool = true) -> Bool {
            ReaderChrome.showsToolbar(playing: playing, idle: idle, pointerInside: pointerInside, popoverOpen: popoverOpen, drawerOpen: drawerOpen,
                                      focusInside: focusInside, reduceMotion: reduceMotion, voiceOver: voiceOver, offersAction: offersAction,
                                      fades: fades)
        }
        #expect(!shows())
        #expect(shows(playing: false), "nothing plays")
        #expect(shows(idle: false), "the pointer moved")
        #expect(shows(pointerInside: true), "the pointer is on it")
        #expect(shows(popoverOpen: true), "Aa is open")
        #expect(shows(drawerOpen: true), "the contents are open")
        #expect(shows(focusInside: true), "the keyboard is in it")
        #expect(shows(reduceMotion: true), "Reduce Motion")
        #expect(shows(voiceOver: true), "VoiceOver")
        #expect(shows(offersAction: true), "Play this chapter or Tune this passage")
        #expect(shows(fades: false), "turned off")
    }

    /// The pointer counts as left alone once it hasn't moved for the time given; text that scrolls under it isn't a movement.
    @Test func thePointerIsIdleOnceItRested() async {
        var place = CGPoint.zero
        let idle = PointerIdle(PointerRest(limit: .milliseconds(80)) { place })
        #expect(!idle.isIdle)
        await idle.rests()
        #expect(idle.isIdle)
        idle.moved()
        #expect(idle.isIdle)
        place.x = 5
        idle.moved()
        #expect(!idle.isIdle)
        await idle.rests()
        #expect(idle.isIdle)
        let cancelled = Task { idle.moved(); await idle.rests() }
        place.x = 9
        cancelled.cancel()
        await cancelled.value
        #expect(!idle.isIdle)   // the page went away first
        #expect(ReaderChrome.patience == .seconds(2.5))
    }

    // MARK: What the ⋯ menu remembers

    @Test func theChoicesOfTheMenuAreRemembered() {
        withTestDefaults { defaults in
            let first = AppState(preview: true, readerMemory: ReaderMemory(defaults: defaults))
            #expect(!first.readerKeepsContents && !first.readerKeepsLibrary && first.readerFadesToolbar)
            #expect(!first.readerShowsContents)
            first.setReaderKeepsContents(true)
            #expect(first.readerShowsContents)
            first.setReaderKeepsLibrary(true)
            first.setReaderFadesToolbar(false)
            let next = AppState(preview: true, readerMemory: ReaderMemory(defaults: defaults))
            #expect(next.readerKeepsContents && next.readerKeepsLibrary && !next.readerFadesToolbar)
            #expect(next.readerShowsContents)   // beside the text from the start
            next.setReaderKeepsContents(false)
            #expect(!next.readerShowsContents)
        }
    }

    // MARK: A look for all books

    @Test func oneLookForAllBooksChangesEveryStoredPlace() {
        withTestDefaults { defaults in
            let memory = ReaderMemory(defaults: defaults)
            memory.save(ReaderPlace(sectionID: "s02", view: .original, theme: .white, liveVoice: "v_1", highlight: .box), bookID: "a")
            memory.save(ReaderPlace(sectionID: "s07", textSize: 24, advance: .pagesSlide), bookID: "b")
            memory.saveParagraph("s02.p004", bookID: "a")
            let state = AppState(preview: true, readerMemory: memory)
            _ = state.readerPlace(bookID: "a")
            state.changeReaderPlace(bookID: "c") {
                $0 = ReaderPlace(sectionID: "s01", theme: .sepia, textSize: 20, liveVoice: "v_3", font: .georgia, highlight: .underline, tint: .blue)
            }
            state.useReaderLookForAllBooks(of: "c")

            // The chapter, the voice, and Text or Original, which the menu doesn't show, stay each book's own.
            func expected(_ change: (inout ReaderPlace) -> Void) -> ReaderPlace {
                var place = ReaderPlace(theme: .sepia, textSize: 20, font: .georgia, highlight: .underline, tint: .blue)
                change(&place)
                return place
            }
            let a = expected { ($0.sectionID, $0.view, $0.liveVoice) = ("s02", .original, "v_1") }
            let b = expected { $0.sectionID = "s07" }
            let c = expected { ($0.sectionID, $0.liveVoice) = ("s01", "v_3") }
            #expect(state.readerPlace(bookID: "a") == a && state.readerPlace(bookID: "b") == b && state.readerPlace(bookID: "c") == c)
            let again = ReaderMemory(defaults: defaults)
            #expect(again.place(bookID: "a") == a && again.place(bookID: "b") == b && again.place(bookID: "c") == c)
            #expect(again.place(bookID: "new") == expected { _ in })
            #expect(again.paragraph(bookID: "a") == "s02.p004")
        }
    }

    /// Also a book already open, whose place isn't read from the store any more, and one kept in memory only.
    @Test func oneLookForAllBooksReachesTheOpenOnes() {
        let state = PreviewData.appState(tab: .read)
        state.changeReaderPlace(bookID: "a") { $0.sectionID = "s02" }
        state.changeReaderPlace(bookID: Self.bookID) { $0.theme = .black }
        state.useReaderLookForAllBooks(of: Self.bookID)
        #expect(state.readerPlace(bookID: "a") == ReaderPlace(sectionID: "s02", theme: .black))
        #expect(state.readerMemory.place(bookID: "a") == ReaderPlace(sectionID: "s02", theme: .black))
    }

    @Test func backToTheUsualLook() {
        let state = PreviewData.appState(tab: .read)
        #expect(state.readerPlace(bookID: Self.bookID).hasUsualLook)
        state.changeReaderPlace(bookID: Self.bookID) {
            $0 = ReaderPlace(sectionID: "s03", view: .original, theme: .grey, textSize: 30, liveVoice: "v_1", font: .charter, chineseFont: .kaiti,
                             spacing: .loose, width: .wide, highlight: .off, tint: .pink, advance: .pagesAtOnce, columns: .one)
        }
        #expect(!state.readerPlace(bookID: Self.bookID).hasUsualLook)
        state.useUsualReaderLook(bookID: Self.bookID)
        #expect(state.readerPlace(bookID: Self.bookID) == ReaderPlace(sectionID: "s03", view: .original, liveVoice: "v_1"))
        #expect(state.readerPlace(bookID: Self.bookID).hasUsualLook)
    }

    // MARK: The Go menu

    @Test func theReadingCommandsWorkOnReadOnly() {
        let state = PreviewData.appState(tab: .read)
        #expect(state.showsReadPage && state.canChangeReaderSize(1) && state.canChangeReaderSize(-1))
        state.toggleReaderContents()
        #expect(state.readerShowsContents)
        state.toggleReaderContents()
        #expect(!state.readerShowsContents)
        state.changeReaderSize(1)
        #expect(state.readerPlace(bookID: Self.bookID).textSize == 18)
        state.changeReaderSize(-1)
        #expect(state.readerPlace(bookID: Self.bookID).textSize == 17)
        state.changeReaderPlace(bookID: Self.bookID) { $0.textSize = 30 }
        #expect(!state.canChangeReaderSize(1) && state.canChangeReaderSize(-1))
        state.tab = .tune
        #expect(!state.showsReadPage && !state.canChangeReaderSize(-1))
        state.changeReaderSize(-1)
        #expect(state.readerPlace(bookID: Self.bookID).textSize == 30)
        state.tab = .read
        state.goHome()
        #expect(!state.showsReadPage)
    }

    // MARK: The contents

    /// The length beside the chapter you are in, and beside the one under the pointer, on the row's own fill.
    @Test(arguments: ReaderTheme.allCases)
    func theContentsAreReadable(_ theme: ReaderTheme) {
        let colors = theme.colors
        for isCurrent in [false, true] {
            for hovered in [false, true] {
                let row = ReaderContentsRow.look(isCurrent: isCurrent, hovered: hovered)
                let text = row.detailIsInk ? colors.ink : colors.secondary
                #expect(contrast(text, over: mix(colors.ink, into: colors.chrome, by: row.fill)) >= 4.5, "current \(isCurrent), hovered \(hovered)")
            }
        }
    }

    /// The one of Text and Original that isn't chosen, as the toolbar draws it: it can be clicked, so it doesn't look switched off.
    @Test(arguments: ReaderTheme.allCases, ReaderViewMode.allCases)
    func theOtherViewIsReadable(_ theme: ReaderTheme, _ other: ReaderViewMode) async throws {
        let (_, page) = try await page { $0.changeReaderPlace(bookID: Self.bookID) { ($0.theme, $0.view) = (theme, other == .text ? .original : .text) } }
        let (colors, fill) = try page.drawing(of: try #require(await page.find(other.rawValue)))
        let best = Set(colors).map { contrast($0, over: fill) }.max() ?? 0
        #expect(best >= 4.5, "\(best)")
    }

    private func mix(_ top: UInt32, into bottom: UInt32, by share: Double) -> UInt32 {
        [16, 8, 0].reduce(0) { sum, shift in
            let (a, b) = (Double(top >> UInt32(shift) & 0xFF), Double(bottom >> UInt32(shift) & 0xFF))
            return sum | UInt32((a * share + b * (1 - share)).rounded()) << UInt32(shift)
        }
    }

    // MARK: On the page

    /// The Read page of the demo's book, chapter 3, in a window nobody sees. `still`: as if Reduce Motion were on or off;
    /// nil, as this Mac has it.
    private func page(width: CGFloat = 1000, still: Bool? = nil,
                      _ change: (AppState) async throws -> Void = { _ in }) async throws -> (state: AppState, tree: AccessibilityTree) {
        let state = PreviewData.appState(tab: .read)
        await state.openReaderSection("s05", bookID: Self.bookID)
        try await change(state)
        let book = state.selectedBook ?? PreviewData.book
        let reader = ReaderView(book: book).environment(state).transformEnvironment(\._accessibilityReduceMotion) { if let still { $0 = still } }
        return (state, AccessibilityTree(reader.frame(height: 556), width: width, height: 556))
    }

    private func press(_ element: NSObject) { element.perform(NSSelectorFromString("accessibilityPerformPress")) }

    private func play(_ sectionID: String, on state: AppState) async throws {
        await state.loadReader(bookID: Self.bookID, sectionID: sectionID)
        await state.playReader(try #require(state.readerDocument(bookID: Self.bookID, sectionID: sectionID)), at: 20)
    }

    /// They say what they are, not what their symbols look like, and their whole 28 points react.
    @Test func theToolbarsControlsAreNamedAndLargeEnough() async throws {
        let (_, page) = try await page()
        for name in ["Contents", "Previous chapter", "Next chapter", "Text", "Original", "Appearance", "Reading options"] {
            let size = AccessibilityTree.frame(try #require(await page.find(name), "\(name)")).size
            #expect(size.width >= 28 && size.height >= 28, "\(name): \(size)")
        }
    }

    /// The page's colour stays under the toolbar's top edge: the window's title and tabs over it have the app's ink, dark on
    /// light, whatever the page's theme is.
    @Test(arguments: [false, true]) func theTitleBarKeepsTheAppsLook(contentsKept: Bool) throws {
        let state = PreviewData.appState(tab: .read)
        state.changeReaderPlace(bookID: Self.bookID) { $0.theme = .night }
        state.setReaderKeepsContents(contentsKept)
        let titleBar: CGFloat = 52
        let page = ReaderView(book: PreviewData.book).environment(state)
            .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: titleBar) }   // it lies in the window as this does
            .background(Color.white)
        let host = try #require(AccessibilityTree(page.frame(height: 600), width: 1000, height: 600).views.first)
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let scale = CGFloat(image.pixelsHigh) / 600
        func isWhite(x: CGFloat, y: CGFloat) -> Bool { (image.colorAt(x: Int(x * scale), y: Int(y * scale))?.greenComponent ?? 0) > 0.98 }
        for x in [6, 120, 500, 990] as [CGFloat] {
            #expect(isWhite(x: x, y: titleBar - 4), "the title bar at \(x)")
            #expect(!isWhite(x: x, y: titleBar + 4), "the page at \(x)")
        }
    }

    /// The way on at the end of a chapter in Pages.
    @Test func theNextChapterUnderThePagesIsLargeEnough() async throws {
        let (_, page) = try await page { state in
            state.changeReaderPlace(bookID: Self.bookID) { $0.layout = .pages }
            state.readerOpensAtEnd = AppState.readingKey(Self.bookID, "s05")
        }
        let size = AccessibilityTree.frame(try #require(await page.first { $0.hasPrefix("Next:") })).size
        #expect(size.height >= 28 && size.width > 60, "\(size)")
    }

    @Test func aBookWithoutItsOwnPagesHasNoSwitch() async throws {
        let (_, page) = try await page { state in
            state.books[try #require(state.books.firstIndex { $0.id == Self.bookID })].source = "pdf"
        }
        #expect(await page.find("Appearance") != nil)
        #expect(page.element("Original") == nil)
    }

    /// A button in the toolbar has its words, also in the smallest window: beside the library, and beside the contents too. Where
    /// they have no room there is no button.
    @Test(arguments: [(1000.0, false, true), (700, false, true), (1000, true, true), (700, true, false)])
    func aButtonInTheToolbarKeepsItsWords(width: Double, contents: Bool, fits: Bool) async throws {
        let (state, page) = try await page(width: width) { state in
            state.setReaderKeepsContents(contents)
            try await play("s03", on: state)
        }
        // Nothing is pushed out.
        let last = AccessibilityTree.frame(try #require(await page.find("Reading options"))), first = AccessibilityTree.frame(try #require(page.element("Contents")))
        #expect(last.maxX - first.minX <= width - (contents ? 250 : 0))
        let button = page.element("Play this chapter")
        #expect((button != nil) == fits)
        if let button { #expect(AccessibilityTree.frame(button).width > 130) }
        state.stopPlayback()
        let gone = await eventually { page.element("Play this chapter") == nil }
        #expect(gone)
    }

    @Test func aSelectionCanBeTunedFromTheToolbar() async throws {
        let (state, page) = try await page()
        #expect(page.element("Tune this passage") == nil)
        let document = try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s05"))
        state.changeReaderSelection(document) { $0.drag(from: SentenceRef(segment: 3, sentence: 1), to: SentenceRef(segment: 3, sentence: 3)) }
        let button = try #require(await page.find("Tune this passage"))
        #expect(page.says("3 sentences"))
        press(button)
        #expect(await eventually { state.tab == .tune })
    }

    /// In Pages a selection can't be seen or changed, so nothing is offered for it; back in Scroll it is there again.
    @Test func aSelectionIsOnlyOfferedWhereItShows() async throws {
        let (state, page) = try await page { state in
            let document = try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s05"))
            state.changeReaderSelection(document) { $0.drag(from: SentenceRef(segment: 3, sentence: 1), to: SentenceRef(segment: 3, sentence: 3)) }
        }
        #expect(await page.find("Tune this passage") != nil)
        state.changeReaderPlace(bookID: Self.bookID) { $0.layout = .pages }
        #expect(await eventually(within: 5) { page.element("Tune this passage") == nil })
        state.changeReaderPlace(bookID: Self.bookID) { $0.layout = .scroll }
        #expect(await page.find("Tune this passage") != nil)
    }

    /// Both apply, and there is room for one: Tune stays, for a click on a sentence plays as well.
    @Test func whereOnlyOneButtonFitsItIsTune() async throws {
        let (_, page) = try await page(width: 700) { state in
            state.setReaderKeepsContents(true)
            state.books[try #require(state.books.firstIndex { $0.id == Self.bookID })].source = "pdf"
            try await play("s03", on: state)
            let document = try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s05"))
            state.changeReaderSelection(document) { $0.drag(from: SentenceRef(segment: 3, sentence: 1), to: SentenceRef(segment: 3, sentence: 3)) }
        }
        #expect(await page.find("Tune this passage") != nil)
        #expect(page.element("Play this chapter") == nil && page.element("Next chapter") != nil)
    }

    @Test func theContentsLieOverThePageAndCloseOnAChoice() async throws {
        let (state, page) = try await page()
        let text = try #require(await page.first { $0.hasPrefix("CHAPTER 3") || $0.contains("Snow-Storms") })
        let before = AccessibilityTree.frame(text)
        press(try #require(page.element("Contents")))
        #expect(state.readerShowsContents)
        let row = try #require(await page.first { $0.hasPrefix("Ch. 1") || $0.contains("The Approach") })
        #expect(AccessibilityTree.frame(text) == before)   // nothing moves for it
        press(row)
        #expect(!state.readerShowsContents)
        #expect(await eventually { state.readerPlace(bookID: Self.bookID).sectionID == "s03" })
    }

    @Test func keptContentsStayBesideThePage() async throws {
        let (state, page) = try await page { $0.setReaderKeepsContents(true) }
        let row = try #require(await page.first { $0.hasPrefix("Ch. 1") || $0.contains("The Approach") })
        press(row)
        #expect(await eventually { state.readerPlace(bookID: Self.bookID).sectionID == "s03" })
        #expect(state.readerShowsContents)
        press(try #require(page.element("Contents")))   // its button hides them all the same
        #expect(!state.readerShowsContents && state.readerKeepsContents)
    }

    private struct Shown: View {
        @Environment(AppState.self) private var state
        var body: some View { ReaderView(book: state.selectedBook ?? PreviewData.book) }
    }

    @Test(arguments: [false, true]) func anotherBookClosesTheContents(kept: Bool) async throws {
        let state = PreviewData.appState(tab: .read)
        state.setReaderKeepsContents(kept)
        state.readerShowsContents = kept
        let page = AccessibilityTree(Shown().environment(state), width: 1000, height: 556)
        #expect(await page.first { $0.contains("Snow-Storms") } != nil)
        state.readerShowsContents = true
        #expect(await page.first { $0.contains("The Approach") } != nil)
        PreviewData.openChineseBook(on: state)
        #expect(await eventually(within: 10) { page.element { $0.contains("The Approach") } == nil && state.readerShowsContents == kept })
    }

    /// In the smallest window two pages fit at the usual size, and one with large text.
    @Test func theSmallestWindowHasOneOrTwoPages() async throws {
        let (state, page) = try await page { $0.changeReaderPlace(bookID: Self.bookID) { $0.advance = .pagesAtOnce } }
        /// By the numbers under them.
        func shows(_ pages: Int) async -> Bool {
            await eventually(within: 10) {
                let isTwo = (1...60).contains { page.says("\($0)–\($0 + 1) of ") }
                return pages == 2 ? isTwo : !isTwo && (1...60).contains { page.says("\($0) of ") }
            }
        }
        #expect(await shows(2))
        state.changeReaderPlace(bookID: Self.bookID) { $0.columns = .one }
        #expect(await shows(1))
        state.changeReaderPlace(bookID: Self.bookID) { $0.columns = .two }
        #expect(await shows(2))
        state.changeReaderPlace(bookID: Self.bookID) { $0.textSize = 30 }
        #expect(await shows(1))
    }

    @Test func leavingThePageClosesTheContents() async throws {
        let state = PreviewData.appState(tab: .read)
        state.toggleReaderContents()
        let window = CoverableWindow.make(width: 1000, height: 600)
        window.contentView = NSHostingView(rootView: Tabs().environment(state).frame(width: 1000, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(state.readerShowsContents)
        state.tab = .tune
        #expect(await eventually {
            window.contentView?.layoutSubtreeIfNeeded()
            return !state.readerShowsContents
        })
    }

    private struct Tabs: View {
        @Environment(AppState.self) private var state
        var body: some View { if state.showsReadPage, let book = state.selectedBook { ReaderView(book: book) } else { Text("Tune") } }
    }

    private func key(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// Esc, and a click on the page, close the contents and do nothing else, whatever has the keys; ⌘= is ⌘+ without Shift.
    @Test(arguments: ReaderLayout.allCases)
    func theContentsCloseWithEscOrAClickOutside(_ layout: ReaderLayout) async throws {
        let (state, page) = try await page { $0.changeReaderPlace(bookID: Self.bookID) { $0.layout = layout } }
        let window = try #require(page.views.first?.window)
        #expect(await eventually { _ = page.count; return window.firstResponder is ScrollKeysView || window.firstResponder is PagedTextCanvas })
        func opens() async {
            state.toggleReaderContents()
            #expect(await page.first { $0.contains("The Approach") } != nil)
        }
        await opens()
        window.sendEvent(try key("\u{1B}", 53, in: window))
        #expect(await eventually { !state.readerShowsContents })
        await opens()
        // A click can't be sent to SwiftUI in a window nobody sees: it is the control that lies there that counts.
        let outside = try #require(page.element("Close contents")), area = AccessibilityTree.frame(outside)
        #expect(area.width == 1000 && area.height == 556 - 44)
        press(outside)
        #expect(!state.readerShowsContents)
        #expect(window.performKeyEquivalent(with: try key("=", 24, .command, in: window)))
        #expect(state.readerPlace(bookID: Self.bookID).textSize == 18)
    }

    /// The book's own page has the keys once you clicked in it, and WebKit keeps the ones it has no use for.
    @Test func theContentsCloseWithEscOverTheBooksOwnPage() async throws {
        let (state, page) = try await page { $0.changeReaderPlace(bookID: Self.bookID) { $0.view = .original } }
        let window = try #require(page.views.first?.window)
        var web: BookWebView? { page.views.lazy.compactMap { $0 as? BookWebView }.first }
        #expect(await eventually { _ = page.count; return web != nil })
        #expect(window.makeFirstResponder(web))
        state.toggleReaderContents()
        #expect(await page.first { $0.contains("The Approach") } != nil)
        window.sendEvent(try key("\u{1B}", 53, in: window))
        #expect(await eventually { !state.readerShowsContents })
        #expect(window.performKeyEquivalent(with: try key("=", 24, .command, in: window)))
        #expect(await eventually { state.readerPlace(bookID: Self.bookID).textSize == 18 })
    }

    /// While the voice reads and nobody points, the toolbar's row is only page; the text stays where it was, and the controls
    /// are still there for the keyboard and Voice Control. With Reduce Motion, which GitHub's Macs have on, it stays.
    @Test func theToolbarFadesAndTheTextStays() async throws {
        let (state, page) = try await page(still: false) { state in
            state.changeReaderPlace(bookID: Self.bookID) { $0.layout = .pages }   // where nothing scrolls
            try await play("s05", on: state)
        }
        let host = try #require(page.views.first)
        func inkInTheToolbar() throws -> Bool {
            host.layoutSubtreeIfNeeded()
            let row = NSRect(x: 0, y: host.isFlipped ? 0 : host.bounds.height - 44, width: host.bounds.width, height: 44)
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: row))
            host.cacheDisplay(in: row, to: image)
            let page = try #require(image.colorAt(x: 4, y: 4))
            return stride(from: 0, to: image.pixelsWide, by: 3).contains { x in
                stride(from: 0, to: image.pixelsHigh, by: 3).contains { y in
                    image.colorAt(x: x, y: y).map { abs($0.greenComponent - page.greenComponent) > 0.02 } ?? false
                }
            }
        }
        let canvas = try #require(page.views.first { $0 is PagedTextCanvas }), frame = canvas.frame
        #expect(try inkInTheToolbar())
        try await Task.sleep(for: ReaderChrome.patience)   // not looked at meanwhile: each look draws it
        #expect(await eventually { (try? inkInTheToolbar()) == false })
        #expect(canvas.frame == frame)
        #expect(page.element("Contents") != nil && page.element("Appearance") != nil)
        state.setReaderFadesToolbar(false)
        #expect(await eventually { (try? inkInTheToolbar()) == true })
    }

    /// The click that closes the Aa menu reaches the window's views too. The page is covered from the menu's opening until a
    /// moment after it closed, so that click neither plays nor turns the page.
    @Test func theClickThatClosesAMenuIsNotForThePage() async throws {
        let window = CoverableWindow.make(width: 600, height: 400), canvas = PagedTextCanvas()
        func show(menu isOpen: Bool) {
            let page = ZStack { Hosted(view: canvas); MenuClickShield(isMenuOpen: isOpen) {} }.frame(width: 600, height: 400)
            if let host = window.contentView as? NSHostingView<AnyView> { host.rootView = AnyView(page) } else { window.contentView = NSHostingView(rootView: AnyView(page)) }
            window.contentView?.layoutSubtreeIfNeeded()
        }
        func reachesThePage() -> Bool {
            window.contentView?.layoutSubtreeIfNeeded()
            return window.contentView?.hitTest(NSPoint(x: 300, y: 200)) === canvas
        }
        show(menu: false)
        #expect(await eventually { reachesThePage() })
        show(menu: true)
        #expect(!reachesThePage())
        try await Task.sleep(for: .milliseconds(50))
        show(menu: false)   // it closes as the click comes
        #expect(!reachesThePage())
        #expect(await eventually { reachesThePage() })
    }

    private struct Hosted: NSViewRepresentable {
        var view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }

    // MARK: The window

    private func studio(_ state: AppState) -> CoverableWindow {
        let controller = NSHostingController(rootView: StudioWindow(opensOnHome: false).environment(state))
        controller.sizingOptions = []
        let window = CoverableWindow.make(width: 1100, height: 700)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1100, height: 700))
        return window
    }

    private func split(in window: CoverableWindow) -> NSSplitViewController? {
        window.contentView?.layoutSubtreeIfNeeded()
        return window.views.lazy.compactMap { ($0 as? NSSplitView)?.delegate as? NSSplitViewController }.first
    }

    /// The window that opens where you quit, on the Read page, has the library on the next page.
    @Test func aWindowThatOpensOnReadHasItsLibraryAfterwards() async throws {
        let state = PreviewData.appState(tab: .read), window = studio(state)
        #expect(await eventually(within: 10) { split(in: window)?.splitViewItems.first?.isCollapsed == true })
        state.goHome()
        #expect(await eventually(within: 10) { split(in: window)?.splitViewItems.first?.isCollapsed == false })
    }

    /// The button in the title bar sends the window this.
    @Test func theLibrarysButtonShowsItWhileYouRead() async throws {
        let state = PreviewData.appState(tab: .read), window = studio(state)
        #expect(await eventually(within: 10) { split(in: window)?.splitViewItems.first?.isCollapsed == true })
        split(in: window)?.toggleSidebar(nil)
        #expect(await eventually(within: 10) { split(in: window)?.splitViewItems.first?.isCollapsed == false })
        state.goHome()
        try await Task.sleep(for: .milliseconds(200))
        #expect(split(in: window)?.splitViewItems.first?.isCollapsed == false)
        state.page = .book   // reading starts without it again
        #expect(await eventually(within: 10) { split(in: window)?.splitViewItems.first?.isCollapsed == true })
    }

    @Test func theWindowHidesItsLibraryWhileYouRead() async throws {
        let state = PreviewData.appState(tab: .chapters), window = studio(state)
        func isHidden(_ hidden: Bool) async -> Bool {
            await eventually(within: 10) { split(in: window)?.splitViewItems.first?.isCollapsed == hidden }
        }
        #expect(await isHidden(false))
        #expect(state.studioWindow === window)
        state.tab = .read
        #expect(await isHidden(true))
        state.goHome()
        #expect(await isHidden(false))
        state.page = .book
        #expect(await isHidden(true))
        state.setReaderKeepsLibrary(true)
        #expect(await isHidden(false))
    }

    // MARK: The Aa menu

    private func menu(_ state: AppState, height: CGFloat = 2000, pageSize: CGSize = CGSize(width: 1000, height: 556)) throws -> AccessibilityTree {
        let book = try #require(state.selectedBook), section = try #require(state.readerSection(of: book))
        let menu = ReaderAppearancePopover(book: book, document: state.readerDocument(bookID: book.id, sectionID: section.id), maxHeight: height,
                                           pageSize: pageSize)
        return AccessibilityTree(menu.environment(state), width: 340, height: height)
    }

    /// A popover takes the text's colour from the button it hangs from, and the toolbar's is the page's: dark on White, also where the
    /// app and the menu are dark.
    @Test(arguments: [(ColorScheme.dark, ReaderTheme.white), (.light, .night)])
    func theMenuKeepsTheAppsInk(_ app: ColorScheme, _ theme: ReaderTheme) async throws {
        let state = PreviewData.appState(tab: .read), book = try #require(state.selectedBook)
        state.changeReaderPlace(bookID: PreviewData.books[1].id) { $0.theme = .grey }   // or there is nothing to use for all books
        state.changeReaderPlace(bookID: book.id) { $0.theme = theme }
        let menu = ReaderAppearancePopover(book: book, document: nil, maxHeight: 2000, pageSize: CGSize(width: 1000, height: 556)).environment(state)
        let tree = AccessibilityTree(menu.background(app == .dark ? Color(hex: 0x1E1E1E) : .white).environment(\.colorScheme, app)
            .foregroundStyle(ReaderLook(theme: theme).ink), width: 340, height: 2000)
        for name in ["Use for all books", "Larger text"] {
            let (colors, fill) = try tree.drawing(of: try #require(await tree.find(name)))
            let best = Set(colors).map { contrast($0, over: fill) }.max() ?? 0
            #expect(best >= 4.5, "\(name): \(best)")
        }
    }

    @Test func everythingInTheMenuAppliesAtOnce() async throws {
        let (state, _) = try await page()
        let menu = try menu(state)
        func chooses(_ name: String, _ change: (inout ReaderPlace) -> Void) async throws {
            var expected = state.readerPlace(bookID: Self.bookID)
            change(&expected)
            let control = try #require(await menu.find(name), "\(name)")
            #expect(AccessibilityTree.frame(control).height >= 28, "\(name)")
            press(control)
            #expect(state.readerPlace(bookID: Self.bookID) == expected, "\(name)")
            #expect(await eventually { menu.element(name).map(AccessibilityTree.isSelected) == true || name.contains("text") }, "\(name)")
        }
        try await chooses("Paper") { $0.theme = .paper }
        try await chooses("Larger text") { $0.textSize = 18 }
        try await chooses("Smaller text") { $0.textSize = 17 }
        try await chooses("Loose") { $0.spacing = .loose }
        try await chooses("Wide") { $0.width = .wide }
        #expect(!AccessibilityTree.isEnabled(try #require(menu.element("One"))))   // the text scrolls
        try await chooses("Pages that slide") { $0.advance = .pagesSlide }
        try await chooses("One") { $0.columns = .one }
        try await chooses("Read so far") { $0.highlight = .readSoFar }
        try await chooses("Purple") { $0.tint = .purple }
        try await chooses("Off") { $0.highlight = .off }
        #expect(await eventually { menu.element("Green").map(AccessibilityTree.isEnabled) == false })   // there is nothing to colour
        for name in ReaderTheme.allCases.map(\.rawValue) + AdvanceMode.allCases.map(\.title) + HighlightStyle.allCases.map(\.title)
            + HighlightTint.allCases.map(\.title) + ["Font", "Preview"] {
            #expect(menu.element(name) != nil, "\(name)")
        }

        // The theme goes with the Mac's until one is picked, and the menu says so meanwhile.
        #expect(!menu.says("your Mac's light or dark"))

        state.changeReaderPlace(bookID: PreviewData.books[1].id) { $0.theme = .grey }   // one that looks otherwise
        #expect(await eventually { menu.element("Use for all books").map(AccessibilityTree.isEnabled) == true })
        press(try #require(menu.element("Use for all books")))
        #expect(await eventually { menu.says("Used for all books") && menu.element("Use for all books").map(AccessibilityTree.isEnabled) == false })
        #expect(state.readerPlace(bookID: "another").theme == .paper)
        press(try #require(menu.element("Back to the usual look")))
        #expect(state.readerPlace(bookID: Self.bookID).hasUsualLook)
        #expect(await eventually { menu.element("Use for all books").map(AccessibilityTree.isEnabled) == true })   // another look since
        #expect(await eventually { menu.says("your Mac's light or dark") })
    }

    /// Two pages in a window that is no wider are narrower than any width asks for: the choice says so instead of doing nothing.
    /// So is one page in a narrow window, where one column is what there is already.
    @Test(arguments: [(1240.0, ReaderColumns.two, AdvanceMode.pagesAtOnce, "Choose one column"), (1240, .one, .pagesAtOnce, nil),
                      (1240, .two, .scrollWithVoice, nil), (1330, .two, .pagesAtOnce, nil),
                      (640, .two, .pagesAtOnce, "Make the window wider"), (640, .one, .pagesSlide, "Make the window wider")]
              as [(CGFloat, ReaderColumns, AdvanceMode, String?)])
    func widthIsOfferedWhereItChangesSomething(_ window: CGFloat, _ columns: ReaderColumns, _ advance: AdvanceMode, _ advice: String?) async throws {
        let (state, _) = try await page { $0.changeReaderPlace(bookID: Self.bookID) { ($0.columns, $0.advance) = (columns, advance) } }
        let menu = try menu(state, pageSize: CGSize(width: window, height: 556))
        let narrow = try #require(await menu.find("Narrow"))
        #expect(AccessibilityTree.isEnabled(narrow) == (advice == nil))
        guard advance.layout == .pages else { return }
        let help = ReaderAppearancePopover.widthHelp(filling: PageGeometry.pagesFilling(CGSize(width: window, height: 556), textSize: 17, columns: columns))
        #expect(help.contains(advice ?? "How wide the text gets"))
    }

    /// The book's own pages only scroll, with the book's own leading.
    @Test func originalSaysWhatDoesNotApply() async throws {
        let (state, _) = try await page { $0.changeReaderPlace(bookID: Self.bookID) { ($0.view, $0.advance) = (.original, .pagesSlide) } }
        let menu = try menu(state)
        #expect(await eventually { menu.says("Original always scrolls. Choose Text to change it.") })
        for name in AdvanceMode.allCases.map(\.title) + ["One", "Two"] {
            #expect(!AccessibilityTree.isEnabled(try #require(menu.element(name))), "\(name)")
        }
        #expect(menu.element("Loose") == nil && menu.says("The book's own"))
        for name in ["Sepia", "Larger text", "Font", "Wide", "Box", "Green"] {
            #expect(AccessibilityTree.isEnabled(try #require(menu.element(name))), "\(name)")
        }
    }

    /// They mark the sentence, as the page does, which looks the same in three of them; in Text each has its own look.
    @Test func theHighlightsShowWhatOriginalDraws() async throws {
        let alike: [HighlightStyle] = [.marker, .readSoFar, .sentence], note = "Original marks whole sentences, Text each word."
        for view in ReaderViewMode.allCases {
            let (state, _) = try await page { $0.changeReaderPlace(bookID: Self.bookID) { ($0.view, $0.highlight) = (view, .off) } }
            let menu = try menu(state)
            var tiles: [[UInt32]] = [], previews: [[UInt32]] = []
            for style in alike {   // none is chosen: a chosen one has a ring
                tiles.append(try menu.drawing(of: try #require(await menu.find(style.title)), height: 44).colors)
            }
            #expect(menu.says(note) == (view == .original))
            for style in alike {
                state.changeReaderPlace(bookID: Self.bookID) { $0.highlight = style }
                #expect(await eventually { menu.element(style.title).map(AccessibilityTree.isSelected) == true })
                previews.append(try menu.drawing(of: try #require(menu.element("Preview"))).colors)
            }
            #expect(Set(tiles).count == (view == .original ? 1 : 3), "tiles, \(view.rawValue)")
            #expect(Set(previews).count == (view == .original ? 1 : 3), "previews, \(view.rawValue)")
        }
    }

    @Test func theChineseFontIsForChineseBooks() async throws {
        let (state, _) = try await page()
        #expect(try menu(state).element("Chinese font") == nil)
        PreviewData.openChineseBook(on: state)
        #expect(try menu(state).element("Chinese font") != nil)
        // An English book that quotes some, wherever it is in the chapter.
        var book = PreviewData.book
        #expect(!book.hasChinese(nil))
        book.title = "The Road to 桂林"
        #expect(book.hasChinese(nil))
        // It has the font to choose, and the English sample.
        let english = state.readerDocument(bookID: Self.bookID, sectionID: "s05")
        #expect(!ReaderAppearancePopover.showsChinese(book, english) && !ReaderAppearancePopover.showsChinese(book, nil))
        #expect(ReaderAppearancePopover.showsChinese(PreviewData.chineseBook, nil))
    }

    @Test func theFontsAreListedInTheirOwnFace() {
        let fonts = ReaderAppearancePopover.fonts(hasOriginal: true)
        #expect(fonts.map(\.value) == [nil] + ReaderFont.installed)
        #expect(Set(fonts.dropFirst().map(\.font)).count == ReaderFont.installed.count && fonts.first?.font == nil)
        #expect(ReaderAppearancePopover.chineseFonts.map(\.value) == ChineseFont.installed)
    }

    /// In a short window the menu is as tall as there is room, and scrolls under the preview, which shows what you choose.
    @Test func theMenuScrollsInAShortWindow() async throws {
        let (state, _) = try await page()
        let menu = try menu(state, height: 420)
        let scroll = try #require(menu.views.lazy.compactMap { $0 as? NSScrollView }.first), text = try #require(scroll.documentView)
        let preview = AccessibilityTree.frame(try #require(menu.element("Preview")))
        #expect(scroll.frame.height + preview.height < 420 && scroll.frame.height > 240, "\(scroll.frame), \(preview)")
        #expect(text.frame.height > 600)
        text.scroll(NSPoint(x: 0, y: text.isFlipped ? text.frame.maxY : 0))
        #expect(await eventually { menu.count > 0 && AccessibilityTree.frame(menu.element("Preview") ?? NSObject()) == preview })
    }
}
