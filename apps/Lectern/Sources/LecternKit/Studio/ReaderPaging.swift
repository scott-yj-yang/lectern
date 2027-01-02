import CoreGraphics
import Foundation

// Pages (live-reading round): the Read page's Text view laid out in pages the size of the window,
// like Apple Books: one page, or two side by side when the window is wide enough; turned with the
// arrow keys, a swipe or a click in the margins; turned for you when what is read moves off the
// spread. Everything here is pure so it can be tested; `ReaderPagesView` draws it.

/// How the Read page's Text view lays out a chapter: one long column, or pages.
public enum ReaderLayout: String, CaseIterable, Identifiable, Codable, Sendable {
    case scroll = "Scroll", pages = "Pages"
    public var id: String { rawValue }
}

extension ReaderPlace {
    /// Pages are the Text view's: the Original view (the EPUB's own pages) only scrolls; a book
    /// without original pages (a PDF) always shows the text.
    public func showsPages(hasOriginalPages: Bool) -> Bool {
        layout == .pages && !(view == .original && hasOriginalPages)
    }
}

/// Where the pages of a spread go in the view: margins, the gutter between two pages, and each
/// page's text rect. Two pages, unless the reader wants one, when each can be at least `minPageWidth` wide.
public struct PageGeometry: Equatable, Sendable {
    public static let outerMargin: CGFloat = 56
    public static let gutter: CGFloat = 72
    public static let top: CGFloat = 40
    /// Room under the pages for the page numbers.
    public static let bottom: CGFloat = 52

    /// About 21 characters per inch of text size: a narrower page reads badly.
    public static func minPageWidth(textSize: Double) -> CGFloat { max(340, CGFloat(textSize) * 21) }

    public var viewport: CGSize
    public var columns: Int
    /// The text rect of each page of a spread, left to right, in the view's (flipped) coordinates.
    public var pageRects: [CGRect]

    public var pageSize: CGSize { pageRects.first?.size ?? .zero }

    /// `measure`: how wide a page gets at most.
    public init(viewport: CGSize, textSize: Double, measure: CGFloat = ReaderWidth.normal.points, columns wanted: ReaderColumns = .two) {
        self.viewport = viewport
        let available = max(120, viewport.width - 2 * Self.outerMargin)
        let half = (available - Self.gutter) / 2
        columns = wanted == .two && half >= Self.minPageWidth(textSize: textSize) ? 2 : 1
        let width = min(measure, columns == 2 ? half : available)
        let height = max(80, viewport.height - Self.top - Self.bottom)
        let spread = CGFloat(columns) * width + CGFloat(columns - 1) * Self.gutter
        let x0 = ((viewport.width - spread) / 2).rounded()
        pageRects = (0..<columns).map { i in
            CGRect(x: x0 + CGFloat(i) * (width + Self.gutter), y: Self.top, width: width.rounded(.down), height: height)
        }
    }

    /// How many pages fill the window, each less wide than the narrowest choice, so that no width changes them; nil: it does.
    static func pagesFilling(_ viewport: CGSize, textSize: Double, columns: ReaderColumns) -> Int? {
        let pages = ReaderWidth.allCases.map { PageGeometry(viewport: viewport, textSize: textSize, measure: $0.points, columns: columns) }
        return Set(pages.map(\.pageSize.width)).count > 1 ? nil : pages.first?.columns
    }
}

/// Which pages show: a spread of `columns` pages starting at a multiple of `columns`.
public struct PageTurner: Equatable, Sendable {
    public enum Turn: Equatable, Sendable {
        case turned
        /// Already on the last spread (the next chapter comes next).
        case pastEnd
        /// Already on the first spread (the previous chapter comes before).
        case beforeStart
    }

    public private(set) var pageCount: Int
    public private(set) var columns: Int
    /// The first page shown.
    public private(set) var first: Int

    public init(pageCount: Int, columns: Int, showing page: Int = 0) {
        self.pageCount = max(0, pageCount)
        self.columns = max(1, columns)
        first = 0
        show(page: page)
    }

    /// The pages shown.
    public var pages: Range<Int> { first..<min(first + columns, pageCount) }
    public var isFirstSpread: Bool { first == 0 }
    public var isLastSpread: Bool { first + columns >= pageCount }

    public func shows(page: Int) -> Bool { pages.contains(page) }

