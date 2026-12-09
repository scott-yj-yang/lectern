import Foundation

// The simplified Render page (spec 2026-12-08-render-page-simplified-design): "What to render" offers
// the jobs people come for (the chapters still to do, the ones that need attention, or a free choice),
// and the list below is plain. Pure, so it can be tested; `ChapterPicker` shows it.

public enum RenderScope: String, CaseIterable, Sendable, Identifiable {
    case toDo, attention, choose
    public var id: String { rawValue }
}

/// One choice under "What to render": its title, which sections and how long, what it selects.
public struct RenderScopeOption: Equatable, Sendable, Identifiable {
    public var scope: RenderScope
    public var title: String
    /// "Preface, chapters 7–8 and Appendix A · ≈ 26 min" (empty for "Choose chapters").
    public var detail: String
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

    /// The choices that have chapters, then "Choose chapters".
    public var options: [RenderScopeOption] {
        var out: [RenderScopeOption] = []
        let toDo = sections(toDoIDs), attention = sections(attentionIDs)
        if !toDo.isEmpty {
            out.append(RenderScopeOption(scope: .toDo, title: Self.title(toDo, "still to do", "still to do"),
                                         detail: Self.detail(toDo), ids: toDo.map(\.id)))
        }
        if !attention.isEmpty {
            out.append(RenderScopeOption(scope: .attention, title: Self.title(attention, "that needs attention", "that need attention"),
                                         detail: Self.detail(attention), ids: attention.map(\.id)))
        }
        out.append(RenderScopeOption(scope: .choose, title: "Choose chapters", detail: "", ids: []))
        return out
    }

    /// Nothing left to do and nothing to fix: only "Choose chapters" (to render some again).
    public var allDone: Bool { toDoIDs.isEmpty && attentionIDs.isEmpty }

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

    /// "Chapter 7", "Chapters 1–3, 7", "Preface, chapters 7–8 and Appendix A", "Chapters 1, 3, 5, 7 +11 more".
    public static func describe(_ sections: [BookSection]) -> String {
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
        let parts = items.map { item -> String in
            switch item {
            case .chapters: return phrase
            case .name(let n): return n
            }
        }
        let text: String
        switch parts.count {
        case 0: text = ""
        case 1: text = parts[0]
        default: text = parts.dropLast().joined(separator: ", ") + " and " + parts.last!
        }
        return text.prefix(1).uppercased() + text.dropFirst()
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

    static func title(_ sections: [BookSection], _ one: String, _ many: String) -> String {
        let noun = sections.allSatisfy { $0.kind == .chapter } ? "chapter" : "section"
        return sections.count == 1 ? "The \(noun) \(one)" : "The \(sections.count) \(noun)s \(many)"
    }

    static func detail(_ sections: [BookSection]) -> String {
        "\(describe(sections)) · ≈ \(Format.duration(sections.reduce(0) { $0 + $1.estimatedAudioS }))"
    }

    private func sections(_ ids: [String]) -> [BookSection] {
        let wanted = Set(ids)
        return book.sections.filter { wanted.contains($0.id) }
    }
}
