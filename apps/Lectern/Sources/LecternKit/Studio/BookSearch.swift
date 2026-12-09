import Foundation

// Searching the whole book in the passage picker: the app loads every included chapter's text
// (`GET …/sections/{sid}`, ~40 ms for all 21 of The Yosemite: bench/picker_search.py) and finds
// a phrase in it here. Pure, so it can be tested.

/// One place a phrase was found: the chapter, the paragraph and sentence it is in (what picking
/// it selects), and a snippet around it.
public struct BookSearchResult: Identifiable, Equatable, Sendable {
    public struct Snippet: Equatable, Sendable {
        /// "…" when cut, then the text before the match (cut at a word).
        public var before: String
        public var match: String
        /// The text after the match (cut at a word), then "…" when cut.
        public var after: String
    }

    public var sectionID: String
    public var chapterTitle: String
    /// Index into the chapter's paragraphs, and the sentence of that paragraph the match starts in.
    public var paragraph: Int
    public var sentence: Int
    /// Where the match starts in the paragraph (Unicode scalars).
    public var offset: Int
    public var snippet: Snippet

    public var id: String { "\(sectionID)/\(paragraph)/\(offset)" }
    public var ref: SentenceRef { SentenceRef(segment: paragraph, sentence: sentence) }
}

/// The included chapters' text, ready to search: case, accents, curly quotes and dash kinds don't
/// matter, and runs of spaces in the query are one space.
public struct BookSearchIndex: Sendable {
    public static let contextBefore = 42
    public static let contextAfter = 90
    public static let minimumQuery = 2

    struct Entry: Sendable {
        var sectionID: String
        var chapterTitle: String
        var paragraph: Int
        var text: String
        /// `text` with quotes and dashes made plain, one scalar for one (offsets stay the same).
        var plain: String
        /// `plain` without case and accents when that keeps one scalar for one (nearly always): a
        /// literal search in it is several times faster than a case- and accent-blind one.
        var folded: String?
        var sentences: [TextSpan]
    }

    /// The chapters searched, in book order (included ones whose text is loaded).
    public let sectionIDs: [String]
    let entries: [Entry]

    public init(book: Book, texts: [String: SectionText]) {
        var ids: [String] = []
        var entries: [Entry] = []
        for section in book.includedSections {
            guard let text = texts[section.id] else { continue }
            ids.append(section.id)
            for (i, p) in text.paragraphs.enumerated() where !p.text.isEmpty {
                let plain = Self.plain(p.text)
                let folded = Self.fold(plain)
                entries.append(Entry(sectionID: section.id, chapterTitle: section.shortTitle, paragraph: i, text: p.text,
                                     plain: plain, folded: folded.unicodeScalars.count == plain.unicodeScalars.count ? folded : nil,
                                     sentences: p.sentences))
            }
        }
        sectionIDs = ids
        self.entries = entries
    }

    /// Every match of `query` in book order (up to `limit`), how many there are and in how many chapters.
    public func search(_ query: String, limit: Int = 200) -> (results: [BookSearchResult], total: Int, chapters: Int) {
        let needle = Self.plain(query.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        guard needle.count >= Self.minimumQuery else { return ([], 0, 0) }
        let foldedNeedle = Self.fold(needle)
        var results: [BookSearchResult] = []
        var total = 0
        var chapters = Set<String>()
        for entry in entries {
            // In the folded text when it lines up with the paragraph, else the slower blind search.
            let haystack = entry.folded ?? entry.plain
            let pattern = entry.folded == nil ? needle : foldedNeedle
            let options: String.CompareOptions = entry.folded == nil ? [.caseInsensitive, .diacriticInsensitive] : [.literal]
            var from = haystack.startIndex
            while from < haystack.endIndex, let found = haystack.range(of: pattern, options: options, range: from..<haystack.endIndex) {
                total += 1
                chapters.insert(entry.sectionID)
                if results.count < limit {
                    let scalars = haystack.unicodeScalars
                    results.append(result(entry, start: scalars.distance(from: scalars.startIndex, to: found.lowerBound),
                                          end: scalars.distance(from: scalars.startIndex, to: found.upperBound)))
                }
                from = found.upperBound
            }
        }
        return (results, total, chapters.count)
    }

    public func results(for query: String, limit: Int = 200) -> [BookSearchResult] { search(query, limit: limit).results }

    private func result(_ entry: Entry, start: Int, end: Int) -> BookSearchResult {
        let sentence = entry.sentences.firstIndex { start < $0.end } ?? max(0, entry.sentences.count - 1)
        let text = entry.text
        let n = text.unicodeScalars.count
        // Context cut at a word: whole words only, "…" where the paragraph goes on.
        var before = ScalarOffsets.substring(text, max(0, start - Self.contextBefore), start)
        if start > Self.contextBefore {
            if let space = before.firstIndex(where: \.isWhitespace) { before = String(before[space...].drop(while: \.isWhitespace)) }
            before = "…" + before
        }
        var after = ScalarOffsets.substring(text, end, min(n, end + Self.contextAfter))
        if end + Self.contextAfter < n {
            if let space = after.lastIndex(where: \.isWhitespace) { after = String(after[..<space]) }
            after += "…"
        }
        return BookSearchResult(sectionID: entry.sectionID, chapterTitle: entry.chapterTitle, paragraph: entry.paragraph,
                                sentence: sentence, offset: start,
                                snippet: .init(before: before, match: ScalarOffsets.substring(text, start, end), after: after))
    }

    /// Lowercase, no accents.
    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    /// Curly quotes and dash kinds made plain, one scalar for one.
    static func plain(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { c -> Unicode.Scalar in
            switch c {
            case "\u{2018}", "\u{2019}", "\u{201B}", "\u{2032}": return "'"
            case "\u{201C}", "\u{201D}", "\u{201F}", "\u{2033}": return "\""
            case "\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2015}", "\u{2212}": return "-"
            default: return c
            }
        }))
    }
}

/// ↑↓ through search results and ⏎: the first ⏎ shows the highlighted result (selects its
/// sentence), the next uses the passage.
public struct SearchNavigation: Equatable, Sendable {
    public var count: Int
    public var highlighted: Int?

    public init(count: Int, highlighted: Int? = nil) {
        self.count = count
        self.highlighted = highlighted
    }

    public mutating func move(_ step: Int) {
        guard count > 0 else { highlighted = nil; return }
        guard let current = highlighted else { highlighted = step >= 0 ? 0 : count - 1; return }
        highlighted = min(count - 1, max(0, current + step))
    }

    public enum ReturnAction: Equatable, Sendable {
        case show(Int)
        case use
    }

    /// What ⏎ does; `showing`: the result whose sentence is selected now.
    public func returnAction(showing: Int?) -> ReturnAction {
        guard count > 0 else { return .use }
        let target = highlighted ?? 0
        return target == showing ? .use : .show(target)
    }
}
