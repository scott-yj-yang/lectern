import AppKit
import Testing
@testable import LecternKit

@Suite struct ServiceSummaryTests {
    private func line(_ status: StudioStatus?, serviceUp: Bool = true, offline: Bool = false, remote: Bool = false,
                      connecting: Bool = false) -> (String, ServiceSummary.Level) {
        let line = ServiceSummary.line(status: status, serviceUp: serviceUp, offline: offline, remote: remote,
                                       connecting: connecting)
        return (line.text, line.level)
    }

    /// Drama 3 loaded and nothing running.
    private var ready: StudioStatus {
        var s = PreviewData.status
        s.job = nil
        s.models.busy = nil
        return s
    }

    @Test func readyWithAModelAndIdleWithoutOne() {
        #expect(line(ready) == ("Drama 3 in memory", .ready))
        #expect(line(PreviewData.idleStatus) == ("Nothing in memory", .off))
    }

    @Test func rendering() {
        #expect(line(PreviewData.status) == ("Rendering", .busy))
        var held = PreviewData.status
        held.job = PreviewData.zoteroPausedJob
        #expect(line(held) == ("Drama 3 in memory", .ready))
    }

    @Test func makingVoices() {
        var s = PreviewData.status
        s.job = PreviewData.voicesJob
        #expect(line(s) == ("Making voices", .busy))
        s.job?.status = .paused
        #expect(line(s) == ("Drama 3 in memory", .ready))
    }

    @Test func readingInZoteroComesBeforeTheRender() {
        var s = PreviewData.status
        s.zotero.active = true
        #expect(line(s) == ("Zotero: reading now", .busy))
    }

    @Test func llmLoaded() {
        var s = PreviewData.idleStatus
        s.llm.loaded = true
        #expect(line(s) == ("LLM: loaded", .busy))
    }

    @Test func serviceDownOrOld() {
        #expect(line(nil, serviceUp: false) == ("Service not running", .warning))
        #expect(line(ready, serviceUp: false) == ("Service not running", .warning))
        #expect(line(nil, serviceUp: false, connecting: true) == ("Connecting…", .off))
        var old = ready
        old.service.version = ServiceInfo.legacyVersion
        #expect(line(old) == ("Studio: needs service 0.2", .warning))
    }

    @Test func offline() {
        #expect(line(ready, serviceUp: false, offline: true, remote: true) == ("Offline", .off))
    }

    @Test func anotherMacNamesTheStudio() {
        #expect(line(ready, remote: true) == ("Studio · Drama 3 in memory", .ready))
        #expect(line(nil, serviceUp: false, remote: true) == ("Can't reach the Studio", .warning))
        var old = ready
        old.service.version = ServiceInfo.legacyVersion
        #expect(line(old, remote: true) == ("Studio: needs service 0.2", .warning))
    }

    @Test func everyLevelHasItsOwnSymbol() {
        let symbols = ServiceSummary.Level.allCases.map(\.symbol)
        #expect(Set(symbols).count == symbols.count)
        #expect(symbols.allSatisfy { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil })
    }

    /// The popover says what the busy symbol means, and gives no other size of the Mac's memory than Rendering does.
    @MainActor @Test func thePopoverSaysWhatIsGoingOn() async {
        let state = PreviewData.appState()
        let details = AccessibilityTree(ServiceDetails().environment(state), width: 260, height: 260)
        #expect(await eventually { details.says("Rendering") })
        #expect(details.says("Memory: \(Format.gb(PreviewData.status.memory.freeGb)) free") && !details.says("137.4"))
        state.status = ready
        #expect(await eventually { !details.says("Rendering") })     // the rows say the rest
        #expect(details.says("In memory"))
    }
}

/// What a drag over the Studio window holds: only books make it a drop.
@Suite struct BookDropTests {
    private func books(_ objects: [any NSPasteboardWriting], offline: Bool = false) -> [String] {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects(objects)
        return BookDrop.books(on: pasteboard, offline: offline).map(\.lastPathComponent)
    }

    private func file(_ name: String) -> NSURL { URL(fileURLWithPath: "/tmp/\(name)") as NSURL }

    @Test func takesTheBooksAmongTheFiles() {
        #expect(books([file("a.epub"), file("cover.png"), file("b.PDF")]) == ["a.epub", "b.PDF"])
    }

    /// Importing talks to the Studio.
    @Test func nothingOffline() {
        #expect(books([file("a.epub")], offline: true).isEmpty)
    }

    @Test func nothingForPicturesLinksTextOrAQueueRow() {
        #expect(books([file("cover.png")]).isEmpty)
        #expect(books([NSURL(string: "https://example.com/book.pdf")!]).isEmpty)
        #expect(books(["/tmp/a.epub" as NSString]).isEmpty)
        #expect(books(["j_20261204_0402_9f31" as NSString]).isEmpty)
        #expect(books([]).isEmpty)
    }
}
