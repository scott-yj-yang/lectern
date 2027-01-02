import AppKit
import SwiftUI
import Testing
import WebKit
@testable import LecternKit

/// A view in a window nobody sees, with what AppKit registered for drags.
@MainActor
private final class Hosted {
    let window = CoverableWindow.make(width: 1000, height: 1400)

    init(_ view: some View) {
        window.contentView = NSHostingView(rootView: view.frame(width: 1000, height: 1400))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func views<V: NSView>(_ type: V.Type = V.self) -> [V] {
        window.contentView?.layoutSubtreeIfNeeded()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return window.contentView.map(all)?.compactMap { $0 as? V } ?? []
    }

    /// The first view of a kind, once it is there.
    func first<V: NSView>(_ type: V.Type) async -> V? {
        _ = await eventually { !self.views(V.self).isEmpty }
        return views(V.self).first
    }
}

/// The types with which a drag from the Finder is offered.
private let fileTypes: Set<NSPasteboard.PasteboardType> = [.fileURL, .URL, .init("NSFilenamesPboardType")]

/// AppKit gives a drag to the deepest view registered for it, so a view inside a page that registers for files takes a
/// book away from the window.
@Suite @MainActor struct ViewsThatTakeNoBooksTests {
    @Test func theOriginalPageTakesNoDrags() async throws {
        let page = BookPageView(bookID: "b", sectionID: "s", sync: ReaderPageSync(document: nil), highlight: nil,
                                following: true, css: "", zoom: 1, background: .white, startParagraph: nil,
                                fetch: { _ in (Data("<html><head><title>loaded</title></head><body>x</body></html>".utf8), "text/html") },
                                onEvent: { _ in })
        let hosted = Hosted(page)
        let web = try #require(await hosted.first(WKWebView.self))
        #expect(web.registeredDraggedTypes.isEmpty)
        #expect(await eventually { web.title == "loaded" })
        #expect(hosted.views(NSView.self).flatMap(\.registeredDraggedTypes).isEmpty)
    }

    /// The Read page's own text, in both layouts, with its words on the page. It has no text view, the kind that registers by
    /// itself and only later.
    @Test(arguments: ReaderLayout.allCases) func theReadPageTakesNoDrags(_ layout: ReaderLayout) async throws {
        let state = PreviewData.appState(tab: .read), bookID = PreviewData.bookID
        state.changeReaderPlace(bookID: bookID) { $0.layout = layout }
        await state.openReaderSection("s05", bookID: bookID)
        let hosted = Hosted(ReaderView(book: PreviewData.book).environment(state))
        let tree = try AccessibilityTree(of: hosted.window)
        #expect(await tree.find("Contents") != nil)
        if layout == .pages { #expect(await hosted.first(PagedTextCanvas.self) != nil) } else {
            #expect(await eventually { hosted.views(NSScrollView.self).contains { ($0.documentView?.frame.height ?? 0) > 2000 } })
        }
        // Not of any kind: SwiftUI registers what takes files for "public.item".
        #expect(hosted.views(NSView.self).flatMap(\.registeredDraggedTypes).isEmpty)
        #expect(hosted.views(NSTextView.self).isEmpty)
    }

    /// Once it has settled: a text view that is there from the start registers its file types again half a second after
    /// it appears, so nothing earlier than that counts. And again once it has had the focus and lost it: the text view that
    /// edits it goes with the focus, and the other tests that type don't wait for the rest.
    @Test(arguments: ["from the start", "after the focus"])
    func theDirectionBoxTakesNoFilesAtRest(_ rests: String) async throws {
        let hosted = Hosted(InspectorView(book: PreviewData.book).environment(PreviewData.appState()))
        if rests == "after the focus" {
            try await Typing.turn {
                let field = try #require(hosted.views(NSTextField.self).first { $0.acceptsFirstResponder })
                try #require(hosted.window.makeFirstResponder(field))
                try #require(await eventually { !hosted.views(NSTextView.self).isEmpty })
                _ = hosted.window.makeFirstResponder(nil)
                #expect(await eventually(within: 5) { hosted.views(NSTextView.self).isEmpty })
            }
        }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(hosted.views(NSView.self).filter { !fileTypes.isDisjoint(with: $0.registeredDraggedTypes) }.isEmpty)
    }
}

/// A drag as AppKit hands it to a view: what is on `pasteboard`, at `location` in the window.
private final class Drag: NSObject, NSDraggingInfo {
    let pasteboard: NSPasteboard
    let window: NSWindow
    let location: NSPoint

