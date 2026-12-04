import AcademicTTSKit
import AppKit
import SwiftUI

/// Academic TTS: a menu bar app (LSUIElement) with the rich panel, plus the Audiobook Studio window.
///
/// Launch arguments: `--login` (used by the launchd agent) starts menu-bar-only; any other launch,
/// or opening the app again while it runs, shows the Studio window. Development: `--demo` shows
/// built-in sample data (The Yosemite, 41% narrated) instead of talking to the service;
/// `--snapshot DIR` writes PNGs of the panel and the Studio tabs, then quits.
@main
struct AcademicTTSApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var inserted = true

    var body: some Scene {
        MenuBarExtra(isInserted: $inserted) {
            PanelView()
                .environment(delegate.state)
        } label: {
            MenuBarLabel(model: MenuBarLabelModel(status: delegate.state.status, connection: delegate.state.connection))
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

        Settings {
            SettingsView()
                .environment(delegate.state)
        }
    }
}

/// Runs once when the menu bar item first appears (it is the only view that exists at launch).
private struct LaunchActions: ViewModifier {
    var state: AppState
    @Environment(\.openWindow) private var openWindow
    @State private var done = false

    func body(content: Content) -> some View {
        content.onAppear {
            guard !done else { return }
            done = true
            if LaunchIntent.opensStudioAtLaunch(arguments: CommandLine.arguments) {
                StudioRequests.open(reason: "launch")
            }
            if let snapshot = Snapshot.directory {
                Task {
                    try? await Task.sleep(for: .seconds(3))  // let the first status and books arrive
                    AppActivation.bringToFront()
                    openWindow(id: "studio")
                    await Snapshot.run(state: state, to: snapshot)
                }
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
        if CommandLine.arguments.contains("--demo") { return PreviewData.appState(tab: .tune) }
        let stored = UserDefaults.standard.string(forKey: "serviceURL").flatMap(URL.init(string:))
        return AppState(client: APIClient(baseURL: stored ?? APIClient.defaultBaseURL))
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The bundle sets LSUIElement; `swift run` has no bundle, so do the same here.
        NSApp.setActivationPolicy(.accessory)
        state.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening the app while it already runs (it starts at login, menu bar only) shows the Studio.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        StudioRequests.open(reason: "reopen")
        return false
    }
}
