import LecternKit
import AppKit
import SwiftUI
import WebKit

/// Development aid: `Lectern --snapshot DIR [--demo]` writes PNGs of the menu bar panel, the
/// sidebar, the inspector and takes library, and the Studio screens (light and dark) by drawing
/// the app's own views — no screen-recording permission needed — then quits. `--only read,settings`
/// and `--appearance light` draw some of them, `--demo --snapshot --list` prints their names (`SnapshotOptions`).
/// The run passes through every state whatever it draws, so a picture is the same alone as in the full set.
@MainActor
enum Snapshot {
    /// nil: an ordinary launch.
    static let options: SnapshotOptions? = {
        do throws(SnapshotOptions.Mistake) {
            return try SnapshotOptions(arguments: CommandLine.arguments)
        } catch {
            fail(error.message)
        }
    }()

    /// The names of the pictures come by so far, drawn or not, with their appearance.
    private static var files: [String] = []

    /// Whether this run draws the picture. Ask before any waiting for it.
    static func draws(_ url: URL) -> Bool {
        let file = url.deletingPathExtension().lastPathComponent
        if !files.contains(file) { files.append(file) }
        return options?.draws(file) == true
    }

    private static func warn(_ message: String) {
        FileHandle.standardError.write(Data("snapshot: \(message)\n".utf8))
    }

    private static func fail(_ message: String) -> Never {
        warn(message)
        exit(1)
    }

    /// The snapshot run's Studio window: the same view as the app's "Audiobook Studio" window,
    /// with its toolbar and title, in a window of our own (there is no menu bar item to open the
    /// scene from).
    private static var studioWindow: NSWindow?

    /// Off every screen, where it is in nobody's way, and drawn all the same: what a window shows isn't updated while
    /// it can't be seen, so it says it can. It stays there with a sheet, which AppKit would bring into view.
    private final class UnseenWindow: NSWindow {
        override var occlusionState: NSWindow.OcclusionState { .visible }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        override func setFrameOrigin(_ point: NSPoint) { super.setFrameOrigin(unseen(NSRect(origin: point, size: frame.size)).origin) }
        override func setFrame(_ frameRect: NSRect, display flag: Bool) { super.setFrame(unseen(frameRect), display: flag) }

        private func unseen(_ rect: NSRect) -> NSRect {
            NSScreen.screens.contains { $0.frame.intersects(rect) } ? NSRect(origin: frame.origin, size: rect.size) : rect
        }
    }

