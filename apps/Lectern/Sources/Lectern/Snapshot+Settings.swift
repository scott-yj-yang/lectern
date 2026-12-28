import LecternKit
import SwiftUI

extension Snapshot {
    /// The Settings window: every category on this Mac, the default voice for Mandarin when there is none and its open list,
    /// the categories another Mac sees otherwise, a change that was refused, and a service that doesn't answer, there and in
    /// the rest of the app.
    static func settingsShots(suffix: String, to dir: URL) {
        func shot(_ name: String, _ state: AppState, _ category: SettingsCategory, editor: SettingsEditor? = nil,
                  focused: Bool = true) {
            state.settingsCategory = category
            host(SettingsWindow(previewing: state, editor: editor, hasSavedKey: state.isRemote, focused: focused), size: SettingsWindow.size,
                 to: dir.appendingPathComponent("settings-\(name)-\(suffix).png"))
        }
        let here = PreviewData.appState()
        for category in SettingsCategory.shown(remote: false) { shot(category.rawValue, here, category) }
        let same = PreviewData.appState()   // no default voice for Mandarin of its own
        same.prefs?.defaultVoiceChinese = ""
        shot("voice-same", same, .voice, focused: false)
        host(MandarinVoiceList(state: here), to: dir.appendingPathComponent("settings-voice-menu-\(suffix).png"))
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
        serviceDownShots("stopped", installed: true, suffix: suffix, to: dir)
        serviceDownShots("not-installed", installed: false, suffix: suffix, to: dir)
        let failing = PreviewData.appState()
        failing.handle(.problem("Internal server error"))
        shot("failing", failing, .connection, focused: false)
        let keyRefused = PreviewData.appState(remote: true)
        keyRefused.handle(.problem(Refusal.badRemoteKey.message))
        shot("key-refused", keyRefused, .connection, focused: false)
    }

    /// Home, and the page where a book would be, while this Mac's service doesn't answer: before any book was read, and as
    /// narrow as the smallest window has them.
    private static func serviceDownShots(_ name: String, installed: Bool, suffix: String, to dir: URL) {
        let state = PreviewData.appState(status: nil, connection: .unreachable("down"))
        state.serviceInstalled = installed
        state.books = []
        let size = CGSize(width: 700, height: 548)
        host(HomeView(importAction: {}).environment(state), size: size, to: dir.appendingPathComponent("studio-home-\(name)-\(suffix).png"))
        host(ServiceDownPage().frame(maxWidth: .infinity, maxHeight: .infinity).environment(state), size: size,
             to: dir.appendingPathComponent("studio-no-book-\(name)-\(suffix).png"))
    }
}

/// The open list of the default voice for Mandarin.
private struct MandarinVoiceList: View {
    var state: AppState

    var body: some View {
        let chosen = PreviewData.prefs.defaultVoiceChinese ?? "", items = VoiceQualitySettings.mandarinVoices(state, current: chosen)
        MenuFieldPopover("Default voice for Mandarin", list: MenuFieldList(items: items, selection: chosen), items: items, selection: chosen,
                         width: 230, choose: { _ in }, close: {}) { _ in EmptyView() }
    }
}
