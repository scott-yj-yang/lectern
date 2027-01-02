import SwiftUI
import UniformTypeIdentifiers

/// Dropping books on the Studio window. SwiftUI's `dropDestination` can't tell what is dragged until it is dropped, so
/// the file names are read from the drag pasteboard, and only a drag that holds a book is taken.
enum BookDrop {
    /// The books among the files on a pasteboard: none for a web link, text, a picture or a queue row, and none
    /// offline, since importing talks to the Studio.
    static func books(on pasteboard: NSPasteboard, offline: Bool) -> [URL] {
        if offline { return [] }
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [NSURL]
        // Finder can hand over a file reference URL, which has no name to read the extension from.
        return BookImport.books(in: (urls ?? []).compactMap { $0.filePathURL })
    }
}

extension EnvironmentValues {
    /// Where a drag's file names are read. Tests use a pasteboard of their own.
    @Entry var dragPasteboard = NSPasteboard.Name.drag
}

/// The text view that edits whichever field has the cursor takes files, to write their paths into the text, and it lies
/// over the drop target around the field: a book dropped there wasn't imported. So it gives up files as soon as one types,
/// and everything while books are over the window (a file's name may come with it as text). AppKit registers it again each
/// time it is given to a field. Of the window this view is in.
private final class FieldEditorWatch: NSView {
    private static let files: Set<String> = ["public.file-url", "public.url", "NSFilenamesPboardType", "Apple URL pasteboard type"]

    private var watching: NSObjectProtocol?
    private var given: (editor: NSTextView, types: [NSPasteboard.PasteboardType])?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watching.map(NotificationCenter.default.removeObserver)
        watching = window == nil ? nil : NotificationCenter.default.addObserver(
            forName: NSTextView.didChangeSelectionNotification, object: nil, queue: nil) { [weak self] note in
            let editor = note.object as? NSTextView
            MainActor.assumeIsolated { if let self, let editor, editor === self.editor { self.giveUpFiles(editor) } }
        }
        if window == nil { takeBack() }
    }

    private var editor: NSTextView? {
        (window?.firstResponder as? NSTextView).flatMap { $0.isFieldEditor ? $0 : nil }
    }

    private static func textOnly(_ types: [NSPasteboard.PasteboardType]) -> [NSPasteboard.PasteboardType] {
        types.filter { !files.contains($0.rawValue) }
    }

    private func giveUpFiles(_ editor: NSTextView) {
        let types = editor.registeredDraggedTypes, text = Self.textOnly(types)
        guard text.count < types.count else { return }
        editor.unregisterDraggedTypes()
        editor.registerForDraggedTypes(text)
    }

    /// Books are over the window.
    func letThrough() {
        guard given == nil, let editor, !editor.registeredDraggedTypes.isEmpty else { return }
        given = (editor, Self.textOnly(editor.registeredDraggedTypes))
        editor.unregisterDraggedTypes()
    }

    /// They are gone, or dropped.
    func takeBack() {
        guard let given else { return }
        self.given = nil
        given.editor.registerForDraggedTypes(given.types)
    }
}

private struct FieldEditorWatchView: NSViewRepresentable {
    let watch: FieldEditorWatch

    func makeNSView(context: Context) -> FieldEditorWatch { watch }
    func updateNSView(_ view: FieldEditorWatch, context: Context) {}
}

/// One part of the window as a drop target for books and, in the queue, for its rows. A queue row has to take books
/// itself: a drag goes to the innermost target only.
private struct StudioDropDelegate: DropDelegate {
    /// A place in the queue: dropping a waiting render here puts it before `before` (nil: last).
    struct QueuePlace {
        var before: String?
        var showsLine: Binding<Bool>
    }

    var state: AppState
    var pasteboard: NSPasteboard.Name
    /// This target's key in `AppState.bookDrags`.
    var id: String
    var queue: QueuePlace?
    var editor: FieldEditorWatch

    private var books: [URL] { BookDrop.books(on: NSPasteboard(name: pasteboard), offline: !state.canImport) }

    func validateDrop(info: DropInfo) -> Bool {
        !books.isEmpty || (queue != nil && info.hasItemsConforming(to: [.utf8PlainText]))
    }

    func dropEntered(info: DropInfo) {
        if books.isEmpty { queue?.showsLine.wrappedValue = true } else {
            state.bookDrags.insert(id)
            editor.letThrough()
        }
    }

    func dropExited(info: DropInfo) { leave() }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if state.bookDrags.contains(id) { editor.letThrough() }   // the part of the window they came from has just taken it back
        return DropProposal(operation: .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        let books = books
        leave()
        if !books.isEmpty {
            state.bookDrags = []
            Task { await state.importBooks(at: books) }
            return true
        }
        guard let queue, let provider = info.itemProviders(for: [.utf8PlainText]).first else { return false }
        _ = provider.loadTransferable(type: String.self) { [state] result in
            guard let dragged = try? result.get() else { return }
            Task { @MainActor in
                // Any text can be dropped here; only the id of a waiting render moves something.
                guard dragged != queue.before, state.liveQueue.upNext.contains(where: { $0.id == dragged }) else { return }
                await state.move(dragged, .before(queue.before))
            }
        }
        return true
    }

    private func leave() {
        state.bookDrags.remove(id)
        editor.takeBack()
        queue?.showsLine.wrappedValue = false
    }
}

private struct StudioDrop: ViewModifier {
    @Environment(\.dragPasteboard) private var pasteboard
    var state: AppState
    var id: String
    var queue: StudioDropDelegate.QueuePlace?
    @State private var editor = FieldEditorWatch()

    func body(content: Content) -> some View {
        content
            .onDrop(of: queue == nil ? [.fileURL] : [.fileURL, .utf8PlainText],
                    delegate: StudioDropDelegate(state: state, pasteboard: pasteboard, id: id, queue: queue, editor: editor))
            .background { if queue == nil { FieldEditorWatchView(watch: editor).accessibilityHidden(true) } }
            .onDisappear { state.bookDrags.remove(id) }   // a row that leaves mid-drag never hears the drag leave
    }
}

extension View {
    /// Books dropped here are imported.
    func bookDrop(_ state: AppState, id: String) -> some View {
        modifier(StudioDrop(state: state, id: id))
    }

    /// A queue row, or the line under them: takes books, and a waiting render dragged from another row.
    func queueDrop(_ state: AppState, id: String, before: String?, showsLine: Binding<Bool>) -> some View {
        modifier(StudioDrop(state: state, id: "queue-\(id)", queue: .init(before: before, showsLine: showsLine)))
    }
}

/// Over the pages while books are dragged over the window. It lets the drop through to what is under it.
package struct DropOverlay: View {
    package init() {}

    package var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.doc").font(.system(size: 34, weight: .light))
            Text("Drop to import").font(.system(size: 17, weight: .semibold))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Tint.blue, style: StrokeStyle(lineWidth: 2, dash: [7, 5])))
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Tint.blue.opacity(0.1)))
        .padding(14)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.96))
        .allowsHitTesting(false)
    }
}