    static func openWindow(state: AppState) {
        AppActivation.staysBehind = true
        // Scroll bars that take room, as with a mouse connected: the first scrolling view is drawn before AppKit has looked.
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["AppleShowScrollBars"] = "Always"
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        // Before the window is there: its title keeps the tint of what it was made in for a while.
        if let first = options?.appearances.first { NSApp.appearance = NSAppearance(named: first.name) }
        let controller = NSHostingController(rootView: StudioWindow().environment(state))
        controller.sceneBridgingOptions = [.toolbars, .title]
        controller.sizingOptions = []
        let window = UnseenWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 740),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        window.identifier = NSUserInterfaceItemIdentifier("studio-snapshot")
        window.contentViewController = controller
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1240, height: 740))
        // Away before it shows, but made on a screen: one that never was on any draws its toolbar with other lines and tints.
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        studioWindow = window
    }

    /// Menu bar items this process shows (a snapshot run must show none: it would look like a
    /// second copy of the app). SwiftUI keeps a status window for a `MenuBarExtra` that isn't
    /// inserted, off screen and 0 pt high; only one with a height is in the menu bar.
    static func visibleStatusItems() -> [NSWindow] {
        let windows = NSApp.windows.filter { String(describing: type(of: $0)).contains("StatusBar") }
        for w in windows {
            FileHandle.standardError.write(Data("snapshot: \(type(of: w)) visible=\(w.isVisible) frame=\(w.frame) onScreen=\(w.occlusionState.contains(.visible))\n".utf8))
        }
        return windows.filter { $0.frame.height > 0 || $0.occlusionState.contains(.visible) }
    }

    static func run(state: AppState, to dir: URL) async {
        guard visibleStatusItems().isEmpty else {
            FileHandle.standardError.write(Data("snapshot: a menu bar item is showing; quitting\n".utf8))
            NSApp.terminate(nil)
            return
        }
        let demo = LaunchIntent.usesDemoData(arguments: CommandLine.arguments)
        if options?.lists == false { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        // The library shots switch Grid/List: a run on your own data (no --demo) mustn't remember that as your choice.
        state.keepLibraryViewInMemory()
        if demo { state.setReaderFadesToolbar(false) }   // or a picture has the toolbar or not, as long as it took to come
        if !demo { try? await Task.sleep(for: .seconds(5.5)) }  // first status / books
        // Dark and light at once, each in a run of its own that starts from the same state.
        var appearances = options?.appearances ?? []
        let light = demo && options?.lists == false && appearances.count > 1
            ? again(SnapshotOptions.lightHalf(of: CommandLine.arguments)) : nil
        if light != nil { appearances = [.dark] }
        for appearance in appearances.map(\.name) {
            NSApp.appearance = NSAppearance(named: appearance)
            let suffix = appearance == .darkAqua ? "dark" : "light"
            panel(state: state, to: dir.appendingPathComponent("panel-\(suffix).png"))
            if demo { jobShots(suffix: suffix, to: dir) }
            host(ControlsGallery(), to: dir.appendingPathComponent("controls-\(suffix).png"))
            host(CardsGallery(), to: dir.appendingPathComponent("controls-cards-\(suffix).png"))
            host(FieldsGallery(), to: dir.appendingPathComponent("controls-fields-\(suffix).png"))
            host(PlayerGallery(samples: await PreviewData.playerSamples()), to: dir.appendingPathComponent("player-gallery-\(suffix).png"))
            host(menuBarStates, to: dir.appendingPathComponent("menubar-icons-\(suffix).png"))
            // The window's sidebar is vibrant and doesn't draw into a bitmap; draw it alone too
            // (on Home, where the Studio opens).
            let showedHome = state.showsHome
            state.goHome()
            host(LibrarySidebar(importAction: {}).environment(state), size: CGSize(width: 230, height: 1100),
                 to: dir.appendingPathComponent("sidebar-\(suffix).png"))
            // A low window with more than fits: the last book is reachable and nothing lies over the footer.
            let crowded = PreviewData.appState()
            PreviewData.crowd(crowded)
            crowded.page = .home
            await hostScrolledToEnd(LibrarySidebar(importAction: {}).environment(crowded), size: CGSize(width: 212, height: 600),
                                    to: dir.appendingPathComponent("sidebar-short-\(suffix).png"))
            host(SidebarFooterGallery(), to: dir.appendingPathComponent("sidebar-footer-\(suffix).png"))
            // Books dragged over a page.
            let library = PreviewData.appState()
            library.page = .library
            host(LibraryView(importAction: {}).environment(library).overlay { DropOverlay() },
                 size: CGSize(width: 1000, height: 560), to: dir.appendingPathComponent("drop-overlay-\(suffix).png"))
            settingsShots(suffix: suffix, to: dir)
            state.showsHome = showedHome
            // Another Mac: the panel without service items.
            let remote = PreviewData.appState(remote: true)
            host(PanelView().environment(remote), to: dir.appendingPathComponent("panel-remote-\(suffix).png"))
            browseShots(remote, suffix: suffix, to: dir)
            if appearance == .aqua { offlineLibraryShots(to: dir) }
            readerMenuShots(light: appearance == .aqua, suffix: suffix, to: dir)
            if appearance == .aqua { await readerShots(to: dir) }
            if let book = state.selectedBook {
                state.inspectorTab = .style
                state.tuneDetailsExpanded = true  // shows the paragraph and sentence pauses
                host(InspectorView(book: book).environment(state), size: CGSize(width: 320, height: 900),
                     to: dir.appendingPathComponent("inspector-\(suffix).png"))
                state.tuneDetailsExpanded = false
                // The takes library: every passage, grouped, with the A/B pair.
                state.inspectorTab = .takes
                state.takesFilter = .all
                host(InspectorView(book: book).environment(state), size: CGSize(width: 320, height: 780),
                     to: dir.appendingPathComponent("takes-library-\(suffix).png"))
                state.inspectorTab = .style
                state.takesFilter = .thisPassage
            }
            if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("studio") == true && $0.isVisible }) {
                /// `wait`: seconds, at most.
                func shot(_ name: String, wait: Double = 1.2) async {
                    let url = dir.appendingPathComponent("\(name)-\(suffix).png")
                    if draws(url) {
                        await write(window, within: wait, to: url)
                    } else if options?.rests(at: name) == true {
                        await settled(window, within: wait)
                    }
                }
                state.goHome()
                await shot("studio-home")
                // Rendering: where the Studio opens while a render runs; tall enough for the
                // queue and the history.
                let size = window.frame.size
                window.setContentSize(NSSize(width: 1240, height: 1180))
                state.goRendering()
                await shot("studio-rendering")
                if demo { await queueShots(state: state, window: window, suffix: suffix, to: dir, shot: shot) }
                // Every render paused by you: the first shows with its Resume button; Resume All.
                if demo, appearance == .aqua {
                    let saved = (state.queue, state.jobs)
                    var q = state.liveQueue
                    q.held = false
                    for i in q.jobs.indices {
                        q.jobs[i].job.status = .paused
                        q.jobs[i].job.pauseReason = .user
                        state.jobs[q.jobs[i].id] = q.jobs[i].job
                    }
                    state.queue = q
                    await shot("studio-rendering-paused")
                    (state.queue, state.jobs) = saved
                }
                // The Library: tall enough that both shelves show ("In the Studio" and "In Apple Books").
                window.setContentSize(NSSize(width: 1240, height: 1180))
                state.goLibrary()
                await shot("studio-library")
                // Three covers selected, one of them from Apple Books.
                state.librarySelection = [PreviewData.bookID, PreviewData.secondBook.id, PreviewData.waldenKey]
                await shot("studio-library-selection")
                state.librarySelection = []
                // List view: the table, grouped by reading status, a listed book being opened.
                state.libraryView.mode = .list
                await shot("studio-library-list")
                state.libraryQuery.grouped = true
                state.importSteps[PreviewData.originKey] = .preparing
                await shot("studio-library-grouped")
                state.libraryQuery.grouped = false
                state.libraryView.mode = .grid
                state.importSteps = [:]
                window.setContentSize(NSSize(width: 1240, height: 740))
                if demo, appearance == .aqua {
                    // The "In Apple Books" collection: one shelf.
                    state.selectCollection(.appleBooks)
                    await shot("studio-library-apple-books")
                    // The "Travel" collection.
                    state.selectCollection(.tag("Travel"))
                    await shot("studio-library-filtered")
                    state.selectCollection(.all)
                }
                // Add to Render Queue for three books: one with a starred take, two without (custom).
                let picks = ["The Yosemite", "A Thousand-Mile Walk to the Gulf", "Steep Trails"]
                let ids = picks.compactMap { title in state.books.first { $0.title == title }?.id }
                host(AddToQueueSheet(bookIDs: ids).environment(state),
                     to: dir.appendingPathComponent("library-add-to-queue-\(suffix).png"))
                if demo, appearance == .aqua {
                    await queueStyleShot(state: state, window: window, bookIDs: ids,
                                         to: dir.appendingPathComponent("library-add-to-queue-style-\(suffix).png"))
                }
                window.setContentSize(size)
                if demo { await voiceShots(state: state, window: window, suffix: suffix, to: dir) { await shot($0, wait: $1) } }
                if demo, appearance == .aqua {
                    // A first launch: no books yet.
                    let (books, takes, jobs, status) = (state.books, state.takes, state.jobs, state.status)
                    state.books = []
                    state.takes = [:]
                    state.jobs = [:]
                    state.status = PreviewData.idleStatus
                    state.goHome()
                    await shot("studio-home-empty")
                    (state.books, state.takes, state.jobs, state.status) = (books, takes, jobs, status)
                }
                state.showsHome = false
                state.tab = .chapters
                await shot("studio-chapters")
                await readShots(state: state, demo: demo, light: appearance == .aqua, shot: shot)
                state.tab = .tune
                await shot("studio-tune")
                if demo { await pickerShots(state: state, window: window, suffix: suffix, to: dir) }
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
                if demo {
                    let size = window.frame.size
                    window.setContentSize(NSSize(width: 1000, height: 600))
                    await shot("studio-render-progress-small", wait: 1.2)
                    await restore(window, to: size)
                }
                await renderShots(state: state, window: window, demo: demo, light: appearance == .aqua, suffix: suffix, to: dir, shot: shot)
                state.setRenderPage(.automatic, bookID: bookID)
                if demo { await playerShots(state: state, window: window, light: appearance == .aqua, suffix: suffix, to: dir, shot: shot) }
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
        if let light { files += light() }
        if options?.isHalf == true {
            print(files.joined(separator: "\n"))
        } else if let options {
            if options.lists { print(SnapshotOptions.names(of: files).joined(separator: "\n")) }
            let unknown = options.unknown(among: files)
            if !unknown.isEmpty {
                // The names this run didn't come by: the other appearance's, and on your own books the demo's of both.
                for other in SnapshotOptions.Appearance.allCases where !demo || !options.appearances.contains(other) {
                    files += again(SnapshotOptions.listing(other))?() ?? []
                }
                fail(SnapshotOptions.message(about: unknown, files: files, onOwnData: demo ? [] : options.appearances))
            }
        }
        NSApp.terminate(nil)
    }

    /// This app again, for the other appearance's pictures or names: gives the names it came by, once it has ended.
    private static func again(_ arguments: [String]) -> (() -> [String])? {
        let (half, output) = (Process(), Pipe())
        half.executableURL = Bundle.main.executableURL
        half.arguments = arguments
        half.standardOutput = output
        guard (try? half.run()) != nil else { return nil }
        return {
            let names = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            half.waitUntilExit()
            if half.terminationStatus != 0 { fail("the run for the other appearance failed") }
            return names.split(separator: "\n").map(String.init)
        }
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

    /// Another Mac with downloads: the Library with its badges and "Downloaded" filter, a book's chapters with their
    /// download buttons and sizes, and the Library offline (only the stored books). Hosted: the window can't draw the
    /// sidebar. These states are set up in memory; the demo never touches this Mac's Offline folder.
    private static func offlineLibraryShots(to dir: URL) {
        let size = CGSize(width: 1240, height: 740)
        let remote = PreviewData.appState(remote: true)
        remote.page = .library
        host(LibraryView(importAction: {}).environment(remote), size: CGSize(width: 1240, height: 1180),
             to: dir.appendingPathComponent("studio-library-downloads-light.png"))
        let chapters = PreviewData.appState(tab: .chapters, remote: true)
        host(ChaptersView(book: PreviewData.book).environment(chapters), size: size,
             to: dir.appendingPathComponent("studio-chapters-downloads-light.png"))
        let offline = PreviewData.appState(status: nil, connection: .unreachable("offline"), tab: .chapters, remote: true)
        offline.page = .library
        host(LibraryView(importAction: {}).environment(offline), size: size,
             to: dir.appendingPathComponent("studio-library-offline-light.png"))
    }

    /// Browse on Studio from another Mac: Travels in Alaska's folder on the Studio with a chapter selected; in the light
    /// run also a download under way and the Studio's switch off. The listing is the demo's (`PreviewData.studioFolder`):
    /// nothing is asked of a Studio and nothing is written to ~/Downloads.
    private static func browseShots(_ remote: AppState, suffix: String, to dir: URL) {
        let folder = PreviewData.studioFolder
        let request = BrowseRequest(bookID: PreviewData.thirdBook.id, path: folder.path)
        let chapter = folder.entries.first { $0.name.hasPrefix("03 ") }.map(\.name)
        host(BrowseStudioSheet(request: request, listing: .folder(folder), selection: Set([chapter].compactMap { $0 }))
                .environment(remote),
             to: dir.appendingPathComponent("browse-on-studio-\(suffix).png"))
        guard suffix == "light" else { return }
        if let m4b = folder.entries.last, let size = m4b.size {
            let progress = BrowseProgress(name: m4b.name, index: 1, count: 1, written: size * 37 / 100, total: size)
            host(BrowseStudioSheet(request: request, listing: .folder(folder), selection: [m4b.name], progress: progress)
                    .environment(remote),
                 to: dir.appendingPathComponent("browse-on-studio-downloading-light.png"))
        }
        host(BrowseStudioSheet(request: request, listing: .off).environment(remote),
             to: dir.appendingPathComponent("browse-on-studio-off-light.png"))
    }

    static func host(_ view: some View, size fixed: CGSize? = nil, to url: URL) {
        guard draws(url) else { return }
        write(hosted(view, size: fixed).view, to: url)
    }

    /// `host`, with the view's list scrolled to its last row first (a list builds its rows over a few turns of the loop).
    static func hostScrolledToEnd(_ view: some View, size: CGSize, to url: URL) async {
        guard draws(url) else { return }
        let (host, window) = hosted(view, size: size)
        for _ in 0..<3 {
            try? await Task.sleep(for: .seconds(0.3))
            if let table = tables(in: host).first { table.scrollRowToVisible(table.numberOfRows - 1) }
            host.layoutSubtreeIfNeeded()
        }
        withExtendedLifetime(window) { write(host, to: url) }
    }

    private static func tables(in view: NSView) -> [NSTableView] {
        (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables(in:))
    }

    /// The view in a window of its own that is never shown, laid out.
    static func hosted(_ view: some View, size fixed: CGSize?) -> (view: NSView, window: NSWindow) {
        // Opaque: a hosted view draws on a clear background (dark captures looked blank).
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let size = fixed ?? host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        return (host, window)
    }

    /// The size back, and a moment to lay it out: a covered window that is given another page at once can keep showing the old one.
    private static func restore(_ window: NSWindow, to size: NSSize) async {
        window.setContentSize(size)
        try? await Task.sleep(for: .seconds(0.3))
    }

    /// Rendering with the waiting books' settings open, in a wide window and in the narrowest one, and what a direction opens.
    private static func queueShots(state: AppState, window: NSWindow, suffix: String, to dir: URL,
                                   shot: (String, Double) async -> Void) async {
        let size = window.frame.size
        state.openQueueSettings = Set(state.liveQueue.upNext.map(\.id))
        await shot("studio-rendering-settings", 1.2)
        window.setContentSize(NSSize(width: 1000, height: 1800))    // the system's card stands above the waiting books
        await shot("studio-rendering-narrow", 1.2)
        state.openQueueSettings = []
        window.setContentSize(NSSize(width: 1000, height: 600))
        await shot("studio-rendering-small", 1.2)
        await restore(window, to: size)
        if let direction = state.liveQueue.upNext.first?.job.settings?.direction {
            host(DirectionText(direction: direction), to: dir.appendingPathComponent("rendering-direction-\(suffix).png"))
        }
    }

    /// Render's setup page, in the window as it opens and as small as it gets, and what its buttons open.
    private static func renderShots(state: AppState, window: NSWindow, demo: Bool, light: Bool, suffix: String, to dir: URL,
                                    shot: (String, Double) async -> Void) async {
        guard let book = state.selectedBook else { return }
        let style = state.bookStyle(book.id)
        defer { state.setBookStyle(style, bookID: book.id) }
        state.setRenderPage(.setup, bookID: book.id)
        var before = style.settings
        (before.expressiveness, before.direction) = (75, "A little faster, with a smile.")
        state.setBookStyle(.custom(before), bookID: book.id)
        if let take = state.takes(for: book.id).first(where: { $0.id == "t_0004" }) { state.useForWholeBook(take) }
        // Something to replace: chapter 3 (paragraphs failed).
        state.changeRenderSelection(for: book) { $0.add(["s05"]) }
        await shot("studio-render", 1.2)
        let size = window.frame.size
        window.setContentSize(NSSize(width: 1000, height: 600))
        await shot("studio-render-small", 1.2)
        window.setContentSize(size)
        // Behind Change…: the takes, and your own settings (with those from before the take).
        for (name, choosingVoice) in [("studio-render-takes", false), ("studio-render-custom", true)] {
            state.styleEdit = StyleEdit(bookID: book.id, choosingVoice: choosingVoice)
            await sheetShot(of: window, to: dir.appendingPathComponent("\(name)-\(suffix).png"))
            state.styleEdit = nil
            await sheetCloses(on: window)
        }
        if light {
            // The chapters that need attention, with the details open.
            state.changeRenderSelection(for: book) { $0.select(RenderScopeModel(book: book).attentionIDs) }
            state.renderDetailsExpanded = true
            await shot("studio-render-attention", 1.2)
            state.renderDetailsExpanded = false
            state.renderChoosing.insert(book.id)
            state.renderLeftOutExpanded = true
            await shot("studio-render-choose", 1.2)
            state.renderChoosing.remove(book.id)
            state.renderLeftOutExpanded = false
        }
        state.renderSelections[book.id] = nil
        // The popover behind a chapter's ⓘ (popovers are windows of their own).
        for (id, name) in [("s05", "paragraphs"), ("s15", "failed")] {
            guard let section = book.sections.first(where: { $0.id == id }) else { continue }
            host(ChapterInfoView(book: book, section: section).environment(state),
                 to: dir.appendingPathComponent("render-attention-\(name)-\(suffix).png"))
        }
        guard demo else { return }
        let small = CGSize(width: 788, height: 560)   // what the smallest window leaves it
        let unread = PreviewData.unreadStyleState()
        host(RenderView(book: unread.selectedBook ?? book).environment(unread), size: small,
             to: dir.appendingPathComponent("studio-render-unread-\(suffix).png"))
        // A render that waits behind another one, as the service tells of it: its chapters aren't known yet.
        let waiting = PreviewData.appState(tab: .render)
        for id in Array(waiting.jobs.keys) where waiting.jobs[id]?.status == .queued { waiting.jobs[id]?.chapters = [] }
        host(RenderView(book: PreviewData.secondBook).environment(waiting), size: small,
             to: dir.appendingPathComponent("studio-render-queued-\(suffix).png"))
        // Add to Queue held back by two of its books, and why.
        unread.setBookStyle(.custom(.defaults(voice: "drama3-grandfather")), bookID: book.id)
        host(AddToQueueSheet(bookIDs: [book.id, unread.selectedBook?.id ?? ""]).environment(unread),
             to: dir.appendingPathComponent("library-add-to-queue-held-\(suffix).png"))
        let gone = PreviewData.appState(tab: .render)
        gone.setRenderPage(.setup, bookID: book.id)
        gone.setBookStyle(.custom(.defaults(voice: "drama3-grandfather")), bookID: book.id)
        host(RenderView(book: book).environment(gone), size: small, to: dir.appendingPathComponent("studio-render-voice-gone-\(suffix).png"))
    }

    /// Add to Render Queue over the Library, and one of its books' Change… over that.
    private static func queueStyleShot(state: AppState, window: NSWindow, bookIDs: [String], to url: URL) async {
        guard draws(url), let book = bookIDs.first.flatMap({ state.book(id: $0) }) else { return }
        // SwiftUI builds its accessibility elements once something asks for them as VoiceOver does.
        let ask = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        if NSApp.responds(to: ask) { _ = NSApp.perform(ask, with: NSNumber(value: true), with: "AXEnhancedUserInterface") }
        state.queueSheetBookIDs = bookIDs
        if let sheet = await sheet(over: window) {
            await settled(sheet, within: 1.4)
            press("Change how \(book.title) will sound", in: sheet.contentView)
            await sheetShot(of: sheet, to: url)
        }
        state.queueSheetBookIDs = nil
        await sheetCloses(on: window)
    }

    /// Presses the control with this label, as VoiceOver does.
    private static func press(_ label: String, in element: NSObject?) {
        func text(_ element: NSObject) -> String? {
            let selector = NSSelectorFromString("accessibilityLabel")
            return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() as? String : nil
        }
        func find(_ element: NSObject) -> NSObject? {
            if text(element) == label { return element }
            let selector = NSSelectorFromString("accessibilityChildren")
            guard element.responds(to: selector) else { return nil }
            let children = element.perform(selector)?.takeUnretainedValue() as? [NSObject] ?? []
            return children.lazy.compactMap(find).first
        }
        let press = NSSelectorFromString("accessibilityPerformPress")
        guard let found = element.flatMap(find), found.responds(to: press) else {
            return FileHandle.standardError.write(Data("snapshot: nothing to press\n".utf8))
        }
        found.perform(press)
    }

    /// The sheet over a window (or over another sheet).
    static func sheetShot(of window: NSWindow, to url: URL) async {
        guard draws(url) else { return }
        guard let sheet = await sheet(over: window) else {
            return FileHandle.standardError.write(Data("snapshot: no sheet for \(url.lastPathComponent)\n".utf8))
        }
        await write(sheet, within: 1.4, to: url)
    }

    /// The window's sheet once it is there.
    private static func sheet(over window: NSWindow) async -> NSWindow? {
        await turns(within: 1.4) { window.attachedSheet != nil }
        return window.attachedSheet
    }

    static func sheetCloses(on window: NSWindow) async {
        await turns(within: 0.8) { window.attachedSheet == nil }
    }

    /// Waits until this is so, `seconds` at most.
    private static func turns(within seconds: Double, _ isSo: () -> Bool) async {
        let end = ContinuousClock.now + .seconds(seconds)
        while !isSo(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// The passage picker (Choose… on Tune) as the sheet it is: searching "valley" with two
    /// sentences of Ch. 3 selected; and, in the light run, the chapter list with a passage that
    /// starts and ends inside paragraphs. Also reports whether the sheet can be resized.
    private static func pickerShots(state: AppState, window: NSWindow, suffix: String, to dir: URL) async {
        guard let book = state.selectedBook, let text = state.sectionText(bookID: book.id, sectionID: "s05"),
              let section = book.sections.first(where: { $0.id == "s05" }) else { return }
        let (passage, search) = (state.passages[book.id], state.pickerSearch)
        func open(_ range: SentenceRange, search: String, name: String) async {
            let url = dir.appendingPathComponent("\(name)-\(suffix).png")
            guard draws(url) else { return }
            state.passages[book.id] = PassageBuilder.passage(range, in: text, section: section)
            state.pickerSearch = search
            state.choosingPassage = true
            guard let sheet = await sheet(over: window) else {
                FileHandle.standardError.write(Data("snapshot: no passage picker sheet\n".utf8))
                return
            }
            FileHandle.standardError.write(Data("snapshot: picker sheet \(sheet.frame.size) resizable=\(sheet.styleMask.contains(.resizable)) min=\(sheet.contentMinSize) max=\(sheet.contentMaxSize)\n".utf8))
            await write(sheet, within: 1.8, to: url)
            // Resized by you, it keeps its size while what it shows changes.
            sheet.setContentSize(NSSize(width: 1240, height: 820))
            state.pickerSearch = search.isEmpty ? "snow" : ""
            await settled(sheet, within: 0.8)
            FileHandle.standardError.write(Data("snapshot: picker sheet after resizing and searching \(sheet.contentLayoutRect.size)\n".utf8))
            state.choosingPassage = false
            await sheetCloses(on: window)
        }
        // ¶ 6, the sentence "…above the Valley" and the next one.
        let ride = SentenceRef(segment: 5, sentence: 2)
        await open(SentenceRange(ride, SentenceRef(segment: 5, sentence: 3)), search: "valley", name: "passage-picker-search")
        if suffix == "light" {
            await open(SentenceRange(SentenceRef(segment: 2, sentence: 3), SentenceRef(segment: 3, sentence: 1)), search: "",
                       name: "passage-picker")
        }
        (state.passages[book.id], state.pickerSearch) = (passage, search)
    }

    /// The Read page: Ch. 3 playing (word timings) as Text and as the EPUB's page; in the demo's
    /// light run also Ch. 1 in sepia (timed by paragraph, being aligned) and Ch. 7 (not rendered).
    private static func readShots(state: AppState, demo: Bool, light: Bool, shot: (String, Double) async -> Void) async {
        let bookID = state.selectedBookID ?? PreviewData.bookID
        state.tab = .read
        await state.openReaderSection("s05", bookID: bookID)
        if demo, let doc = state.readerDocument(bookID: bookID, sectionID: "s05"), doc.segments.count > 3,
           doc.segments[3].words.count > 40 {
            // Mid-paragraph in ¶ 3: the word under the faked time and its sentence are highlighted.
            await state.playReader(doc, at: doc.segments[3].words[40].t0 + 0.05)
        }
        await shot("studio-read", 1.6)
        state.changeReaderPlace(bookID: bookID) { $0.view = .original }
        await shot("studio-read-original", 3.5)
        state.changeReaderPlace(bookID: bookID) { $0.view = .text }
        if demo {
            // Three sentences of ¶ 3 selected: Tune this passage in the toolbar. Back in Text while
            // the chapter still plays, the page opens at the voice in ¶ 3; then it stops.
            try? await Task.sleep(for: .seconds(0.8))
            state.player.stop()
            if let doc = state.readerDocument(bookID: bookID, sectionID: "s05") {
                state.changeReaderSelection(doc) { $0.drag(from: SentenceRef(segment: 3, sentence: 1), to: SentenceRef(segment: 3, sentence: 3)) }
            }
            await shot("studio-read-selection", 1.4)
            state.clearReaderSelection()
            // A dark page in the light app and a light one in the dark: the title bar has the app's own look.
            state.changeReaderPlace(bookID: bookID) { $0.theme = light ? .night : .sepia }
            await shot("studio-read-other-theme", 1.4)
            state.changeReaderPlace(bookID: bookID) { $0.theme = nil }
        }
        if demo, light {
            state.changeReaderPlace(bookID: bookID) { $0.theme = .sepia; $0.textSize = 18 }
            await state.openReaderSection("s03", bookID: bookID)
            if let doc = state.readerDocument(bookID: bookID, sectionID: "s03"), doc.segments.count > 2 {
                await state.playReader(doc, at: doc.segments[2].startS + 4)
            }
            await shot("studio-read-sepia", 1.6)
            state.player.stop()
            await state.openReaderSection("s09", bookID: bookID)
            state.changeReaderPlace(bookID: bookID) { $0.theme = nil; $0.textSize = ReaderTextSize.standard }
            await shot("studio-read-not-rendered", 1.6)
            // Chapter 7 isn't rendered: a click on a sentence of ¶ 2 reads it live with Drama 3.
            if let doc = state.readerDocument(bookID: bookID, sectionID: "s09"), doc.segments.count > 2 {
                await state.playReader(doc, segment: 2, target: .sentence(5))
            }
            await shot("studio-read-live", 1.6)
            state.player.stop()
            // The end of chapter 1 with "Continue to next chapter" off: the next one, a click away.
            state.setReaderContinues(false)
            await state.openReaderSection("s03", bookID: bookID)
            if let doc = state.readerDocument(bookID: bookID, sectionID: "s03"), let audio = doc.audio, let item = doc.item {
                await state.playReader(doc, at: max(0, audio.durationS - 1.5))
                state.player.pause()
                await state.continueReading(after: item)
            }
            await shot("studio-read-chapter-end", 1.6)
            state.player.stop()
            state.setReaderContinues(true)
            // Pages: chapter 3 as two pages side by side, the sentence being read
            // highlighted.
            await state.openReaderSection("s05", bookID: bookID)
            state.changeReaderPlace(bookID: bookID) { $0.layout = .pages }
            if let doc = state.readerDocument(bookID: bookID, sectionID: "s05"), doc.segments.count > 3,
               doc.segments[3].words.count > 40 {
                await state.playReader(doc, at: doc.segments[3].words[40].t0 + 0.05)
            }
            await shot("studio-read-pages", 1.6)
            state.player.stop()
            state.changeReaderPlace(bookID: bookID) { $0.layout = .scroll }
        }
        state.player.stop()
    }

    /// The player under every page: a chapter, one read live, a take with its A/B pair, one still loading, the Read page
    /// before anything plays, the smallest window; then other pages while a chapter plays, and the menu bar panel.
    private static func playerShots(state: AppState, window: NSWindow, light: Bool, suffix: String, to dir: URL,
                                    shot: (String, Double) async -> Void) async {
        let bookID = PreviewData.bookID
        let size = NSSize(width: 1240, height: 740)
        let smallest = NSSize(width: 1000, height: 600)   // the window's `minWidth`, `minHeight`
        func playChapter() async {
            await state.playChapter(bookID: bookID, sectionID: "s05", title: "")
            state.player.seek(to: 256)
        }
        state.tab = .read
        state.rememberReaderParagraph("s05.p001", bookID: bookID)   // where the Read page's pictures leave it, drawn or not
        await state.openReaderSection("s05", bookID: bookID)
        await shot("player-ready", 1.6)
        await playChapter()
        await shot("player-chapter", 1.6)
        // Another chapter on the page: it offers its own.
        await state.openReaderSection("s03", bookID: bookID)
        await shot("player-another-chapter", 1.6)
        window.setContentSize(smallest)
        await shot("player-another-chapter-narrow", 1.2)
        window.setContentSize(size)
        if light {
            state.changeReaderPlace(bookID: bookID) { $0.theme = .sepia }
            await shot("player-sepia", 1.2)
            state.changeReaderPlace(bookID: bookID) { $0.theme = nil }
        }
        state.stopPlayback()
        await state.openReaderSection("s09", bookID: bookID)
        await shot("player-ready-live", 1.6)
        if let doc = state.readerDocument(bookID: bookID, sectionID: "s09"), doc.segments.count > 2 {
            await state.playReader(doc, segment: 2, target: .sentence(5))
        }
        await shot("player-live", 1.6)
        state.stopPlayback()
        // Offline, a chapter that was never rendered on the page: with nothing playing, then while a downloaded one plays.
        PreviewData.setOffline(true, on: state)
        await shot("player-offline-ready", 1.2)
        await playChapter()
        await shot("player-offline-not-downloaded", 1.2)
        state.stopPlayback()
        PreviewData.setOffline(false, on: state)
        await state.openReaderSection("s05", bookID: bookID)
        state.tab = .chapters
        PreviewData.showLoading("s05", on: state)
        await shot("player-loading", 1.2)
        state.stopPlayback()
        // Other pages while a chapter plays.
        await playChapter()
        await shot("player-chapters", 1.2)
        state.tab = .tune
        await shot("player-tune", 1.2)
        state.tab = .render
        state.setRenderPage(.setup, bookID: bookID)
        await shot("player-render", 1.2)
        state.setRenderPage(.automatic, bookID: bookID)
        state.goHome()
        await shot("player-home", 1.2)
        state.goLibrary()
        await shot("player-library", 1.2)
        state.goRendering()
        await shot("player-rendering", 1.2)
        host(PanelView().environment(state), to: dir.appendingPathComponent("panel-playing-\(suffix).png"))
        state.stopPlayback()
        state.page = .book
        state.tab = .tune
        if let take = state.selectedTake {
            state.player.showPreview(take: take, at: 33.0, playing: true)
            await shot("player-take-ab", 1.2)
            window.setContentSize(smallest)
            await shot("player-narrow", 1.2)
            window.setContentSize(size)
            state.stopPlayback()
        }
    }

    static func write(_ view: NSView?, to url: URL) {
        guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// The window, with its toolbar and title, once it stops changing or after `limit` seconds.
    static func write(_ window: NSWindow, within limit: Double, to url: URL) async {
        let drawing = await settled(window, within: limit)
        if drawing.isLoading { warn("\(url.lastPathComponent): its page wasn't there after \(limit) s, so it may be blank") }
        try? drawing.pixels?.representation(using: .png, properties: [:])?.write(to: url)
    }

    @discardableResult
    private static func settled(_ window: NSWindow, within limit: Double) async -> Drawing {
        await Settling.drawing(within: .seconds(limit), quiet: .milliseconds(300), every: .milliseconds(50), isLoading: \.isLoading) {
            await Drawing(window)
        }
    }

    /// A window's pixels, with each web view's own snapshot drawn over its place (a web view draws in
    /// another process, so `cacheDisplay` leaves it blank). Equal when every pixel is.
    private struct Drawing: Equatable {
        var pixels: NSBitmapImageRep?
        /// Whether a book's page wasn't there yet as the drawing began.
        var isLoading = false

        @MainActor init(_ window: NSWindow) async {
            guard let view = window.contentView?.superview ?? window.contentView else { return }
            view.layoutSubtreeIfNeeded()
            let pages = Snapshot.webViews(in: view).filter { !$0.isHiddenOrHasHiddenAncestor }
            isLoading = pages.contains(where: \.isLoadingPage)
            view.display()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            for web in pages {
                guard let image = try? await web.takeSnapshot(configuration: nil) else { continue }
                var frame = web.convert(web.bounds, to: view)
                if view.isFlipped { frame.origin.y = view.bounds.height - frame.maxY }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                image.draw(in: frame)
                NSGraphicsContext.restoreGraphicsState()
            }
            pixels = rep
        }

        static func == (a: Drawing, b: Drawing) -> Bool {
            guard let a = a.pixels, let b = b.pixels, a.size == b.size, a.bytesPerPlane == b.bytesPerPlane,
                  let one = a.bitmapData, let other = b.bitmapData else { return false }
            return memcmp(one, other, a.bytesPerPlane) == 0
        }
    }

    private static func webViews(in view: NSView) -> [BookWebView] {
        (view as? BookWebView).map { [$0] } ?? view.subviews.flatMap(webViews(in:))
    }
}

private extension SnapshotOptions.Appearance {
    var name: NSAppearance.Name { self == .dark ? .darkAqua : .aqua }
}

/// The player in every state and at the widths where what fits changes (`player-gallery-{light,dark}.png`).
private struct PlayerGallery: View {
    var samples: [PreviewData.PlayerSample]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(samples.enumerated()), id: \.offset) { _, sample in
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(sample.name), \(Int(sample.width)) pt").font(.caption).foregroundStyle(.secondary)
                    PlaybackBar()
                        .environment(sample.state)
                        .environment(\.controlPose, sample.pose)
                        .frame(width: sample.width)
                }
            }
        }
        .padding(24)
    }
}

