import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The "Audiobook Studio" window: sidebar (Home, then the library); Home, or a book's
/// Chapters | Read | Tune | Render; under every page, the player (`PlaybackBar`). It opens on Home.
public struct StudioWindow: View {
    @Environment(AppState.self) private var state
    private let opensOnHome: Bool
    /// Not `.automatic`: macOS remembers a sidebar hidden when you quit, and quitting while you read would leave Home without one.
    @State private var sidebar = NavigationSplitViewVisibility.all
    @State private var sidebarMemory = SidebarMemory()

    /// `opensOnHome: false` keeps the state's book view (previews).
    public init(opensOnHome: Bool = true) {
        self.opensOnHome = opensOnHome
    }

    /// What the window shows, and hears when you open or close it.
    private var sidebarShown: Binding<NavigationSplitViewVisibility> {
        Binding { sidebar } set: { sidebar = sidebarMemory.told($0) }
    }

    public var body: some View {
        @Bindable var state = state
        NavigationSplitView(columnVisibility: sidebarShown) {
            LibrarySidebar(importAction: importWithPanel)
                .navigationSplitViewColumnWidth(min: 190, ideal: 212, max: 300)
                .bookDrop(state, id: "sidebar")
        } detail: {
            // Stacked, not a bottom safe-area inset: Tune's inspector doesn't pass one on, so the bar would cover the
            // text's last lines and the Generate button.
            VStack(spacing: 0) {
                detail
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if let alert = state.alert {
                            AlertBanner(text: alert) { state.alert = nil }
                                .padding(.horizontal, 16).padding(.top, 8)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay { if !state.bookDrags.isEmpty { DropOverlay() } }
                PlaybackBar()
            }
            .bookDrop(state, id: "detail")
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .principal) {
                if showsBook {
                    ChoiceBar("Step", selection: $state.tab, items: StudioTab.choices, size: .compact)
                        .help("Chapters ⌘1 · Read ⌘2 · Tune ⌘3 · Render ⌘4 · Home ⇧⌘H")
                }
            }
            .sharedBackgroundVisibility(.hidden)  // the bar has its own track; no glass capsule around it
            ToolbarItemGroup(placement: .primaryAction) {
                if showsBook, state.libraryInfo != nil, let id = state.selectedBookID {
                    // The book's reading status and tags.
                    ReadingStatusMenu(keys: [id], showsStatus: true)
                    TagsMenu(keys: [id])
                }
                ImportToolbarButton(state: state, action: importWithPanel)
                if state.controls.finderActions { ExportMenu(book: showsBook ? state.selectedBook : nil) }
            }
        }
        .frame(minWidth: 1000, minHeight: 600)
        .onChange(of: state.showsReadPage, initial: true) { _, reading in
            // At once, with the page: sliding, it would lay the text out again for every width on the way.
            sidebar = sidebarMemory.entered(reading: reading, current: sidebar, keepOpen: state.readerKeepsLibrary)
        }
        .onChange(of: state.readerKeepsLibrary) { _, keeps in sidebar = sidebarMemory.keeps(open: keeps, current: sidebar) }
        .background { SpacePlays() }
        .sheet(item: $state.tagSheet) { sheet in
            switch sheet {
            case .new(let keys): NewTagSheet(keys: keys).environment(state)
            case .manage: ManageTagsSheet().environment(state)
            }
        }
        .sheet(isPresented: Binding(get: { state.queueSheetBookIDs != nil }, set: { if !$0 { state.queueSheetBookIDs = nil } })) {
            AddToQueueSheet(bookIDs: state.queueSheetBookIDs ?? []).environment(state)
        }
        .sheet(item: $state.browsing) { request in
            BrowseStudioSheet(request: request).environment(state)
        }
        .confirmationDialog(DeleteText.title(deletingBooks), isPresented: Binding(
            get: { state.deletingBookIDs != nil }, set: { if !$0 { state.deletingBookIDs = nil } })) {
            Button(deletingBooks.count == 1 ? "Delete" : "Delete \(deletingBooks.count) Books", role: .destructive) {
                let ids = deletingBooks.map(\.id)
                state.deletingBookIDs = nil
                Task { await state.deleteBooks(ids) }
            }
            Button("Cancel", role: .cancel) { state.deletingBookIDs = nil }
        } message: {
            Text(DeleteText.message(deletingBooks, jobs: Array(state.jobs.values)))
        }
        .onAppear {
            AppActivation.bringToFront()
            if opensOnHome { state.studioOpened() }
        }
        .onDisappear {
            state.studioClosed()
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                AppActivation.returnToMenuBarIfNoWindows()
            }
        }
        .task(id: state.serviceUp) {
            if state.serviceUp, state.books.isEmpty, state.status?.isLegacy == false { await state.loadStudioData() }
        }
    }

    /// A book's tabs are showing (not Home, Rendering or Library).
    private var showsBook: Bool { state.page == .book && state.selectedBook != nil }

    private var deletingBooks: [Book] { (state.deletingBookIDs ?? []).compactMap { state.book(id: $0) } }

    private var title: String {
        switch state.page {
        case .home: return "Audiobook Studio"
        case .rendering: return "Rendering"
        case .library: return "Library"
        case .book: return state.selectedBook?.title ?? "Audiobook Studio"
        }
    }

    @ViewBuilder private var detail: some View {
        if state.page == .home {
            HomeView(importAction: importWithPanel)
        } else if state.page == .rendering {
            if state.isOffline { NeedsStudioView() } else { RenderingView() }
        } else if state.page == .library {
            LibraryView(importAction: importWithPanel)
        } else if let book = state.selectedBook {
            switch state.tab {
            case .chapters: ChaptersView(book: book)
            case .read: ReaderView(book: book)
            case .tune: if state.isOffline { NeedsStudioView() } else { TuneView(book: book) }
            case .render: if state.isOffline { NeedsStudioView() } else { RenderView(book: book) }
            }
        } else if !state.serviceUp {
            let remote = state.isRemote
            ContentUnavailableView {
                Label(ConnectionCopy.serviceDownTitle(remote: remote), systemImage: remote ? "network.slash" : "power.circle")
            } description: {
                Text(remote ? ConnectionCopy.serviceDownDetail(remote: true, host: state.client.baseURL.host)
                            : "The Studio talks to the Lectern service on this Mac.")
            } actions: {
                if remote {
                    Button("Retry") { Task { await state.refreshStatus() } }
                    Button("Work Offline") { state.setWorkOffline(true) }
                } else {
                    Button(state.actionNote ?? "Start Service") { Task { await state.runService(.start) } }
                        .disabled(state.actionNote != nil)
                }
            }
        } else if state.status?.isLegacy == true {
            ContentUnavailableView("The Studio needs Lectern 0.2", systemImage: "arrow.triangle.2.circlepath",
                                   description: Text("The running service predates the Audiobook Studio. Update Lectern and restart the service from the menu bar."))
        } else {
            NoBooksView(importAction: importWithPanel)
        }
    }

    private var subtitle: String {
        if state.page == .rendering || state.page == .library { return "" }  // the page's own header says it
        guard showsBook, let book = state.selectedBook else {
            return state.books.isEmpty ? "" : "\(state.books.count) book\(state.books.count == 1 ? "" : "s")"
        }
        let sections = book.sections.isEmpty ? "" : " · \(book.sections.count) sections in book"
        let item = state.libraryItem(bookID: book.id)
        let source = item?.link == "matched" ? " · Also in Apple Books" : (item?.link == "opened" ? " · From Apple Books" : "")
        return book.author + sections + source
    }

    private func importWithPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = BookImport.contentTypes
        panel.allowsMultipleSelection = true
        panel.message = "Choose an EPUB or PDF to turn into an audiobook"
        panel.prompt = "Import"
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Developer/books")
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { for url in urls { await state.importBook(at: url) } }
    }
}

