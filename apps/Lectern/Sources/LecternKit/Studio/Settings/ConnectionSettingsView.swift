import SwiftUI

/// The line that says how the connection is now, whatever is being typed under it.
struct ConnectionLine: Equatable {
    enum Kind { case connected, waiting, problem }

    var text: String
    var kind: Kind
}

extension AppState {
    var connectionLine: ConnectionLine {
        if isRemote, workOffline { return ConnectionLine(text: "Working offline", kind: .waiting) }
        switch connection {
        case .connecting: return ConnectionLine(text: "Connecting…", kind: .waiting)
        case .unreachable: return ConnectionLine(text: ConnectionCopy.unreachable(remote: isRemote), kind: .problem)
        case .live, .polling: break
        }
        guard let status else {   // it answers, but its status hasn't come or can't be read
            return alert.map { ConnectionLine(text: $0, kind: .problem) } ?? ConnectionLine(text: "Connecting…", kind: .waiting)
        }
        if status.isLegacy { return ConnectionLine(text: "Connected, but it needs Lectern 0.2", kind: .problem) }
        let place = isRemote ? client.baseURL.host ?? "the Studio" : "this Mac"
        return ConnectionLine(text: "Connected to \(place), version \(status.service.version)", kind: .connected)
    }
}

extension ConnectionSettings {
    /// The settings as saved, with what the app is connected to now taking precedence over a stale mode.
    static func inUse(_ client: APIClient, _ defaults: UserDefaults) -> ConnectionSettings {
        var settings = load(defaults)
        if client.isRemote {
            settings.mode = .anotherMac
            settings.remoteAddress = client.baseURL
        } else {
            settings.mode = .thisMac
            settings.localURL = client.baseURL
        }
        return settings
    }
}

/// Settings › Connection: which Mac the service runs on, and how to reach it. Nothing changes until Connect.
struct ConnectionSettingsView: View {
    private enum Field { case address, key, local }

    @Environment(AppState.self) private var state
    /// Where the connection setting is kept.
    private let defaults: UserDefaults
    /// The form and this Mac's address as edited; nil until the first edit or `onAppear`, shown from the connection in use
    /// meanwhile (a snapshot can't wait for `onAppear`).
    @State private var editedForm: ConnectionForm?
    @State private var editedLocal: String?
    @State private var connectionError: String?
    @State private var serviceFailure: String?
    /// Whether a remote key is saved: read when the view appears or the connection changes, not on every redraw.
    @State private var hasSavedKey: Bool
    @FocusState private var focus: Field?

    init(defaults: UserDefaults, hasSavedKey: Bool) {
        self.defaults = defaults
        _hasSavedKey = State(initialValue: hasSavedKey)
    }

    var body: some View {
        let current = form.wrappedValue
        VStack(alignment: .leading, spacing: 7) {
            SettingsGroupTitle("Lectern runs on")
            HStack(spacing: 10) {
                ForEach(ConnectionMode.allCases) { mode in
                    ChoiceCard(title: mode.title, detail: mode == .thisMac ? "The service is installed here" : "Reached over Tailscale",
                               symbol: mode == .thisMac ? "desktopcomputer" : "network", isSelected: current.mode == mode) {
                        form.mode.wrappedValue = mode
                    }
                }
            }
            .choiceCards("Lectern runs on")
        }
        SettingsGroup {
            if current.mode == .anotherMac {
                SettingsRow(title: "Studio address") {
                    TextField("Studio address", text: form.address, prompt: Text(verbatim: "https://mac-studio.tailnet.ts.net"))
                        .modifier(field(.address))
                }
                SettingsRow(title: "Remote key", info: "Run “lectern remote-key” on the Studio to get it. It is kept in a private file on this Mac.") {
                    SecureField("Remote key", text: form.key, prompt: Text(current.hasSavedKey ? "Saved: paste a new one to replace it" : "Paste the key"))
                        .modifier(field(.key))
                }
            } else {
                SettingsRow(title: "Service address", info: "The API key is read from \(abbreviateHome(APIClient.defaultTokenURL.path)).") {
                    TextField("Service address", text: local).modifier(field(.local))
                }
            }
            let canStart = state.settingsNotice?.help == .startService
            SettingsRow(title: "Status", error: canStart ? serviceFailure : nil) {
                ConnectionStatus(line: state.connectionLine)
                if canStart {
                    ServiceButton(command: .start, title: "Start", failure: $serviceFailure).buttonStyle(SecondaryActionStyle())
                }
            }
        }
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if let connectionError {
                SettingsError(connectionError)
            } else if let missing = missing(current) {
                Text(missing).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("Connect", action: connect)
                .buttonStyle(PrimaryActionStyle())
                .disabled(!canConnect(current))
        }
        .onAppear(perform: reset)
        .onChange(of: state.connectionGeneration, reset)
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
                .frame(width: 290)
        }
    }

    private func field(_ field: Field) -> FieldLook { FieldLook(focus: $focus, field: field, submit: connect) }

    private var form: Binding<ConnectionForm> {
        Binding { editedForm ?? initialForm } set: {
            editedForm = $0
            connectionError = nil
        }
    }

    private var local: Binding<String> {
        Binding { editedLocal ?? initialLocal } set: {
            editedLocal = $0
            connectionError = nil
        }
    }

    private var inUse: ConnectionSettings { .inUse(state.client, defaults) }
    private var initialForm: ConnectionForm { ConnectionForm(settings: inUse, hasSavedKey: hasSavedKey) }
    private var initialLocal: String { inUse.localURL.absoluteString }

    private func reset() {
        hasSavedKey = state.remoteKeyStore.read() != nil
        editedForm = initialForm
        editedLocal = initialLocal
        connectionError = nil
        serviceFailure = nil
    }

    private var localURL: URL? {
        URL(string: local.wrappedValue.trimmingCharacters(in: .whitespaces)).flatMap { $0.scheme == nil ? nil : $0 }
    }

    /// What is still to be filled in.
    private func missing(_ current: ConnectionForm) -> String? {
        current.mode == .thisMac && localURL == nil ? ConnectionApply.localAddressMissing : current.problem
    }

    private func canConnect(_ current: ConnectionForm) -> Bool {
        guard missing(current) == nil else { return false }
        return current.mode == .anotherMac || state.client.isRemote || local.wrappedValue != state.client.baseURL.absoluteString
    }

    /// Saves the key (if one was typed) and the setting, then talks to that service from now on.
    private func connect() {
        let current = form.wrappedValue
        guard canConnect(current) else { return }
        if let error = ConnectionApply.run(form: current, localURL: localURL, defaults: defaults, state: state) {
            connectionError = error
            return
        }
        // `connect` bumps the generation (which resets the form); this also clears the key typed here.
        reset()
    }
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
