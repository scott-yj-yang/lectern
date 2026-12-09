import Foundation

// The Render page's chapter picker (render queue round): each section's state, the filter
// chips, search, grouping, quick selections and ranges. Pure, so it can be tested;
// `RenderView`'s picker shows it.

/// What a section is up to, from its `render_state` and `rendered` file. An unfinished render
/// wins over everything (it is what happens next); then a failed last render; then whether
/// the Chapters tab includes it; then its file.
public enum ChapterState: Equatable, Sendable {
    /// Being narrated now.
    case rendering(progress: Double)
    /// Waiting in the queue (`position` = its job's place; 1 = the running render).
    case queued(position: Int?)
    case paused(progress: Double)
    /// Its last render failed before this chapter was finished.
    case failed(message: String?)
    /// It was rendered, but the chapter file is gone (deleted or moved).
    case fileMissing(message: String?)
    /// Rendered, but paragraphs failed the speech check after the retry.
    case renderedWithIssues(failed: Int)
    case rendered
    case notRendered
    /// Not included on the Chapters tab.
    case excluded

    public init(_ section: BookSection) {
        switch section.renderState?.state {
        case .rendering?: self = .rendering(progress: section.renderState?.progress ?? 0); return
        case .queued?: self = .queued(position: section.renderState?.position); return
        case .paused?: self = .paused(progress: section.renderState?.progress ?? 0); return
        case .failed?: self = .failed(message: section.renderState?.message); return
        case .missing?, .unknown?, nil: break
        }
        if !section.include { self = .excluded; return }
        if section.renderState?.state == .missing, section.rendered == nil {
            self = .fileMissing(message: section.renderState?.message); return
        }
        guard let rendered = section.rendered else { self = .notRendered; return }
        self = rendered.failedUnits > 0 ? .renderedWithIssues(failed: rendered.failedUnits) : .rendered
    }

    /// The last render failed, paragraphs failed the speech check, or the file is gone.
    /// (Not rendered yet is "to do".)
    public var needsAttention: Bool {
        switch self {
        case .failed, .renderedWithIssues, .fileMissing: return true
        default: return false
        }
    }

    /// In an unfinished render (rendering, queued or paused).
    public var isInProgress: Bool {
        switch self {
        case .rendering, .queued, .paused: return true
        default: return false
        }
    }

    /// Can't be selected again: an unfinished render already includes it.
    public var isLocked: Bool { isInProgress }

    /// "Rendering 22%", "Queued #3", "2 paragraphs failed", "Rendered", …
    public var title: String {
        switch self {
        case .rendering(let p): return "Rendering \(Format.percent(p))"
        case .queued(let position?) where position <= 1: return "Queued · this render"
        case .queued(let position?): return "Queued #\(position)"
        case .queued: return "Queued"
        case .paused: return "Paused"
        case .failed: return "Last render failed"
        case .fileMissing: return "File missing"
        case .renderedWithIssues(let n): return "\(n) paragraph\(n == 1 ? "" : "s") failed"
        case .rendered: return "Rendered"
        case .notRendered: return "Not rendered"
        case .excluded: return "Excluded"
        }
    }
}

/// The picker's words for a section beyond its state's title.
public enum ChapterStateText {
    /// "Lively 55"
    public static func style(_ settings: StyleSettings) -> String { "\(settings.level.title) \(settings.expressiveness)" }

    /// The second line under a state: a rendered file's style and time ("Lively 55 · Today 9:41 PM";
    /// its length has a column of its own), a failure's message, a paused render's progress; nil
    /// when there is nothing to add.
    public static func detail(_ section: BookSection, now: Date = Date(), calendar: Calendar = .current,
                              locale: Locale = .current) -> String? {
        func file(_ r: RenderedChapter) -> String {
            var parts: [String] = []
            if let s = r.settings { parts.append(style(s)) }
            if r.finishedAt > 0 { parts.append(Format.when(r.finishedAt, now: now, calendar: calendar, locale: locale)) }
            return parts.joined(separator: " · ")
        }
        switch ChapterState(section) {
        case .failed(let message):
            return message ?? "The render stopped before this chapter was finished"
        case .fileMissing(let message):
            return message ?? "The chapter file is gone"
        case .paused(let p):
            let mine = section.renderState?.message
            return [p > 0 ? "at \(Format.percent(p))" : nil, mine].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
        case .rendered, .renderedWithIssues:
            return section.rendered.map(file)
        case .queued, .rendering:
            // A file from an earlier render is still there; this render replaces it.
            return section.rendered.map { "Replaces the file from \(Format.when($0.finishedAt, now: now, calendar: calendar, locale: locale))" }
        case .excluded:
            return section.rendered.map { "Rendered \(Format.when($0.finishedAt, now: now, calendar: calendar, locale: locale))" }
        case .notRendered:
            return nil
        }
    }