/// The sidebar's footer at its narrowest, usual and widest, and what its status button's popover says
/// (`sidebar-footer-{light,dark}.png`).
private struct SidebarFooterGallery: View {
    private var states: [(String, AppState)] {
        var quiet = PreviewData.status
        quiet.job = nil
        quiet.models.busy = nil
        var reading = quiet
        reading.zotero.active = true
        let importing = PreviewData.appState()
        importing.runningImports = 1
        let offline = PreviewData.appState(status: nil, connection: .unreachable("offline"), remote: true)
        offline.workOffline = true
        let refused = PreviewData.appState(remote: true)
        refused.handle(.problem(Refusal.badRemoteKey.message))
        return [("Ready", PreviewData.appState(status: quiet)), ("Rendering", PreviewData.appState()),
                ("Reading in Zotero", PreviewData.appState(status: reading)),
                ("Another Mac", PreviewData.appState(status: quiet, remote: true)),
                ("Nothing loaded", PreviewData.appState(status: PreviewData.idleStatus)),
                ("Service down", PreviewData.appState(status: nil, connection: .unreachable("down"))),
                ("Key refused", refused), ("Importing", importing), ("Offline", offline)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(states.enumerated()), id: \.offset) { _, sample in
                Text(sample.0).font(.caption).foregroundStyle(.secondary)
                HStack(alignment: .center, spacing: 18) {
                    ForEach([190, 212, 300], id: \.self) { (width: CGFloat) in
                        SidebarFooter(importAction: {}).environment(sample.1)
                            .frame(width: width)
                            .border(.primary.opacity(0.12))
                    }
                    ServiceDetails().environment(sample.1).popoverLook()
                }
            }
        }
        .padding(24)
    }
}