    init(_ pasteboard: NSPasteboard, over view: NSView) {
        self.pasteboard = pasteboard
        window = view.window!
        location = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic] }
    var draggingLocation: NSPoint { location }
    var draggedImageLocation: NSPoint { location }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}

    /// Drops on `view` as AppKit would: entered, then performed unless refused.
    @MainActor func drop(on view: NSView) {
        guard !view.draggingEntered(self).isEmpty else { return }
        _ = view.draggingUpdated(self)
        if view.prepareForDragOperation(self), view.performDragOperation(self) { view.concludeDragOperation(self) }
    }
}

/// A book dropped on a text box that one is typing in.
@Suite @MainActor struct TypingDropTests {
    /// SwiftUI registers a drop target for everything there is.
    private func takesFiles(_ view: NSView) -> Bool {
        !fileTypes.union([.init("public.data"), .init("public.item")]).isDisjoint(with: view.registeredDraggedTypes)
    }

    @Test(.typing) func theBookIsImportedAndTheTextStays() async throws {
        let server = StubServer(), pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/walden.epub") as NSURL])
        let state = AppState(client: localClient(server), gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        (state.status, state.connection) = (PreviewData.idleStatus, .live)
        let text = Locked("")
        let box = DirectionField(text: Binding { text.value } set: { new in text.withLock { $0 = new } }).padding(60)
        let hosted = Hosted(box.bookDrop(state, id: "page").environment(\.dragPasteboard, pasteboard.name))
        let field = try #require(hosted.views(NSTextField.self).first { $0.acceptsFirstResponder })
        try #require(hosted.window.makeFirstResponder(field))
        try #require(await eventually { hosted.window.firstResponder is NSTextView })
        let editor = try #require(hosted.window.firstResponder as? NSTextView)
        editor.insertText("Calm, and slow", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(1_000))   // until AppKit has registered it for files again
        editor.insertText("ly", replacementRange: editor.selectedRange())
        #expect(fileTypes.isDisjoint(with: editor.registeredDraggedTypes))    // also for a drag that comes straight to the box
        #expect(editor.registeredDraggedTypes.contains(.init("NSStringPboardType")))    // text is still dragged into it
        // The drag comes over the page's edge, and then over the box. The Finder may offer the name as text.
        let page = try #require(hosted.views(NSView.self).first { !($0 is NSText) && takesFiles($0) })
        let drag = Drag(pasteboard, over: editor)
        _ = page.draggingEntered(drag)
        #expect(editor.registeredDraggedTypes.isEmpty)
        page.draggingExited(drag)
        #expect(editor.registeredDraggedTypes.contains(.init("NSStringPboardType")) && !takesFiles(editor))
        _ = page.draggingEntered(drag)
        drag.drop(on: page)
        #expect(await eventually(within: 10) { await server.requests.contains { bodyJSON($0)?["path"] as? String == "/tmp/walden.epub" } })
        #expect(hosted.window.firstResponder === editor && editor.string == "Calm, and slowly")
        #expect(!editor.registeredDraggedTypes.isEmpty)
    }
}

/// Drops on the queue's rows and on the line under them.
@Suite @MainActor struct QueueDropTests {
    private static let running = "j_run", second = "j_two", third = "j_three"

    private func state(_ server: StubServer) -> AppState {
        // A preview reorders in memory, so nothing depends on what a stub answers.
        let s = AppState(client: localClient(server), preview: true, readerMemory: ReaderMemory(defaults: nil))
        s.status = PreviewData.idleStatus
        s.connection = .live
        let jobs = [PausedQueueTests.job(Self.running, status: .running), PausedQueueTests.job(Self.second),
                    PausedQueueTests.job(Self.third)]
        for job in jobs { s.jobs[job.id] = job }
        s.queue = PausedQueueTests.queue(jobs)
        return s
    }

    /// Drops what `objects` are on each drop target of the queue in turn (rows from the top, then the line under them).
    private func drop(_ objects: [any NSPasteboardWriting], onTarget index: Int, _ state: AppState) async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        pasteboard.writeObjects(objects)
        let hosted = Hosted(RenderingView().environment(state).environment(\.dragPasteboard, pasteboard.name))
        func targets() -> [NSView] {
            hosted.views(NSView.self).filter { !$0.registeredDraggedTypes.isEmpty }
                .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
        }
        _ = await eventually { targets().count >= 3 }
        let all = targets()
        try #require(all.count >= 3)
        Drag(pasteboard, over: all[index]).drop(on: all[index])
    }

