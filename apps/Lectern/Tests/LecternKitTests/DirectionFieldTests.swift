import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// What the direction was set to, and how often the window's default button was pressed.
@MainActor
private final class Writes {
    var all: [String] = []
    var presses = 0
}

/// The style controls as in the Add to Queue sheet: in a scroll view, over a default button.
private struct Sheet: View {
    var writes: Writes
    @State var settings: StyleSettings

    var body: some View {
        VStack {
            ScrollView {
                StyleControls(settings: Binding(get: { settings },
                                                set: { settings = $0; writes.all.append($0.direction) }),
                              voices: [], palette: nil, showsAdvanced: false, advancedExpanded: .constant(false))
                    .padding(14)
            }
            Button("Add to Queue") { writes.presses += 1 }.keyboardShortcut(.defaultAction)
        }
    }
}

@Suite @MainActor struct DirectionFieldTests {
    private func sheet(_ direction: String) -> (TypingWindow, Writes) {
        var settings = StyleSettings.defaults(voice: "drama3-narrator")
        settings.direction = direction
        let writes = Writes()
        return (TypingWindow(Sheet(writes: writes, settings: settings)), writes)
    }

    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private func field(_ window: TypingWindow) throws -> NSTextField {
        try #require(views(window.window.contentView!).compactMap { $0 as? NSTextField }.first { $0.acceptsFirstResponder })
    }

    /// The focus in the direction, the cursor after its last character.
    private func edit(_ window: TypingWindow) async throws -> NSTextView {
        try #require(await window.edit())
        let editor = try #require(window.editor as? NSTextView)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        return editor
    }

    /// Return as AppKit sends it: offered as a key equivalent first, then as a key.
    private func pressReturn(_ window: TypingWindow, _ modifiers: NSEvent.ModifierFlags = []) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.window.windowNumber, context: nil, characters: "\r",
                                                  charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        if !window.window.performKeyEquivalent(with: event) { window.window.sendEvent(event) }
        window.settle()
    }

    @Test func eachChangeIsWrittenAndSpaceIsTyped() async throws {
        let (window, writes) = sheet("Calm")
        _ = try await edit(window)
        window.type(", a")
        #expect(writes.all.suffix(3) == ["Calm,", "Calm, ", "Calm, a"])
    }

    @Test(arguments: [NSEvent.ModifierFlags(), .shift, .option])
    func returnIsANewLineNotTheDefaultButton(modifiers: NSEvent.ModifierFlags) async throws {
        let (window, writes) = sheet("Calm")
        _ = try await edit(window)
        try pressReturn(window, modifiers)
        window.type("z")
        #expect(writes.all.last == "Calm\nz")
        #expect(writes.presses == 0)
    }

    @Test func outsideTheFieldReturnPressesTheDefaultButton() async throws {
        let (window, writes) = sheet("Calm")
        _ = try await edit(window)
        window.leave()
        try pressReturn(window)
        #expect(writes.presses == 1)
    }

    @Test func returnWhileAnInputMethodIsComposingOnlyEndsTheComposing() async throws {
        let (window, writes) = sheet("Calm ")
        let editor = try await edit(window)
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: editor.selectedRange())
        try #require(editor.hasMarkedText())
        try pressReturn(window)
        #expect(!editor.hasMarkedText())
        #expect(editor.string == "Calm ni")
        #expect(writes.presses == 0)
    }

    @Test func aClickInTheBoxBesideTheTextPutsTheCursorAfterIt() async throws {
        let (window, writes) = sheet("Calm")
        let field = try field(window)
        // In the box's padding, left of the field.
        let point = field.convert(NSPoint(x: -4, y: field.bounds.midY), to: nil)
        // A window nobody sees gets no mouse events of its own, so the click goes to what AppKit finds there.
        let target = try #require(window.window.contentView?.hitTest(point))
        target.mouseDown(with: try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        // No waiting from here on: another test's window could take the focus.
        window.settle()
        try #require(window.editor?.selectedRange == NSRange(location: 4, length: 0))
        window.type("!")
        #expect(writes.all.last == "Calm!")
    }

    @Test func alongDirectionGrowsTheBox() throws {
        let short = try field(sheet("Calm").0).frame.height
        let long = try field(sheet(String(repeating: "Slow down at the river, then settle. ", count: 30)).0).frame.height
        #expect((60...70).contains(short))
        #expect(long > 200)
    }

    @Test func voiceOverReadsItsLabel() async throws {
        let tree = AccessibilityTree(Sheet(writes: Writes(), settings: .defaults(voice: "drama3-narrator")), width: 320, height: 500)
        #expect(await tree.find("Your direction") != nil)
        let prompt = try field(sheet("").0).placeholderString ?? ""
        #expect(prompt.hasPrefix("e.g. Calm and unhurried"))
    }

    @Test func halfTypedTextStaysWithItsBook() async throws {
        let state = PreviewData.appState()
        var other = PreviewData.book
        other.id = "other"
        state.takes[other.id] = []   // read, so its style is known and its controls are on
        let shown = Shown(book: PreviewData.book)
        let window = TypingWindow(Switching(shown: shown).environment(state))
        let before = state.tuneDraft(other.id).direction
        _ = try await edit(window)
        window.type(" zz")
        #expect(state.tuneDraft(PreviewData.book.id).direction.hasSuffix(" zz"))
        shown.book = other
        window.settle()
        window.type("q")
        #expect(state.tuneDraft(other.id).direction == before)
        #expect(try field(window).stringValue == before)
    }
}

@MainActor @Observable
private final class Shown {
    var book: Book
    init(book: Book) { self.book = book }
}

private struct Switching: View {
    var shown: Shown
    var body: some View { InspectorView(book: shown.book) }
}
