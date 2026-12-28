import AppKit
import SwiftUI

/// The direction, in plain English: a field that grows with its text, in a box that is all of it. Not a `TextEditor`:
/// its text view takes files to paste their paths, and AppKit registers it for them again after the app says otherwise,
/// so a book dropped on it was not imported. A field at rest takes no drags.
struct DirectionField: View {
    @Binding var text: String
    @FocusState private var focused: Bool
    @State private var anchor = Anchor()
    @State private var clickedBeside = false

    var body: some View {
        TextField("Your direction", text: $text,
                  prompt: Text("e.g. Calm and unhurried, like a ranger telling a story by the fire."), axis: .vertical)
            .textFieldStyle(.plain)
            .labelsHidden()
            .accessibilityLabel("Your direction")
            .font(.system(size: 12.5))
            .lineLimit(4...)
            .focused($focused)
            .onChange(of: focused) { cursorToEnd() }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(AnchorView(anchor: anchor, click: focusAtEnd))
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.06)))
            .background { if focused { returns } }
    }

    /// The field's editor, while it has the cursor.
    private var editor: NSTextView? { anchor.window?.firstResponder as? NSTextView }

    /// A click in the box beside the text.
    private func focusAtEnd() {
        if focused { return }
        clickedBeside = true
        focused = true
    }

    /// Once such a click has given the field the focus: taking it selects everything, and the next key would replace it.
    private func cursorToEnd() {
        guard focused, clickedBeside else { return }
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

/// Under the field: it takes the clicks in the box beside the text, and says which window the box is in.
private final class Anchor: NSView {
    var click: () -> Void = {}

    override func mouseDown(with event: NSEvent) { click() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }
}

private struct AnchorView: NSViewRepresentable {
    let anchor: Anchor
    let click: () -> Void

    func makeNSView(context: Context) -> Anchor { anchor }
    func updateNSView(_ view: Anchor, context: Context) { view.click = click }
}
