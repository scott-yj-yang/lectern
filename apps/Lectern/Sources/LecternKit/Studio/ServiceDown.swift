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

/// Asks the Studio again, starts this Mac's service or, where there is none, leads to the choice of another Mac. Where it
/// stands, `ServiceFailureLine` stands under it.
struct ServiceDownButton: View {
    /// See `ServiceButton`.
    var offersLog = true

    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if state.isRemote {
            Button("Retry") { Task { await state.refreshStatus() } }
        } else if state.canRunService {
            ServiceButton(command: .start, offersLog: offersLog)
        } else {
            Button("Connection settings…") {
                state.settingsCategory = .connection
                AppActivation.bringToFront()
                openSettings()
            }
        }
    }
}

/// Starts or restarts this Mac's service. When that didn't work, the log is one press away.
struct ServiceButton: View {
    var command: ServiceCommand
    /// False where Open Log is there anyway, or beside another button like this one.
    var offersLog = true

    @Environment(AppState.self) private var state

    var body: some View {
        if offersLog {
            HStack(spacing: 8) {
                button
                if state.serviceFailure != nil { Button("Open Log") { ServiceControl.openLog() }.buttonStyle(SecondaryActionStyle()) }
            }
            .fixedSize()   // what stands beside them wraps
        } else {
            button
        }
    }

    private var button: some View {
        Button(state.actionNote ?? command.title) { Task { await state.runService(command) } }.disabled(state.actionNote != nil)
    }
}

/// Why the service isn't running after its button was pressed.
struct ServiceFailureLine: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if let failure = state.serviceFailure { SettingsError(failure).lineLimit(5).help(failure) }
    }
}

/// In the Studio window, where a book, or the voices, would be.
package struct ServiceDownPage: View {
    @Environment(AppState.self) private var state

    package init() {}

    package var body: some View {
        ContentUnavailableView {
            Label(state.serviceDownTitle, systemImage: state.isRemote ? "network.slash" : "power.circle")
        } description: {
            Text(state.serviceDownDetail(here: "The Studio talks to the Lectern service on this Mac."))
        } actions: {
            VStack(spacing: 10) {
                ServiceDownButton().buttonStyle(PrimaryActionStyle())
                ServiceFailureLine()
            }
            if state.isRemote { Button("Work Offline") { state.setWorkOffline(true) }.buttonStyle(SecondaryActionStyle()) }
        }
    }
}
