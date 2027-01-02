import AppKit

// A setting changed just before ⌘Q: its delay still runs, its answer is on its way, or its field still has the keyboard.

extension AppState {
    /// A change in the Settings window isn't saved yet, or one of its fields is being edited.
    package var hasUnsavedSettings: Bool { settingsEditors.allObjects.contains { $0.isSaving || $0.isTyping } }

    /// Saves all of it, and returns when it is answered: a refusal has nobody left to read it. `limit`: a Studio that
    /// doesn't answer keeps nobody from quitting.
    package func saveSettings(within limit: Duration) async {
        let end = ContinuousClock.now + limit
        let editors = settingsEditors.allObjects
        TypedNumber.take()
        for editor in editors where editor.isTyping { editor.window?.makeFirstResponder(nil) }
        try? await Task.sleep(for: .milliseconds(50))   // a field hands over its text a moment after it lost the keyboard
        for editor in editors { Task { await editor.flush() } }
        repeat { try? await Task.sleep(for: .milliseconds(20)) } while editors.contains(where: \.isSaving) && ContinuousClock.now < end
    }
}
