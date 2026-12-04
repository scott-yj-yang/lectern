import AcademicTTSKit
import AppKit
import SwiftUI

/// Academic TTS: a menu bar app (LSUIElement) with the rich panel, plus the Audiobook Studio window.
///
/// Launch arguments (development): `--open-studio` opens the Studio at launch; `--demo` shows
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
            if CommandLine.arguments.contains("--open-studio") {
                AppActivation.bringToFront()
                openWindow(id: "studio")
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
}
