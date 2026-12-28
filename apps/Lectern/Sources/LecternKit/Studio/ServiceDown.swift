import SwiftUI

// A service that doesn't answer: what the panel, Home and the Studio window say of it, and the one button that helps. In
// the Settings window `SettingsNotice` says it.

extension AppState {
    /// What this app can tell the service to do: nothing to the Studio's, nor on a Mac where none is installed.
    var serviceCommands: [ServiceCommand] { isRemote || !canRunService ? [] : [.start, .restart, .stop] }

    var serviceDownTitle: String {
        isRemote || canRunService ? ConnectionCopy.serviceDownTitle(remote: isRemote) : ConnectionCopy.notInstalled
    }

    /// The line under it. `here`: what the place says of a service that only has to be started.
    func serviceDownDetail(here: String) -> String {
        if isRemote { return ConnectionCopy.serviceDownDetail(remote: true, host: client.baseURL.host) }
        return canRunService ? here : ConnectionCopy.notInstalledDetail
    }
}

/// Asks the Studio again, starts this Mac's service or, where there is none, leads to the choice of another Mac.
struct ServiceDownButton: View {
    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if state.isRemote {
            Button("Retry") { Task { await state.refreshStatus() } }
        } else if state.canRunService {
            Button(state.actionNote ?? ServiceCommand.start.title) { Task { await state.runService(.start) } }
                .disabled(state.actionNote != nil)
        } else {
            Button("Connection settings…") {
                state.settingsCategory = .connection
                AppActivation.bringToFront()
                openSettings()
            }
        }
    }
}

/// In the Studio window, where a book would be.
package struct ServiceDownPage: View {
    @Environment(AppState.self) private var state

    package init() {}

    package var body: some View {
        ContentUnavailableView {
            Label(state.serviceDownTitle, systemImage: state.isRemote ? "network.slash" : "power.circle")
        } description: {
            Text(state.serviceDownDetail(here: "The Studio talks to the Lectern service on this Mac."))
        } actions: {
            ServiceDownButton().buttonStyle(PrimaryActionStyle())
            if state.isRemote { Button("Work Offline") { state.setWorkOffline(true) }.buttonStyle(SecondaryActionStyle()) }
        }
    }
}
