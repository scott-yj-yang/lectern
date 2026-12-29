import Foundation

// "What to render" on Render: the jobs people come for (the chapters still to do, the ones that need attention, or a
// free choice), and the plain list below. Pure, so it can be tested; `ChapterPicker` shows it.

public enum RenderScope: String, CaseIterable, Sendable, Identifiable {
    case toDo, attention, choose
    public var id: String { rawValue }
}

/// One choice under "What to render": how many chapters it has, how long they are, what it selects.
public struct RenderScopeOption: Equatable, Sendable, Identifiable {
    public var scope: RenderScope
    public var title: String
    /// "4 chapters, 26 min"
    public var detail: String
    /// Which ones: "Preface, chapters 7–8 and Appendix A" (nil for "Choose chapters").
    public var help: String?
    public var ids: [String]
    public var id: RenderScope { scope }
}

public struct RenderScopeModel: Sendable {
    public let book: Book

    public init(book: Book) {
        self.book = book
    }

    /// Included, never rendered, in no render yet (the default selection).
    public var toDoIDs: [String] { ChapterPickerModel(book: book).toDoIDs }

    /// The last render failed, paragraphs failed the speech check, or the file is gone; and no
    /// unfinished render has it already.
    public var attentionIDs: [String] {
        let locked = ChapterPickerModel(book: book).lockedIDs
        return ChapterPickerModel(book: book).attentionIDs.filter { !locked.contains($0) }
    }

    /// The choices that have chapters, then "Choose chapters", which says what is `ticked` once it is on.
    public func options(ticked: SectionSelection? = nil) -> [RenderScopeOption] {
        var out: [RenderScopeOption] = []
        for (scope, title, ids) in [(RenderScope.toDo, "Still to do", toDoIDs), (.attention, "Need attention", attentionIDs)] where !ids.isEmpty {
            let sections = sections(ids)
            out.append(RenderScopeOption(scope: scope, title: title, detail: Self.detail(sections), help: Self.describe(sections), ids: ids))
        }
        let chosen = ticked.map { sections($0.ordered) } ?? []
        out.append(RenderScopeOption(scope: .choose, title: "Choose chapters",
                                     detail: chosen.isEmpty ? "Tick them in the list" : Self.detail(chosen), ids: []))
        return out
    }

    /// Stands in for the choices when there is only one: nothing left to do and nothing to fix.
    public var note: String? {
        guard toDoIDs.isEmpty, attentionIDs.isEmpty else { return nil }
        let included = book.sections.filter(\.include)
        if included.isEmpty { return "Tick the chapters to render." }
        let waiting = included.contains { ChapterState($0).isInProgress }
        return "Every chapter is rendered\(waiting ? " or in the queue" : ""). Tick the ones to render again."
    }

    /// Which choice is on: "Choose chapters" once picked (or after ticking a box), else the choice
    /// whose chapters are exactly the selection.
    public func scope(of selection: SectionSelection, choosing: Bool) -> RenderScope {
        if choosing || selection.count == 0 { return .choose }
        let chosen = Set(selection.ordered)
        if chosen == Set(toDoIDs) { return .toDo }
        if chosen == Set(attentionIDs) { return .attention }
        return .choose
    }

    /// The list: the book's sections (matching the search) in order, those left out on the Chapters
    /// tab apart, at the end.
    public func list(search: String) -> (included: [BookSection], leftOut: [BookSection]) {
        let shown = book.sections.filter { ChapterSearch.matches($0, search) }
        return (shown.filter(\.include), shown.filter { !$0.include })
    }

    /// A search field only helps in a long book.
    public static func showsSearch(sectionCount: Int) -> Bool { sectionCount > 12 }

    // MARK: Words

    /// "Chapter 7", "Chapters 1–3, 7", "Preface, chapters 7–8 and Appendix A", "Chapters 1, 3, 5, 7 +11 more",
    /// "Wild Wool, Shasta Rambles, Summer Days and 37 more".
    public static func describe(_ sections: [BookSection]) -> String { phrase(sections).capitalizedFirst }

    /// How many sections without a number are named: a book of plain titles has nothing else.
    private static let namesShown = 3

    /// The same inside a sentence: "chapters 1–3, 7".
    static func phrase(_ sections: [BookSection]) -> String {
        enum Item { case chapters, name(String) }
        var items: [Item] = []
        var numbers: [Int] = []
        for s in sections {
            if s.kind == .chapter, let n = Int(s.number) {
                if numbers.isEmpty { items.append(.chapters) }
                numbers.append(n)
            } else {
                let label = s.label.trimmingCharacters(in: .whitespaces)
                items.append(.name(label.isEmpty ? s.title : label))
            }
        }
        let phrase = chaptersPhrase(numbers)
        var parts: [String] = []
        var names = 0
        for item in items {
            switch item {
            case .chapters: parts.append(phrase)
            case .name(let n):
                names += 1
                if names <= namesShown { parts.append(n) }
            }
        }
        if names > namesShown { parts.append("\(names - namesShown) more") }
        guard parts.count > 1 else { return parts.first ?? "" }
        return parts.dropLast().joined(separator: ", ") + " and " + parts.last!
    }

    /// "chapter 7", "chapters 1–3, 7", "chapters 1, 3, 5, 7 +11 more" (numbers in book order).
    static func chaptersPhrase(_ numbers: [Int]) -> String {
        var ranges: [(Int, Int)] = []
        for n in numbers {
            if let last = ranges.last, n == last.1 + 1 { ranges[ranges.count - 1].1 = n } else { ranges.append((n, n)) }
        }
        func text(_ r: (Int, Int)) -> String { r.0 == r.1 ? "\(r.0)" : "\(r.0)–\(r.1)" }
        let noun = numbers.count == 1 ? "chapter" : "chapters"
        guard ranges.count > 5 else { return "\(noun) " + ranges.map(text).joined(separator: ", ") }
        let shown = ranges.prefix(4)
        let rest = numbers.count - shown.reduce(0) { $0 + ($1.1 - $1.0 + 1) }
        return "\(noun) " + shown.map(text).joined(separator: ", ") + " +\(rest) more"
    }

    static func chapters(_ count: Int) -> String { "\(count) chapter\(count == 1 ? "" : "s")" }

    static func detail(_ sections: [BookSection]) -> String {
        "\(chapters(sections.count)), \(Format.duration(sections.reduce(0) { $0 + $1.estimatedAudioS }))"
    }

    private func sections(_ ids: [String]) -> [BookSection] {
        let wanted = Set(ids)
        return book.sections.filter { wanted.contains($0.id) }
    }
}
