import CoreGraphics
import Foundation

// Selecting a passage in a chapter's text (passage picker round): runs of whole sentences, what
// they make as a passage for the service, and which sentence is under the pointer. Pure, so it can
// be tested; `ChapterTextColumn`, `PassagePicker` and the Read page only call it.

/// A run of whole sentences of a text made of segments (paragraphs), from one sentence to another,
/// both included, in reading order.
public struct SentenceRange: Equatable, Hashable, Sendable {
    public private(set) var lower: SentenceRef
    public private(set) var upper: SentenceRef

    public init(_ a: SentenceRef, _ b: SentenceRef) {
        lower = min(a, b)
        upper = max(a, b)
    }

    public init(_ one: SentenceRef) { self.init(one, one) }

    public func contains(_ ref: SentenceRef) -> Bool { lower <= ref && ref <= upper }

    /// The sentences of segment `i` it covers, of the `count` that segment has; nil: none.
    public func sentences(inSegment i: Int, count: Int) -> ClosedRange<Int>? {
        guard count > 0, lower.segment <= i, i <= upper.segment else { return nil }
        let from = i == lower.segment ? min(lower.sentence, count - 1) : 0
        let to = i == upper.segment ? min(upper.sentence, count - 1) : count - 1
        return from <= to ? from...to : nil
    }

    /// How many sentences it covers, given each segment's sentence count.
    public func count(in sentenceCounts: [Int]) -> Int {
        (lower.segment...upper.segment).reduce(0) { total, i in
            guard sentenceCounts.indices.contains(i), let r = sentences(inSegment: i, count: sentenceCounts[i]) else { return total }
            return total + r.count
        }
    }
}

/// What a text's sentence selection is: where it started (a click, the start of a drag) and the
/// range from there. ⇧-click extends from that anchor, like selecting text.
public struct SentenceSelection: Equatable, Sendable {
    public private(set) var anchor: SentenceRef?
    public private(set) var range: SentenceRange?

    public init() {}

    public init(_ range: SentenceRange) {
        anchor = range.lower
        self.range = range
    }

    public var isEmpty: Bool { range == nil }

    /// A click selects its sentence; with `extend` (⇧) the run from the anchor to it.
    public mutating func click(_ ref: SentenceRef, extend: Bool) {
        if extend, let anchor {
            range = SentenceRange(anchor, ref)
        } else {
            anchor = ref
            range = SentenceRange(ref)
        }
    }

    /// A drag selects every sentence it passes over, from where it started.
    public mutating func drag(from: SentenceRef, to: SentenceRef) {
        anchor = from
        range = SentenceRange(from, to)
    }

    public mutating func clear() {
        anchor = nil
        range = nil
    }
}

/// A selection in a chapter's text as the passage the service reads, and back.
public enum PassageBuilder {
    /// The passage of a range over the section text's paragraphs (segment i = paragraph i). Sentence
    /// bounds as the service keeps them: none at a paragraph's start or end, so whole paragraphs are
    /// plain paragraph ranges. Words count what is read (text paragraphs), like the service.
    public static func passage(_ range: SentenceRange, in text: SectionText, section: BookSection) -> Passage? {
        let paragraphs = text.paragraphs
        guard paragraphs.indices.contains(range.lower.segment), paragraphs.indices.contains(range.upper.segment) else { return nil }
        let first = range.lower.segment, last = range.upper.segment
        let startSentence = clamp(range.lower.sentence, paragraphs[first].sentences.count)
        let lastCount = paragraphs[last].sentences.count
        let stop = clamp(range.upper.sentence, lastCount) + 1
        var words = 0
        for i in first...last where paragraphs[i].kind == .text {
            let p = paragraphs[i]
            let n = p.text.unicodeScalars.count
            let from = i == first && p.sentences.indices.contains(startSentence) ? p.sentences[startSentence].start : 0
            let to = i == last && p.sentences.indices.contains(stop - 1) ? p.sentences[stop - 1].end : n
            words += ScalarOffsets.substring(p.text, from, to).split(whereSeparator: \.isWhitespace).count
        }
        return Passage(sectionId: text.id, start: first, end: last + 1, startSentence: startSentence,
                       endSentence: stop >= lastCount ? nil : stop, title: title(at: first, in: text, section: section),
                       words: words)
    }