    /// "s05.p004" → "¶ 5" (paragraph keys count from 0); anything else as it is.
    public static func paragraph(of unit: String) -> String {
        guard let p = unit.split(separator: ".").last, p.hasPrefix("p"), let n = Int(p.dropFirst()) else { return unit }
        return "¶ \(n + 1)"
    }

    /// One line per failed paragraph: "¶ 5 · words missing at the end · 31% word errors".
    public static func issueLines(_ issues: [UnitIssue]) -> [String] {
        issues.map { issue in
            var parts = [paragraph(of: issue.unit)]
            if let problem = issue.problem, !problem.isEmpty { parts.append(problem) }
            if let wer = issue.wer { parts.append("\(Int((wer * 100).rounded()))% word errors") }
            return parts.joined(separator: " · ")
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Filters and search

public enum ChapterFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    /// Included sections with no chapter file that no unfinished render includes.
    case toDo = "To Do"
    case attention = "Needs Attention"
    /// Has a chapter file (also when being rendered again, or with failed paragraphs).
    case rendered = "Rendered"
    case inProgress = "In Progress"
    case excluded = "Excluded"

    public var id: String { rawValue }

    public func includes(_ section: BookSection) -> Bool {
        let state = ChapterState(section)
        switch self {
        case .all: return true
        case .toDo: return section.include && section.rendered == nil && !state.isInProgress
        case .attention: return state.needsAttention
        case .rendered: return section.rendered != nil
        case .inProgress: return state.isInProgress
        case .excluded: return !section.include
        }
    }
}

public enum ChapterSearch {
    /// The number shown ("7", "A", "IV"), the title, or (3+ letters) the label ("appendix").
    public static func matches(_ section: BookSection, _ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        if section.number.caseInsensitiveCompare(q) == .orderedSame { return true }
        if section.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
        return q.count >= 3 && section.label.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

// MARK: - Groups

public enum ChapterGroupKind: String, CaseIterable, Identifiable, Sendable {
    case front = "Front matter", chapters = "Chapters", back = "Back matter"
    public var id: String { rawValue }
}

public struct ChapterGroup: Equatable, Sendable, Identifiable {
    public var kind: ChapterGroupKind
    public var sections: [BookSection]
    public var id: ChapterGroupKind { kind }
}

public enum ChapterGrouping {
    /// Each section's group in the whole book: what comes before the first chapter is front
    /// matter, after the last one back matter. A book without chapters goes by kind.
    public static func kinds(of book: [BookSection]) -> [String: ChapterGroupKind] {
        var out: [String: ChapterGroupKind] = [:]
        guard let first = book.firstIndex(where: { $0.kind == .chapter }),
              let last = book.lastIndex(where: { $0.kind == .chapter }) else {
            for s in book {
                switch s.kind {
                case .front: out[s.id] = .front
                case .back, .appendix: out[s.id] = .back
                default: out[s.id] = .chapters
                }
            }
            return out
        }
        for (i, s) in book.enumerated() {
            out[s.id] = i < first ? .front : (i > last ? .back : .chapters)
        }
        return out
    }

    /// `sections` (a filtered list, in book order) in their groups; empty groups are left out.
    public static func groups(_ sections: [BookSection], in book: [BookSection]) -> [ChapterGroup] {
        let kinds = kinds(of: book)
        return ChapterGroupKind.allCases.compactMap { kind in
            let members = sections.filter { (kinds[$0.id] ?? .chapters) == kind }
            return members.isEmpty ? nil : ChapterGroup(kind: kind, sections: members)
        }
    }
}

// MARK: - Ranges

public enum ChapterRange {
    public struct Result: Equatable, Sendable {
        public var ids: [String]
        /// The parts that matched no section ("40", "x-y").
        public var unmatched: [String]
    }

    /// "3-7, 10" against the numbers the picker shows: numeric ranges ("3-7", "7-", "-2"),
    /// single numbers or letters ("10", "A"), and ranges between two shown numbers ("A-C").
    /// Commas, semicolons or spaces separate; en and em dashes work as hyphens. Ids come back
    /// in book order.
    public static func parse(_ text: String, in sections: [BookSection]) -> Result {
        var normalized = text.replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "—", with: "-")
        normalized = normalized.replacingOccurrences(of: #"\s*-\s*"#, with: "-", options: .regularExpression)
        let tokens = normalized.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace }).map(String.init)
        var chosen = Set<String>()
        var unmatched: [String] = []
        for token in tokens {
            let ids = match(token, in: sections)
            if ids.isEmpty { unmatched.append(token) } else { chosen.formUnion(ids) }
        }
        return Result(ids: sections.map(\.id).filter(chosen.contains), unmatched: unmatched)
    }

    private static func match(_ token: String, in sections: [BookSection]) -> [String] {
        guard let dash = token.firstIndex(of: "-") else {
            return sections.filter { $0.number != "—" && $0.number.caseInsensitiveCompare(token) == .orderedSame }.map(\.id)
        }
        let lo = String(token[..<dash]), hi = String(token[token.index(after: dash)...])
        if lo.isEmpty && hi.isEmpty { return [] }
        let numbered = sections.compactMap { s in Int(s.number).map { (s.id, $0) } }
        if (lo.isEmpty || Int(lo) != nil) && (hi.isEmpty || Int(hi) != nil) {
            let a = Int(lo) ?? Int.min, b = Int(hi) ?? Int.max
            let (from, to) = (min(a, b), max(a, b))
            return numbered.filter { $0.1 >= from && $0.1 <= to }.map(\.0)
        }
        // Between two shown numbers, in book order ("A-C").
        func index(_ n: String) -> Int? {
            sections.firstIndex { $0.number != "—" && $0.number.caseInsensitiveCompare(n) == .orderedSame }
        }
        guard !lo.isEmpty, !hi.isEmpty, let i = index(lo), let j = index(hi) else { return [] }
        return sections[min(i, j)...max(i, j)].filter { $0.number != "—" }.map(\.id)
    }
}

// MARK: - The picker

/// What the picker shows for a book: counts per filter, the visible rows, quick selections.
public struct ChapterPickerModel: Sendable {
    public let book: Book

    public init(book: Book) {
        self.book = book
    }

    public func count(_ filter: ChapterFilter) -> Int { book.sections.filter(filter.includes).count }

    /// Sections passing the filter and the search, in book order.
    public func visible(filter: ChapterFilter, search: String) -> [BookSection] {
        book.sections.filter { filter.includes($0) && ChapterSearch.matches($0, search) }
    }

    public func groups(filter: ChapterFilter, search: String) -> [ChapterGroup] {
        ChapterGrouping.groups(visible(filter: filter, search: search), in: book.sections)
    }

    /// Sections an unfinished render already includes (can't be selected again).
    public var lockedIDs: Set<String> { Set(book.sections.filter { ChapterState($0).isLocked }.map(\.id)) }

    /// "To Do (n)": every section the To Do chip lists.
    public var toDoIDs: [String] { book.sections.filter(ChapterFilter.toDo.includes).map(\.id) }

    /// "Needs Attention (n)", without sections that are being rendered again.
    public var attentionIDs: [String] {
        book.sections.filter { ChapterState($0).needsAttention }.map(\.id)
    }

    /// The row the arrow keys land on: the next or previous visible row (the first or last when
    /// none has focus), staying put at the ends.
    public static func move(from current: String?, by step: Int, in ids: [String]) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let current, let i = ids.firstIndex(of: current) else { return step >= 0 ? ids.first : ids.last }
        return ids[min(ids.count - 1, max(0, i + step))]
    }
}
