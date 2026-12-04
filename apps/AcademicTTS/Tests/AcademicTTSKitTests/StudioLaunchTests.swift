import Foundation
import Testing
@testable import AcademicTTSKit

/// Opening "Academic TTS" yourself (Spotlight, Launchpad, Finder) must show something: the app is
/// menu-bar-only, and launchd already starts it at login, so a bare reopen used to do nothing.
@Suite("Opening the app")
struct StudioLaunchTests {

    @Test func loginLaunchStaysInTheMenuBar() {
        #expect(LaunchIntent.opensStudioAtLaunch(arguments: ["/x/AcademicTTS", "--login"]) == false)
    }

    @Test func launchingItYourselfOpensTheStudio() {
        #expect(LaunchIntent.opensStudioAtLaunch(arguments: ["/x/AcademicTTS"]) == true)
        #expect(LaunchIntent.opensStudioAtLaunch(arguments: ["/x/AcademicTTS", "--open-studio"]) == true)
    }

    @Test func snapshotModeManagesItsOwnWindows() {
        #expect(LaunchIntent.opensStudioAtLaunch(arguments: ["/x/AcademicTTS", "--snapshot", "/tmp/s"]) == false)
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
}
