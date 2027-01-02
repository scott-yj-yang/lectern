import AppKit
import SwiftUI

/// The keys that scroll the text a step: ↑ ↓ a few lines, Page Up and Page Down a window.
enum ScrollStep: Equatable {
    case lines(Int), window(Int)

    init?(_ event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return nil }
        switch event.keyCode {
        case 126: self = .lines(-1)
        case 125: self = .lines(1)
        case 116: self = .window(-1)
        case 121: self = .window(1)
        default: return nil
        }
    }

    /// How far down it goes. Two lines of the window before stay in view, to read on from.
    func distance(line: CGFloat, viewport: CGFloat) -> CGFloat {
        switch self {
        case .lines(let n): CGFloat(n) * 2 * line
        case .window(let n): CGFloat(n) * max(line, viewport - 2 * line)
        }
    }

    var duration: Double {
        switch self {
        case .lines: 0.15
        case .window: 0.35
        }
    }
}

/// The reading page's keys work as soon as it shows, without a click in it.
enum PageFocus {
    @MainActor static func take(_ view: NSView) {
        DispatchQueue.main.async { [weak view] in
            guard let view, let window = view.window, mayTake(from: window.firstResponder, event: NSApp?.currentEvent) else { return }
            window.makeFirstResponder(view)
        }
    }

    /// Back to the page after the contents had them. One that is still to come, with the chapter chosen there, takes them itself
    /// when it finds them with nobody.
    @MainActor static func giveBack(in window: NSWindow?) {
        DispatchQueue.main.async { [weak window] in
            guard let window, !SpaceBar.isTyping(in: window.firstResponder) else { return }
            window.makeFirstResponder(window.contentView.flatMap(page(in:)))
        }
    }

    @MainActor private static func page(in view: NSView) -> NSView? {
        switch view {
        case is PagedTextCanvas, is ScrollKeysView, is BookWebView: view
        default: view.subviews.lazy.compactMap(page(in:)).first
        }
    }

    /// Not from text being typed, nor from what is used with the keyboard: the next ↓ is for the sidebar too when the last
    /// one there brought the page. `event`: the last one.
    @MainActor static func mayTake(from responder: NSResponder?, event: NSEvent?) -> Bool {
        switch responder {
        case nil, is NSWindow, is PagedTextCanvas, is ScrollKeysView, is BookWebView: return true
        default: break
        }
        if SpaceBar.isTyping(in: responder) { return false }
        guard let event, event.type == .keyDown || event.type == .keyUp else { return true }
        return event.modifierFlags.contains(.command)   // a menu's key: ⌘2, ⌘]
    }
}

/// Behind the text in Scroll: takes the keys for it, for SwiftUI's scroll view has none. Every other key goes on, so Space
/// plays and pauses.
struct ScrollKeys: NSViewRepresentable {
    /// `held`: the key repeats.
    var scroll: (ScrollStep, _ held: Bool) -> Void

    func makeNSView(context: Context) -> ScrollKeysView { ScrollKeysView() }

    func updateNSView(_ view: ScrollKeysView, context: Context) { view.scroll = scroll }
}

final class ScrollKeysView: NSView {
    var scroll: (ScrollStep, Bool) -> Void = { _, _ in }
    private var clicks: Any?

    override var acceptsFirstResponder: Bool { true }
    /// Tab goes past it: it can't show that it has the keys, and the page has them without.
    override var canBecomeKeyView: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        guard window != nil else { return }
        PageFocus.take(self)
        // A click in the text brings the keys back, say from the sidebar: SwiftUI's text doesn't take them.
        clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated { self?.clicked(event) }
            return event
        }
    }

    isolated deinit {
        if let clicks { NSEvent.removeMonitor(clicks) }
    }

    private func clicked(_ event: NSEvent) {
        guard let window, event.windowNumber == window.windowNumber, window.firstResponder !== self,
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        window.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        guard let step = ScrollStep(event) else { return super.keyDown(with: event) }
        scroll(step, event.isARepeat)
    }
}