/// The toolbar's Import, and ⌘O.
struct ImportToolbarButton: View {
    var state: AppState
    var action: () -> Void

    var body: some View {
        Button(action: action) { Label("Import", systemImage: "plus") }
            .keyboardShortcut("o", modifiers: .command)
            .offersImport(state, help: "Import an EPUB or PDF (⌘O)")
    }
}

/// A book's page with no book to show.
struct NoBooksView: View {
    @Environment(AppState.self) private var state
    var importAction: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No books yet", systemImage: "books.vertical")
        } description: {
            Text(state.canImport
                 ? "Drop an EPUB or PDF here, or import one. The Studio finds the chapters, you tune a short sample, then render the whole book."
                 : AppState.importNeedsStudio)
        } actions: {
            Button("Import…", action: importAction)
                .offersImport(state, help: "Import an EPUB or PDF (⌘O)")
        }
    }
}

extension View {
    /// A control that imports: off while the Studio can't be reached, saying why.
    func offersImport(_ state: AppState, help: String) -> some View {
        disabled(!state.canImport).help(state.canImport ? help : AppState.importNeedsStudio)
    }
}

extension StudioTab {
    /// The toolbar's segments.
    static var choices: [ChoiceItem<StudioTab>] {
        allCases.map { ChoiceItem(value: $0, title: $0.rawValue, symbol: $0.symbol) }
    }

    private var symbol: String {
        switch self {
        case .chapters: "list.bullet"
        case .read: "book"
        case .tune: "slider.horizontal.3"
        case .render: "waveform"
        }
    }
}

#Preview("Studio · Home") {
    StudioWindow()
        .environment(PreviewData.appState())
        .frame(width: 1240, height: 720)
}

#Preview("Studio · Rendering") {
    let state = PreviewData.appState()
    state.page = .rendering
    return StudioWindow(opensOnHome: false).environment(state).frame(width: 1240, height: 900)
}

#Preview("Studio · Library") {
    let state = PreviewData.appState()
    state.page = .library
    return StudioWindow(opensOnHome: false).environment(state).frame(width: 1240, height: 720)
}

#Preview("Studio · Tune") {
    StudioWindow(opensOnHome: false)
        .environment(PreviewData.appState(tab: .tune))
        .frame(width: 1240, height: 720)
}

#Preview("Studio · Read") {
    StudioWindow(opensOnHome: false)
        .environment(PreviewData.appState(tab: .read))
        .frame(width: 1240, height: 740)
}

#Preview("Studio · Chapters") {
    StudioWindow(opensOnHome: false)
        .environment(PreviewData.appState(tab: .chapters))
        .frame(width: 1240, height: 720)
}

#Preview("Studio · Render") {
    StudioWindow(opensOnHome: false)
        .environment(PreviewData.appState(tab: .render))
        .frame(width: 1240, height: 720)
}
