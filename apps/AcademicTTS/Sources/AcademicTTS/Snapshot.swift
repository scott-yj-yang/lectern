import AcademicTTSKit
import AppKit
import SwiftUI

/// Development aid: `AcademicTTS --snapshot DIR [--demo]` writes PNGs of the menu bar panel, the
/// sidebar, the inspector and takes library, and the Studio screens (light and dark) by drawing
/// the app's own views — no screen-recording permission needed — then quits.
@MainActor
enum Snapshot {
    static var directory: URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1], isDirectory: true)
    }

    static func run(state: AppState, to dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? await Task.sleep(for: .seconds(2.5))  // first status / books
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let suffix = appearance == .darkAqua ? "dark" : "light"
            panel(state: state, to: dir.appendingPathComponent("panel-\(suffix).png"))
            host(menuBarStates, to: dir.appendingPathComponent("menubar-icons-\(suffix).png"))
            // The window's sidebar is vibrant and doesn't draw into a bitmap; draw it alone too
            // (on Home, where the Studio opens).
            let showedHome = state.showsHome
            state.goHome()
            host(LibrarySidebar(importAction: {}).environment(state), size: CGSize(width: 230, height: 720),
                 to: dir.appendingPathComponent("sidebar-\(suffix).png"))
            state.showsHome = showedHome
            if let book = state.selectedBook {
                state.inspectorTab = .style
                state.tuneAdvancedExpanded = true  // shows the paragraph and sentence pauses
                host(InspectorView(book: book).environment(state), size: CGSize(width: 320, height: 900),
                     to: dir.appendingPathComponent("inspector-\(suffix).png"))
                state.tuneAdvancedExpanded = false
                // The takes library: every passage, grouped, with the A/B pair.
                state.inspectorTab = .takes
                state.takesFilter = .all
                host(InspectorView(book: book).environment(state), size: CGSize(width: 320, height: 780),
                     to: dir.appendingPathComponent("takes-library-\(suffix).png"))
                state.inspectorTab = .style
                state.takesFilter = .thisPassage
            }
            if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("studio") == true && $0.isVisible }) {
                window.orderFrontRegardless()  // occluded windows don't redraw updates
                func shot(_ name: String) async {
                    try? await Task.sleep(for: .seconds(1.2))
                    let view = window.contentView?.superview ?? window.contentView
                    view?.layoutSubtreeIfNeeded()
                    view?.display()
                    write(view, to: dir.appendingPathComponent("\(name)-\(suffix).png"))
                }
                let demo = CommandLine.arguments.contains("--demo")
                state.goHome()
                await shot("studio-home")
                // Rendering: where the Studio opens while a render runs; tall enough for the
                // queue and the history.
                let size = window.frame.size
                window.setContentSize(NSSize(width: 1240, height: 1180))
                state.goRendering()
                await shot("studio-rendering")
                window.setContentSize(NSSize(width: 1240, height: 740))
                state.goLibrary()
                state.librarySelection = [PreviewData.bookID, PreviewData.secondBook.id]
                await shot("studio-library")
                state.librarySelection = []
                // Add to Render Queue for three books: one with a starred take, two without (custom).
                let picks = ["The Yosemite", "A Thousand-Mile Walk to the Gulf", "Steep Trails"]
                let ids = picks.compactMap { title in state.books.first { $0.title == title }?.id }
                host(AddToQueueSheet(bookIDs: ids).environment(state), size: CGSize(width: 640, height: 820),
                     to: dir.appendingPathComponent("library-add-to-queue-\(suffix).png"))
                window.setContentSize(size)
                if demo, appearance == .aqua {
                    // A first launch: no books yet.
                    let (books, takes, jobs, status) = (state.books, state.takes, state.jobs, state.status)
                    state.books = []
                    state.takes = [:]
                    state.jobs = [:]
                    state.status = PreviewData.idleStatus
                    await shot("studio-home-empty")
                    (state.books, state.takes, state.jobs, state.status) = (books, takes, jobs, status)
                }
                state.showsHome = false
                state.tab = .chapters
                await shot("studio-chapters")
                state.tab = .tune
                await shot("studio-tune")
                if demo, let take = state.selectedTake {
                    // Mid-playback: the player's time is faked, the word under it is highlighted.
                    state.player.showPreview(take: take, at: 33.0, playing: true)
                    await shot("studio-tune-playing")
                    state.player.stop()
                }
                state.tab = .render
                let bookID = state.selectedBookID ?? PreviewData.bookID
                state.setRenderPage(.automatic, bookID: bookID)
                await shot("studio-render-progress")
                // The setup page: sections, style from a take, summary.
                state.setRenderPage(.setup, bookID: bookID)
                state.renderStyle = .fromTake
                // Something to replace: chapter 3 (paragraphs failed) and chapter 13 (failed).
                state.changeRenderSelection(for: state.selectedBook ?? PreviewData.book) { $0.add(["s05"]) }
                await shot("studio-render")
                if let book = state.selectedBook {
                    // The popover behind a chapter's ⓘ (popovers are windows of their own).
                    for id in ["s05", "s15"] {
                        if let section = book.sections.first(where: { $0.id == id }) {
                            host(ChapterIssuesView(book: book, section: section).environment(state),
                                 to: dir.appendingPathComponent("render-attention-\(id == "s05" ? "paragraphs" : "failed")-\(suffix).png"))
                        }
                    }
                }
                if demo, appearance == .aqua {
                    state.chapterFilter = .attention
                    await shot("studio-render-attention")
                    state.chapterFilter = .all
                }
                state.renderSelections[bookID] = nil
                if demo, appearance == .aqua {
                    state.renderStyle = .custom
                    state.renderAdvancedExpanded = true
                    await shot("studio-render-custom")
                    state.renderAdvancedExpanded = false
                }
                state.setRenderPage(.automatic, bookID: bookID)
                state.tab = .tune
                if demo, appearance == .aqua {
                    // The Tune tab while Take 7 is being generated.
                    var job = PreviewData.renderJob
                    job.id = "j_take_demo"
                    job.kind = .take
                    job.phase = .enrich
                    job.progress = 0.15
                    job.current = "Adding cues (LLM)…"
                    job.chapters = []
                    job.createdAt += 10
                    state.merge(job)
                    await shot("studio-tune-generating")
                }
            }
        }
        NSApp.terminate(nil)
    }

    /// Every menu bar icon state, tinted the way the menu bar tints template images.
    private static var menuBarStates: some View {
        let states: [MenuBarLabelModel] = [
            .init(symbols: ["waveform"], dimmed: true), .init(symbols: ["hourglass"]),
            .init(symbols: ["waveform"], text: "72 GB"), .init(symbols: ["sparkles"], text: "12%"),
            .init(symbols: ["waveform"], text: "41%"), .init(symbols: ["book", "pause.fill"], text: "41%"),
            .init(symbols: ["pause.circle"], text: "41%"), .init(symbols: ["speaker.slash"]),
        ]
        return HStack(spacing: 18) {
            ForEach(states, id: \.self) { MenuBarLabel(model: $0).foregroundStyle(.primary) }
        }
        .padding(.horizontal, 14)
        .frame(height: 24)
    }

    private static func panel(state: AppState, to url: URL) {
        host(PanelView().environment(state), to: url)
    }

    private static func host(_ view: some View, size fixed: CGSize? = nil, to url: URL) {
        // Opaque: a hosted view draws on a clear background (dark captures looked blank).
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let size = fixed ?? host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        write(host, to: url)
    }

    private static func write(_ view: NSView?, to url: URL) {
        guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
