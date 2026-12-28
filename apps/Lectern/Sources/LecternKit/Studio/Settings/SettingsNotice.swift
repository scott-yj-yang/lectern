import SwiftUI

/// Why the settings that the service keeps can't be shown now, and what helps.
struct SettingsNotice: Equatable {
    enum Help: Equatable { case openConnection, openDownloads, startService, restartService, readAgain }

    var text: String
    /// nil: there is only waiting.
    var help: Help?
}

extension AppState {
    /// nil: they can be shown.
    var settingsNotice: SettingsNotice? {
        if isRemote, workOffline {
            return SettingsNotice(text: "You are working offline, so the Studio's settings can't be read.", help: .openDownloads)
        }
        switch connection {
        case .connecting: return SettingsNotice(text: "Connecting…")
        case .unreachable:
            if isRemote { return SettingsNotice(text: "The Studio isn't answering, so its settings can't be read.", help: .openConnection) }
            return canRunService ? SettingsNotice(text: "The service isn't running, so its settings can't be read.", help: .startService)
                                 : SettingsNotice(text: "\(ConnectionCopy.notInstalled).", help: .openConnection)
        case .live, .polling: break
        }
        if let connectionProblem {
            return SettingsNotice(text: connectionProblem, help: !isRemote && canRunService ? .restartService : .openConnection)
        }
        guard let status else { return SettingsNotice(text: "Connecting…") }   // it answers; its status is on its way
        if prefs != nil { return nil }
        if status.isLegacy {
            return isRemote ? SettingsNotice(text: "The Studio needs Lectern 0.2 before its settings can be changed here.", help: .openConnection)
                            : SettingsNotice(text: "The settings need Lectern 0.2. Restart the service after updating.",
                                             help: canRunService ? .restartService : .openConnection)
        }
        return prefsFailed ? SettingsNotice(text: "The settings couldn't be read.", help: .readAgain)
                           : SettingsNotice(text: "Reading the settings…")
    }
}

/// One line and one button in a category's place.
struct SettingsNoticeView: View {
    var notice: SettingsNotice

    @Environment(AppState.self) private var state
    /// Why the service didn't start.
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if notice.help == nil { ProgressView().controlSize(.small) }
                Text(notice.text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            }
            if let help = notice.help { button(help).buttonStyle(SecondaryActionStyle()) }
            if let failure { SettingsError(failure) }
        }
    }

    @ViewBuilder private func button(_ help: SettingsNotice.Help) -> some View {
        switch help {
        case .openConnection: Button("Open Connection") { state.settingsCategory = .connection }
        case .openDownloads: Button("Open Downloads") { state.settingsCategory = .downloads }
        case .startService: ServiceButton(command: .start, failure: $failure)
        case .restartService: ServiceButton(command: .restart, failure: $failure)
        case .readAgain: Button("Try again") { Task { await state.loadStudioData() } }
        }
    }
}

/// Starts or restarts this Mac's service. When that didn't work, the log is one press away.
struct ServiceButton: View {
    var command: ServiceCommand
    /// Why it isn't running after that, to be said beside the button.
    @Binding var failure: String?

    @Environment(AppState.self) private var state

    var body: some View {
        HStack(spacing: 8) {
            Button(state.actionNote ?? command.title) {
                failure = nil
                Task { failure = await state.runService(command) }
            }
            .disabled(state.actionNote != nil)
            if failure != nil { Button("Open Log") { ServiceControl.openLog() } }
        }
        .fixedSize()   // what stands beside them wraps
    }
}
