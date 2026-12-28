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

    private var books: [URL] { BookDrop.books(on: NSPasteboard(name: pasteboard), offline: !state.canImport) }

    func validateDrop(info: DropInfo) -> Bool {
        !books.isEmpty || (queue != nil && info.hasItemsConforming(to: [.utf8PlainText]))
    }

    func dropEntered(info: DropInfo) {
        if books.isEmpty { queue?.showsLine.wrappedValue = true } else { state.bookDrags.insert(id) }
    }

    func dropExited(info: DropInfo) { leave() }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }

    func performDrop(info: DropInfo) -> Bool {
        let books = books
        leave()
        if !books.isEmpty {
            state.bookDrags = []
            Task { for url in books { await state.importBook(at: url) } }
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
        queue?.showsLine.wrappedValue = false
    }
}

private struct StudioDrop: ViewModifier {
    @Environment(\.dragPasteboard) private var pasteboard
    var state: AppState
    var id: String
    var queue: StudioDropDelegate.QueuePlace?

    func body(content: Content) -> some View {
        content
            .onDrop(of: queue == nil ? [.fileURL] : [.fileURL, .utf8PlainText],
                    delegate: StudioDropDelegate(state: state, pasteboard: pasteboard, id: id, queue: queue))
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

    /// For a text view inside a page: AppKit gives a drag to the deepest view registered for it, and a text view takes
    /// files to paste their paths. This one keeps taking text.
    func takesNoFileDrops() -> some View {
        background(TextDropsOnly())
    }
}

/// Behind a `TextEditor`: registers the text view over it for text alone.
struct TextDropsOnly: NSViewRepresentable {
    final class Probe: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            apply()
        }

        /// The text view already seen to: asked again at every layout, `apply` then costs one comparison.
        private weak var settled: NSTextView?
        private(set) var searches = 0

        private var isSettled: Bool {
            guard let settled, settled.window === window else { return false }
            return settled.registeredDraggedTypes == [.string]
        }

        /// After this turn of the loop, when the text view is there and has registered.
        func apply() {
            if isSettled { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isSettled, let text = self.textView() else { return }
                text.unregisterDraggedTypes()
                text.registerForDraggedTypes([.string])
                self.settled = text
            }
        }

        /// The nearest text view this one lies over. Each view is visited once: under the superview first, then under
        /// each view further out, leaving out what was just searched. (A recursive search in a lazy chain doubles its
        /// work at every level, and froze the app for minutes.)
        func textView() -> NSTextView? {
            searches += 1
            let frame = convert(bounds, to: nil)
            var searched: NSView = self
            while let outer = searched.superview {
                var left = [outer]
                while let view = left.popLast() {
                    if let text = view as? NSTextView, text.convert(text.bounds, to: nil).intersects(frame) { return text }
                    left += view.subviews.reversed().filter { $0 !== searched }
                }
                searched = outer
            }
            return nil
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.apply() }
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
