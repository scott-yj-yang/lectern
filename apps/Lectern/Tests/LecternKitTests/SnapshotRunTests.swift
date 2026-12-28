import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// Which pictures a snapshot run draws (`Lectern --demo --snapshot DIR`), and how long it waits for one.
@Suite("Snapshot runs")
struct SnapshotRunTests {
    private func options(_ arguments: String...) throws -> SnapshotOptions? {
        try SnapshotOptions(arguments: ["/x/Lectern", "--demo"] + arguments)
    }

    @Test func drawsEverythingInDarkAndLight() throws {
        let all = try #require(try options("--snapshot", "/tmp/s"))
        #expect(all.directory?.path == "/tmp/s")
        #expect(all.appearances == [.dark, .light])
        #expect(all.draws("studio-read-dark"))
        #expect(all.unknown(among: ["panel"]) == [])
    }

    @Test func anOrdinaryLaunchIsNoSnapshotRun() throws {
        #expect(try options() == nil)
    }

    @Test func onlyThePicturesWhoseNamesBeginLikeThis() throws {
        let some = try #require(try options("--snapshot", "/tmp/s", "--only", "settings, studio-tune"))
        #expect(some.draws("settings-light"))
        #expect(some.draws("settings-remote-dark"))
        #expect(some.draws("studio-tune-playing-light"))
        #expect(!some.draws("panel-light"))
        #expect(!some.draws("studio-read-light"))
        #expect(!some.draws("sidebar-light"))
    }

    /// The Read page's pictures are "studio-read…": "read" is enough.
    @Test func studioMayBeLeftOut() throws {
        let some = try #require(try options("--snapshot", "/tmp/s", "--only", "read"))
        #expect(some.draws("studio-read-original-dark"))
        #expect(!some.draws("player-ready-dark"))
    }

    @Test func aNameThatBeginsNoPictureIsUnknown() throws {
        let some = try #require(try options("--snapshot", "/tmp/s", "--only", "read,setings,panel"))
        #expect(some.unknown(among: ["panel", "studio-read", "settings"]) == ["setings"])
    }

    /// A name copied from the folder of pictures.
    @Test func aFilesNameIsKnown() throws {
        let files = ["studio-read-dark", "studio-read-light", "studio-read-sepia-light"]
        let some = try #require(try options("--snapshot", "/tmp/s", "--only", "studio-read-light,read-sepia-light,studio-read"))
        #expect(some.draws("studio-read-light"))
        #expect(!some.draws("panel-light"))
        #expect(some.unknown(among: files) == [])
    }

