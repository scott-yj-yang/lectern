import Foundation

/// Which Studio-only controls the app shows. From another Mac they are hidden (or read-only): the service, its log
/// and its folders belong to the Studio.
public struct ControlsShown: Equatable, Sendable {
    /// Start, Stop and Restart Service, Open Log, Copy API Key.
    public var serviceControls: Bool
    /// Show in Finder, Open in Books, the Export menu.
    public var finderActions: Bool
    /// The output and Apple Books folders in Settings.
    public var folderSettingsEditable: Bool
    /// The Browse on Studio switch in Settings (`remote_browse`): the Studio's to change, read-only from another Mac.
    public var browseSwitchEditable: Bool
    /// Making, keeping, renaming and removing voices.
    public var voiceChanges: Bool
}

extension ControlsShown {
    public init(remote: Bool) {
        self.init(serviceControls: !remote, finderActions: !remote, folderSettingsEditable: !remote,
                  browseSwitchEditable: !remote, voiceChanges: !remote)
    }
}

/// What the app says when the service doesn't answer: this Mac's service, or the Studio over Tailscale.
public enum ConnectionCopy {
    public static func serviceDownTitle(remote: Bool) -> String {
        remote ? "Can't reach the Studio" : "Service not running"
    }

    public static func serviceDownDetail(remote: Bool, host: String?) -> String {
        guard remote else {
            return "Zotero read-aloud and audiobooks need the Lectern service. Starting it uses no memory until a voice is needed."
        }
        return "Lectern on \(host ?? "the Studio") isn't answering. Check that the Studio is awake and connected to Tailscale."
    }

    static let notInstalled = "Lectern's service isn't installed on this Mac"
    /// The same where there is room for a few words.
    static let notInstalledLine = "Service not installed"
    static let notInstalledDetail = "Connect to the Mac that runs it, or run “lectern install” in Terminal."

    /// A service from before the Studio. `restarts`: this app can restart it.
    static func outdated(remote: Bool, restarts: Bool) -> String {
        "The running service is from before the Audiobook Studio. "
            + (remote ? "Update Lectern on the Studio and restart its service there."
               : "Update Lectern and restart the service\(restarts ? " from the menu bar" : "").")
    }

    /// The service answers, but refuses. Why stands under it.
    static let refusedTitle = "The connection isn't working"

    /// The Studio's Mac answers, its service doesn't.
    static let studioStopped = "Lectern isn't running on the Studio. Start it there."

    /// After Start Service or Restart Service, once the wait for it is over.
    static let stillNotAnswering = "The service still isn't answering. Its log may say why."

    /// For the row that asked. It stays there until the next try, also once the service is back, so it says what happened
    /// and not how the service is.
    static func didNotAnswer(remote: Bool) -> String {
        "\(remote ? "The Studio" : "The service") didn't answer. Try again."
    }

    public static func unreachable(remote: Bool) -> String {
        remote ? "The Studio isn't answering. Check that it is awake and connected to Tailscale."
               : "The Lectern service is not running."
    }
}