    /// A spread forward (+1) or back (-1).
    public mutating func turn(_ step: Int) -> Turn {
        if step > 0 {
            guard !isLastSpread else { return .pastEnd }
            first += columns
        } else {
            guard !isFirstSpread else { return .beforeStart }
            first = max(0, first - columns)
        }
        return .turned
    }

    /// Shows the spread a page is on (clamped to the chapter).
    public mutating func show(page: Int) {
        let p = min(max(0, page), max(0, pageCount - 1))
        first = (p / columns) * columns
    }

    public mutating func show(lastSpread: Bool) {
        show(page: lastSpread ? pageCount - 1 : 0)
    }

    /// The pages were laid out again (a resize, another text size): keep showing `page`.
    public mutating func relayout(pageCount: Int, columns: Int, keeping page: Int) {
        self.pageCount = max(0, pageCount)
        self.columns = max(1, columns)
        show(page: page)
    }
}

/// Turning the page for the voice.
public enum PageFollow {
    /// The page to show so what is read is in view (nil: it is, or you turned pages yourself and
    /// the page stays until *Back to playing*).
    public static func page(toShow spokenPage: Int?, turner: PageTurner, following: Bool) -> Int? {
        guard following, let spokenPage, !turner.shows(page: spokenPage) else { return nil }
        return spokenPage
    }

    /// The character of the paged text whose page shows: the spoken word's first, so a sentence that goes on over the page
    /// turns it at the word. Where words aren't timed, the one the voice has come to by now (`offset`, in the paragraph:
    /// `SpokenPlace`); without it the sentence's first, or the paragraph's.
    public static func character(of cursor: PlaybackCursor, offset: Int? = nil, in map: PagedTextMap) -> Int? {
        if let w = cursor.highlight.word, let word = map.wordRange(segment: cursor.segment, word: w) { return word.location }
        if let offset, let here = map.range(segment: cursor.segment, start: offset, end: offset) { return here.location }
        if let s = cursor.highlight.sentence, let sentence = map.sentenceRange(segment: cursor.segment, sentence: s) { return sentence.location }
        return map.paragraphRange(segment: cursor.segment)?.location
    }
}

/// Where a click on the Pages view lands: the margins turn pages, the text plays.
public enum PageMargins {
    public enum Zone: Equatable, Sendable { case previous, next, text }

    /// Left / right eighth of the view.
    public static func zone(x: CGFloat, width: CGFloat) -> Zone {
        if x < width * 0.12 { return .previous }
        if x > width * 0.88 { return .next }
        return .text
    }

    /// Left of the first page / right of the last.
    public static func zone(x: CGFloat, width: CGFloat, pages: [CGRect]) -> Zone {
        guard let first = pages.first, let last = pages.last else { return zone(x: x, width: width) }
        if x < first.minX { return .previous }
        if x > last.maxX { return .next }
        return .text
    }
}

/// The chapter as the one text the Pages view lays out: the heading (label, title), then every
/// paragraph, one per line. Knows where each paragraph, sentence and word is in it (UTF-16, as
/// TextKit counts) from the service's Unicode scalar offsets, and the reverse for clicks.
public struct PagedTextMap: Equatable, Sendable {
    public enum Part: Equatable, Sendable {
        case label, title, paragraph(Int)
    }

    public private(set) var text: String
    /// Each line of `text`: what it is and where it is.
    public private(set) var parts: [(part: Part, range: NSRange)] = []
    public private(set) var titleIndex: Int?
    private var segments: [TakeSegment]
    /// Per segment: UTF-16 offset of each scalar of its text (and one past the end).
    private var utf16: [Int: [Int]] = [:]

    public static func == (a: PagedTextMap, b: PagedTextMap) -> Bool {
        a.text == b.text && a.titleIndex == b.titleIndex && a.segments == b.segments
    }

