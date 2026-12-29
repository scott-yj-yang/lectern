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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if notice.help == nil { ProgressView().controlSize(.small) }
                Text(notice.text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            }
            if let help = notice.help { button(help).buttonStyle(SecondaryActionStyle()) }
            if notice.help == .startService || notice.help == .restartService { ServiceFailureLine() }
        }
    }

    @ViewBuilder private func button(_ help: SettingsNotice.Help) -> some View {
        switch help {
        case .openConnection: Button("Open Connection") { state.settingsCategory = .connection }
        case .openDownloads: Button("Open Downloads") { state.settingsCategory = .downloads }
        case .startService: ServiceButton(command: .start)
        case .restartService: ServiceButton(command: .restart)
        case .readAgain: Button("Try again") { Task { await state.loadStudioData() } }
        }
    }
}
