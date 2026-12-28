import Foundation
import os

/// What the app shows when it starts. launchd starts it at login with `--login` (menu bar only);
/// any other launch is you opening "Lectern" (Spotlight, Launchpad, Finder), so the Studio
/// window opens too — a menu-bar-only app that shows nothing looks like it failed to open.
public enum LaunchIntent {
    public static let loginFlag = "--login"

    public static func opensStudioAtLaunch(arguments: [String]) -> Bool {
        !arguments.contains(loginFlag) && !arguments.contains("--snapshot")
    }

    /// Whether this run shows the sample data and asks nothing of a service. Listing the pictures' names always does: it
    /// walks through every page, which on your own books could start work on the service.
    public static func usesDemoData(arguments: [String]) -> Bool {
        arguments.contains("--demo") || (arguments.contains("--snapshot") && arguments.contains("--list"))
    }

    /// Whether this run may have the Mac's media keys and Control Centre: not a development run or Xcode's canvas, as
    /// the app itself may be playing on this Mac.
    public static func takesMediaKeys(arguments: [String], environment: [String: String]) -> Bool {
        !arguments.contains(where: SecondLaunch.developmentFlags.contains) && environment["XCODE_RUNNING_FOR_PREVIEWS"] == nil
    }
}

/// Requests to show the Studio window that arrive outside SwiftUI (e.g. the app delegate's
/// "reopen" event when the already-running app is opened again).
@MainActor
public enum StudioRequests {
    public static let openStudio = Notification.Name("local.lectern.openStudio")
    static let log = Logger(subsystem: "local.lectern.app", category: "launch")

    public static func open(center: NotificationCenter = .default, reason: String = "reopen") {
        log.info("Opening the Studio window (\(reason, privacy: .public))")
        center.post(name: openStudio, object: nil)
    }
}

/// What a launch does when an older copy of the app is already running: each copy would add its
/// own menu bar item (a blank one when it ran an older build). launchd's login copy steps aside;
/// a copy you open asks the running one to show the Studio, then quits. Development runs
/// (`--snapshot`, `--dump-status-item`, `--demo`) always run alongside.
public enum SecondLaunch: Equatable, Sendable {
    case proceed
    case exitQuietly
    case forwardToRunningCopy

    /// Posted to the running copy (DistributedNotificationCenter) by a copy that steps aside.
    public static let openStudioInRunningCopy = Notification.Name("local.lectern.openStudio.forwarded")
    static let developmentFlags = ["--snapshot", "--dump-status-item", "--demo"]

    public static func decide(arguments: [String], olderCopyRunning: Bool) -> SecondLaunch {
        guard olderCopyRunning, !arguments.contains(where: developmentFlags.contains) else { return .proceed }
        return arguments.contains(LaunchIntent.loginFlag) ? .exitQuietly : .forwardToRunningCopy
    }
}
