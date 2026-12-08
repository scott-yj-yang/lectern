import Foundation

// The takes library (round 2): takes grouped by the passage they read, filters, the text of a
// row, and the explicit A/B pair. Pure, so it can be tested; `TakesLibraryView` shows it.

/// A passage's identity: its section, paragraph range and sentence bounds (titles and word counts
/// can change).
public struct PassageKey: Hashable, Sendable {
    public var sectionId: String
    public var start: Int
    public var end: Int
    public var startSentence: Int = 0
    public var endSentence: Int?
}

extension Passage {
    public var key: PassageKey {
        PassageKey(sectionId: sectionId, start: start, end: end, startSentence: startSentence, endSentence: endSentence)
    }
}

/// Which takes the library lists.
public enum TakesScope: Hashable, Sendable {
    case all
    case passage(PassageKey)
}

/// The takes of one passage, newest first.
public struct TakeGroup: Identifiable, Equatable, Sendable {
    public var passage: Passage
    public var takes: [Take]
    public var id: PassageKey { passage.key }

    /// "¶ 3–6 · 166 words · 3 takes"
    public var detail: String {
        "\(passage.rangeText) · \(takes.count) take\(takes.count == 1 ? "" : "s")"
    }
}

public enum TakesLibrary {
    /// Takes grouped by passage; the group with the newest take first, newest first inside.
    public static func groups(_ takes: [Take], scope: TakesScope = .all, favoritesOnly: Bool = false) -> [TakeGroup] {
        let shown = takes.filter { take in
            if favoritesOnly && !take.favorite { return false }
            if case .passage(let key) = scope, take.passage.key != key { return false }
            return true
        }
        let newestFirst = shown.sorted { ($0.createdAt, $0.number) > ($1.createdAt, $1.number) }
        var groups: [TakeGroup] = []
        var index: [PassageKey: Int] = [:]
        for take in newestFirst {
            if let i = index[take.passage.key] {
                groups[i].takes.append(take)
            } else {
                index[take.passage.key] = groups.count
                groups.append(TakeGroup(passage: take.passage, takes: [take]))
            }
        }
        return groups
    }
}

extension Take {
    /// "Lively 55"
    public var styleLine: String { "\(settings.level.title) \(settings.expressiveness)" }

    /// The start of your direction in quotes, cut at a word ("“Calm and unhurried, like a…”");
    /// nil without direction.
    public func directionExcerpt(limit: Int = 48) -> String? {
        let text = settings.direction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard text.count > limit else { return "“\(text)”" }
        var cut = String(text.prefix(limit))
        if let space = cut.lastIndex(where: \.isWhitespace) { cut = String(cut[..<space]) }
        cut = cut.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return "“\(cut)…”"
    }

    /// "WER 4% · 6 cues" (word errors from the speech check, when it ran); nil without checks.
    public var checksLine: String? {
        guard let c = checks else { return nil }
        var parts: [String] = []
        if let wer = c.wer { parts.append("WER \(Int((wer * 100).rounded()))%") }
        parts.append(c.cues == 0 ? "no cues" : "\(c.cues) cue\(c.cues == 1 ? "" : "s")")
        return parts.joined(separator: " · ")
    }
}

/// The two sides of an A/B comparison.
public enum ABSide: String, CaseIterable, Sendable {
    case a = "A", b = "B"
    public var other: ABSide { self == .a ? .b : .a }
}

/// The two takes being compared (always of the same passage). You choose them; nothing pairs
/// takes behind your back.
public struct TakeComparison: Equatable, Sendable {
    public private(set) var a: String?
    public private(set) var b: String?
    /// The passage both sides read (set while either side is).
    public private(set) var passage: PassageKey?

    public init() {}

    public var isComplete: Bool { a != nil && b != nil }
    public var isEmpty: Bool { a == nil && b == nil }

    public func id(for side: ABSide) -> String? { side == .a ? a : b }

    public func side(of takeID: String) -> ABSide? {
        if a == takeID { return .a }
        if b == takeID { return .b }
        return nil
    }

    /// The take on the other side of `takeID`'s.
    public func other(than takeID: String) -> String? {
        side(of: takeID).flatMap { id(for: $0.other) }
    }

    /// Whether a take can join without starting over (same passage, or nothing chosen yet).
    public func accepts(_ take: Take) -> Bool { passage == nil || passage == take.passage.key }

    /// A take in the comparison leaves it (the other keeps its letter); a new one fills A, then
    /// B, then replaces B. A take of another passage starts a new comparison as A.
    public mutating func toggle(_ take: Take) {
        if let side = side(of: take.id) {
            clear(side)
            return
        }
        guard accepts(take) else {
            self = TakeComparison()
            set(take, as: .a)
            return
        }
        set(take, as: a == nil ? .a : .b)
    }

    /// Puts a take on a side (moving it if it is on the other one). A take of another passage
    /// clears the other side.
    public mutating func set(_ take: Take, as side: ABSide) {
        if !accepts(take) { self = TakeComparison() }
        if self.side(of: take.id) == side.other { clear(side.other) }
        if side == .a { a = take.id } else { b = take.id }
        passage = take.passage.key
    }

    public mutating func swap() {
        (a, b) = (b, a)
    }

    /// Drops a take (deleted, or no longer listed).
    public mutating func remove(_ takeID: String) {
        if let side = side(of: takeID) { clear(side) }
    }

    private mutating func clear(_ side: ABSide) {
        if side == .a { a = nil } else { b = nil }
        if isEmpty { passage = nil }
    }
}
