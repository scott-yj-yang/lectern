import SwiftUI

/// What the sidebar selects. `library` is the Library on All Books; `collection` is any other collection.
enum SidebarItem: Hashable {
    case home, rendering, voices, library
    case collection(LibraryCollection)
    case book(String)

    /// The row of a collection: All Books is the Library row.
    static func of(_ collection: LibraryCollection) -> SidebarItem {
        collection == .all ? .library : .collection(collection)
    }
}

extension AppState {
    /// The sidebar row for what shows: the page, the Library's collection, or the selected book (which keeps the tab
    /// you were on). Choosing a row opens it; a collection opens the Library filtered to it.
    var sidebarSelection: SidebarItem? {
        get {
            switch page {
            case .home: return .home
            case .rendering: return .rendering
            case .voices: return .voices
            case .library: return .of(libraryCollection)
            case .book: return selectedBookID.map(SidebarItem.book)
            }
        }
        set {
            switch newValue {
            case .home?: goHome()
            case .rendering?: goRendering()
            case .voices?: goVoices()
            case .library?: selectCollection(.all)
            case .collection(let collection)?: selectCollection(collection)
            case .book(let id)?: Task { await open(bookID: id) }
            case nil: break
            }
        }
    }
}

/// Home, Rendering (with a live badge) and Voices; the Library's collections and the owner's tags, each with its count; then
/// the books with covers and status badges; under the list, never over it, the footer (`SidebarFooter`).
public struct LibrarySidebar: View {
    @Environment(AppState.self) private var state
    var importAction: () -> Void

    public init(importAction: @escaping () -> Void) {
        self.importAction = importAction
    }

    public var body: some View {
        VStack(spacing: 0) {
            list
            Divider()
            SidebarFooter(importAction: importAction)
        }
    }

    private var list: some View {
        @Bindable var state = state
        let collections = state.libraryCollections
        let counts = state.libraryCollectionCounts
        return List(selection: $state.sidebarSelection) {
            Label("Home", systemImage: "house")
                .tag(SidebarItem.home)
                .accessibilityHint("Your books, what to continue and recent activity")
            Label("Rendering", systemImage: "waveform")
                .badge(state.renderingBadge.map { Text($0) })
                .tag(SidebarItem.rendering)
                .accessibilityHint("What is rendering, the queue, GPU and history")
            let newVoices = state.newVoicesWaiting
            Label("Voices", systemImage: "person.wave.2")
                .badge(newVoices == 0 ? nil : Text("\(newVoices) new"))
                .tag(SidebarItem.voices)
                .accessibilityHint("Hear every voice, and make new ones")
            // The Library: All Books is the Library row (Go › Library); the others open it filtered.
            Section("Library") {
                ForEach(collections.filter { !$0.isTag }) { collection in
                    CollectionRow(collection: collection, count: counts[collection] ?? 0).tag(SidebarItem.of(collection))
                }
            }
            let tags = collections.filter(\.isTag)
            if !tags.isEmpty {
                Section("Tags") {
                    ForEach(tags) { CollectionRow(collection: $0, count: counts[$0] ?? 0).tag(SidebarItem.of($0)) }
                }
            }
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
        .scrollEdgeEffectHidden(true, for: .bottom)
    }

    /// Books with a render running or queued: they stay in the sidebar whatever their reading status.
    private var busyBookIDs: Set<String> {
        Set(state.jobs.values.filter { $0.kind == .render && $0.status.isActive }.compactMap(\.bookId))
    }
}

/// A Library collection or a tag: its icon, name and how many items it holds (no count when it holds none).
private struct CollectionRow: View {
    var collection: LibraryCollection
    var count: Int

    var body: some View {
        Label(collection.title, systemImage: collection.systemImage)
            .badge(count)
            .accessibilityHint(hint)
    }

    private var hint: String {
        if collection == .all { return "Every book in the Studio and in Apple Books, as covers or a list" }
        return collection.isTag ? "The books tagged \(collection.title)" : ""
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
