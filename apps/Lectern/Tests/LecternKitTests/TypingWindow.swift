import AppKit
import SwiftUI

/// A window nobody sees, whose keys come as from the keyboard. Once something has the focus a test must not wait
/// (`await`) between keys: another test's window can take the focus meanwhile.
@MainActor
final class TypingWindow {
    enum Key: UInt16 {
        case down = 125, up = 126, enter = 36, escape = 53, space = 49

        var characters: String {
            switch self {
            case .down: "\u{F701}"
            case .up: "\u{F700}"
            case .enter: "\r"
            case .escape: "\u{1B}"
            case .space: " "
            }
        }
    }

    let window = CoverableWindow.make(width: 400, height: 500)

    init(_ view: some View) {
        window.contentView = NSHostingView(rootView: view.frame(width: 400, height: 500))
        settle()
    }

    func press(_ keys: Key...) {
        for key in keys { send(key.characters, code: key.rawValue) }
    }

    /// The key goes down, repeats while it is held, and comes up.
    func hold(_ key: Key, repeats: Int) {
        send(key.characters, code: key.rawValue, repeats: repeats)
    }

    func type(_ text: String) {
        for character in text { send(String(character), code: 0) }
    }

    /// The text being edited in the field that has the focus.
    var editor: NSText? { window.firstResponder as? NSText }

    /// The focus in the text field, all of its text selected.
    func edit() async -> Bool {
        await eventually {
            guard let field = self.window.contentView.map(self.views)?.compactMap({ $0 as? NSTextField }).first(where: \.acceptsFirstResponder),
                  self.window.makeFirstResponder(field) else { return false }
            self.settle()
            return self.editor != nil
        }
    }

    func leave() {
        window.makeFirstResponder(nil)
        settle()
    }

    private func send(_ characters: String, code: UInt16, repeats: Int = 0) {
        let downs = (0...repeats).map { (NSEvent.EventType.keyDown, $0 > 0) }
        for (type, isRepeat) in downs + [(.keyUp, false)] {
            window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, characters: characters,
                                              charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: code)!)
        }
        settle()
    }

    /// Lets the view take the change in, without giving way to other tests.
    func settle() {
        window.contentView?.layoutSubtreeIfNeeded()
        CFRunLoopRunInMode(.defaultMode, 0.01, false)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
}
