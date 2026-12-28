import Foundation

/// What a snapshot run draws: `Lectern --demo --snapshot DIR` every picture, dark and light;
/// `--only read,settings` those whose names begin like this; `--appearance light` one of the two;
/// `--snapshot --list` prints the names and draws none.
public struct SnapshotOptions: Equatable, Sendable {
    public enum Appearance: String, CaseIterable, Sendable { case dark, light }

    /// What is wrong with the arguments, in words.
    public struct Mistake: Error, Equatable { public var message: String }

    /// nil only when listing.
    public private(set) var directory: URL?
    /// Beginnings of names; empty: every picture.
    public private(set) var only: [String] = []
    /// In the order they are drawn.
    public private(set) var appearances = Appearance.allCases
    public private(set) var lists: Bool
    /// Started by a run that draws dark itself: it tells that one the names it came by, and judges none.
    public private(set) var isHalf: Bool

    /// nil: not a snapshot run.
    public init?(arguments: [String]) throws(Mistake) {
        func value(of flag: String) -> String? {
            guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count, !arguments[i + 1].hasPrefix("--") else { return nil }
            return arguments[i + 1]
        }
        guard arguments.contains("--snapshot") else { return nil }
        lists = arguments.contains("--list")
        isHalf = arguments.contains("--half")
        directory = value(of: "--snapshot").map { URL(fileURLWithPath: $0, isDirectory: true) }
        guard lists || directory != nil else { throw Mistake(message: "--snapshot needs a folder to write to") }
        if arguments.contains("--only") {
            only = (value(of: "--only") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !only.isEmpty else { throw Mistake(message: "--only needs names, like --only read,settings (--snapshot --list prints them)") }
        }
        if arguments.contains("--appearance") {
            guard let one = value(of: "--appearance").flatMap(Appearance.init) else { throw Mistake(message: "--appearance is light or dark") }
            appearances = [one]
        }
    }

    /// `name`: a picture's, with or without its "-light" or "-dark".
    public func draws(_ name: String) -> Bool {
        !lists && (only.isEmpty || only.contains { Self.begins(name, with: $0) })
    }

    /// Whether the window comes to rest in a picture's state though the picture may not be drawn: a page's later pictures
    /// start from where the earlier ones leave it.
    public func rests(at name: String) -> Bool {
        draws(name) || (!lists && only.contains { Self.page($0) == Self.page(name) })
    }

    /// The arguments of the run that draws light while this one, started with `arguments`, draws dark.
    public static func lightHalf(of arguments: [String]) -> [String] {
        arguments.dropFirst() + ["--appearance", Appearance.light.rawValue, "--half"]
    }

    /// What `--only` asks for that is none of these pictures.
    public func unknown(among names: [String]) -> [String] {
        only.filter { beginning in !names.contains { Self.begins($0, with: beginning) } }
    }

    /// "read" is enough for "studio-read".
    private static func begins(_ name: String, with beginning: String) -> Bool {
        name.hasPrefix(beginning) || name.hasPrefix("studio-" + beginning)
    }

    /// "read" for "studio-read-live-light".
    private static func page(_ name: String) -> Substring? {
        name.split(separator: "-").first { $0 != "studio" }
    }
}

/// Waiting for a view to stop changing.
public enum Settling {
    /// Draws every `pause` until every drawing for `quiet` is the same, and gives the last one. A view that keeps moving
    /// is given as it is after `limit`. The first comes after a `pause` too: a list drawn while it fills makes AppKit
    /// complain. Nothing moves during a drawing, so a slow one is followed by as long a pause.
    @MainActor
    public static func drawing<Drawing: Equatable>(within limit: Duration, quiet: Duration, every pause: Duration,
                                                   clock: some Clock<Duration> = ContinuousClock(),
                                                   draw: () async -> Drawing) async -> Drawing {
        let start = clock.now
        try? await clock.sleep(for: pause)
        var began = clock.now
        var last = await draw()
        var (since, took) = (clock.now, began.duration(to: clock.now))
        while since.duration(to: clock.now) < quiet, start.duration(to: clock.now) < limit {
            try? await clock.sleep(for: min(max(pause, took), limit - start.duration(to: clock.now)))
            began = clock.now
            let next = await draw()
            took = began.duration(to: clock.now)
            if next != last { since = clock.now }
            last = next
        }
        return last
    }
}
