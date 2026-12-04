import AcademicTTSKit
import AppKit
import SwiftUI

/// Academic TTS: a menu bar app (LSUIElement) with the rich panel, plus the Audiobook Studio window.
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
        }
        .menuBarExtraStyle(.window)
        .onChange(of: inserted) { _, isInserted in
            // Removing the item from the menu bar (⌘-drag) means "quit", like the ⋯ menu's Quit.
            if !isInserted { NSApp.terminate(nil) }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The bundle sets LSUIElement; `swift run` has no bundle, so do the same here.
        NSApp.setActivationPolicy(.accessory)
        state.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