    /// The passage of a range over other segments (the Read page's: a rendered chapter's spoken
    /// title comes first), matched to the section text by paragraph id. Segments that aren't
    /// paragraphs of the section (the title) are left out; nil when nothing is left.
    public static func passage(_ range: SentenceRange, segments: [TakeSegment], in text: SectionText,
                               section: BookSection) -> Passage? {
        let index = Dictionary(text.paragraphs.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        func paragraph(_ segment: Int) -> Int? {
            segments.indices.contains(segment) ? index[segments[segment].paragraphId] : nil
        }
        var lower = range.lower, upper = range.upper
        while lower <= upper, paragraph(lower.segment) == nil { lower = SentenceRef(segment: lower.segment + 1, sentence: 0) }
        while upper >= lower, paragraph(upper.segment) == nil {
            guard upper.segment > 0 else { return nil }
            upper = SentenceRef(segment: upper.segment - 1, sentence: Int.max)
        }
        guard lower <= upper, let from = paragraph(lower.segment), let to = paragraph(upper.segment) else { return nil }
        return passage(SentenceRange(SentenceRef(segment: from, sentence: lower.sentence), SentenceRef(segment: to, sentence: upper.sentence)),
                       in: text, section: section)
    }

    /// The sentences a passage covers in its section's paragraphs (`sentenceCounts[i]`: how many
    /// paragraph i has): what the picker shows selected when it opens. nil when it doesn't fit.
    public static func range(of passage: Passage, sentenceCounts: [Int]) -> SentenceRange? {
        guard passage.start >= 0, passage.start < passage.end, passage.end <= sentenceCounts.count else { return nil }
        let last = passage.end - 1
        let stop = passage.endSentence ?? sentenceCounts[last]
        return SentenceRange(SentenceRef(segment: passage.start, sentence: clamp(passage.startSentence, sentenceCounts[passage.start])),
                             SentenceRef(segment: last, sentence: clamp(stop - 1, sentenceCounts[last])))
    }

    /// The service's passage title: "Ch. 3 · <the subheading at or before it, else the chapter's title>".
    static func title(at start: Int, in text: SectionText, section: BookSection) -> String {
        let label = section.label.trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return section.title }
        let head = label.replacingOccurrences(of: "Chapter ", with: "Ch. ")
        let sub = text.paragraphs[...min(start, text.paragraphs.count - 1)].last { $0.kind != .text }?.text
        return "\(head) · \(sub ?? section.title)"
    }

    private static func clamp(_ i: Int, _ count: Int) -> Int { max(0, min(i, count - 1)) }
}

extension SectionText {
    /// Its paragraphs as untimed segments (what the reader's text view draws), each with its
    /// sentences so they can be selected.
    public var segments: [TakeSegment] {
        paragraphs.map { p in
            TakeSegment(paragraphId: p.id, startS: 0, endS: 0, text: p.text, cues: [], kind: p.kind,
                        sentences: p.sentences.map { TextTiming(start: $0.start, end: $0.end, t0: 0, t1: 0) })
        }
    }
}

/// Which sentence is under the pointer in a chapter's text: the paragraph the point is over (else
/// the nearest one), and in it the sentence on the nearest line nearest the point (a drag past the
/// end of a line, between paragraphs or above the text still lands on a sentence).
public enum SentenceHitTest {
    /// `frames`: each laid-out paragraph's frame in the text's coordinates; `map`: its click map
    /// (pieces in its text's own coordinates); `inset`: how far right of the frame the text starts.
    public static func sentence(at point: CGPoint, frames: [Int: CGRect], inset: CGFloat,
                                map: (Int) -> TextHitMap?) -> SentenceRef? {
        let candidates = frames.compactMap { i, frame -> (Int, CGRect, CGFloat)? in
            guard let m = map(i), m.boxes.contains(where: { $0.sentence != nil }) else { return nil }
            let dy = point.y < frame.minY ? frame.minY - point.y : (point.y > frame.maxY ? point.y - frame.maxY : 0)
            return (i, frame, dy)
        }
        guard let (i, frame, _) = candidates.min(by: { $0.2 == $1.2 ? $0.0 < $1.0 : $0.2 < $1.2 }),
              let m = map(i) else { return nil }
        let local = CGPoint(x: point.x - frame.minX - inset, y: point.y - frame.minY)
        guard case .sentence(let s)? = m.target(at: local, lineGap: .greatestFiniteMagnitude, granularity: .sentence) else { return nil }
        return SentenceRef(segment: i, sentence: s)
    }
}
