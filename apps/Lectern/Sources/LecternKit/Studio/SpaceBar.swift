import AppKit
import SwiftUI
import WebKit

/// Space plays and pauses in the Studio window, unless something else there has a use for it.
enum SpaceBar {
    static func plays(responderIsText: Bool, responderHandlesSpace: Bool, hasSheet: Bool, somethingToPlay: Bool,
                      modifiers: NSEvent.ModifierFlags) -> Bool {
        !responderIsText && !responderHandlesSpace && !hasSheet && somethingToPlay
            && modifiers.isDisjoint(with: [.command, .option, .control, .shift])
    }

    static func isSpace(_ event: NSEvent) -> Bool { event.keyCode == 49 }

    /// Views that keep Space without doing anything a reader would miss: a list (for its search by typing), a web page
    /// (scrolls), text that can be selected but not edited. The sidebar's list has the focus when the window opens.
    @MainActor static func takesForNothing(_ responder: NSResponder?) -> Bool {
        switch responder {
        // `.textSelection(.enabled)`: on macOS 26 a label under the window's own text view, which can't be edited then; on
        // later ones a private view of SwiftUI's, which says what it is.
        case let text as NSText: !text.isEditable
        case is PagedTextCanvas: false   // turns its page
        case is NSTableView, is WKWebView: true
        case let view as NSView: view.accessibilityRole() == .staticText
        default: false
        }
    }

    /// Where Space is a space.
    @MainActor static func isTyping(in responder: NSResponder?) -> Bool { (responder as? NSText)?.isEditable == true }

    /// Something over a window that Space is meant for, or that hides what it would do: a sheet, an alert, a popover. A
    /// popover's window is a panel; in full screen the toolbar has a window of its own over it too, a plain one.
    @MainActor static func isCovered(_ window: NSWindow) -> Bool {
        window.attachedSheet != nil || window.childWindows?.contains { $0 is NSPanel && $0.isVisible && $0.canBecomeKey } == true
    }
}

/// Plays and pauses with Space in one window. It stands behind the window in the responder chain, so it gets the Space
/// that nothing focused took: no guessing which control wants it. Only the views that take it for nothing
/// (`SpaceBar.takesForNothing`) are asked before them, by a monitor.
final class SpaceKey: NSResponder {
    var canPlay: () -> Bool = { false }
    var play: () -> Void = {}

    private weak var window: NSWindow?
    private var monitor: Any?
    private var becameKey: (any NSObjectProtocol)?
    /// When a letter was last typed in a list: a Space soon after is part of what it searches for.
    private var typed: TimeInterval?
    /// A list forgets what was typed after about this long.
    private static let search: TimeInterval = 1

    /// Takes its place in a window; nil when the view that brought it leaves (the window doesn't keep it alive).
    func move(to window: NSWindow?) {
        guard window !== self.window else { return }
        leave()
        guard let window else { return }
        self.window = window
        join(window)
        // A window's controller may take the place after the view arrives.
        becameKey = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window,
                                                           queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, let window = self.window { self.join(window) } }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.passOver(event) == true } ? nil : event
        }
    }

    isolated deinit { leave() }

    private func join(_ window: NSWindow) {
        guard Self.before(self, in: window) == nil else { return }
        nextResponder = window.nextResponder
        window.nextResponder = self
    }

    private func leave() {
        if let window { Self.before(self, in: window)?.nextResponder = nextResponder }
        nextResponder = nil
        window = nil
        if let becameKey { NotificationCenter.default.removeObserver(becameKey) }
        if let monitor { NSEvent.removeMonitor(monitor) }
        (becameKey, monitor, typed) = (nil, nil, nil)
    }

    /// What passes its keys on to `responder`.
    private static func before(_ responder: NSResponder, in window: NSWindow) -> NSResponder? {
        var link: NSResponder? = window
        while let current = link, current.nextResponder !== responder { link = current.nextResponder }
        return link
    }

    /// The Space nobody in the window took.
    override func keyDown(with event: NSEvent) {
        if !take(event, handled: false) { super.keyDown(with: event) }
    }

    /// A key before the window has it: true when it was ours, though a view that has no use for it would take it.
    func passOver(_ event: NSEvent) -> Bool {
        guard let window, event.windowNumber == window.windowNumber, SpaceBar.takesForNothing(window.firstResponder) else { return false }
        let searching = window.firstResponder is NSTableView && typed.map { event.timestamp - $0 < Self.search } == true
        if SpaceBar.isSpace(event) {
            if searching { typed = event.timestamp }
            return take(event, handled: searching)
        }
        let isTyping = event.modifierFlags.isDisjoint(with: [.command, .control, .function])
            && event.characters?.unicodeScalars.first.map(CharacterSet.alphanumerics.contains) == true
        typed = isTyping ? event.timestamp : nil
        return false
    }

    private func take(_ event: NSEvent, handled: Bool) -> Bool {
        guard let window, SpaceBar.isSpace(event), event.windowNumber == window.windowNumber,
              SpaceBar.plays(responderIsText: SpaceBar.isTyping(in: window.firstResponder), responderHandlesSpace: handled,
                             hasSheet: SpaceBar.isCovered(window), somethingToPlay: canPlay(), modifiers: event.modifierFlags)
        else { return false }
        if !event.isARepeat { play() }   // held down it counts once
        return true
    }
}

/// In the Studio window's background: Space does there what the player's button does.
struct SpacePlays: View {
    @Environment(AppState.self) private var state
    @State private var key = SpaceKey()

    var body: some View {
        WindowReader { [state, key] window in
            key.canPlay = { state.hasSomethingToPlay }
            key.play = { Task { await state.playOrPause() } }
            key.move(to: window)
        }
    }
}
