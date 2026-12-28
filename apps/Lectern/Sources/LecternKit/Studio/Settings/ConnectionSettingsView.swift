import SwiftUI

/// The line that says how the connection is now, whatever is being typed under it.
struct ConnectionLine: Equatable {
    enum Kind { case connected, waiting, problem }

    var text: String
    var kind: Kind
}

extension AppState {
    /// Whether this Mac has a service to start: on one that only uses the Studio's there is none.
    var canRunService: Bool { serviceInstalled ?? (isPreview || ServiceControl.isInstalled()) }

    var connectionLine: ConnectionLine {
        if isRemote, workOffline { return ConnectionLine(text: "Working offline", kind: .waiting) }
        switch connection {
        case .connecting: return ConnectionLine(text: "Connecting…", kind: .waiting)
        case .unreachable:
            let here = canRunService ? "Not running on this Mac" : ConnectionCopy.notInstalled
            return ConnectionLine(text: isRemote ? ConnectionCopy.unreachable(remote: true) : here, kind: .problem)
        case .live, .polling: break
        }
        if let connectionProblem { return ConnectionLine(text: connectionProblem, kind: .problem) }
        guard let status else { return ConnectionLine(text: "Connecting…", kind: .waiting) }   // it answers; its status is on its way
        if status.isLegacy { return ConnectionLine(text: "Connected, but it needs Lectern 0.2", kind: .problem) }
        let place = isRemote ? client.baseURL.host ?? "the Studio" : "this Mac"
        return ConnectionLine(text: "Connected to \(place), version \(status.service.version)", kind: .connected)
    }
}

/// Settings › Connection: which Mac the service runs on, and how to reach it. Nothing changes until Connect.
struct ConnectionSettingsView: View {
    /// The text fields, by the names of their rows: VoiceOver doesn't connect a field with the title beside it.
    private enum Field: String { case address = "Studio address", key = "Remote key", local = "Service address" }

    @Bindable var draft: ConnectionDraft

    @Environment(AppState.self) private var state
    /// Why Start didn't start the service.
    @State private var serviceFailure: String?
    @FocusState private var focus: Field?

    var body: some View {
        let form = draft.form
        VStack(alignment: .leading, spacing: 7) {
            SettingsGroupTitle("Lectern runs on")
            HStack(spacing: 10) {
                ForEach(ConnectionMode.allCases) { mode in
                    ChoiceCard(title: mode.title, detail: mode == .thisMac ? "Use the service on this Mac" : "Reached over Tailscale",
                               symbol: mode == .thisMac ? "desktopcomputer" : "network", isSelected: form.mode == mode) {
                        draft.form.mode = mode
                    }
                }
            }
            .choiceCards("Lectern runs on")
        }
        SettingsGroup {
            if form.mode == .anotherMac {
                SettingsRow(title: Field.address.rawValue) {
                    TextField(Field.address.rawValue, text: $draft.form.address, prompt: Text(verbatim: "https://mac-studio.tailnet.ts.net"))
                        .modifier(field(.address))
                }
                SettingsRow(title: Field.key.rawValue, info: "Run “lectern remote-key” on the Studio to get it. It is kept in a private file on this Mac.") {
                    SecureField(Field.key.rawValue, text: $draft.form.key, prompt: Text(form.hasSavedKey ? "Saved: paste a new one to replace it" : "Paste the key"))
                        .modifier(field(.key))
                }
            } else {
                SettingsRow(title: Field.local.rawValue, info: "The API key is read from \(abbreviateHome(APIClient.defaultTokenURL.path)).") {
                    TextField(Field.local.rawValue, text: $draft.localAddress).modifier(field(.local))
                }
            }
            // The status is of the connection in use, whatever is chosen above; Start and Restart are this Mac's.
            let help = form.mode == .thisMac ? state.settingsNotice?.help : nil
            let command: ServiceCommand? = help == .startService ? .start : help == .restartService ? .restart : nil
            SettingsRow(title: "Status", info: offersInstall ? "To run the service on this Mac, run “lectern install” in Terminal." : nil,
                        error: command == nil ? nil : serviceFailure) {
                ConnectionStatus(line: state.connectionLine)
                if let command {
                    ServiceButton(command: command, title: command == .start ? "Start" : "Restart", failure: $serviceFailure)
                        .buttonStyle(SecondaryActionStyle())
                }
            }
        }
        .onChange(of: state.connectionGeneration) { serviceFailure = nil }
        .onChange(of: state.serviceUp) { serviceFailure = nil }
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if let error = draft.error {
                SettingsError(error)
            } else if let missing = draft.missing {
                Text(missing).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("Connect", action: draft.connect)
                .buttonStyle(PrimaryActionStyle())
                .disabled(!draft.canConnect)
        }
    }

    private var offersInstall: Bool {
        draft.form.mode == .thisMac && !state.isRemote && !state.connection.isReachable && !state.canRunService
    }

    private struct FieldLook: ViewModifier {
        var focus: FocusState<Field?>.Binding
        var field: Field
        var submit: () -> Void

        func body(content: Content) -> some View {
            content
                .focused(focus, equals: field)
                .modifier(SettingsFieldStyle(isFocused: focus.wrappedValue == field) { focus.wrappedValue = field })
                .onSubmit(submit)
                .frame(width: SettingsMetrics.textField)
                .accessibilityLabel(field.rawValue)
        }
    }

    private func field(_ field: Field) -> FieldLook { FieldLook(focus: $focus, field: field, submit: draft.connect) }
}

/// A symbol and a sentence: "Connected to this Mac, version 0.2.0".
private struct ConnectionStatus: View {
    var line: ConnectionLine

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(line.text).lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13))
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch line.kind {
        case .connected: "checkmark.circle.fill"
        case .waiting: "circle.dashed"
        case .problem: "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch line.kind {
        case .connected: Tint.green
        case .waiting: .secondary
        case .problem: Tint.orange
        }
    }
}
