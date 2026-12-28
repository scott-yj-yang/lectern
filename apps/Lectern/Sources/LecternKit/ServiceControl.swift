import AppKit
import Foundation

public enum ServiceCommand: String, Sendable, CaseIterable {
    case start, stop, restart

    /// What its buttons and menu items say, everywhere.
    var title: String {
        switch self {
        case .start: "Start Service"
        case .stop: "Stop Service"
        case .restart: "Restart Service"
        }
    }

    public var progressNote: String {
        switch self {
        case .start: return "Starting service…"
        case .stop: return "Stopping service…"
        case .restart: return "Restarting service…"
        }
    }
}

public struct ServiceControlError: Error, LocalizedError, Sendable {
    public var message: String
    public var errorDescription: String? { message }
}

/// Start/stop/restart the service through the project's own CLI (`lectern start|stop|restart`,
/// which drives the launchd agent), copy the API key, open the log.
public enum ServiceControl {
    /// Used when the app runs without a bundle Info.plist (e.g. `swift run`).
    public static let fallbackProjectRoot = "/Users/scottyang/Developer/tts"

    /// `<LecternProjectRoot>/.venv/bin/lectern`, `LecternProjectRoot` coming from the app's Info.plist.
    public static func lecternExecutable(infoDictionary: [String: Any]?) -> URL {
        let root = (infoDictionary?["LecternProjectRoot"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackProjectRoot
        return URL(fileURLWithPath: (root as NSString).expandingTildeInPath)
            .appendingPathComponent(".venv/bin/lectern")
    }

    public static var lecternExecutable: URL { lecternExecutable(infoDictionary: Bundle.main.infoDictionary) }

    /// The launch agent that `lectern install` writes; `lectern start` refuses without it (`PLIST` in cli.py).
    static var launchAgent: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/LaunchAgents/local.lectern.gateway.plist")
    }

    /// Whether there is a service on this Mac to start. The command alone doesn't say so: a Mac that uses another Mac's
    /// service has it too when the app was built there (`lectern menubar --client`).
    static func isInstalled(command: URL = lecternExecutable, agent: URL = launchAgent) -> Bool {
        FileManager.default.isExecutableFile(atPath: command.path) && FileManager.default.fileExists(atPath: agent.path)
    }

    public static var logURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/lectern/lectern.log")
    }

    /// Runs `lectern <command>` and returns its output; throws with the output if it fails.
    public static func run(_ command: ServiceCommand, executable: URL = lecternExecutable) async throws -> String {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw ServiceControlError(message: "Can't find the lectern command at \(executable.path).")
        }
        return try await Task.detached(priority: .userInitiated) { () throws -> String in
            let process = Process()
            process.executableURL = executable
            process.arguments = [command.rawValue]
            process.currentDirectoryURL = executable.deletingLastPathComponent()
            var env = ProcessInfo.processInfo.environment
            // Apps started by launchd get a bare PATH; lectern calls launchctl, ps, …
            env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "")
            process.environment = env
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard process.terminationStatus == 0 else {
                throw ServiceControlError(message: output.isEmpty ? "lectern \(command.rawValue) failed (\(process.terminationStatus))." : output)
            }
            return output
        }.value
    }

    /// Copies the API key (for OpenReader's settings). Returns false if there is no token file.
    @MainActor @discardableResult
    public static func copyAPIKey(tokenURL: URL = APIClient.defaultTokenURL) -> Bool {
        guard let raw = try? String(contentsOf: tokenURL, encoding: .utf8) else { return false }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(raw.trimmingCharacters(in: .whitespacesAndNewlines), forType: .string)
        return true
    }

    @MainActor
    public static func openLog() {
        NSWorkspace.shared.open(logURL)
    }
}
