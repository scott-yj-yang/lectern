import Foundation

// The Render page (round 2): which sections to render and what Start will do. Pure, so it can
// be tested; `RenderView` shows it.

/// How a row was clicked.
public enum ClickKind: Sendable {
    /// A plain click toggles the row.
    case plain
    /// ⌘-click toggles the row too (the Finder habit).
    case command
    /// ⇧-click gives the rows from the last clicked one to this one the last clicked row's state
    /// (select a range, or clear one).
    case shift
}

/// The sections chosen for a render, in the book's order. Sections an unfinished render already
/// includes are `locked`: nothing selects them.
public struct SectionSelection: Equatable, Sendable {
    public let order: [String]
    public private(set) var selected: Set<String>
    public private(set) var locked: Set<String>
    /// The last row clicked (where a ⇧-click range starts).
    public private(set) var anchor: String?

    public init(order: [String], selected: some Sequence<String> = [String](), locked: Set<String> = []) {
        self.order = order
        self.locked = locked.intersection(order)
        self.selected = Set(selected).intersection(order).subtracting(locked)
    }

    /// "To Do": included sections with no chapter file that no unfinished render includes. When
    /// everything included is rendered, nothing: re-rendering takes hours, so you choose what to redo.
    public static func defaults(for book: Book) -> SectionSelection {
        var selection = SectionSelection(order: book.sections.map(\.id), locked: ChapterPickerModel(book: book).lockedIDs)
        selection.selectNotRendered(in: book)
        return selection
    }

    public var ordered: [String] { order.filter(selected.contains) }
    public var count: Int { selected.count }
    public func contains(_ id: String) -> Bool { selected.contains(id) }
    public func isLocked(_ id: String) -> Bool { locked.contains(id) }

    public mutating func click(_ id: String, _ kind: ClickKind) {
        guard order.contains(id), !locked.contains(id) else { return }
        switch kind {
        case .plain, .command: toggle(id)
        case .shift: extend(to: id)
        }
    }

    public mutating func toggle(_ id: String) {
        guard order.contains(id), !locked.contains(id) else { return }
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
        anchor = id
    }

    /// The rows from the anchor to `id` take the anchor's state (locked rows stay out); without
    /// an anchor it toggles.
    public mutating func extend(to id: String) {
        guard let anchor, let from = order.firstIndex(of: anchor), let to = order.firstIndex(of: id) else {
            toggle(id)
            return
        }
        let range = Set(order[min(from, to)...max(from, to)]).subtracting(locked)
        if selected.contains(anchor) { selected.formUnion(range) } else { selected.subtract(range) }
    }

    // Bulk buttons start over: the next ⇧-click has no anchor (a stale one could clear a range).

    public mutating func selectAll() { replace(with: Set(order)) }
    public mutating func selectNone() { replace(with: []) }
    public mutating func invert() { replace(with: Set(order).subtracting(selected)) }

    /// Exactly these (quick selections, a typed range).
    public mutating func select(_ ids: some Sequence<String>) { replace(with: Set(ids)) }

    /// These as well as what is selected.
    public mutating func add(_ ids: some Sequence<String>) { replace(with: selected.union(ids)) }

    /// "Chapters only": the sections the Chapters tab includes.
    public mutating func selectIncluded(in book: Book) {
        replace(with: Set(book.sections.filter(\.include).map(\.id)))
    }

    /// "To Do": included sections without a chapter file that no unfinished render includes.
    public mutating func selectNotRendered(in book: Book) {
        replace(with: Set(ChapterPickerModel(book: book).toDoIDs))
    }

    private mutating func replace(with ids: Set<String>) {
        selected = ids.intersection(order).subtracting(locked)
        anchor = nil
    }

    /// The same choices for a book whose sections changed.
    public func adapted(to order: [String]) -> SectionSelection {
        var copy = SectionSelection(order: order, selected: selected, locked: locked)
        copy.anchor = anchor.flatMap { order.contains($0) ? $0 : nil }
        return copy
    }

    /// The same choices with these sections locked (and so dropped).
    public func locking(_ ids: Set<String>) -> SectionSelection {
        var copy = SectionSelection(order: order, selected: selected, locked: ids)
        copy.anchor = anchor.flatMap { ids.contains($0) ? nil : $0 }
        return copy
    }
}

/// What Start will do: the selected sections, their words and audio, a rough time, and the
/// chapters whose files will be replaced.
public struct RenderPlan: Equatable, Sendable {
    public static let wordsPerMinute = 155.0

    public var sections: [BookSection]
    public var settings: StyleSettings
    /// The level allows cues, so the LLM runs first.
    public var enrich: Bool

    public init(book: Book, selection: SectionSelection, settings: StyleSettings, enrich: Bool) {
        let chosen = Set(selection.ordered)
        sections = book.sections.filter { chosen.contains($0.id) }
        self.settings = settings
        self.enrich = enrich
    }

    public var isEmpty: Bool { sections.isEmpty }
    public var words: Int { sections.reduce(0) { $0 + $1.words } }
    public var audioS: Double { sections.reduce(0) { $0 + $1.estimatedAudioS } }
    public var narrateS: Double { audioS * RenderEstimate.realTimeFactor }
    public var enrichS: Double { enrich ? Double(words) / RenderEstimate.enrichWordsPerMinute * 60 : 0 }
    public var renderS: Double { narrateS + enrichS }
    /// Narration at the service's measured seconds per word (`/studio/queue`), or the default rate
    /// before it has measured any: the same rate the queue's start and finish times use.
    public func narrateS(secondsPerWord spw: Double?) -> Double {
        Double(words) * (spw.flatMap { $0 > 0 ? $0 : nil } ?? QueuePlacement.defaultSecondsPerWord)
    }
    public func renderS(secondsPerWord spw: Double?) -> Double { narrateS(secondsPerWord: spw) + enrichS }
    /// Selected sections that already have a chapter file (it is replaced).
    public var replaced: [BookSection] { sections.filter { $0.rendered != nil } }
    /// Selected sections that need attention (their last render failed or had failed paragraphs).
    public var attention: [BookSection] { sections.filter { ChapterState($0).needsAttention } }

    /// Takes a render can use: playable ones, favorites first, then newest first.
    public static func takeChoices(_ takes: [Take]) -> [Take] {
        takes.filter(\.isPlayable).sorted { a, b in
            a.favorite != b.favorite ? a.favorite : (a.createdAt, a.number) > (b.createdAt, b.number)
        }
    }
}

extension BookSection {
    /// The number column on Render: "1" for Chapter 1, "A" for Appendix A, "IV" for Part IV,
    /// "—" for unnumbered sections.
    public var number: String {
        let words = label.split(separator: " ")
        guard words.count >= 2, let last = words.last else { return "—" }
        let token = String(last).trimmingCharacters(in: .punctuationCharacters)
        let roman = !token.isEmpty && token.allSatisfy { "IVXLCDM".contains($0) }
        if Int(token) != nil || (token.count == 1 && token.first?.isLetter == true) || roman { return token }
        return "—"
    }

    /// Estimated audio (the service's estimate, else 155 words a minute).
    public var estimatedAudioS: Double {
        estAudioS > 0 ? estAudioS : Double(words) / RenderPlan.wordsPerMinute * 60
    }
}