    public init(segments: [TakeSegment], titleIndex: Int?, label: String, title: String) {
        self.segments = segments
        self.titleIndex = titleIndex
        var lines: [(Part, String)] = []
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !label.isEmpty, label != title { lines.append((.label, label)) }
        if !title.isEmpty { lines.append((.title, title)) }
        for (i, segment) in segments.enumerated() where i != titleIndex {
            lines.append((.paragraph(i), segment.text))
        }
        var text = ""
        var location = 0
        for (k, (part, line)) in lines.enumerated() {
            let length = (line as NSString).length
            parts.append((part, NSRange(location: location, length: length)))
            text += line
            location += length
            if k < lines.count - 1 {
                text += "\n"
                location += 1
            }
        }
        self.text = text
        for (i, segment) in segments.enumerated() where i != titleIndex {
            var offsets: [Int] = []
            offsets.reserveCapacity(segment.text.unicodeScalars.count + 1)
            var o = 0
            for scalar in segment.text.unicodeScalars {
                offsets.append(o)
                o += scalar.utf16.count
            }
            offsets.append(o)
            utf16[i] = offsets
        }
    }

    /// The heading line the title segment stands for (the title, else the label).
    private var titleLine: NSRange? {
        parts.first { $0.part == .title }?.range ?? parts.first { $0.part == .label }?.range
    }

    public func paragraphRange(segment: Int) -> NSRange? {
        if segment == titleIndex { return titleLine }
        return parts.first { $0.part == .paragraph(segment) }?.range
    }

    /// Scalar offsets [start, end) of a segment's text, in `text`.
    public func range(segment: Int, start: Int, end: Int) -> NSRange? {
        guard let line = paragraphRange(segment: segment) else { return nil }
        if segment == titleIndex { return line }
        guard let offsets = utf16[segment], start >= 0, start <= end else { return nil }
        let a = offsets[min(start, offsets.count - 1)], b = offsets[min(end, offsets.count - 1)]
        return NSRange(location: line.location + a, length: b - a)
    }

    public func sentenceRange(segment: Int, sentence: Int) -> NSRange? {
        guard segments.indices.contains(segment), segments[segment].sentences.indices.contains(sentence) else { return nil }
        let s = segments[segment].sentences[sentence]
        return range(segment: segment, start: s.start, end: s.end)
    }

    public func wordRange(segment: Int, word: Int) -> NSRange? {
        guard segments.indices.contains(segment), segments[segment].words.indices.contains(word) else { return nil }
        let w = segments[segment].words[word]
        return range(segment: segment, start: w.start, end: w.end)
    }

    /// The paragraph (segment) a character of `text` belongs to (the title line: the title segment).
    public func segment(at location: Int) -> Int? {
        guard let line = parts.first(where: { NSLocationInRange(location, $0.range) || location == NSMaxRange($0.range) }) else { return nil }
        switch line.part {
        case .paragraph(let i): return i
        case .title: return titleIndex
        case .label: return parts.contains { $0.part == .title } ? nil : titleIndex
        }
    }

    /// The place a character of `text` is at. A heading that isn't read counts as the start of what comes under it.
    func spot(at location: Int) -> ReaderSpot? {
        guard let i = segment(at: location) ?? segments.indices.first, let line = paragraphRange(segment: i) else { return nil }
        let above = i == titleIndex ? 0 : Double(location - line.location) / Double(max(1, line.length))
        return ReaderSpot(paragraphID: segments[i].paragraphId, fraction: above)
    }

    /// The character at a place; nil: its paragraph isn't in this text.
    func character(at spot: ReaderSpot) -> Int? {
        guard let i = segments.firstIndex(where: { $0.paragraphId == spot.paragraphID }), let line = paragraphRange(segment: i) else { return nil }
        if let first = spot.character, let range = range(segment: i, start: first, end: first) { return range.location }
        return line.location + min(Int((spot.fraction * Double(line.length)).rounded()), max(0, line.length - 1))
    }

    /// The sentence a character of `text` belongs to (a click).
    public func target(at location: Int) -> SentenceRef? {
        guard let i = segment(at: location), segments.indices.contains(i) else { return nil }
        if i == titleIndex { return segments[i].sentences.isEmpty ? nil : SentenceRef(segment: i, sentence: 0) }
        guard let line = paragraphRange(segment: i), let offsets = utf16[i] else { return nil }
        let unit = location - line.location
        // The scalar at this UTF-16 offset.
        var lo = 0, hi = offsets.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if offsets[mid] <= unit { lo = mid } else { hi = mid - 1 }
        }
        let sentences = segments[i].sentences
        guard !sentences.isEmpty else { return nil }
        let k = TimingLookup.containing(offset: lo, in: sentences) ?? 0
        return SentenceRef(segment: i, sentence: k)
    }
}
