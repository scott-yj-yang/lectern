import Foundation
import Testing
@testable import LecternKit

/// Opening "Lectern" yourself (Spotlight, Launchpad, Finder) must show something: the app is
/// menu-bar-only, and launchd already starts it at login, so a bare reopen used to do nothing.
@Suite("Opening the app")
struct StudioLaunchTests {

    @Test func loginLaunchStaysInTheMenuBar() {
        #expect(LaunchIntent.opensStudioAtLaunch(arguments: ["/x/Lectern", "--login"]) == false)
    }

    @Test func launchingItYourselfOpensTheStudio() {
        #expect(LaunchIntent.opensStudioAtLaunch(arguments: ["/x/Lectern"]) == true)
        #expect(LaunchIntent.opensStudioAtLaunch(arguments: ["/x/Lectern", "--open-studio"]) == true)
    }

    @Test func snapshotModeManagesItsOwnWindows() {
        #expect(LaunchIntent.opensStudioAtLaunch(arguments: ["/x/Lectern", "--snapshot", "/tmp/s"]) == false)
    }

    /// `--snapshot --list` walks through every page to print the names: never on the owner's books and service.
    @Test func listingThePicturesUsesTheDemo() {
        #expect(LaunchIntent.usesDemoData(arguments: ["/x/Lectern", "--snapshot", "--list"]))
        #expect(LaunchIntent.usesDemoData(arguments: ["/x/Lectern", "--demo"]))
        #expect(!LaunchIntent.usesDemoData(arguments: ["/x/Lectern", "--snapshot", "/tmp/s"]))
        #expect(!LaunchIntent.usesDemoData(arguments: ["/x/Lectern", "--login"]))
    }

    @MainActor
    @Test func reopeningRequestsTheStudio() async {
        let center = NotificationCenter()
        var received = 0
        let token = center.addObserver(forName: StudioRequests.openStudio, object: nil, queue: nil) { _ in received += 1 }
        StudioRequests.open(center: center)
        center.removeObserver(token)
        #expect(received == 1)
    }

    // A second copy would add a second menu bar item (one of them blank when it ran an older build).
    // The oldest copy keeps running; a newer one steps aside.

    @Test func onlyCopyProceeds() {
        #expect(SecondLaunch.decide(arguments: ["/x/Lectern", "--login"], olderCopyRunning: false) == .proceed)
        #expect(SecondLaunch.decide(arguments: ["/x/Lectern"], olderCopyRunning: false) == .proceed)
    }

    @Test func loginCopyStepsAsideQuietly() {
        #expect(SecondLaunch.decide(arguments: ["/x/Lectern", "--login"], olderCopyRunning: true) == .exitQuietly)
    }

    @Test func copyYouOpenAsksTheRunningOneForTheStudio() {
        #expect(SecondLaunch.decide(arguments: ["/x/Lectern"], olderCopyRunning: true) == .forwardToRunningCopy)
    }

    @Test func developmentRunsAlwaysProceed() {
        for flag in ["--snapshot", "--dump-status-item", "--demo"] {
            #expect(SecondLaunch.decide(arguments: ["/x/Lectern", "--login", flag, "/tmp/s"], olderCopyRunning: true) == .proceed)
        }
    }
}
