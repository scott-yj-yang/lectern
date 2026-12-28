import Foundation
import Observation

/// What is chosen and typed in Settings › Connection. Nothing applies before Connect, so the window keeps it: it is still
/// there after a look at another category.
@MainActor @Observable final class ConnectionDraft {
    @ObservationIgnored private let state: AppState
    /// Where the connection setting is kept.
    @ObservationIgnored private let defaults: UserDefaults
    /// As edited; nil shows the connection in use.
    private var editedForm: ConnectionForm?
    private var editedLocal: String?
    /// Whether a remote key is saved: read when the window opens or the connection changes, not on every redraw.
    private var hasSavedKey: Bool
    /// Why the last Connect failed.
    private(set) var error: String?

    init(state: AppState, defaults: UserDefaults, hasSavedKey: Bool) {
        self.state = state
        self.defaults = defaults
        self.hasSavedKey = hasSavedKey
    }

    private var inUse: ConnectionSettings { .inUse(state.client, defaults) }

    var form: ConnectionForm {
        get {
            if let editedForm { return editedForm }
            var form = ConnectionForm(settings: inUse, hasSavedKey: hasSavedKey)
            if isFirstLaunchElsewhere { form.mode = .anotherMac }
            return form
        }
        set {
            editedForm = newValue
            error = nil
        }
    }

    /// No connection was ever chosen and this Mac has no service (a MacBook's first launch): what is left is another Mac's.
    private var isFirstLaunchElsewhere: Bool {
        !state.client.isRemote && !state.connection.isReachable && !state.canRunService
            && defaults.string(forKey: ConnectionSettings.modeKey) == nil
    }

    /// The service's address on this Mac.
    var localAddress: String {
        get { editedLocal ?? inUse.localURL.absoluteString }
        set {
            editedLocal = newValue
            error = nil
        }
    }

    private var localURL: URL? {
        URL(string: localAddress.trimmingCharacters(in: .whitespaces)).flatMap { $0.scheme == nil ? nil : $0 }
    }

    /// What is still to be filled in.
    var missing: String? {
        form.mode == .thisMac && localURL == nil ? ConnectionApply.localAddressMissing : form.problem
    }

    /// Whether this is another connection than the one in use, or a new key for it.
    private var isEdited: Bool {
        guard form.mode == .anotherMac else {
            return state.client.isRemote || localAddress != state.client.baseURL.absoluteString
        }
        return !state.client.isRemote || !form.typedKey.isEmpty || ConnectionSettings.normalizedAddress(form.address)
            != ConnectionSettings.normalizedAddress(state.client.baseURL.absoluteString)
    }

    /// Connected to the Studio with nothing edited there is nothing to do; not connected, Connect tries it again.
    var canConnect: Bool {
        guard missing == nil else { return false }
        return isEdited || (form.mode == .anotherMac && state.connectionLine.kind != .connected)
    }

    /// Saves the key (if one was typed) and the setting, then talks to that service from now on. With nothing edited it
    /// only asks the Studio again: connecting would forget what is typed in Tune, the book's style and what plays.
    func connect() {
        guard canConnect else { return }
        guard isEdited else { return state.retryConnection() }
        if let error = ConnectionApply.run(form: form, localURL: localURL, defaults: defaults, state: state) {
            self.error = error
        } else {
            reset()   // the key typed here too
        }
    }

    /// Back to the connection in use.
    func reset() {
        hasSavedKey = state.remoteKeyStore.read() != nil
        editedForm = nil
        editedLocal = nil
        error = nil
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
