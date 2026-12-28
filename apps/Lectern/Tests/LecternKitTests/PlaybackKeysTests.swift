import AppKit
import SwiftUI
import Testing
import WebKit
@testable import LecternKit

/// Space in the Studio window, and the Playback menu.
@Suite("Playback keys")
@MainActor
struct PlaybackKeysTests {

    // MARK: When Space plays

    private func plays(text: Bool = false, handled: Bool = false, sheet: Bool = false, something: Bool = true,
                       _ modifiers: NSEvent.ModifierFlags = []) -> Bool {
        SpaceBar.plays(responderIsText: text, responderHandlesSpace: handled, hasSheet: sheet, somethingToPlay: something,
                       modifiers: modifiers)
    }

    @Test func spacePlaysUnlessSomethingElseHasAUseForIt() {
        #expect(plays())
        #expect(!plays(text: true))
        #expect(!plays(handled: true))
        #expect(!plays(sheet: true))
        #expect(!plays(something: false))
    }

    @Test func spaceWithAModifierIsNotOurs() {
        for modifier in [NSEvent.ModifierFlags.command, .option, .control, .shift] { #expect(!plays(modifier)) }
        #expect(!plays([.shift, .capsLock]))
        #expect(plays(.capsLock))
    }

    // MARK: Space in a window

    /// A window nobody sees. Its keys come as from the keyboard, and each time one would play or pause is counted.
    @MainActor private final class Keys {
        let window: CoverableWindow
        let key = SpaceKey()
        var canPlay = true
        private(set) var plays = 0

        init(_ view: some View, height: CGFloat = 400) {
            window = CoverableWindow.make(width: 1000, height: height)
            window.contentView = NSHostingView(rootView: view.frame(width: 1000, height: height))
            window.contentView?.layoutSubtreeIfNeeded()
            key.canPlay = { [unowned self] in canPlay }
            key.play = { [unowned self] in plays += 1 }
            key.move(to: window)
        }

        static func event(_ characters: String = " ", code: UInt16 = 49, in window: NSWindow, _ modifiers: NSEvent.ModifierFlags = [],
                          held: Bool = false, at time: TimeInterval = 1) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: time, windowNumber: window.windowNumber,
                             context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: held, keyCode: code)!
        }

        /// Space as the window sends it to what has the focus: how often it played or paused.
        func space(_ modifiers: NSEvent.ModifierFlags = [], held: Bool = false) -> Int {
            let before = plays
            window.sendEvent(Self.event(in: window, modifiers, held: held))
            return plays - before
        }

        /// A key as the monitor hears it, before the window: whether it was taken from what has the focus.
        func taken(_ characters: String = " ", code: UInt16 = 49, _ modifiers: NSEvent.ModifierFlags = [], held: Bool = false,
                   at time: TimeInterval) -> Bool {
            key.passOver(Self.event(characters, code: code, in: window, modifiers, held: held, at: time))
        }

        /// The first view of a kind that takes the focus.
        func focus<V: NSView>(_ type: V.Type, where fits: (V) -> Bool = { _ in true }) -> V? {
            window.contentView?.layoutSubtreeIfNeeded()
            return window.views.compactMap { $0 as? V }
                .first { $0.acceptsFirstResponder && fits($0) && window.makeFirstResponder($0) }
        }

        /// The focus on one of SwiftUI's own focusable views. AppKit knows them by a private class, made once it asks
        /// where Tab goes, a moment after the view is there.
        func focusControl() async -> Bool {
            await eventually {
                self.window.recalculateKeyViewLoop()
                self.window.selectNextKeyView(nil)
                return self.focus(NSView.self) { String(describing: type(of: $0)) == "KeyViewProxy" } != nil
            }
        }

