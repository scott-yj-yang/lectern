import LecternKit
import SwiftUI

extension Snapshot {
    /// The Settings window: every category on this Mac, those another Mac sees otherwise, a change that was refused, and a
    /// service that doesn't answer.
    static func settingsShots(suffix: String, to dir: URL) {
        func shot(_ name: String, _ state: AppState, _ category: SettingsCategory, editor: SettingsEditor? = nil,
                  focused: Bool = true) {
            state.settingsCategory = category
            host(SettingsWindow(previewing: state, editor: editor, hasSavedKey: state.isRemote, focused: focused), size: SettingsWindow.size,
                 to: dir.appendingPathComponent("settings-\(name)-\(suffix).png"))
        }
        let here = PreviewData.appState()
        for category in SettingsCategory.shown(remote: false) { shot(category.rawValue, here, category) }
        let remote = PreviewData.appState(remote: true)
        for category in [SettingsCategory.library, .connection, .downloads] { shot("remote-\(category.rawValue)", remote, category) }

        // Without the keyboard in the categories.
        let refused = PreviewData.appState()
        refused.libraryInfo?.scanError = ScanError(
            code: "not_allowed", message: "macOS doesn't let Lectern read the Apple Books folder. Allow it in System Settings › Privacy & Security › Files and Folders.")
        let editor = SettingsEditor(state: refused)
        editor.change(.outputDir(""))
        shot("error", refused, .library, editor: editor, focused: false)
        shot("offline", PreviewData.appState(status: nil, connection: .unreachable("offline"), remote: true), .voice, focused: false)
        shot("stopped", PreviewData.appState(status: nil, connection: .unreachable("down")), .connection, focused: false)
        let without = PreviewData.appState(status: nil, connection: .unreachable("down"))   // a MacBook's first launch
        without.serviceInstalled = false
        shot("not-installed", without, .connection)
        host(PanelView().environment(without), to: dir.appendingPathComponent("panel-not-installed-\(suffix).png"))
        let failing = PreviewData.appState()
        failing.handle(.problem("Internal server error"))
        shot("failing", failing, .connection, focused: false)
        let keyRefused = PreviewData.appState(remote: true)
        keyRefused.handle(.problem(Refusal.badRemoteKey.message))
        shot("key-refused", keyRefused, .connection, focused: false)
    }
}
