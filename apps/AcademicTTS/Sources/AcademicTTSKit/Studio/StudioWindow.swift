import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The "Audiobook Studio" window: sidebar (Home, then the library); Home, or a book's
/// Chapters | Tune | Render. It opens on Home.
public struct StudioWindow: View {
    @Environment(AppState.self) private var state
    private let opensOnHome: Bool

    /// `opensOnHome: false` keeps the state's book view (previews).
    public init(opensOnHome: Bool = true) {
        self.opensOnHome = opensOnHome
    }

    public var body: some View {
        @Bindable var state = state
        NavigationSplitView {
            LibrarySidebar(importAction: importWithPanel)
                .navigationSplitViewColumnWidth(min: 190, ideal: 212, max: 300)
        } detail: {
            detail
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let alert = state.alert {
                        AlertBanner(text: alert) { state.alert = nil }
                            .padding(.horizontal, 16).padding(.top, 8)
                    }
                }
        }
        .navigationTitle(showsBook ? (state.selectedBook?.title ?? "Audiobook Studio") : "Audiobook Studio")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .principal) {
                if showsBook {
                    Picker("Step", selection: $state.tab) {
                        ForEach(StudioTab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("Chapters ⌘1 · Tune ⌘2 · Render ⌘3 · Home ⇧⌘H")
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: importWithPanel) { Label("Import", systemImage: "plus") }
                    .keyboardShortcut("o", modifiers: .command)
                    .help("Import an EPUB or PDF (⌘O)")
                ExportMenu(book: showsBook ? state.selectedBook : nil)
            }
        }
        .frame(minWidth: 1000, minHeight: 600)
        .onAppear {
            AppActivation.bringToFront()
            if opensOnHome { state.goHome() }
        }
        .onDisappear {
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                AppActivation.returnToMenuBarIfNoWindows()
            }
        }
        .task(id: state.serviceUp) {
            if state.serviceUp, state.books.isEmpty, state.status?.isLegacy == false { await state.loadStudioData() }
        }
    }

    /// A book's tabs are showing (not Home).
    private var showsBook: Bool { !state.showsHome && state.selectedBook != nil }

    @ViewBuilder private var detail: some View {
        if state.showsHome {
            HomeView(importAction: importWithPanel)
        } else if let book = state.selectedBook {
            switch state.tab {
            case .chapters: ChaptersView(book: book)
            case .tune: TuneView(book: book)
            case .render: RenderView(book: book)
            }
        } else if !state.serviceUp {
            ContentUnavailableView {
                Label("Service not running", systemImage: "power.circle")
            } description: {
                Text("The Studio talks to the academic-tts service on this Mac.")
            } actions: {
                Button(state.actionNote ?? "Start Service") { Task { await state.runService(.start) } }
                    .disabled(state.actionNote != nil)
            }
        } else if state.status?.isLegacy == true {
            ContentUnavailableView("The Studio needs academic-tts 0.2", systemImage: "arrow.triangle.2.circlepath",
                                   description: Text("The running service predates the Audiobook Studio. Update academic-tts and restart the service from the menu bar."))
        } else {
            ContentUnavailableView {
                Label("No books yet", systemImage: "books.vertical")
            } description: {
                Text("Drop an EPUB or PDF on the sidebar, or import one. The Studio finds the chapters, you tune a short sample, then render the whole book.")
            } actions: {
                Button("Import…", action: importWithPanel)
            }
        }
    }

    private var subtitle: String {
        guard showsBook, let book = state.selectedBook else {
            return state.books.isEmpty ? "" : "\(state.books.count) book\(state.books.count == 1 ? "" : "s")"
        }
        let sections = book.sections.isEmpty ? "" : " · \(book.sections.count) sections in book"
        return book.author + sections
    }

    private func importWithPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.epub, .pdf]
        panel.allowsMultipleSelection = true
        panel.message = "Choose an EPUB or PDF to turn into an audiobook"
        panel.prompt = "Import"
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Developer/books")
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { for url in urls { await state.importBook(at: url) } }
    }
}

#Preview("Studio · Home") {
    StudioWindow()
        .environment(PreviewData.appState())
        .frame(width: 1240, height: 720)
}

#Preview("Studio · Tune") {
    StudioWindow(opensOnHome: false)
        .environment(PreviewData.appState(tab: .tune))
        .frame(width: 1240, height: 720)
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
