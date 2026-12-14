import SwiftUI
import UniformTypeIdentifiers

/// What the sidebar selects.
enum SidebarItem: Hashable {
    case home, rendering, library
    case book(String)
}

/// Home, Rendering (with a live badge), Library, then the books with covers and status badges;
/// a drop target for EPUB/PDF files, and the service state at the bottom.
public struct LibrarySidebar: View {
    @Environment(AppState.self) private var state
    var importAction: () -> Void
    @State private var dropTargeted = false

    public init(importAction: @escaping () -> Void) {
        self.importAction = importAction
    }

    public var body: some View {
        List(selection: selection) {
            Label("Home", systemImage: "house")
                .tag(SidebarItem.home)
                .accessibilityHint("Your books, what to continue and recent activity")
            Label("Rendering", systemImage: "waveform")
                .badge(state.renderingBadge.map { Text($0) })
                .tag(SidebarItem.rendering)
                .accessibilityHint("What is rendering, the queue, GPU and history")
            Label("Library", systemImage: "books.vertical")
                .badge(libraryCount == 0 ? nil : Text("\(libraryCount)"))
                .tag(SidebarItem.library)
                .accessibilityHint("Every book in a table: status, chapters, queue and delete")
            Section("Books") {
                // Not Finished or Abandoned ones (unless rendering or queued); books listed from Apple Books and
                // never opened are on the Library page only.
                ForEach(LibraryModel.sidebarBooks(books: state.books, items: state.libraryInfo?.items ?? [], busyBookIDs: busyBookIDs)) { book in
                    BookRow(book: book, cover: state.covers[book.id], status: state.libraryStatus(of: book))
                        .tag(SidebarItem.book(book.id))
                        .contextMenu { BookActionsMenu(bookIDs: [book.id]) }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                dropZone
                SidebarStatus()
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
        .dropDestination(for: URL.self) { urls, _ in
            let books = BookImport.books(in: urls)
            guard !books.isEmpty else { return false }
            Task { for url in books { await state.importBook(at: url) } }
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    /// Every library item: the Studio's books and those listed from Apple Books.
    private var libraryCount: Int {
        state.books.count + (state.libraryInfo?.items.filter(\.isListed).count ?? 0)
    }

    /// Books with a render running or queued: they stay in the sidebar whatever their reading status.
    private var busyBookIDs: Set<String> {
        Set(state.jobs.values.filter { $0.kind == .render && $0.status.isActive }.compactMap(\.bookId))
    }

    /// The page showing, or the selected book (which keeps the tab you were on).
    private var selection: Binding<SidebarItem?> {
        Binding(get: {
                    switch state.page {
                    case .home: return .home
                    case .rendering: return .rendering
                    case .library: return .library
                    case .book: return state.selectedBookID.map(SidebarItem.book)
                    }
                },
                set: { item in
                    switch item {
                    case .home?: state.goHome()
                    case .rendering?: state.goRendering()
                    case .library?: state.goLibrary()
                    case .book(let id)?: Task { await state.open(bookID: id) }
                    case nil: break
                    }
                })
    }

    private var dropZone: some View {
        VStack(spacing: 3) {
            if state.importing {
                ProgressView().controlSize(.small)
                Text("Importing…")
            } else {
                Text("Drop an EPUB or PDF here")
                Button("or ＋ Import", action: importAction).buttonStyle(.link).foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(dropTargeted ? Tint.blue.opacity(0.12) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(dropTargeted ? Tint.blue : .secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
    }
}

private struct BookRow: View {
    var book: Book
    var cover: NSImage?
    var status: LibraryStatus

    var body: some View {
        HStack(spacing: 9) {
            BookCover(title: book.title, image: cover, width: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(book.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(2)
                HStack(spacing: 4) {
                    Text(book.author).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    if status.shortTitle != nil { LibraryStatusChip(status: status, compact: true) }
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// "● Drama 3 in memory / LLM: not loaded / Zotero: idle"
private struct SidebarStatus: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                StatusDot(color: dot, size: 6)
                Text(first)
            }
            if let s = state.status, state.serviceUp {
                Text(s.isLegacy ? "Studio: needs service 0.2" : (s.llm.loaded ? "LLM: loaded" : "LLM: not loaded")).padding(.leading, 11)
                Text(s.zotero.active ? "Zotero: reading now" : "Zotero: idle").padding(.leading, 11)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }

    private var dot: Color {
        guard state.serviceUp else { return Tint.red }
        return state.status?.models.loaded.isEmpty == false ? Tint.green : .gray
    }

    private var first: String {
        guard state.serviceUp, let s = state.status else {
            if case .connecting = state.connection { return "Connecting…" }
            return ConnectionCopy.serviceDownTitle(remote: state.isRemote)
        }
        return s.models.loaded.isEmpty ? "Nothing in memory" : "Drama 3 in memory"
    }
}
