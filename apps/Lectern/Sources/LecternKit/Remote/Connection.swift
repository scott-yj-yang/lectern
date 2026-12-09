import Foundation

public enum ConnectionMode: String, Sendable, CaseIterable, Identifiable {
    case thisMac = "this_mac", anotherMac = "another_mac"
    public var id: String { rawValue }
    public var title: String { self == .thisMac ? "This Mac" : "Another Mac" }
}

/// Where the app's service is: this Mac (`serviceURL`, api.token) or another Mac's (`remoteAddress`, remote key).
public struct ConnectionSettings: Equatable, Sendable {
    public static let modeKey = "connectionMode"
    public static let remoteAddressKey = "remoteAddress"
    public static let serviceURLKey = "serviceURL"

    public var mode: ConnectionMode
    public var localURL: URL
    public var remoteAddress: URL?

    public init(mode: ConnectionMode = .thisMac, localURL: URL = APIClient.defaultBaseURL, remoteAddress: URL? = nil) {
        self.mode = mode; self.localURL = localURL; self.remoteAddress = remoteAddress
    }

    /// Another Mac without a valid address loads as This Mac.
    public static func load(_ defaults: UserDefaults) -> ConnectionSettings {
        let local = defaults.string(forKey: serviceURLKey).flatMap(URL.init(string:)) ?? APIClient.defaultBaseURL
        let remote = defaults.string(forKey: remoteAddressKey).flatMap(normalizedAddress)
        let mode = defaults.string(forKey: modeKey).flatMap(ConnectionMode.init(rawValue:)) ?? .thisMac
        return ConnectionSettings(mode: mode == .anotherMac && remote == nil ? .thisMac : mode,
                                  localURL: local, remoteAddress: remote)
    }

    public func save(_ defaults: UserDefaults) {
        defaults.set(mode.rawValue, forKey: Self.modeKey)
        defaults.set(localURL.absoluteString, forKey: Self.serviceURLKey)
        if let remoteAddress { defaults.set(remoteAddress.absoluteString, forKey: Self.remoteAddressKey) }
        else { defaults.removeObject(forKey: Self.remoteAddressKey) }
    }

    public var baseURL: URL {
        mode == .anotherMac ? (remoteAddress ?? localURL) : localURL
    }

    public func client(keyStore: RemoteKeyStore = .standard, transport: HTTPTransport? = nil) -> APIClient {
        mode == .anotherMac && remoteAddress != nil
            ? APIClient(baseURL: baseURL, token: .remoteKey(keyStore), transport: transport)
            : APIClient(baseURL: baseURL, token: .apiToken(), transport: transport)
    }

    /// "mac-studio.tailnet.ts.net" -> https://mac-studio.tailnet.ts.net. Host and optional port only.
    public static func normalizedAddress(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard var c = URLComponents(string: s), let scheme = c.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = c.host, !host.isEmpty, !host.contains(where: \.isWhitespace),
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.path.isEmpty || c.path == "/" else { return nil }
        c.scheme = scheme; c.host = host.lowercased(); c.path = ""
        return c.url
    }

    /// True on a Mac with no local service: no mode was ever saved and there is no local api.token.
    public static func needsSetup(_ defaults: UserDefaults, localTokenExists: Bool) -> Bool {
        defaults.string(forKey: modeKey) == nil && !localTokenExists
    }
}

/// The connection editor's state: validates, and turns into settings. An empty key keeps the saved one.
public struct ConnectionForm: Equatable, Sendable {
    public var mode: ConnectionMode
    public var address: String
    public var key: String
    public var hasSavedKey: Bool

    public init(settings: ConnectionSettings, hasSavedKey: Bool) {
        mode = settings.mode
        address = settings.remoteAddress?.absoluteString ?? ""
        key = ""
        self.hasSavedKey = hasSavedKey
    }

    private var typedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var problem: String? {
        guard mode == .anotherMac else { return nil }
        if ConnectionSettings.normalizedAddress(address) == nil {
            return "Enter the Studio's address, e.g. https://mac-studio.tailnet.ts.net."
        }
        if typedKey.isEmpty && !hasSavedKey {
            return "Paste the remote key from `lectern remote-key` on the Studio."
        }
        return nil
    }

    /// nil while there is a problem. The key is saved separately by the caller.
    public func settings(base: ConnectionSettings) -> ConnectionSettings? {
        guard problem == nil else { return nil }
        var s = base
        s.mode = mode
        if mode == .anotherMac { s.remoteAddress = ConnectionSettings.normalizedAddress(address) }
        return s
    }
}
