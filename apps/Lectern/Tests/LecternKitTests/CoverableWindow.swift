import AppKit
import Testing

/// A window that is never on screen, and says it has the sheet and the windows over it that a test gives it: real ones
/// would show and animate.
final class CoverableWindow: NSWindow {
    var sheetOver: NSWindow?
    var over: [NSWindow] = []
    var parentOfSheet: NSWindow?
    var below: NSWindow?
    var shows = false

    override var attachedSheet: NSWindow? { sheetOver }
    override var childWindows: [NSWindow]? { over }
    override var sheetParent: NSWindow? { parentOfSheet }
    override var parent: NSWindow? {
        get { below }
        set { below = newValue }
    }
    override var isVisible: Bool { shows }
    override var occlusionState: NSWindow.OcclusionState { shows ? .visible : super.occlusionState }

    private let test = Test.current?.name
    private let mayType = Typing.isMyTurn

    /// Without its turn it would take the focus from another test, and that one would fail.
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if !mayType, !Typing.isMyTurn, (responder as? NSTextField)?.isEditable == true {
            Issue.record("\(test ?? "A test") has the focus in a text field: it needs `.typing`, or a `Typing.turn`")
        }
        return super.makeFirstResponder(responder)
    }

    /// Every view in it.
    var views: [NSView] {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return contentView.map(all) ?? []
    }

    /// What has the focus and the views, for a failure's message: each one's class, its superclasses and its role.
    var outline: String {
        func line(_ responder: NSResponder) -> String {
            var (kinds, kind): ([String], AnyClass?) = ([], type(of: responder))
            while let current = kind, current != NSObject.self {
                kinds.append(NSStringFromClass(current))
                kind = class_getSuperclass(current)
            }
            let role = (responder as? NSView)?.accessibilityRole()?.rawValue ?? "no role"
            return "\(kinds.joined(separator: " < ")), \(role), takes the focus: \(responder.acceptsFirstResponder)"
        }
        return "Focus: \(firstResponder.map(line) ?? "none")\nViews:\n" + views.map(line).joined(separator: "\n")
    }

    static func make(width: CGFloat = 300, height: CGFloat = 200) -> CoverableWindow {
        let window = CoverableWindow(contentRect: NSRect(x: -5000, y: -5000, width: width, height: height), styleMask: [.titled],
                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }
}

/// A popover's window as AppKit has it, a panel that can have the keys. Never on screen: it says whether it shows.
final class PopoverWindow: NSPanel {
    var shows = false
    override var isVisible: Bool { shows }
    override var occlusionState: NSWindow.OcclusionState { shows ? .visible : super.occlusionState }
    override var canBecomeKey: Bool { true }

    convenience init() {
        self.init(contentRect: NSRect(x: -5000, y: -5000, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
    }
}
