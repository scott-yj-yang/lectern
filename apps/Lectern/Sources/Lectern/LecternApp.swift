import LecternKit
import AppKit
import SwiftUI

/// What the program starts as. An option it doesn't know stops it here, before anything of the app's own is touched.
@main
enum Launch {
    static func main() {
        if let mistake = LaunchIntent.mistake(in: CommandLine.arguments) {
            FileHandle.standardError.write(Data("Lectern: \(mistake)\n".utf8))
            exit(2)
        }
        LecternApp.main()
    }
}

/// Lectern: a menu bar app (LSUIElement) with the rich panel, plus the Audiobook Studio window.
///
/// Launch arguments: `--login` (used by the launchd agent) starts menu-bar-only; any other launch,
/// or opening the app again while it runs, shows the Studio window. Development: `--demo` shows
/// built-in sample data (The Yosemite, 41% narrated) instead of talking to the service;
/// `--snapshot DIR` writes PNGs of the panel and the Studio tabs, then quits. A snapshot run adds
/// no menu bar item (it opens its own Studio window), so it never shows a second icon, and it stays
/// off the screen. Any other option starts nothing (`LaunchIntent.mistake`).
struct LecternApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var inserted = Snapshot.options == nil

    var body: some Scene {
        MenuBarExtra(isInserted: $inserted) {
            PanelView()
                .environment(delegate.state)
        } label: {
            MenuBarLabel(model: MenuBarLabelModel(status: delegate.state.status, connection: delegate.state.connection,
                                                  job: delegate.state.currentJob))
                .modifier(LaunchActions(state: delegate.state))
        }
        .menuBarExtraStyle(.window)
        .onChange(of: inserted) { _, isInserted in
            // Removing the item from the menu bar (⌘-drag) means "quit", like the ⋯ menu's Quit.
            if !isInserted { NSApp.terminate(nil) }
        }

        Window("Audiobook Studio", id: "studio") {
            StudioWindow()
                .environment(delegate.state)
        }
        .defaultSize(width: 1240, height: 740)
        .defaultLaunchBehavior(.suppressed)
        .windowToolbarStyle(.unified)
        .commands {
            StudioCommands(state: delegate.state)
            PlaybackCommands(state: delegate.state)
        }

        Settings {
            SettingsWindow(state: delegate.state)
        }
        .defaultSize(SettingsWindow.size)
        .windowResizability(.contentMinSize)
    }
}

/// Runs once when the menu bar item first appears (it is the only view that exists at launch).
private struct LaunchActions: ViewModifier {
    var state: AppState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var done = false

    func body(content: Content) -> some View {
        content.onAppear {
            guard !done else { return }
            done = true
            // A Mac with no local service and no saved choice: Settings › Connection first.
            if !LaunchIntent.usesDemoData(arguments: CommandLine.arguments), ConnectionSettings.needsSetup(.standard, localTokenExists: FileManager.default.fileExists(atPath: APIClient.defaultTokenURL.path)) {
                state.settingsCategory = .connection
                AppActivation.bringToFront()
                openSettings()
            }
            if LaunchIntent.opensStudioAtLaunch(arguments: CommandLine.arguments) {
                StudioRequests.open(reason: "launch")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: StudioRequests.openStudio)) { _ in
            AppActivation.bringToFront()
            openWindow(id: "studio")
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state: AppState = {
        if LaunchIntent.usesDemoData(arguments: CommandLine.arguments) { return PreviewData.appState(tab: .tune) }
        // The only place the real offline library and the app's own defaults are named; AppState uses the offline
        // library for a remote connection only, and the defaults to remember the Library's view.
        return AppState(client: ConnectionSettings.load(.standard).client(), remoteKeyStore: .standard,
                        offlineBase: OfflineStore.defaultBase, defaults: .standard)
    }()
    /// The media keys and Control Centre (nil in a development run).
    private var systemPlayback: SystemPlayback?
    private var menuKeys: MenuKeys?

    /// Only one copy runs: a newer one steps aside (see `SecondLaunch`) before it adds a menu bar item.
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard let other = Self.olderRunningCopy() else { return }
        switch SecondLaunch.decide(arguments: CommandLine.arguments, olderCopyRunning: true) {
        case .proceed:
            return
        case .exitQuietly:
            exit(0)
        case .forwardToRunningCopy:
            DistributedNotificationCenter.default().postNotificationName(
                SecondLaunch.openStudioInRunningCopy, object: nil, userInfo: nil, deliverImmediately: true)
            NSApp.yieldActivation(to: other)
            other.activate()
            exit(0)
        }
    }

    /// The oldest other running copy of this app (by launch time, then PID); nil when this copy is the
    /// oldest or has no bundle identifier (`swift run`).
    static func olderRunningCopy() -> NSRunningApplication? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        let me = NSRunningApplication.current
        let mine = (me.launchDate ?? .distantFuture, me.processIdentifier)
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.processIdentifier != me.processIdentifier && !$0.isTerminated }
            .filter { ($0.launchDate ?? .distantPast, $0.processIdentifier) < mine }
            .min { ($0.launchDate ?? .distantPast, $0.processIdentifier) < ($1.launchDate ?? .distantPast, $1.processIdentifier) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The bundle sets LSUIElement; `swift run` has no bundle, so do the same here.
        NSApp.setActivationPolicy(.accessory)
        state.start()
        menuKeys = MenuKeys()
        if LaunchIntent.takesMediaKeys(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment) {
            systemPlayback = .ofThisMac(state)
            systemPlayback?.start()
        }
        if let options = Snapshot.options {
            // No menu bar item to open the Studio from: its own window, then the snapshots.
            guard Snapshot.visibleStatusItems().isEmpty else { exit(1) }
            Snapshot.openWindow(state: state)
            Task { await Snapshot.run(state: state, to: options.directory ?? URL(fileURLWithPath: "/dev/null")) }
        }
        DistributedNotificationCenter.default().addObserver(forName: SecondLaunch.openStudioInRunningCopy, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StudioRequests.open(reason: "second launch") }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--dump-status-item"), i + 1 < CommandLine.arguments.count {
            let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { StatusItemDump.write(to: dir); NSApp.terminate(nil) }
        }
    }

    /// A setting changed a moment ago, or half typed, is saved first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard state.hasUnsavedSettings else { return .terminateNow }
        Task {
            await state.saveSettings(within: .seconds(2))
            sender.reply(toApplicationShouldTerminate: true)
        }
        // Asked to quit from a block of the main queue, no task runs until that is over: the app quits all the same.
        let limit = Timer(timeInterval: 2.5, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.reply(toApplicationShouldTerminate: true) }
        }
        RunLoop.main.add(limit, forMode: .common)
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { state.keepPlaceOfVoice() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening the app while it already runs (it starts at login, menu bar only) shows the Studio.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        StudioRequests.open(reason: "reopen")
        return false
    }
}