/// Every state a control has in the galleries; hover, press and focus are posed.
private enum Pose: String, CaseIterable, Identifiable {
    case normal = "Normal", hover = "Hover", pressed = "Pressed", focused = "Focused", disabled = "Disabled"

    var id: Self { self }

    /// `segment`: the part of the control that is hovered or pressed.
    func pose(segment: Int? = nil) -> ControlPose {
        ControlPose(hovered: self == .hover, pressed: self == .pressed, focused: self == .focused, segment: segment)
    }
}

/// A name, and what it names beside it.
private struct GalleryRow<Content: View>: View {
    var name: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 16) {
            Text(name).font(.caption).foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
            content
        }
    }
}

/// The choice bar and the button styles (`controls-{light,dark}.png`).
private struct ControlsGallery: View {
    private static let steps = [
        ChoiceItem(value: 0, title: "Chapters", symbol: "list.bullet"),
        ChoiceItem(value: 1, title: "Read", symbol: "book"),
        ChoiceItem(value: 2, title: "Tune", symbol: "slider.horizontal.3"),
        ChoiceItem(value: 3, title: "Render", symbol: "waveform"),
    ]
    private static let mixed = [
        ChoiceItem(value: 0, title: "Monotone"), ChoiceItem(value: 1, title: "Natural"),
        ChoiceItem(value: 2, title: "Slightly lively", isEnabled: false),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choice bar, regular and compact").font(.headline)
            GalleryRow(name: "Selected") { ChoiceBar("Step", selection: .constant(2), items: Self.steps) }
            GalleryRow(name: "Hover") { bar(ControlPose(hovered: true, segment: 1)) }
            GalleryRow(name: "Pressed") { bar(ControlPose(pressed: true, segment: 1)) }
            GalleryRow(name: "Focused") { bar(ControlPose(focused: true)) }
            GalleryRow(name: "Disabled") { ChoiceBar("Step", selection: .constant(2), items: Self.steps).disabled(true) }
            GalleryRow(name: "Compact") { ChoiceBar("Step", selection: .constant(0), items: Self.steps, size: .compact) }
            GalleryRow(name: "One off") { ChoiceBar("Level", selection: .constant(1), items: Self.mixed) }
            Text("Actions: primary, secondary, icon (32 and 40), play").font(.headline)
            ForEach(Pose.allCases) { pose in
                GalleryRow(name: pose.rawValue) {
                    HStack(spacing: 14) {
                        Button("Render 3 Chapters", systemImage: "waveform") {}.buttonStyle(PrimaryActionStyle())
                        Button("Change…") {}.buttonStyle(SecondaryActionStyle())
                        Button("Play sample", systemImage: "play.fill") {}.buttonStyle(SecondaryActionStyle())
                        Button("Back 15 seconds", systemImage: "gobackward.15") {}.buttonStyle(IconActionStyle())
                        Button("Next", systemImage: "forward.end.fill") {}.buttonStyle(IconActionStyle(size: 40))
                        Button("Play", systemImage: "play.fill") {}.buttonStyle(PlayActionStyle())
                    }
                    .environment(\.controlPose, pose.pose())
                    .disabled(pose == .disabled)
                }
            }
        }
        .padding(24)
        .frame(width: 700, alignment: .leading)
    }

    private func bar(_ pose: ControlPose) -> some View {
        ChoiceBar("Step", selection: .constant(2), items: Self.steps).environment(\.controlPose, pose)
    }
}

