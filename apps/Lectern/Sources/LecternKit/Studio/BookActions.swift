import AppKit
import SwiftUI

/// What you can do with books, the same everywhere: the Library's context menu, Home's cards and
/// the sidebar's rows. `bookIDs` are library keys: book ids, or `d_…` for books listed from Apple Books
/// (Open/Read/Tune/Render import those first). The sheets and the delete confirmation are shown by the
/// Studio window.
struct BookActionsMenu: View {
    @Environment(AppState.self) private var state
    var bookIDs: [String]

    var body: some View {
        let books = bookIDs.compactMap { state.book(id: $0) }
        let listed = state.libraryItems(keys: bookIDs).filter(\.isListed)
        if books.isEmpty, listed.count == 1, let item = listed.first {
            ForEach(StudioTab.allCases) { tab in
                Button("Open on \(tab.rawValue)") { Task { await state.openItem(item, tab: tab) } }
                    .disabled(item.availability.map { $0 != .available && $0 != .inIcloud } ?? false)
            }
            Divider()
        }
        Button(books.count > 1 ? "Add \(books.count) Books to Render Queue…" : "Add to Render Queue…") {
            state.requestQueue(bookIDs: books.map(\.id))
        }
        .disabled(books.isEmpty || !state.studioActionsEnabled)
        if books.count == 1, listed.isEmpty, let book = books.first {
            Divider()
            ForEach(StudioTab.allCases) { tab in
                Button("Open on \(tab.rawValue)") { Task { await state.open(bookID: book.id, tab: tab) } }
            }
            if state.controls.finderActions {
                Divider()
                Button("Show in Finder") { BookFiles.reveal(book) }
                    .disabled(BookFiles.folder(book) == nil)
                Button("Open in Books") { BookFiles.openInBooks(book) }
                    .disabled(BookFiles.m4b(book) == nil)
            }
        }
        if state.isRemote, books.count == 1, listed.isEmpty, let book = books.first {
            Divider()
            downloadItems(for: book)
            if state.offersBrowse {
                Button("Browse on Studio") { state.browse(book: book) }
                    .disabled(!state.studioActionsEnabled)
                    .help("The book's folder on the Studio: download its chapter files or the audiobook")
            }
        }
        if state.libraryInfo != nil {
            Divider()
            ReadingStatusMenu(keys: bookIDs)
            TagsMenu(keys: bookIDs)
        }
        Divider()
        if !listed.isEmpty {
            Button(listed.count == 1 ? "Remove “\(listed[0].title)” from the Library" : "Remove \(listed.count) Apple Books Books from the Library") {
                Task { await state.removeListed(keys: listed.map(\.key)) }
            }
            .help("Apple Books keeps the book; Settings › Apple Books › Show Again brings it back")
        }
        if !books.isEmpty || listed.isEmpty {
            Button(books.count == 1 ? "Delete “\(books[0].title)”…" : "Delete \(books.count) Books…", role: .destructive) {
                state.requestDelete(bookIDs: books.map(\.id))
            }
            .disabled(books.isEmpty || !state.studioActionsEnabled)
        }
    }
}

extension BookActionsMenu {
    /// Another Mac: keep the book for offline reading, update it when the Studio re-rendered chapters, or remove it.
    /// "Browse on Studio" follows when the Studio allows it (`AppState.offersBrowse`).
    @ViewBuilder fileprivate func downloadItems(for book: Book) -> some View {
        let badge = state.downloadBadges[book.id]
        if badge == nil {
            Button("Download for Offline") { state.downloads?.downloadBook(book.id) }
                .disabled(!state.studioActionsEnabled)
        } else {
            if case .updateAvailable? = badge {
                Button("Update Download") { state.downloads?.update(book) }
                    .disabled(!state.studioActionsEnabled)
            }
            Button("Remove Download") { state.removeDownload(bookID: book.id) }
        }
    }
}

/// A book's files on disk.
enum BookFiles {
    static func folder(_ book: Book) -> URL? {
        guard let path = book.output.folder ?? book.output.m4b, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    static func m4b(_ book: Book) -> URL? {
        guard let path = book.output.m4b, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    @MainActor static func reveal(_ book: Book) {
        if let url = m4b(book) ?? folder(book) { Finder.reveal(url) }
    }

    @MainActor static func openInBooks(_ book: Book) {
        if let url = m4b(book) { ExportMenu.openInBooks(url) }
    }
}

/// The delete confirmation's words: which books, what goes and what stays.
enum DeleteText {
    static func title(_ books: [Book]) -> String {
        books.count == 1 ? "Delete “\(books[0].title)” from the Studio?" : "Delete \(books.count) books from the Studio?"
    }

    @MainActor static func message(_ books: [Book], jobs: [JobSummary]) -> String {
        let active = Set(jobs.filter { $0.isQueueKind && $0.status.isActive }.compactMap(\.bookId))
        var text: String
        if books.count == 1, let book = books.first {
            text = "Its takes and render jobs are removed from the Studio."
            if let folder = BookFiles.folder(book) {
                text += " Finished audiobook files in \(abbreviateHome(folder.path)) are kept."
            } else {
                text += " Finished audiobook files are kept."
            }
            if active.contains(book.id) { text += " Its render in the queue is cancelled." }
            text += " The original \(book.source.uppercased()) is not touched."
        } else {
            let names = Palette.list(books.map { "“\($0.title)”" }, conjunction: "and")
            text = "\(names): their takes and render jobs are removed from the Studio. Finished audiobook files are kept, and the original files are not touched."
            let queued = books.filter { active.contains($0.id) }.count
            if queued > 0 { text += " \(queued == 1 ? "One of them has a render" : "\(queued) of them have renders") in the queue; \(queued == 1 ? "it is" : "they are") cancelled." }
        }
        return text
    }
}

/// Status chip for the Library and the sidebar: icon, color and words.
struct LibraryStatusChip: View {
    var status: LibraryStatus
    /// The short words and no icon (sidebar rows, Home cards).
    var compact = false

    var body: some View {
        Label(compact ? (status.shortTitle ?? status.title) : status.title, systemImage: icon)
            .labelStyle(CompactAwareLabelStyle(showsIcon: !compact))
            .font(.system(size: compact ? 10 : 11, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, compact ? 6 : 7).padding(.vertical, compact ? 1 : 2)
            .foregroundStyle(color)
            .background(Capsule().fill(color.opacity(0.14)))
            .fixedSize()
            .accessibilityLabel(status.title)
    }

    private struct CompactAwareLabelStyle: LabelStyle {
        var showsIcon: Bool
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 4) {
                if showsIcon { configuration.icon }
                configuration.title
            }
        }
    }

    private var icon: String {
        switch status {
        case .rendering(_, let paused): return paused ? "pause.circle.fill" : "waveform"
        case .inQueue: return "clock"
        case .attention: return "exclamationmark.triangle.fill"
        case .done: return "checkmark.circle.fill"
        case .partlyRendered: return "circle.lefthalf.filled"
        case .tuning: return "slider.horizontal.3"
        case .notStarted: return "circle.dashed"
        }
    }

    private var color: Color { Self.color(status) }

    /// The status's color (also the cover grid's render badge).
    static func color(_ status: LibraryStatus) -> Color {
        switch status {
        case .rendering(_, let paused): return paused ? .secondary : Tint.blue
        case .inQueue: return Tint.blue
        case .attention: return Tint.orange
        case .done: return Tint.green
        case .partlyRendered: return Color(hex: 0x40C8E0)
        case .tuning: return Tint.purple
        case .notStarted: return .secondary
        }
    }
}
