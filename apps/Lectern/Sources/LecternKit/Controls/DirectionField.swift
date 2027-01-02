import AppKit
import SwiftUI

/// The direction, in plain English, or a new voice's description: a field that grows with its text, in a box that is all
/// of it. Not a `TextEditor`: its text view takes files to paste their paths, and AppKit registers it for them again after
/// the app says otherwise, so a book dropped on it was not imported. A field at rest takes no drags; one being edited lets
/// books through (`FieldEditorWatch`).
struct DirectionField: View {
    var label = "Your direction"
    var example = "Calm and unhurried, like a ranger telling a story by the fire."
    /// Whatever gives it the focus, the cursor goes after the text that is there: one goes on in it.
    var goesOn = false
    @Binding var text: String
    @FocusState private var focused: Bool
    @State private var box = DirectionBox()
    @State private var clickedBeside = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        TextField(label, text: $text, prompt: Text("e.g. \(example)"), axis: .vertical)
            .textFieldStyle(.plain)
            .labelsHidden()
            .accessibilityLabel(label)
            .font(.system(size: 12.5))
            .lineLimit(4...)
            .focused($focused)
            .onChange(of: focused) { cursorToEnd() }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(DirectionBoxView(box: box, click: click))
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.06)))
            .background { if focused { returns } }
    }

    /// A field that is off isn't clicked.
    private var click: (() -> Void)? { isEnabled ? { focusAtEnd() } : nil }

    /// The field's editor, while it has the cursor.
    private var editor: NSTextView? { box.window?.firstResponder as? NSTextView }

    /// A click in the box beside the text.
    private func focusAtEnd() {
        if focused { return }
        clickedBeside = true
        focused = true
    }

    /// Once such a click has given the field the focus: taking it selects everything, and the next key would replace it.
    private func cursorToEnd() {
        guard focused, clickedBeside || goesOn else { return }
        clickedBeside = false
        guard let editor else { return }
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
    }

    /// Return is a new line here. Left to AppKit it would press the window's default button ("Add to Queue"), and a
    /// shortcut is offered the key before that button and before the field.
    private var returns: some View {
        ZStack {
            Button("New Line", action: newLine).keyboardShortcut(.return, modifiers: [])
            Button("New Line", action: newLine).keyboardShortcut(.return, modifiers: .shift)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func newLine() {
        guard let editor else { return }
        if editor.hasMarkedText() {
            // An input method's Return: keep what is being composed, and add nothing.
            editor.unmarkText()
            editor.inputContext?.discardMarkedText()
        } else {
            editor.insertNewlineIgnoringFieldEditor(nil)
        }
    }
}

/// Under a plain text field (this one, the Voices page's filter): it takes the clicks in the box beside the text, and says
/// which window the box is in.
final class DirectionBox: NSView {
    /// nil while the field is off.
    var click: (() -> Void)? {
        didSet { if (click == nil) != (oldValue == nil) { window?.invalidateCursorRects(for: self) } }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { click == nil ? nil : super.hitTest(point) }
    override func mouseDown(with event: NSEvent) { click?() }
    override func resetCursorRects() { if click != nil { addCursorRect(bounds, cursor: .iBeam) } }
}

struct DirectionBoxView: NSViewRepresentable {
    let box: DirectionBox
    let click: (() -> Void)?

    func makeNSView(context: Context) -> DirectionBox { box }
    func updateNSView(_ view: DirectionBox, context: Context) { view.click = click }
    /// What it does holds the view's state, which holds the box.
    static func dismantleNSView(_ view: DirectionBox, coordinator: ()) { view.click = nil }
}