/// Cards, pills, rows with a switch and the ⓘ (`controls-cards-{light,dark}.png`).
private struct CardsGallery: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choice cards: the first is chosen").font(.headline)
            ForEach(Pose.allCases) { pose in
                GalleryRow(name: pose.rawValue) {
                    cards.environment(\.controlPose, pose.pose()).disabled(pose == .disabled)
                }
            }
            GalleryRow(name: "Column") {
                VStack(spacing: 8) {
                    ChoiceCard(title: "Scroll with the voice", isSelected: false) {}
                    ChoiceCard(title: "Turn the pages", isSelected: true) {}
                }
                .choiceCards("Advance")
                .frame(width: 280)
            }
            Text("Toggle pills: on, off, with a symbol").font(.headline)
            ForEach(Pose.allCases) { pose in
                GalleryRow(name: pose.rawValue) {
                    HStack(spacing: 8) {
                        TogglePill(title: "Pauses", isOn: .constant(true))
                        TogglePill(title: "Pace", isOn: .constant(false))
                        TogglePill(title: "Breaths", symbol: "wind", isOn: .constant(true))
                        TogglePill(title: "Breaths", symbol: "wind", isOn: .constant(false))
                    }
                    .environment(\.controlPose, pose.pose())
                    .disabled(pose == .disabled)
                }
            }
            Text("Switch rows and the ⓘ").font(.headline)
            ForEach(Pose.allCases) { pose in
                GalleryRow(name: pose.rawValue) {
                    HStack(alignment: .top, spacing: 44) {
                        VStack(spacing: 4) {
                            SwitchRow(title: "Read chapter titles", isOn: .constant(true))
                            SwitchRow(title: "Browse on Studio", isOn: .constant(false))
                        }
                        SwitchRow(title: "Check with Whisper", detail: "Redoes a paragraph once if words are wrong",
                                  info: "Whisper listens to each paragraph.", isOn: .constant(true))
                    }
                    .environment(\.controlPose, pose.pose())
                    .disabled(pose == .disabled)
                }
            }
            GalleryRow(name: "Popover") {
                InfoText(text: "Whisper listens to each paragraph after it is read. When words are missing or wrong, the paragraph is read once more.")
                    .popoverLook()
            }
        }
        .padding(24)
        .frame(width: 760, alignment: .leading)
    }

    private var cards: some View {
        HStack(spacing: 10) {
            ChoiceCard(title: "Still to do", detail: "12 chapters", symbol: "circle.dotted", isSelected: true) {}
            ChoiceCard(title: "Need attention", detail: "2 chapters with words that may be wrong", symbol: "exclamationmark.triangle",
                       isSelected: false) {}
            ChoiceCard(title: "Choose chapters", isSelected: false) {}
        }
        .choiceCards("What to render")
    }
}

