import AppKit
import SwiftUI

/// Export: "Show in Finder" / "Open in Books" for the book's `.m4b` (spec §17 item 4); disabled
/// until a render has produced one.
struct ExportMenu: View {
    var book: Book?

    var body: some View {
        Menu {
            Button("Show in Finder") { if let url = m4bURL { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
            Button("Open in Books") { if let url = m4bURL { Self.openInBooks(url) } }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }
        .disabled(m4bURL == nil)
        .help(m4bURL == nil ? "Available once the whole book has been rendered" : "The audiobook (.m4b)")
    }

    private var m4bURL: URL? {
        guard let path = book?.output.m4b, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    static func openInBooks(_ url: URL) {
        guard let books = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iBooksX") else {
            NSWorkspace.shared.open(url)
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: books, configuration: NSWorkspace.OpenConfiguration())
    }
}
