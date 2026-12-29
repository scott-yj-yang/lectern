import AppKit
import SwiftUI
import Testing

/// For a test, or a suite, that has the focus in a text field: such tests take turns, whatever suites they are in. SwiftUI
/// edits all the text fields of a process in one text view. A field that gets the focus takes it from the one that has it,
/// in another test's window too, and that one's focus is gone.
struct Typing: SuiteTrait, TestTrait, TestScoping {
    @TaskLocal static var isMyTurn = false

    let isRecursive = true

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        try await Self.turn(ahead: false, function)
    }

    /// For a part of a test, in place of the trait, when the rest of it waits long for something else: the other tests that
    /// type wait too while it has its turn. It goes ahead of whole tests, as the rest of this one is still to come. In a
    /// test that has its turn already, it is part of that turn. `line` is for the tests about turns: one of their own.
    nonisolated(nonsending) static func turn<R>(in line: Turns = .typing, ahead: Bool = true,
                                                _ part: nonisolated(nonsending) () async throws -> R) async rethrows -> R {
        if isMyTurn { return try await part() }
        await line.take(ahead: ahead)
        do {
            let result = try await $isMyTurn.withValue(true, operation: part)
            await line.pass()
            return result
        } catch {
            await line.pass()
            throw error
        }
    }

    /// The line: one has its turn, the others wait.
    actor Turns {
        static let typing = Turns()

        private var isTaken = false
        private(set) var waiting: [CheckedContinuation<Void, Never>] = []

        func take(ahead: Bool) async {
            if isTaken { await withCheckedContinuation { waiting.insert($0, at: ahead ? 0 : waiting.count) } }
            isTaken = true
        }

        /// To the first in the line.
        func pass() {
            if waiting.isEmpty { isTaken = false } else { waiting.removeFirst().resume() }
        }
    }
}

extension Trait where Self == Typing {
    static var typing: Self { Self() }
}

/// A window nobody sees, whose keys come as from the keyboard.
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

    /// The button goes down on the AppKit view here, in the window's coordinates: a window nobody sees gets no mouse events
    /// of its own, and SwiftUI's gestures in it hear of none.
    func click(_ point: NSPoint) {
        window.contentView?.hitTest(point)?.mouseDown(with: NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        settle()
    }

    /// The text being edited in the field that has the focus.
    var editor: NSText? { window.firstResponder as? NSText }

    /// The focus in the text field (the one that says `text`, among several), all of its text selected.
    func edit(_ text: String? = nil) async -> Bool {
        await eventually {
            guard let field = self.window.contentView.map(self.views)?.compactMap({ $0 as? NSTextField })
                .first(where: { $0.acceptsFirstResponder && text.map($0.stringValue.contains) ?? true }),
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

    /// Lets the view take the change in, without giving way to other tests: until the run loop has had nothing to do for a
    /// millisecond, 10 at most. The whole run stands still meanwhile, and there are hundreds of these.
    func settle() {
        window.contentView?.layoutSubtreeIfNeeded()
        let latest = ContinuousClock.now + .milliseconds(10)
        while CFRunLoopRunInMode(.defaultMode, 0.001, true) == .handledSource, ContinuousClock.now < latest {}
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
}
