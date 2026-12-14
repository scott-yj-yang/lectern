import Foundation

/// The Settings form's copy of the Studio settings, tied to the connection it was read from: a draft taken from one
/// Studio is never saved to another (switching Studio → This Mac must not write the Studio's folders here).
public struct SettingsDraft: Equatable, Sendable {
    public var prefs: StudioPrefs?
    /// `AppState.connectionGeneration` when the draft was read.
    public private(set) var generation: Int
    /// The settings the draft was last given: while it still equals them, it is untouched.
    private var base: StudioPrefs?

    public init(prefs: StudioPrefs?, generation: Int) {
        self.prefs = prefs
        self.generation = generation
        base = prefs
    }

    /// The settings or the connection changed. Another connection replaces the draft; on the same one an untouched
    /// draft (nil, or still what it was last given) follows the new settings and an edited one is kept.
    public mutating func sync(prefs current: StudioPrefs?, generation now: Int) {
        if generation != now || prefs == nil || prefs == base { prefs = current }
        generation = now
        base = current
    }

    /// Save is possible: there is a draft, read from this connection, that differs from the settings.
    public func canSave(current: StudioPrefs?, generation now: Int) -> Bool {
        prefs != nil && generation == now && prefs != current
    }
}