    @Test func namesAreListedWithoutTheirAppearance() {
        #expect(SnapshotOptions.names(of: ["panel-dark", "studio-read-dark", "panel-light", "studio-read-sepia-light"])
                == ["panel", "studio-read", "studio-read-sepia"])
    }

    /// Asked for in dark, by the run or by the name: the picture exists, but in light.
    @Test(arguments: [["--only", "read-sepia", "--appearance", "dark"], ["--only", "studio-read-sepia-dark"],
                      ["--only", "studio-read-light", "--appearance", "dark"]])
    func aPictureOfTheOtherAppearanceIsNotCalledUnknown(_ arguments: [String]) throws {
        let some = try #require(try SnapshotOptions(arguments: ["/x/Lectern", "--demo", "--snapshot", "/tmp/s"] + arguments))
        let files = ["studio-read-dark", "studio-read-light", "studio-read-sepia-light"]
        let unknown = some.unknown(among: files.filter { file in some.appearances.contains { file.hasSuffix("-" + $0.rawValue) } })
        #expect(unknown == [arguments[1]])
        #expect(SnapshotOptions.message(about: unknown, files: files) == "drawn only in light: \(arguments[1])")
    }

    @Test func aMisspeltNameIsAnsweredWithTheNames() {
        let files = ["studio-read-dark", "studio-read-light", "studio-read-sepia-light"]
        #expect(SnapshotOptions.message(about: ["setings-dark", "read-sepia"], files: files) == """
            drawn only in light: read-sepia
            no picture's name begins with setings-dark. There are:
            studio-read
            studio-read-sepia
            """)
        // Half a name with an appearance is no picture in either.
        #expect(SnapshotOptions.message(about: ["read-sep-dark"], files: files).hasPrefix("no picture's name begins with read-sep-dark."))
    }

    /// A run on your own books came by the pictures it can draw there. `files` are the demo's: of one that is only in the
    /// other appearance, nobody knows whether it needs the demo too.
    @Test func aPictureOnlyTheDemoDrawsIsSaidToNeedIt() {
        let files = ["picker-dark", "picker-light", "studio-read-sepia-light"]
        func message(_ unknown: String..., passed: SnapshotOptions.Appearance...) -> String {
            SnapshotOptions.message(about: unknown, files: files, onOwnData: passed)
        }
        #expect(message("picker", passed: .light) == "drawn only with --demo: picker")
        #expect(message("picker", "read-sepia", passed: .dark, .light) == "drawn only with --demo: picker, read-sepia")
        #expect(message("picker", "read-sepia", passed: .dark) == """
            drawn only with --demo: picker
            drawn only in light, and perhaps only with --demo: read-sepia
            """)
        #expect(message("studio-read-sepia-dark", passed: .dark, .light)
                == "drawn only in light, and perhaps only with --demo: studio-read-sepia-dark")
        #expect(message("piker", passed: .light).hasPrefix("no picture's name begins with piker."))
    }

    /// The other appearance's names, for that message.
    @Test func theOtherAppearancesNamesComeFromADemoRunThatDrawsNothing() throws {
        let arguments = ["/x/Lectern"] + SnapshotOptions.listing(.light)
        let list = try #require(try SnapshotOptions(arguments: arguments))
        #expect(list.lists && list.isHalf)
        #expect(list.appearances == [.light])
        #expect(LaunchIntent.usesDemoData(arguments: arguments))
    }

    /// Chapter 7 read live stands where the page's pictures before it left it: the view comes to rest there too, undrawn.
    @Test func restsAtTheOtherPicturesOfThePage() throws {
        let some = try #require(try options("--snapshot", "/tmp/s", "--only", "studio-read-live,settings"))
        #expect(some.rests(at: "studio-read-light"))
        #expect(some.rests(at: "studio-read-sepia-light"))
        #expect(!some.rests(at: "studio-render-light"))
        #expect(!some.rests(at: "player-ready-light"))
        #expect(try options("--snapshot", "/tmp/s", "--only", "read")?.rests(at: "studio-read-dark") == true)
        #expect(try options("--snapshot", "--list")?.rests(at: "studio-read-dark") == false)
    }

    /// Dark and light are drawn at the same time, light by a second run of the app.
    @Test func theOtherHalfDrawsLightAndLeavesTheNamesToTheFirst() throws {
        let arguments = ["/x/Lectern", "--demo", "--snapshot", "/tmp/s", "--only", "read"]
        #expect(try SnapshotOptions(arguments: arguments)?.isHalf == false)
        let half = try #require(try SnapshotOptions(arguments: ["/x/Lectern"] + SnapshotOptions.lightHalf(of: arguments)))
        #expect(half.isHalf)
        #expect(half.appearances == [.light])
        #expect(half.only == ["read"])
        #expect(half.directory?.path == "/tmp/s")
    }

    @Test func oneAppearance() throws {
        #expect(try options("--snapshot", "/tmp/s", "--appearance", "light")?.appearances == [.light])
        #expect(try options("--snapshot", "/tmp/s", "--appearance", "dark")?.appearances == [.dark])
    }

    @Test func listingDrawsNothingAndNeedsNoFolder() throws {
        let list = try #require(try options("--snapshot", "--list"))
        #expect(list.lists)
        #expect(list.directory == nil)
        #expect(!list.draws("panel-dark"))
    }

    @Test(arguments: [["--snapshot"], ["--snapshot", "--only", "read"], ["--snapshot", "/tmp/s", "--only"],
                      ["--snapshot", "/tmp/s", "--only", ","], ["--snapshot", "/tmp/s", "--only", "--list"],
                      ["--snapshot", "/tmp/s", "--appearance", "blue"], ["--snapshot", "/tmp/s", "--appearance"]])
    func aMistakeIsAnErrorNotAFullRun(_ arguments: [String]) {
        #expect(throws: SnapshotOptions.Mistake.self) { try SnapshotOptions(arguments: ["/x/Lectern"] + arguments) }
    }

    /// Whoever types what the message says gets the demo's names, not a walk through the real service.
    @Test func theMessageNamesTheDemosList() {
        #expect { try SnapshotOptions(arguments: ["/x/Lectern", "--snapshot", "/tmp/s", "--only"]) } throws: {
            ($0 as? SnapshotOptions.Mistake)?.message.contains("--demo --snapshot --list") == true
        }
    }

    // MARK: Waiting

    /// Time passes only while someone sleeps.
    private final class SleptClock: Clock, @unchecked Sendable {
        struct Instant: InstantProtocol {
            var offset: Duration = .zero
            func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
            func duration(to other: Instant) -> Duration { other.offset - offset }
            static func < (a: Instant, b: Instant) -> Bool { a.offset < b.offset }
        }
        private(set) var now = Instant()
        let minimumResolution = Duration.zero
        func sleep(until deadline: Instant, tolerance: Duration?) async { now = max(now, deadline) }
    }

    /// What is taken of a view that draws `looks[n]` after n × 50 ms (the last one from then on), and when.
    @MainActor private func taken(_ looks: [Int], within limit: Duration = .milliseconds(1_200)) async -> (look: Int, at: Duration) {
        let clock = SleptClock()
        let look = await Settling.drawing(within: limit, quiet: .milliseconds(200), every: .milliseconds(50), clock: clock) {
            looks[min(Int(clock.now.offset / .milliseconds(50)), looks.count - 1)]
        }
        return (look, clock.now.offset)
    }

    /// The first drawing comes after a pause: the view needs a moment to take up its new state.
    @MainActor @Test func aStillViewIsTakenAfterTheQuietTime() async {
        #expect(await taken([7]) == (7, .milliseconds(250)))
    }

    /// Two alike in a row are not enough: a page stands still for a moment before it scrolls to its place.
    @MainActor @Test func aMomentsRestIsNotTheEnd() async {
        #expect(await taken([1, 2, 2, 2, 3, 3, 4]) == (4, .milliseconds(500)))
    }

    @MainActor @Test func aViewThatKeepsMovingIsTakenAtTheLimit() async {
        #expect(await taken(Array(0..<1_000)) == (24, .milliseconds(1_200)))
    }

    /// Nothing moves while a page is drawn: at least as much time goes to the page as to drawing it.
    @MainActor @Test func aSlowDrawingLeavesTimeToMove() async {
        let clock = SleptClock()
        var drawing = Duration.zero
        _ = await Settling.drawing(within: .milliseconds(1_200), quiet: .milliseconds(300), every: .milliseconds(50), clock: clock) {
            await clock.sleep(until: clock.now.advanced(by: .milliseconds(200)), tolerance: nil)
            drawing += .milliseconds(200)
            return 1
        }
        #expect(drawing == .milliseconds(400))
        #expect(clock.now.offset - drawing >= .milliseconds(200))
    }

    /// A web page is blank, and still, until it has loaded: what is loading isn't finished, however still it is.
    @MainActor @Test func aViewStillLoadingIsNotTaken() async {
        let clock = SleptClock()
        func look() -> Int { clock.now.offset < .milliseconds(700) ? 0 : 1 }
        let taken = await Settling.drawing(within: .milliseconds(1_200), quiet: .milliseconds(200), every: .milliseconds(50), clock: clock,
                                           isLoading: { $0 == 0 }) { look() }
        #expect(taken == 1)
        #expect(clock.now.offset == .milliseconds(900))
    }

    /// Loaded and drawn are two things: the quiet time starts once it has loaded, even if nothing has changed yet.
    @MainActor @Test func theQuietTimeStartsWhenItHasLoaded() async {
        let clock = SleptClock()
        struct Page: Equatable { var look = 0; var isLoading: Bool; static func == (a: Page, b: Page) -> Bool { a.look == b.look } }
        let taken = await Settling.drawing(within: .milliseconds(1_200), quiet: .milliseconds(200), every: .milliseconds(50), clock: clock,
                                           isLoading: \.isLoading) {
            Page(look: clock.now.offset < .milliseconds(500) ? 0 : 1, isLoading: clock.now.offset < .milliseconds(400))
        }
        #expect(taken.look == 1)
    }

    @MainActor @Test func aViewThatNeverLoadsIsTakenAtTheLimit() async {
        let clock = SleptClock()
        let taken = await Settling.drawing(within: .milliseconds(1_200), quiet: .milliseconds(200), every: .milliseconds(50), clock: clock,
                                           isLoading: { _ in true }) { 7 }
        #expect(taken == 7)
        #expect(clock.now.offset == .milliseconds(1_200))
    }

    /// Blank from the start, before anything is asked for, until the page is there; and again for the next chapter.
    @MainActor @Test func aBooksPageIsLoadingUntilItIsThere() async throws {
        let (first, second) = (RequestGate(), RequestGate())
        func page(_ section: String) -> BookPageView {
            BookPageView(bookID: "b", sectionID: section, sync: ReaderPageSync(document: nil), highlight: nil, following: true,
                         css: "", zoom: 1, background: .white, startParagraph: nil,
                         fetch: { path in
                             await (path.hasSuffix("s1") ? first : second).hold()
                             return (Data("<html><head></head><body>x</body></html>".utf8), "text/html")
                         }, onEvent: { _ in })
        }
        func web(in view: NSView) -> BookWebView? { view as? BookWebView ?? view.subviews.lazy.compactMap(web).first }
        let window = CoverableWindow.make(width: 400, height: 300)
        let host = NSHostingView(rootView: page("s1"))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let shown = try #require(web(in: host))
        #expect(shown.isLoadingPage)
        #expect(await eventually { await first.held == 1 })
        #expect(shown.isLoadingPage)
        await first.open()
        #expect(await eventually { !shown.isLoadingPage })
        host.rootView = page("s2")
        #expect(await eventually { await second.held == 1 })
        #expect(shown.isLoadingPage)
        await second.open()
        #expect(await eventually { !shown.isLoadingPage })
    }

    // MARK: Not in the way

    @MainActor @Test func aSnapshotRunNeverComesToTheFront() {
        NSApplication.shared.setActivationPolicy(.accessory)
        AppActivation.staysBehind = true
        defer { AppActivation.staysBehind = false }
        AppActivation.bringToFront()
        #expect(NSApp.activationPolicy() == .accessory, "no Dock icon, no menu bar of its own")
    }
}