/// Menu fields with their open lists, and step fields (`controls-fields-{light,dark}.png`).
private struct FieldsGallery: View {
    private static let levels = [
        MenuFieldItem(value: 0, title: "Monotone", detail: "A flat, even read"),
        MenuFieldItem(value: 1, title: "Natural", detail: "Pauses where the thought turns"),
        MenuFieldItem(value: 2, title: "Slightly lively", detail: "More pauses, a slower pace", isEnabled: false),
    ]
    private static let voices: [MenuFieldItem<Int>] = [
        MenuFieldItem(value: 0, title: "The book's voice", symbol: "book"),
    ] + ["Cedar", "Birch", "Ash", "Rowan", "Hazel", "Juniper", "Maple", "Alder"].enumerated().map { i, name in
        MenuFieldItem(value: i + 1, title: "Drama 3 · \(name)", section: i < 5 ? "English" : "中文", isEnabled: i != 2)
    }

    private static let many = (0..<45).map {
        MenuFieldItem(value: $0, title: "Voice \($0)", detail: "Drama 3, made on this Mac", section: $0 < 28 ? "English" : "中文")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Menu field").font(.headline)
            ForEach(Pose.allCases) { pose in
                GalleryRow(name: pose.rawValue) {
                    HStack(spacing: 14) {
                        MenuField("Level", selection: .constant(1), items: Self.levels).frame(width: 180)
                        MenuField("Voice", selection: .constant(0), items: Self.voices).frame(width: 220)
                        MenuField("Voice", selection: .constant(99), items: Self.voices, placeholder: "Choose a voice").frame(width: 180)
                    }
                    .environment(\.controlPose, pose.pose())
                    .disabled(pose == .disabled)
                }
            }
            Text("Its list: as it opens, after ↑ and pressed; with a search field; with 45 voices").font(.headline)
            HStack(alignment: .top, spacing: 18) {
                VStack(spacing: 18) {
                    list(Self.levels, selection: 1)
                    list(Self.levels, selection: 1) { $0.move(-1) }
                    list(Self.levels, selection: 1) { $0.move(-1) }.environment(\.controlPose, ControlPose(pressed: true))
                }
                list(Self.voices, selection: 5)
                list(Self.many, selection: 30)
            }
            Text("Searched, no match, with an accessory").font(.headline)
            HStack(alignment: .top, spacing: 18) {
                list(Self.voices, selection: 5) { $0.search("a") }
                list(Self.voices, selection: 5) { $0.search("willow") }
                list(Self.voices, selection: 2, accessory: true)
            }
            Text("Step field: −, value and + (hover and press on +)").font(.headline)
            ForEach(Pose.allCases) { pose in
                GalleryRow(name: pose.rawValue) {
                    steps.environment(\.controlPose, pose.pose(segment: 2)).disabled(pose == .disabled)
                }
            }
            GalleryRow(name: "Typing") {
                StepField("Pause", value: .constant(0.75), in: 0.2...3, step: 0.05, format: .seconds)
                    .environment(\.controlPose, ControlPose(focused: true, text: "1,2"))
            }
            GalleryRow(name: "At an end") {
                HStack(spacing: 14) {
                    StepField("Pause", value: .constant(0.2), in: 0.2...3, step: 0.05, format: .seconds)
                    StepField("Pause", value: .constant(3), in: 0.2...3, step: 0.05, format: .seconds)
                }
            }
        }
        .padding(24)
        .frame(width: 860, alignment: .leading)
    }

    private var steps: some View {
        HStack(spacing: 14) {
            StepField("Pause", value: .constant(0.75), in: 0.2...3, step: 0.05, format: .seconds)
            StepField("Hold-off", value: .constant(90), in: 0...3_600, step: 15, format: .minutes)
            StepField("Text size", value: .constant(18), in: 10...40, step: 1, format: .points)
            StepField("Line spacing", value: .constant(1.4), in: 1...2, step: 0.1, format: .plain)
        }
    }

    private func list(_ items: [MenuFieldItem<Int>], selection: Int, accessory: Bool = false,
                      _ change: (inout MenuFieldList<Int>) -> Void = { _ in }) -> some View {
        var list = MenuFieldList(items: items, selection: selection)
        change(&list)
        return Group {
            if accessory {
                MenuFieldPopover("Voice", list: list, items: items, selection: selection, width: 220, choose: { _ in }, close: {}) { _ in
                    Button("Play sample", systemImage: "play.fill") {}.buttonStyle(IconActionStyle(size: 28))
                }
            } else {
                MenuFieldPopover("Voice", list: list, items: items, selection: selection, width: 220, choose: { _ in }, close: {}) { _ in
                    EmptyView()
                }
            }
        }
        .popoverLook()
    }
}

extension View {
    /// Roughly what the system draws round a popover's content.
    func popoverLook() -> some View {
        background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.18), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
    }
}
