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

/// One part of the window as a drop target; `targeted` while books are dragged over it.
private struct BookDropDelegate: DropDelegate {
    var state: AppState
    @Binding var targeted: Bool

    private var books: [URL] { BookDrop.books(on: NSPasteboard(name: .drag), offline: state.isOffline) }

    func validateDrop(info: DropInfo) -> Bool { !books.isEmpty }
    func dropEntered(info: DropInfo) { targeted = true }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
    func dropExited(info: DropInfo) { targeted = false }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        let books = books
        guard !books.isEmpty else { return false }
        Task { for url in books { await state.importBook(at: url) } }
        return true
    }
}

extension View {
    func bookDrop(_ state: AppState, targeted: Binding<Bool>) -> some View {
        onDrop(of: [.fileURL], delegate: BookDropDelegate(state: state, targeted: targeted))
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