    private func imports(_ server: StubServer) async -> [String] {
        await server.requests.compactMap { bodyJSON($0)?["path"] as? String }
    }

    @Test func aWaitingRenderDroppedOnARowMoves() async throws {
        let server = StubServer()
        let s = state(server)
        try await drop([Self.third as NSString], onTarget: 0, s)
        let moved = await eventually(within: 10) { s.liveQueue.jobs.map(\.id) == [Self.running, Self.third, Self.second] }
        #expect(moved)
    }

    @Test(arguments: [0, 2])
    func aBookDroppedOnTheQueueIsImportedAndMovesNothing(target: Int) async throws {
        let server = StubServer()
        let s = state(server)
        // The Finder also offers the name as text.
        let item = NSPasteboardItem()
        item.setString(URL(fileURLWithPath: "/tmp/walden.epub").absoluteString, forType: .fileURL)
        item.setString(Self.third, forType: .string)
        try await drop([item], onTarget: target, s)
        #expect(await eventually(within: 10) { await imports(server) == ["/tmp/walden.epub"] })
        #expect(s.liveQueue.jobs.map(\.id) == [Self.running, Self.second, Self.third])
    }

    @Test func aBookWithNoTextIsImportedToo() async throws {
        let server = StubServer()
        try await drop([URL(fileURLWithPath: "/tmp/walden.epub") as NSURL], onTarget: 0, state(server))
        #expect(await eventually(within: 10) { await imports(server) == ["/tmp/walden.epub"] })
    }

    @Test(arguments: ["walden.epub", "j_run", "j_gone"])
    func textThatIsNotAWaitingRenderMovesNothing(text: String) async throws {
        let server = StubServer()
        let s = state(server)
        try await drop([text as NSString], onTarget: 2, s)
        try await Task.sleep(for: .milliseconds(300))
        #expect(s.liveQueue.jobs.map(\.id) == [Self.running, Self.second, Self.third])
    }
}

@Suite @MainActor struct OverlappingImportTests {
    @Test func theSpinnerStaysWhileAnotherImportRuns() async throws {
        let server = StubServer()
        let gate = RequestGate()
        let client = APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: tempDir().appending(path: "api.token"),
                               transport: { request in
                                   if bodyJSON(request)?["path"] as? String == "/tmp/slow.epub" { await gate.hold() }
                                   return try await server.handle(request)
                               })
        let s = AppState(client: client, readerMemory: ReaderMemory(defaults: nil))
        let slow = Task { await s.importBook(at: URL(fileURLWithPath: "/tmp/slow.epub")) }
        #expect(await eventually { await gate.held == 1 })
        await s.importBook(at: URL(fileURLWithPath: "/tmp/quick.epub"))
        #expect(s.importing)
        await gate.open()
        await slow.value
        #expect(!s.importing)
    }
}

/// Offline, nothing on screen offers to import.
@Suite @MainActor struct ImportOfflineTests {
    private func offline() -> AppState {
        let s = PreviewData.appState(remote: true)
        s.workOffline = true
        s.books = []
        return s
    }

    private func offers(_ view: some View, _ label: String, _ state: AppState) async throws -> (enabled: Bool, help: String?) {
        let tree = AccessibilityTree(view.environment(state), width: 1000, height: 900)
        let button = try #require(await tree.find(label))
        return (AccessibilityTree.isEnabled(button), AccessibilityTree.help(button))
    }

    @Test func homesDropBox() async throws {
        let box = try await offers(HomeView(importAction: {}), "Choose a Book…", offline())
        #expect(!box.enabled && box.help == "Importing needs the Studio")
    }

    @Test func noBooksYet() async throws {
        let button = try await offers(NoBooksView(importAction: {}), "Import…", offline())
        #expect(!button.enabled && button.help == "Importing needs the Studio")
    }

    @Test func theToolbarsImport() async throws {
        let s = offline()
        let button = try await offers(ImportToolbarButton(state: s, action: {}), "Import", s)
        #expect(!button.enabled && button.help == "Importing needs the Studio")
    }

    @Test func theSidebarsImport() async throws {
        let button = try await offers(SidebarFooter(importAction: {}), "Import book…", offline())
        #expect(!button.enabled && button.help == "Importing needs the Studio")
    }

    @Test func onlineEachOffersIt() async throws {
        let s = PreviewData.appState()
        s.books = []
        #expect(try await offers(NoBooksView(importAction: {}), "Import…", s).enabled)
        #expect(try await offers(ImportToolbarButton(state: s, action: {}), "Import", s).enabled)
    }
}
