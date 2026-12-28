import Foundation

/// What a snapshot run draws: `Lectern --demo --snapshot DIR` every picture, dark and light;
/// `--only read,settings` those whose names begin like this; `--appearance light` one of the two;
/// `--demo --snapshot --list` prints the names and draws none.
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
            guard !only.isEmpty else { throw Mistake(message: "--only needs names, like --only read,settings (--demo --snapshot --list prints them)") }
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

    /// The arguments of a run that gives this appearance's pictures by name and draws none.
    public static func listing(_ appearance: Appearance) -> [String] {
        ["--demo", "--snapshot", "--list", "--appearance", appearance.rawValue, "--half"]
    }

    /// What `--only` asks for that is none of these pictures ("studio-read-light": names with their appearance).
    public func unknown(among files: [String]) -> [String] {
        only.filter { beginning in !files.contains { Self.begins($0, with: beginning) } }
    }

    /// What to say about names that are none of a run's pictures. `files`: all there are, in dark and in light.
    /// `passed`: the appearances a run without `--demo` went through. Your own books give it only some of the pictures, so
    /// one it didn't come by there needs the demo; of one in the other appearance it can't tell.
    public static func message(about unknown: [String], files: [String], onOwnData passed: [Appearance] = []) -> String {
        /// The appearance a picture has when it isn't one this run draws, or not the one its name was given.
        func elsewhere(_ beginning: String) -> Appearance? {
            let asked = name(of: beginning)
            let file = files.first { begins($0, with: beginning) }
                ?? files.first { asked != beginning && [asked, "studio-" + asked].contains(name(of: $0)) }
            return Appearance.allCases.first { file?.hasSuffix("-" + $0.rawValue) == true }
        }
        let demos = unknown.filter { beginning in
            files.contains { file in begins(file, with: beginning) && passed.contains { file.hasSuffix("-" + $0.rawValue) } }
        }
        let others = unknown.filter { !demos.contains($0) }
        var lines = demos.isEmpty ? [] : ["drawn only with --demo: \(demos.joined(separator: ", "))"]
        lines += Appearance.allCases.compactMap { appearance in
            let there = others.filter { elsewhere($0) == appearance }
            let perhaps = passed.isEmpty ? "" : ", and perhaps only with --demo"
            return there.isEmpty ? nil : "drawn only in \(appearance.rawValue)\(perhaps): \(there.joined(separator: ", "))"
        }
        let nowhere = others.filter { elsewhere($0) == nil }
        if !nowhere.isEmpty {
            lines += ["no picture's name begins with \(nowhere.joined(separator: ", ")). There are:"] + names(of: files)
        }
        return lines.joined(separator: "\n")
    }

    /// The pictures' names without their appearance, each once.
    public static func names(of files: [String]) -> [String] {
        files.map(name).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private static func name(of file: String) -> String {
        file.replacing(/-(light|dark)$/, with: "")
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
    /// is given as it is after `limit`, and so is one that is still loading, which may look still because it is blank.
    /// The first comes after a `pause` too: a list drawn while it fills makes AppKit complain. Nothing moves during a
    /// drawing, so a slow one is followed by as long a pause.
    @MainActor
    public static func drawing<Drawing: Equatable>(within limit: Duration, quiet: Duration, every pause: Duration,
                                                   clock: some Clock<Duration> = ContinuousClock(),
                                                   isLoading: (Drawing) -> Bool = { _ in false },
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
            let loads = isLoading(next)
            if loads || next != last { since = clock.now }
            last = next
        }
        return last
    }
}
