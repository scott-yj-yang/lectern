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

    @Test func theDirectionFieldTakesTextButNoFiles() async throws {
        let hosted = Hosted(InspectorView(book: PreviewData.book).environment(PreviewData.appState()))
        let field = try #require(await hosted.first(NSTextView.self))
        #expect(await eventually { !field.registeredDraggedTypes.isEmpty })
        #expect(await eventually(within: 5) { field.registeredDraggedTypes == [.string] })
        #expect(fileTypes.isDisjoint(with: field.registeredDraggedTypes))
        // It does not last: AppKit registers the file types again (measured 0.5 s after the field appears, with no layout
        // after it to ask the probe again).
        withKnownIssue("The Direction field takes files again once AppKit re-registers it") {
            field.updateDragTypeRegistration()
            #expect(field.registeredDraggedTypes == [.string])
        }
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

/// Counts how often its subviews are read: once for every visit of a search.
private final class CountedView: NSView {
    @MainActor static var reads = 0
    override var subviews: [NSView] {
        get {
            Self.reads += 1
            return super.subviews
        }
        set { super.subviews = newValue }
    }
}

/// The search for the Direction field's text view runs on the main thread, in a hierarchy as deep as a window's.
@Suite @MainActor struct TextViewSearchTests {
    private static let depth = 16
    private static let frame = NSRect(x: 0, y: 0, width: 100, height: 100)

    /// A chain of views, the first the outermost.
    private func chain() -> [NSView] {
        let views = (0..<Self.depth).map { _ in CountedView(frame: Self.frame) }
        for (outer, inner) in zip(views, views.dropFirst()) { outer.addSubview(inner) }
        return views
    }

    private func search(_ probe: TextDropsOnly.Probe) -> (found: NSTextView?, reads: Int) {
        CountedView.reads = 0
        let found = probe.textView()
        return (found, CountedView.reads)
    }

    @Test func aTextViewFarDownIsFoundVisitingEachViewOnce() {
        let views = chain()
        let text = NSTextView(frame: Self.frame)
        views.last!.addSubview(text)
        let probe = TextDropsOnly.Probe(frame: Self.frame)
        views.first!.addSubview(probe)
        let result = search(probe)
        #expect(result.found === text)
        #expect(result.reads <= Self.depth)
    }

    /// The probe sits deep and the text view hangs off the root: what was searched one level lower isn't searched again.
    @Test func walkingOutwardsSearchesNothingTwice() {
        let views = chain()
        let probe = TextDropsOnly.Probe(frame: Self.frame)
        views.last!.addSubview(probe)
        let text = NSTextView(frame: Self.frame)
        views.first!.addSubview(text)
        let result = search(probe)
        #expect(result.found === text)
        #expect(result.reads <= Self.depth)
    }

    /// Every layout and SwiftUI update asks again.
    @Test func onceTheTextViewTakesTextAloneNothingIsSearchedAgain() async {
        let window = CoverableWindow.make()
        let root = NSView(frame: Self.frame)
        window.contentView = root
        let text = NSTextView(frame: Self.frame)
        let probe = TextDropsOnly.Probe(frame: Self.frame)
        root.addSubview(text)
        root.addSubview(probe)
        probe.apply()
        #expect(await eventually(within: 5) { text.registeredDraggedTypes == [.string] })
        let searches = probe.searches
        for _ in 0..<20 { probe.apply() }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(probe.searches == searches)
    }

    @Test func noTextViewAnywhere() {
        let views = chain()
        let probe = TextDropsOnly.Probe(frame: Self.frame)
        views.last!.addSubview(probe)
        let result = search(probe)
        #expect(result.found == nil)
        #expect(result.reads <= Self.depth)
    }
}
