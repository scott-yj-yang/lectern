import Foundation

/// What "Connect" in Settings › Connection does, in this order: save the typed key, save the setting, then talk to
/// that service. A key that can't be saved stops everything: the setting and the client stay as they were.
@MainActor public enum ConnectionApply {
    static let localAddressMissing = "Enter the service address, e.g. http://127.0.0.1:8000."

    /// nil when connected; otherwise what to tell the user (nothing was changed).
    public static func run(form: ConnectionForm, localURL: URL?, defaults: UserDefaults, state: AppState) -> String? {
        guard var settings = form.settings(base: ConnectionSettings.load(defaults)) else { return form.problem }
        if form.mode == .thisMac {
            guard let localURL else { return localAddressMissing }
            settings.localURL = localURL
        }
        let store = state.remoteKeyStore
        let typed = form.key.trimmingCharacters(in: .whitespacesAndNewlines)
        if form.mode == .anotherMac, !typed.isEmpty {
            do { try store.save(typed) } catch { return "The remote key couldn't be saved on this Mac." }
        }
        settings.save(defaults)
        state.connect(client: settings.client(keyStore: store))
        return nil
    }
}
