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

    // MARK: A stopped service

    /// The library with the service's status is away while you read, so the page says why the chapter doesn't come, and once
    /// the service answers it is there.
    @Test(arguments: ReaderViewMode.allCases) func aChapterThatCannotBeReadSaysTheServiceIsStopped(_ view: ReaderViewMode) async throws {
        let server = StubServer(), book = offlineBook(id: "b_1", rendered: ["s01": "j_1"])
        let state = AppState(client: localClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.serviceInstalled = true
        state.books = [book]
        (state.selectedBookID, state.page, state.tab) = ("b_1", .book, .read)
        state.changeReaderPlace(bookID: "b_1") { $0.view = view }
        await server.failAll(URLError(.cannotConnectToHost))
        let tree = AccessibilityTree(ReaderView(book: book).environment(state), height: 600)
        #expect(await tree.find("Start Service") != nil)
        #expect(tree.says("Service not running") && tree.element("Contents") != nil)
        await server.recover()
        await server.on("GET /studio/books/b_1/sections/s01/reading", json: try PlaybackRoutingTests.json(PlaybackRoutingTests.reading(jobID: "j_1", starts: [0, 10, 20])))
        state.handle(.connection(.live))
        state.handle(.event(.status(PreviewData.idleStatus)))
        func isThere() -> Bool {
            guard state.readerDocument(bookID: "b_1", sectionID: "s01") != nil else { return false }
            return view == .text ? tree.says("One. Two. Six.") : tree.views.contains { $0 is BookWebView }
        }
        #expect(await eventually { isThere() })
        #expect(tree.element("Start Service") == nil)
        // A chapter that is here stays, whatever the service does.
        state.handle(.connection(.unreachable("down")))
        try await Task.sleep(for: .milliseconds(100))
        #expect(isThere() && tree.element("Start Service") == nil)
    }

    // MARK: The player's voice list

    /// The voices of a chapter read live open over the page from the player. The click that closes them neither plays from the
    /// sentence it falls on nor turns the page, as with the Aa menu.
    @Test func theClickThatClosesTheVoiceListIsNotForThePage() async throws {
        let state = PreviewData.appState(tab: .read)
        state.changeReaderPlace(bookID: Self.bookID) { $0.layout = .pages }
        await state.openReaderSection("s05", bookID: Self.bookID)
        let tree = AccessibilityTree(ReaderView(book: PreviewData.book).environment(state), height: 600)
        let host = try #require(tree.views.first)
        func reachesThePage() -> Bool {
            host.layoutSubtreeIfNeeded()
            return host.hitTest(NSPoint(x: host.bounds.midX, y: host.bounds.midY)) is PagedTextCanvas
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