        /// The focus on selectable text, as a click gives it. What SwiftUI has there differs: on macOS 27 a view of its own
        /// that says it is static text; on macOS 26 a text field one can't edit, over which the window lays its field editor.
        func focusSelectableText() -> Bool {
            window.contentView?.layoutSubtreeIfNeeded()
            let fields = window.views.compactMap { $0 as? NSTextField }
            guard let field = fields.first(where: { $0.isSelectable && !$0.isEditable }) else {
                return focus(NSView.self) { $0.accessibilityRole() == .staticText } != nil
            }
            field.selectText(nil)
            return window.firstResponder is NSText
        }
    }

    @Test func withNothingFocusedSpacePlays() {
        let keys = Keys(Text("Page"))
        #expect(keys.window.firstResponder === keys.window)
        #expect(keys.space() == 1)
        #expect(keys.space() == 1)
        #expect(keys.space(.shift) == 0)
        #expect(keys.space(.command) == 0)
    }

    @Test func aHeldSpaceCountsOnce() {
        let keys = Keys(Text("Page"))
        let after = Listener()
        keys.key.nextResponder = after
        #expect(keys.space() == 1)
        for _ in 0..<4 { #expect(keys.space(held: true) == 0) }
        #expect(after.keys == 0)   // no beep either
    }

    @Test func withNothingToPlaySpaceGoesOn() {
        let keys = Keys(Text("Page"))
        let after = Listener()
        keys.key.nextResponder = after
        keys.canPlay = false
        #expect(keys.space() == 0)
        #expect(after.keys == 1)
    }

    private final class Listener: NSResponder {
        var keys = 0
        override func keyDown(with event: NSEvent) { keys += 1 }
    }

    @Test(.typing) func inATextFieldSpaceIsASpace() throws {
        let keys = Keys(TextField("Find", text: .constant("")))
        _ = try #require(keys.focus(NSTextField.self))
        #expect(keys.window.firstResponder is NSText)
        #expect(keys.space() == 0)
        #expect(!keys.taken(at: 1))
        #expect((keys.window.firstResponder as? NSText)?.string == " ")
    }

    /// The choice bar, the scrubber and the covers are such views: focusable, with other keys than Space.
    @Test func aFocusedControlWithNoUseForSpaceLeavesItToThePlayer() async {
        let keys = Keys(Color.clear.focusable().onKeyPress(.leftArrow) { .handled })
        #expect(await keys.focusControl())
        #expect(keys.space() == 1)
    }

    @Test func aChaptersTickKeepsSpace() async throws {
        let state = PreviewData.appState(tab: .render)
        let book = try #require(state.selectedBook)
        let keys = Keys(ChapterPicker(book: book).environment(state), height: 600)
        #expect(await keys.focusControl())
        #expect(keys.space() == 1)   // the list, with no chapter to tick yet
        keys.window.sendEvent(Keys.event("\u{F701}", code: 125, in: keys.window, [.function, .numericPad]))
        let ticked = state.renderSelection(for: book)
        #expect(!keys.taken(at: 1))   // nor before the window
        #expect(keys.space() == 0)
        #expect(state.renderSelection(for: book) != ticked)
    }

    @Test func theLibrarysCoversLeaveSpaceToThePlayer() async {
        let state = PreviewData.appState()
        let keys = Keys(LibraryGrid(shelves: LibraryShelves.split(state.libraryRows), settings: .constant(LibraryViewSettings())).environment(state))
        #expect(await keys.focusControl())
        #expect(keys.space() == 1)
    }

    @Test func thePagesReaderTurnsThePage() {
        let turned = Locked(0)
        let canvas = PagedTextCanvas()
        let events = PagedEvents(tap: { _, _ in }, turned: {}, edge: { step in turned.withLock { $0 += step } }, top: { _ in }, pages: { _ in })
        canvas.update(PagedTextRepresentable(
            content: PagedContent(documentID: "d", segments: [], label: "", title: "", look: ReaderLook(ReaderPlace(), appScheme: .light),
                                  playable: true),
            following: false, startAtEnd: false, events: events))
        let keys = Keys(Text("Page"))
        keys.window.contentView?.addSubview(canvas)
        #expect(keys.window.makeFirstResponder(canvas))
        #expect(!keys.taken(at: 1))
        #expect(keys.space() == 0)
        #expect(turned.value == 1)
    }

    // MARK: Views that take Space for nothing

    private func sidebar() -> some View {
        List(["Home", "The Yosemite"], id: \.self, selection: .constant("Home")) { Text($0) }.listStyle(.sidebar)
    }

    /// A list keeps every key for its search by typing, so the player's key comes first; not while a search goes on.
    @Test func aFocusedListPlaysButKeepsASearchByTyping() throws {
        let keys = Keys(sidebar())
        _ = try #require(keys.focus(NSTableView.self))
        #expect(keys.taken(at: 10) && keys.plays == 1)
        #expect(keys.taken(held: true, at: 10.5) && keys.plays == 1)
        #expect(!keys.taken("t", code: 17, at: 20))
        #expect(!keys.taken(at: 20.8))
        #expect(!keys.taken("y", code: 16, at: 21.6))
        #expect(keys.taken(at: 24) && keys.plays == 2)
        #expect(!keys.taken("\u{F701}", code: 125, [.function, .numericPad], at: 30))   // ↓ moves, it doesn't search
        #expect(keys.taken(at: 30.2) && keys.plays == 3)
        #expect(!keys.taken(" ", .shift, at: 40))
        #expect(!keys.taken("t", code: 17, .command, at: 50))
        #expect(keys.taken(at: 50.2) && keys.plays == 4)
    }

    /// The key as the app gets it: the monitor hears it before the list.
    @Test func theMonitorIsThere() throws {
        let keys = Keys(sidebar())
        _ = try #require(keys.focus(NSTableView.self))
        NSApplication.shared.sendEvent(Keys.event(in: keys.window))
        #expect(keys.plays == 1)
        keys.key.move(to: nil)
        NSApplication.shared.sendEvent(Keys.event(in: keys.window))
        #expect(keys.plays == 1)
    }

    @Test func onlyViewsWithNoUseForSpaceArePassedOver() {
        #expect(SpaceBar.takesForNothing(NSTableView()))
        #expect(SpaceBar.takesForNothing(NSOutlineView()))
        #expect(SpaceBar.takesForNothing(WKWebView()))
        let text = NSTextView()
        #expect(!SpaceBar.takesForNothing(text))
        text.isEditable = false
        #expect(SpaceBar.takesForNothing(text))
        #expect(!SpaceBar.takesForNothing(NSButton()))
        #expect(!SpaceBar.takesForNothing(PagedTextCanvas()))
        #expect(!SpaceBar.takesForNothing(nil))
    }

    @Test func overTextOneCanOnlySelectSpacePlays() async throws {
        let keys = Keys(Text("Words one can select").textSelection(.enabled))
        try #require(await eventually { keys.focusSelectableText() }, "\(keys.window.outline)")
        #expect(SpaceBar.takesForNothing(keys.window.firstResponder), "\(keys.window.outline)")
        #expect(keys.taken(at: 1) && keys.plays == 1, "\(keys.window.outline)")
    }

    /// What selectable text is on macOS 26, on any macOS: a label under the window's own text view, which can't be edited.
    @Test func overASelectableLabelSpacePlays() {
        let label = NSTextField(labelWithString: "Words one can select")
        label.isSelectable = true
        let keys = Keys(Text("Page"))
        keys.window.contentView?.addSubview(label)
        #expect(keys.focusSelectableText(), "\(keys.window.outline)")
        #expect((keys.window.firstResponder as? NSText)?.isEditable == false)
        #expect(keys.taken(at: 1) && keys.plays == 1)
    }

    // MARK: Over the window, and other windows

    @Test func underASheetSpaceIsNotOurs() {
        let keys = Keys(Text("Page"))
        keys.window.sheetOver = CoverableWindow.make()
        #expect(keys.space() == 0)
        keys.window.sheetOver = nil
        #expect(keys.space() == 1)
    }

    /// A popover hands the keys it has no use for to the window under it; and while it shows, that window's are not ours.
    @Test func underAPopoverSpaceIsNotOurs() {
        let keys = Keys(Text("Page"))
        let popover = PopoverWindow()
        popover.nextResponder = keys.window
        popover.sendEvent(Keys.event(in: popover))
        #expect(!keys.key.passOver(Keys.event(in: popover)))
        #expect(keys.plays == 0)
        popover.shows = true
        keys.window.over = [popover]
        #expect(keys.space() == 0)
        popover.shows = false
        #expect(keys.space() == 1)
    }

    /// In full screen AppKit moves the toolbar into a window of its own, over the window's: visible, and it can have the
    /// keys, but it is a part of the window and hides nothing.
    @Test func inFullScreenSpaceStillPlays() throws {
        let keys = Keys(sidebar())
        let toolbar = CoverableWindow.make()
        toolbar.shows = true
        keys.window.over = [toolbar]
        #expect(toolbar.isVisible && toolbar.canBecomeKey)
        #expect(!SpaceBar.isCovered(keys.window))
        #expect(keys.window.makeFirstResponder(keys.window) && keys.space() == 1)
        _ = try #require(keys.focus(NSTableView.self))
        #expect(keys.taken(at: 1) && keys.plays == 2)
    }

    /// How a popover is told from that toolbar. Both are private to AppKit, so an update may change them.
    @Test func ofAppKitsWindowsThePopoversIsAPanel() throws {
        #expect(try #require(NSClassFromString("_NSPopoverWindow")) is NSPanel.Type)
        let toolbar: AnyClass = try #require(NSClassFromString("NSToolbarFullScreenWindow"))
        #expect(toolbar is NSWindow.Type && !(toolbar is NSPanel.Type))
    }

    @Test func leavingTheWindowGivesItsKeysBack() {
        let keys = Keys(Text("Page"))
        let after = keys.key.nextResponder
        #expect(keys.window.nextResponder === keys.key)
        keys.key.move(to: nil)
        #expect(keys.window.nextResponder === after)
        #expect(keys.key.nextResponder == nil)
        #expect(keys.space() == 0)
    }

    /// AppKit puts a window's controller there after the view arrives.
    @Test func putOutOfTheChainItComesBackWithTheWindow() {
        let keys = Keys(Text("Page"))
        let controller = Listener()
        keys.window.nextResponder = controller
        #expect(keys.space() == 0)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: keys.window)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: keys.window)
        #expect(keys.space() == 1)
        #expect(keys.window.nextResponder === keys.key && keys.key.nextResponder === controller)
    }

    /// What the Studio window has in its background: it pauses what plays, and goes with the window's content.
    @Test func theViewInTheWindowPausesWhatPlays() async {
        let state = PreviewData.appState()
        await state.playChapter(bookID: PreviewData.bookID, sectionID: "s05", title: "")
        let window = CoverableWindow.make()
        window.contentView = NSHostingView(rootView: Text("Page").background { SpacePlays() }.environment(state))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(window.nextResponder is SpaceKey)
        window.sendEvent(Keys.event(in: window))
        #expect(await eventually { !state.player.isPlaying })
        window.contentView = NSView()
        #expect(!(window.nextResponder is SpaceKey))
    }

    // MARK: The player's button

    /// With nothing loaded, on the Read page, the key starts the page's chapter, as the button there does.
    @Test func withNothingLoadedThePagesChapterPlays() async {
        let state = PreviewData.appState(tab: .read)
        await state.loadReader(bookID: PreviewData.bookID, sectionID: "s05")
        #expect(state.nowPlaying == nil && state.offeredPage?.sectionID == "s05")
        #expect(state.hasSomethingToPlay)
        await state.playOrPause()
        #expect(state.player.item == .chapter(bookID: PreviewData.bookID, sectionID: "s05") && state.player.isPlaying)
        #expect(state.offeredPage == nil)
        await state.playOrPause()
        #expect(!state.player.isPlaying)
    }

    @Test func awayFromTheReadPageThereIsNothingToPlay() async {
        let state = PreviewData.appState(tab: .tune)
        #expect(state.offeredPage == nil && !state.hasSomethingToPlay)
        await state.playOrPause()
        #expect(state.player.item == nil)
    }
}
