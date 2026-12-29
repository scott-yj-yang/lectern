import Foundation

/// What the Settings window is divided into, in this order.
public enum SettingsCategory: String, CaseIterable, Identifiable, Sendable {
    case voice, library, performance, connection, downloads

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .voice: "Voice and quality"
        case .library: "Library"
        case .performance: "Performance"
        case .connection: "Connection"
        case .downloads: "Downloads"
        }
    }

    public var symbol: String {
        switch self {
        case .voice: "waveform"
        case .library: "books.vertical"
        case .performance: "gauge.with.dots.needle.50percent"
        case .connection: "network"
        case .downloads: "arrow.down.circle"
        }
    }

    /// Only an app that uses another Mac's service downloads anything.
    public static func shown(remote: Bool) -> [SettingsCategory] {
        allCases.filter { remote || $0 != .downloads }
    }

    /// This one, or Connection when it is no longer shown (Downloads, back on this Mac).
    func kept(remote: Bool) -> SettingsCategory {
        Self.shown(remote: remote).contains(self) ? self : .connection
    }
}
