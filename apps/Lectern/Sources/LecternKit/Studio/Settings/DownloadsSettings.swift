import SwiftUI

/// Settings › Downloads, on another Mac: what is stored for offline reading, working offline, and removing it all.
struct DownloadsSettings: View {
    var actions: SettingsActions

    @Environment(AppState.self) private var state
    @State private var isConfirming = false

    var body: some View {
        SettingsGroup {
            SettingsRow(title: "Stored on this Mac", error: actions.failure(.removeDownloads) ?? state.downloads?.lastError.map { "Last download: \($0)" }) {
                SettingsValue(Format.bytes(state.downloadsTotalBytes))
            }
            SettingsSwitch(title: "Work offline",
                           info: "Stops talking to the Studio and pauses downloads; the books you downloaded still read and play.",
                           isOn: Binding { state.workOffline } set: { state.setWorkOffline($0) })
        }
        Button("Remove all downloads…", role: .destructive) { isConfirming = true }
            .buttonStyle(SecondaryActionStyle())
            .disabled(state.downloadsTotalBytes == 0 && state.downloadBadges.isEmpty)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .confirmationDialog("Remove all downloads?", isPresented: $isConfirming) {
                Button("Remove all downloads", role: .destructive) { actions.run(.removeDownloads) { $0.removeAllDownloads() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The books and chapter audio stored on this Mac are deleted. The Studio keeps everything; you can download again.")
            }
    }
}
