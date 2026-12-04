import Foundation
import os

/// What the app shows when it starts. launchd starts it at login with `--login` (menu bar only);
/// any other launch is you opening "Academic TTS" (Spotlight, Launchpad, Finder), so the Studio
/// window opens too — a menu-bar-only app that shows nothing looks like it failed to open.
public enum LaunchIntent {
    public static let loginFlag = "--login"

    public static func opensStudioAtLaunch(arguments: [String]) -> Bool {
        !arguments.contains(loginFlag) && !arguments.contains("--snapshot")
    }
}

/// Requests to show the Studio window that arrive outside SwiftUI (e.g. the app delegate's
/// "reopen" event when the already-running app is opened again).
@MainActor
public enum StudioRequests {
    public static let openStudio = Notification.Name("local.academic-tts.openStudio")
    static let log = Logger(subsystem: "local.academic-tts.app", category: "launch")

    public static func open(center: NotificationCenter = .default, reason: String = "reopen") {
        log.info("Opening the Studio window (\(reason, privacy: .public))")
        center.post(name: openStudio, object: nil)
    }
}
