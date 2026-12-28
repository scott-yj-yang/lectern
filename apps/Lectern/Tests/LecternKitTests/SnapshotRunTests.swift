import AppKit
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

    // MARK: Not in the way

    @MainActor @Test func aSnapshotRunNeverComesToTheFront() {
        NSApplication.shared.setActivationPolicy(.accessory)
        AppActivation.staysBehind = true
        defer { AppActivation.staysBehind = false }
        AppActivation.bringToFront()
        #expect(NSApp.activationPolicy() == .accessory, "no Dock icon, no menu bar of its own")
    }
}
