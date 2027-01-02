import SwiftUI
import Testing
@testable import LecternKit

/// The Read page beside the rest of the Studio: a voice's sample on the Voices page, a service that is stopped, and the keys
/// of all pages.
@Suite("The Read page and the rest")
@MainActor
struct ReaderAndTheRestTests {
    private typealias Word = ScrollPage.Word
    private static let bookID = PreviewData.bookID

    private func press(_ element: NSObject?) throws {
        try #require(element).perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    // MARK: A voice's sample

    /// What ends a chapter that plays while you are on another page.
    enum Ending: CaseIterable { case sample, take, stop }

    private static func end(_ state: AppState, _ ending: Ending) async throws {
        switch ending {
        case .sample: await state.playSample(voice: try #require(state.voiceLibrary?.voices.first), language: .english)
        case .take: await state.play(take: try #require(state.takes(for: bookID).first), selects: false)
        case .stop: state.stopPlayback()
        }
    }

    /// Listened to from the Voices page, the chapter goes on without the Read page. A sample there ends it, and back on Read
    /// you are where the voice was, not where you left the page.
    @Test(arguments: Ending.allCases) func whatEndsAChapterElsewhereKeepsItsPlace(_ ending: Ending) async throws {
        let page = try await ScrollPage(still: true) { start in
            start.state.rememberReaderParagraph("s05.p001", bookID: Self.bookID)
            await start.reads(Word(segment: 1, word: 0), autoplay: true)
            start.state.goVoices()
            start.state.player.seek(to: start.document.segments[6].words[200].t0)
            try? await Self.end(start.state, ending)
            await start.state.open(bookID: Self.bookID, tab: .read)
        }
        let state = page.state, book = PreviewData.book, section = try #require(state.readerSection(of: book))
        #expect(state.readerCursor(for: page.document) == nil && !state.isReadAloud(page.document))
        #expect(!state.offersBackToPlaying(over: section, in: book))   // the voice isn't in the book
        #expect(try await page.opens { try page.top().segment == 6 })
        if ending == .stop { await state.playOrPause() } else { try press(await page.tree.find("Play this chapter")) }
        #expect(await eventually { state.readerCursor(for: page.document)?.sentence == SentenceRef(segment: 6, sentence: 0) })
        // The page goes with it again, and once you scroll away offers the way back.
        #expect(state.player.isPlaying && state.readerFollow.isFollowing && page.tree.element("Back to playing") == nil)
        let far = Word(segment: 1, word: 450)
        page.voice(at: far)
        #expect(try await page.settles { try page.shows(far) })
        state.readerFollow.userScrolled()
        #expect(await page.tree.find("Back to playing") != nil)
    }

    /// Your place stays yours: scrolled away from the voice, on another chapter, or on the Read page, which keeps it itself.
    @Test(arguments: ["scrolled away", "another chapter", "on Read"]) func aSampleLeavesAPlaceOfYourOwn(_ how: String) async throws {
        let state = PreviewData.appState(tab: .read)
        state.studioOpened()
        await state.open(bookID: Self.bookID, tab: .read)
        await state.openReaderSection("s05", bookID: Self.bookID)
        let document = try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s05"))
        await state.playReader(document, at: document.segments[6].startS + 1)
        let place = how == "another chapter" ? "s03.p001" : "s05.p002"
        if how == "another chapter" { await state.openReaderSection("s03", bookID: Self.bookID) }
        if how == "scrolled away" { state.readerFollow.userScrolled() }
        state.rememberReaderParagraph(place, bookID: Self.bookID)
        if how != "on Read" { state.goVoices() }
        try await Self.end(state, .sample)
        #expect(state.readerMemory.paragraph(bookID: Self.bookID) == place)
    }

    /// A render you only listen to for a moment, from a list, is no reading: the line you were at in that chapter stays.
    @Test(arguments: ["✕", "Pause", "another chapter", "a take", "a sample"]) func aChapterPlayedFromAListLeavesYourPlace(_ how: String) async throws {
        let state = PreviewData.appState(tab: .read)
        state.studioOpened()
        await state.open(bookID: Self.bookID, tab: .read)
        await state.openReaderSection("s05", bookID: Self.bookID)
        let line = ReaderSpot(paragraphID: "s05.p004", fraction: 0.4)
        state.readerMemory.saveSpot(line, bookID: Self.bookID)
        state.tab = .chapters
        await state.toggleChapter(bookID: Self.bookID, sectionID: "s05", title: "Snow-Storms")
        #expect(state.player.item == .chapter(bookID: Self.bookID, sectionID: "s05") && state.player.isPlaying)
        state.player.seek(to: 4)
        switch how {
        case "Pause": await state.toggleChapter(bookID: Self.bookID, sectionID: "s05", title: "Snow-Storms")
        case "another chapter": await state.toggleChapter(bookID: Self.bookID, sectionID: "s03", title: "The Approach to the Valley")
        case "a take": try await Self.end(state, .take)
        case "a sample": try await Self.end(state, .sample)
        default: try await Self.end(state, .stop)
        }
        #expect(state.readerMemory.opening(bookID: Self.bookID, sectionID: "s05") == line)
        #expect(state.readerMemory.paragraph(bookID: Self.bookID) == "s05.p004")
    }

    /// The window's content: the Read page is there only while it is the page.
    private struct Pages: View {
        @Environment(AppState.self) private var state
        var body: some View { if state.showsReadPage, let book = state.selectedBook { ReaderView(book: book) } else { Text("Another page") } }
    }

    /// The demo's book at chapter 3, paragraph 4 on the Read page, with a text of its own for the chapter after it.
    private static func atParagraphFour(tab: StudioTab) async throws -> (state: AppState, document: ReaderDocument) {
        let state = PreviewData.appState(tab: tab)
        state.studioOpened()
        await state.open(bookID: bookID, tab: tab)
        await state.openReaderSection("s05", bookID: bookID)
        state.rememberReaderParagraph("s05.p004", bookID: bookID)
        let paragraphs = (1...3).map { SectionParagraph(id: "s06.p00\($0)", kind: .text, text: "One sentence. Two sentences.") }
        let segments = PreviewData.readerSegments(title: "Chapter 4.", sectionID: "s06", paragraphs: paragraphs, words: true)
        state.readings[AppState.readingKey(bookID, "s06")] = SectionReading(
            sectionId: "s06", rendered: true, audio: ReadingAudio(file: "/tmp/04.m4a", durationS: 60), timing: .words, segments: segments)
        return (state, try #require(state.readerDocument(bookID: bookID, sectionID: "s05")))
    }

    /// Started from a list, but then the Read page went along with the voice: you read it like one started there, and so you do
    /// the chapters it goes on to. `opening`: how the Read page came to show it.
    @Test(arguments: [("Read opened later", "✕"), ("Read opened later", "Pause"), ("Read open before", "quit"),
                      ("the window opened at it", "✕"), ("Read opened later", "the next chapter"),
                      ("Read opened later, in Pages", "✕"), ("Read opened later, in Original", "✕")])
    func aListedChapterReadAlongKeepsItsPlace(opening: String, _ how: String) async throws {
        let (state, document) = try await Self.atParagraphFour(tab: opening.hasPrefix("Read opened later") ? .chapters : .read)
        if opening.hasSuffix("Pages") { state.changeReaderPlace(bookID: Self.bookID) { $0.layout = .pages } }
        if opening.hasSuffix("Original") { state.changeReaderPlace(bookID: Self.bookID) { $0.view = .original } }
        func list() async { await state.playChapter(bookID: Self.bookID, sectionID: "s05", title: "Snow-Storms") }
        let tree: AccessibilityTree
        switch opening {
        case "Read open before":   // read there already, and then started again from the menu bar's panel
            tree = AccessibilityTree(Pages().environment(state), height: 600)
            await state.playReader(document, at: 0)
            #expect(await tree.find("Contents") != nil)
            await list()
        case "the window opened at it":
            state.studioClosed()
            await list()
            await state.showPlayingInStudio {}
            tree = AccessibilityTree(Pages().environment(state), height: 600)
            state.studioOpened()
        default:
            tree = AccessibilityTree(Pages().environment(state), height: 600)
            await list()
            state.tab = .read
        }
        state.player.seek(to: document.segments[2].startS + 1)
        #expect(await eventually {
            if opening.hasSuffix("Original") { return Self.web(tree) != nil }
            _ = tree.views   // lays the page out
            return state.readerMemory.paragraph(bookID: Self.bookID) == "s05.p002"
        })
        state.goLibrary()
        #expect(await eventually { tree.says("Another page") })
        state.player.seek(to: document.segments[6].startS + 1)
        switch how {
        case "Pause": await state.playOrPause()
        case "quit": state.keepPlaceOfVoice()   // what the app does then
        case "the next chapter":
            await state.continueReading(after: try #require(document.item))
            let next = try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s06"))
            #expect(state.player.item == next.item && state.readerPlace(bookID: Self.bookID).sectionID == "s06")
            state.player.seek(to: next.segments[2].startS + 0.1)
            state.stopPlayback()
        default: state.stopPlayback()
        }
        #expect(state.readerMemory.paragraph(bookID: Self.bookID) == (how == "the next chapter" ? "s06.p002" : "s05.p006"))
    }

    /// Only listened to, it leaves your place alone in the chapters it goes on to as well: the Read page stays where you were,
    /// and offers the way to the voice.
    @Test(arguments: ["chapter's end", "next", "into the chapter you read"]) func aListedChapterThatGoesOnLeavesYourPlace(_ how: String) async throws {
        let (state, document) = try await Self.atParagraphFour(tab: .read)
        let yours = how == "into the chapter you read" ? "s06" : "s05"
        if yours == "s06" {   // read there with the voice, and then on without it
            await state.openReaderSection("s06", bookID: Self.bookID)
            await state.playReader(try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s06")), at: 0)
            state.stopPlayback()
        }
        let line = ReaderSpot(paragraphID: "\(yours).p003", fraction: 0.4)
        state.readerMemory.saveSpot(line, bookID: Self.bookID)
        state.tab = .chapters
        await state.toggleChapter(bookID: Self.bookID, sectionID: "s05", title: "Snow-Storms")
        if how == "next" { await state.playNeighbor(1) } else { await state.continueReading(after: try #require(document.item)) }
        #expect(state.player.item == .chapter(bookID: Self.bookID, sectionID: "s06") && state.player.isPlaying)
        let section = try #require(state.readerSection(of: PreviewData.book))
        #expect(section.id == yours && state.offersBackToPlaying(over: section, in: PreviewData.book) == (yours == "s05"))
        state.player.seek(to: 1)
        state.stopPlayback()
        #expect(state.readerPlace(bookID: Self.bookID).sectionID == yours)
        #expect(state.readerMemory.opening(bookID: Self.bookID, sectionID: yours) == line)
    }

    /// The window was closed on Read. Opened again it shows that page for a moment, before Home: that is no reading either.
    @Test func openingTheWindowLeavesYourPlace() async throws {
        let (state, document) = try await Self.atParagraphFour(tab: .read)
        state.studioClosed()
        await state.toggleChapter(bookID: Self.bookID, sectionID: "s05", title: "Snow-Storms")
        let tree = AccessibilityTree(Pages().environment(state), height: 600)
        state.studioOpened()
        #expect(await eventually { tree.says("Another page") })
        state.player.seek(to: document.segments[6].startS + 1)
        state.stopPlayback()
        #expect(state.readerMemory.paragraph(bookID: Self.bookID) == "s05.p004")
    }

    /// The Read page can't keep your place when it isn't there, or nobody sees it (it stands still then): another page shows, or
    /// the window was closed on it, minimized or covered, and you listen from the menu bar.
    @Test(arguments: ["another page", "closed", "out of sight"], ["a sample", "Pause", "quit"])
    func thePlaceIsKeptWithoutTheReadPage(_ left: String, _ how: String) async throws {
        let state = PreviewData.appState(tab: .read)
        state.studioOpened()
        await state.open(bookID: Self.bookID, tab: .read)
        await state.openReaderSection("s05", bookID: Self.bookID)
        let document = try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s05"))
        await state.playReader(document, at: 0)
        state.rememberReaderParagraph("s05.p001", bookID: Self.bookID)
        let window = CoverableWindow()   // not on the screen: macOS says so, as of a minimized one
        switch left {
        case "closed": state.studioClosed()
        case "out of sight": state.studioWindow = window
        default: state.goLibrary()
        }
        state.player.seek(to: document.segments[6].startS + 1)
        switch how {
        case "Pause": await state.playOrPause()
        case "quit": state.keepPlaceOfVoice()   // what the app does then
        default: try await Self.end(state, .sample)
        }
        #expect(state.readerMemory.paragraph(bookID: Self.bookID) == "s05.p006")
    }

    /// In sight, the page itself knows your line, and nothing else writes over it.
    @Test func aPageInSightKeepsItsOwnPlace() async throws {
        let (state, document) = try await Self.atParagraphFour(tab: .read)
        let window = CoverableWindow()
        window.shows = true
        state.studioWindow = window
        await state.playReader(document, at: document.segments[6].startS + 1)
        await state.playOrPause()
        #expect(state.readerMemory.paragraph(bookID: Self.bookID) == "s05.p004")
    }

    /// Read live, too.
    @Test func aSampleKeepsThePlaceOfAChapterReadLive() async throws {
        let state = PreviewData.appState(tab: .read)
        await state.openReaderSection("s09", bookID: Self.bookID)
        let document = try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s09"))
        await state.playLive(document, from: SentenceRef(segment: 2, sentence: 1))
        state.goVoices()
        try await Self.end(state, .sample)
        #expect(state.live == nil && state.readerMemory.paragraph(bookID: Self.bookID) == "s09.p002")
    }

    // MARK: A stopped service, or one that refuses

    private static let readingPath = "GET /studio/books/b_1/sections/s01/reading", pagePath = "GET /studio/books/b_1/pages/s01"
    private static let refusal = "The service rejected the API key (~/Library/Application Support/lectern/api.token)."

    /// The Read page of a book whose service is a stub, at a chapter that isn't loaded yet.
    private static func readPage(_ view: ReaderViewMode, _ server: StubServer) -> (state: AppState, tree: () -> AccessibilityTree) {
        let book = offlineBook(id: "b_1", rendered: ["s01": "j_1"])
        let state = AppState(client: localClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.serviceInstalled = true
        state.books = [book]
        (state.selectedBookID, state.page, state.tab) = ("b_1", .book, .read)
        state.changeReaderPlace(bookID: "b_1") { $0.view = view }
        return (state, { AccessibilityTree(ReaderView(book: book).environment(state), height: 600) })
    }

    private static func answers(_ server: StubServer) async throws {
        await server.recover()
        await server.on(readingPath, json: try PlaybackRoutingTests.json(PlaybackRoutingTests.reading(jobID: "j_1", starts: [0, 10, 20])))
        await server.on(pagePath, bytes: Data(#"<html><body><p data-pid="s01.p001">One.</p></body></html>"#.utf8), contentType: "text/html")
    }

    private static func web(_ tree: AccessibilityTree) -> BookWebView? { tree.views.lazy.compactMap { $0 as? BookWebView }.first }

    /// The library with the service's status is away while you read, so the page says why the chapter doesn't come, and once
    /// the service answers it is there.
    @Test(arguments: ReaderViewMode.allCases, [false, true])
    func aChapterThatCannotBeReadSaysWhy(_ view: ReaderViewMode, isRefused: Bool) async throws {
        let server = StubServer(), (state, open) = Self.readPage(view, server)
        if isRefused {
            for path in [Self.readingPath, "GET /studio/books/b_1/sections/s01", Self.pagePath] { await server.on(path, status: 401, json: "{}") }
            state.handle(.connection(.live))
            state.handle(.problem(Self.refusal))   // so its status is
        } else {
            await server.failAll(URLError(.cannotConnectToHost))
        }
        let tree = open(), button = isRefused ? "Restart Service" : "Start Service"
        #expect(await tree.find(button) != nil)
        #expect(tree.says(isRefused ? Self.refusal : "Service not running") && tree.element("Contents") != nil)
        for control in tree.controls where [button, "Open Log"].contains(control.label) { #expect(control.size.height >= 28) }
        try await Self.answers(server)
        state.handle(.connection(.live))
        state.handle(.event(.status(PreviewData.idleStatus)))
        func isThere() -> Bool {
            guard state.readerDocument(bookID: "b_1", sectionID: "s01") != nil else { return false }
            return view == .text ? tree.says("One. Two. Six.") : Self.web(tree) != nil
        }
        #expect(await eventually { isThere() })
        #expect(tree.element(button) == nil)
        // A chapter that is here stays, whatever the service does.
        state.handle(isRefused ? .problem(Self.refusal) : .connection(.unreachable("down")))
        try await Task.sleep(for: .milliseconds(100))
        #expect(isThere() && tree.element(button) == nil)
    }

    /// The chapter's text is there, but the book's own page can't be had: Original says why in its place, not in a banner, and
    /// asks for it again once the service answers.
    @Test(arguments: [false, true]) func theBooksOwnPageComesWithTheService(isRefused: Bool) async throws {
        let server = StubServer(), (state, open) = Self.readPage(.text, server)
        try await Self.answers(server)
        state.handle(.connection(.live))
        let tree = open()
        #expect(await eventually { tree.says("One. Two. Six.") })
        if isRefused { await server.on(Self.pagePath, status: 401, json: "{}") } else { await server.failAll(URLError(.cannotConnectToHost)) }
        state.changeReaderPlace(bookID: "b_1") { $0.view = .original }
        if isRefused {
            #expect(await tree.find("Try again") != nil && tree.says(Self.refusal))
            state.handle(.problem(Self.refusal))   // the app hears of it, too
        }
        #expect(await tree.find(isRefused ? "Restart Service" : "Start Service") != nil)
        #expect(state.connection.isReachable == isRefused && (state.alert ?? Self.refusal) == Self.refusal)
        #expect(await server.calls(Self.pagePath) == 1)
        try await Self.answers(server)
        state.handle(.event(.status(PreviewData.idleStatus)))
        #expect(await eventually { Self.web(tree)?.isLoadingPage == false })
        #expect(await server.calls(Self.pagePath) == 2 && tree.element("Start Service", "Restart Service", "Try again") == nil)
        // It stays, whatever the service does.
        let web = Self.web(tree)
        state.handle(.connection(.unreachable("down")))
        state.handle(.event(.status(PreviewData.idleStatus)))
        try await Task.sleep(for: .milliseconds(100))
        #expect(await server.calls(Self.pagePath) == 2)
        #expect(web != nil && Self.web(tree) === web)
    }

    /// The service is fine, only this page fails: you can ask again.
    @Test func aPageThatFailedIsAskedForAgain() async throws {
        let server = StubServer(), (state, open) = Self.readPage(.original, server)
        try await Self.answers(server)
        await server.on(Self.pagePath, status: 500, json: #"{"error":{"message":"The book's file can't be read."}}"#)
        state.handle(.connection(.live))
        let tree = open()
        #expect(await tree.find("Try again") != nil)
        #expect(tree.says("The original page couldn't be loaded"))
        #expect(await eventually { tree.says("The book's file can't be read. You can read the chapter in Text meanwhile.") })
        try await Self.answers(server)
        try press(tree.element("Try again"))
        #expect(await eventually { Self.web(tree)?.isLoadingPage == false })
    }

    /// The Studio goes while you read a downloaded book on another Mac: the page comes from what is stored.
    @Test func theBooksOwnPageComesFromTheStore() async throws {
        let server = StubServer(), (state, _) = try offlineAppState(server)
        state.books = [offlineBook(rendered: ["s01": "j_1", "s02": "j_1"])]
        (state.selectedBookID, state.page, state.tab) = ("b_off1", .book, .read)
        await server.on("GET /studio/books/b_off1/sections/s01/reading", json: try PlaybackRoutingTests.json(offlineReading("s01", jobID: "j_1")))
        state.handle(.connection(.live))
        let tree = AccessibilityTree(ReaderView(book: try #require(state.selectedBook)).environment(state), height: 600)
        #expect(await eventually { tree.says("Hello there.") })
        await server.failAll(URLError(.cannotConnectToHost))   // nobody has noticed yet
        state.changeReaderPlace(bookID: "b_off1") { $0.view = .original }
        #expect(await eventually { state.isOffline && Self.web(tree)?.isLoadingPage == false })
        #expect(await server.calls("GET /studio/books/b_off1/pages/s01") == 1)   // online it asked the Studio
    }

    // MARK: The player's voice list

    /// The voices of a chapter read live open over the page from the player. The click that closes them neither plays from the
    /// sentence it falls on nor turns the page, as with the Aa menu.
    @Test(arguments: [(ReaderLayout.pages, ReaderViewMode.text), (.scroll, .text), (.scroll, .original)])
    func theClickThatClosesTheVoiceListIsNotForThePage(_ layout: ReaderLayout, _ view: ReaderViewMode) async throws {
        let state = PreviewData.appState(tab: .read)
        state.changeReaderPlace(bookID: Self.bookID) { ($0.layout, $0.view) = (layout, view) }
        await state.openReaderSection("s05", bookID: Self.bookID)
        let tree = AccessibilityTree(ReaderView(book: PreviewData.book).environment(state), height: 600)
        let host = try #require(tree.views.first)
        func reachesThePage() -> Bool {
            host.layoutSubtreeIfNeeded()
            let hit = host.hitTest(NSPoint(x: host.bounds.midX, y: host.bounds.midY))
            if view == .original { return Self.web(tree).map { hit?.isDescendant(of: $0) == true } ?? false }
            return layout == .pages ? hit is PagedTextCanvas : hit?.enclosingScrollView != nil
        }
        #expect(await eventually { reachesThePage() })
        state.choosingLiveVoice = LiveVoiceChoice(bookID: Self.bookID)
        #expect(await eventually { !reachesThePage() })
        state.choosingLiveVoice = nil   // the list closes as the click comes
        #expect(!reachesThePage())
        #expect(await eventually { reachesThePage() })
    }

    // MARK: Keys

    /// The menus of the Studio window and the buttons with a key of their own there: no key does two things.
    @Test func noKeyIsUsedTwice() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/LecternKit/Studio").standardized
        var keys = PlaybackCommand.allCases.map { "\($0.shortcut.modifiers.rawValue) \($0.shortcut.key.character)" }
        for i in StudioTab.allCases.indices { keys.append("\(EventModifiers.command.rawValue) \(i + 1)") }
        let written = #/\.keyboardShortcut\("(.)", modifiers: (\.command|\[\.command, \.shift\])\)/#
        for file in ["StudioCommands.swift", "StudioWindow.swift", "ReaderView.swift"] {
            let text = try String(contentsOf: sources.appending(path: file), encoding: .utf8)
            let found = text.matches(of: written)
            #expect(found.count + text.components(separatedBy: "KeyEquivalent(").count - 1 == text.components(separatedBy: ".keyboardShortcut(").count - 1,
                    "\(file) writes a key in another way")
            keys += found.map { match in
                let modifiers: EventModifiers = match.output.2 == ".command" ? .command : [.command, .shift]
                return "\(modifiers.rawValue) \(match.output.1)"
            }
        }
        #expect(keys.count >= 25)
        #expect(Dictionary(grouping: keys, by: \.self).filter { $1.count > 1 }.keys.sorted() == [])
    }

    /// The keys of the Read page do nothing on the others, whichever tab the book is on underneath.
    @Test func theReadPagesKeysAreForTheReadPage() async throws {
        let state = PreviewData.appState(tab: .read)
        await state.openReaderSection("s05", bookID: Self.bookID)
        func isOn(_ on: Bool, _ page: Comment) {
            #expect(state.showsReadPage == on && state.canChangeReaderSize(1) == on && state.canChangeReaderSize(-1) == on, page)
            #expect(state.canGoToReaderChapter(1) == on && state.canGoToReaderChapter(-1) == on, page)
            #expect((state.offeredPage != nil) == on, page)   // Space starts its chapter
        }
        isOn(true, "Read")
        for page in [StudioPage.home, .rendering, .voices, .library] {
            state.page = page
            isOn(false, "\(page)")
        }
        state.page = .book
        for tab in StudioTab.allCases {
            state.tab = tab
            isOn(tab == .read, "\(tab)")
        }
    }
}
