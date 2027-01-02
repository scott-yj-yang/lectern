import CoreGraphics
import Foundation

// Word-level playback (round 2): what is being said at a time, what a click on the text asks
// for, and where that is in the audio. Everything here is pure so it can be tested; the views
// only call it.

/// What the text shows for one paragraph while its take plays.
public enum TextHighlight: Equatable, Hashable, Sendable {
    case none
    /// No timings: the whole paragraph is tinted (takes made before round 2).
    case paragraph
    /// Sentence timings only.
    case sentence(Int)
    /// The word being spoken, and its sentence when known.
    case word(Int, sentence: Int?)

    public var word: Int? {
        if case .word(let w, _) = self { return w }
        return nil
    }

    public var sentence: Int? {
        switch self {
        case .sentence(let s): return s
        case .word(_, let s): return s
        default: return nil
        }
    }
}

public enum TimingLookup {
    /// The last timing that has started at `time` (`t0 ≤ time`), nil before the first. A binary
    /// search: timings are in text order with non-decreasing `t0` (`TextTiming.monotonic`).
    public static func lastStarted(_ timings: [TextTiming], at time: Double) -> Int? {
        guard time.isFinite else { return nil }
        var lo = 0, hi = timings.count  // first index whose t0 is after `time`
        while lo < hi {
            let mid = (lo + hi) / 2
            if timings[mid].t0 <= time + 1e-9 { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : lo - 1
    }

    /// The timing whose text starts at or before `offset` (the sentence a word belongs to).
    public static func containing(offset: Int, in timings: [TextTiming]) -> Int? {
        var lo = 0, hi = timings.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if timings[mid].start <= offset { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? (timings.isEmpty ? nil : 0) : lo - 1
    }
}

/// Where the player is in a take's text: the paragraph, and in it the word (with its sentence),
/// else the sentence, else just the paragraph.
public struct PlaybackCursor: Equatable, Sendable {
    public var segment: Int
    public var highlight: TextHighlight

    public init?(segments: [TakeSegment], time: Double) {
        guard let i = CueLayout.segmentIndex(at: time, in: segments) else { return nil }
        let seg = segments[i]
        segment = i
        if !seg.words.isEmpty {
            // Before the first word (the paragraph's lead-in) the first word is shown.
            let w = TimingLookup.lastStarted(seg.words, at: time) ?? 0
            highlight = .word(w, sentence: TimingLookup.containing(offset: seg.words[w].start, in: seg.sentences))
        } else if seg.sentencesAreTimed {
            highlight = .sentence(TimingLookup.lastStarted(seg.sentences, at: time) ?? 0)
        } else {
            highlight = .paragraph
        }
    }

    /// The sentence playing, when the highlight knows it.
    public var sentence: SentenceRef? { highlight.sentence.map { SentenceRef(segment: segment, sentence: $0) } }

    public func highlight(forSegment index: Int) -> TextHighlight {
        index == segment ? highlight : .none
    }
}

extension TakeSegment {
    /// Its sentences carry their own times. A chapter timed only by paragraphs (reader round)
    /// sends every sentence with its paragraph's start, which says nothing about where in the
    /// paragraph the voice is: the paragraph is highlighted then.
    public var sentencesAreTimed: Bool {
        guard let first = sentences.first, let last = sentences.last else { return false }
        return sentences.count == 1 || last.t0 > first.t0
    }
}

/// One sentence of a text made of segments (paragraphs): the unit the Read page plays from, and
/// what a run of selected sentences (a later passage picker) is made of. Ordered by reading order.
public struct SentenceRef: Hashable, Comparable, Sendable {
    public var segment: Int
    public var sentence: Int

    public init(segment: Int, sentence: Int) {
        self.segment = segment
        self.sentence = sentence
    }

    public static func < (a: SentenceRef, b: SentenceRef) -> Bool { (a.segment, a.sentence) < (b.segment, b.sentence) }
}

/// What a click on a paragraph's text points at.
public enum TextTarget: Equatable, Hashable, Sendable {
    case word(Int)
    case sentence(Int)

    /// What a click picks: the word (Tune plays from any word) or its sentence (Read).
    public enum Granularity: Sendable, Equatable {
        case word, sentence
    }
}

public enum SeekTarget {
    /// Where playback starts for a click: the word's start, else the sentence's, else the
    /// paragraph's (also for a target the segment doesn't have).
    public static func time(for target: TextTarget?, in segment: TakeSegment) -> Double {
        switch target {
        case .word(let i)? where segment.words.indices.contains(i): return segment.words[i].t0
        case .sentence(let i)? where segment.sentences.indices.contains(i): return segment.sentences[i].t0
        default: return segment.startS
        }
    }
}

/// The laid-out pieces of one paragraph (recorded while it is drawn) and the click lookup.
public struct TextHitMap: Equatable, Sendable {
    public struct Box: Equatable, Sendable {
        public var rect: CGRect
        public var word: Int?
        public var sentence: Int?
        public var line: Int
        /// The first piece of a line: how far into the text it is (UTF-16).
        public var offset: Int?

        public init(rect: CGRect, word: Int?, sentence: Int?, line: Int, offset: Int? = nil) {
            self.rect = rect
            self.word = word
            self.sentence = sentence
            self.line = line
            self.offset = offset
        }
    }

    public var boxes: [Box]

    public init(boxes: [Box] = []) {
        self.boxes = boxes
    }

    /// The word under `point` (or the nearest one on that line, so the space between words and
    /// the end of a line count too), else the sentence there; nil off the text. With `.sentence`
    /// granularity, the sentence of the nearest piece that has one.
    public func target(at point: CGPoint, lineGap: CGFloat = 9, granularity: TextTarget.Granularity = .word) -> TextTarget? {
        var lines: [Int: CGRect] = [:]
        for box in boxes { lines[box.line] = lines[box.line].map { $0.union(box.rect) } ?? box.rect }
        let near = lines.map { line, rect -> (Int, CGFloat) in
            let dy = point.y < rect.minY ? rect.minY - point.y : (point.y > rect.maxY ? point.y - rect.maxY : 0)
            return (line, dy)
        }
        guard let (line, dy) = near.min(by: { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }), dy <= lineGap else { return nil }
        let onLine = boxes.filter { $0.line == line }

        func nearest(_ candidates: [Box]) -> Box? {
            candidates.min { distance($0.rect, point.x) < distance($1.rect, point.x) }
        }
        if granularity == .word, let w = nearest(onLine.filter { $0.word != nil })?.word { return .word(w) }
        if let s = nearest(onLine.filter { $0.sentence != nil })?.sentence { return .sentence(s) }
        return nil
    }

    /// The first line a sentence is drawn on, and the box of its first piece there (the Read
    /// page puts its ▶ beside it).
    public func firstBox(ofSentence sentence: Int) -> Box? {
        boxes.filter { $0.sentence == sentence }.min { ($0.line, $0.rect.minX) < ($1.line, $1.rect.minX) }
    }

    /// The pieces of the first line that is not over `y` by more than half.
    func line(at y: CGFloat) -> [Box] {
        let below = boxes.filter { $0.rect.midY > y }
        guard let first = below.map(\.line).min() else { return [] }
        return below.filter { $0.line == first }
    }

    private func distance(_ rect: CGRect, _ x: CGFloat) -> CGFloat {
        x < rect.minX ? rect.minX - x : (x > rect.maxX ? x - rect.maxX : 0)
    }
}

/// Unicode scalar offsets (Python `str` indices, as the service sends them) ↔ `String.Index`.
public enum ScalarOffsets {
    /// The index `offset` scalars into `text`, clamped to the text.
    public static func index(_ offset: Int, in text: String) -> String.Index {
        let scalars = text.unicodeScalars
        guard offset > 0 else { return scalars.startIndex }
        return scalars.index(scalars.startIndex, offsetBy: offset, limitedBy: scalars.endIndex) ?? scalars.endIndex
    }

    public static func offset(of index: String.Index, in text: String) -> Int {
        text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: index)
    }

    /// The text between two offsets (empty when they are reversed).
    public static func substring(_ text: String, _ start: Int, _ end: Int) -> String {
        let lo = index(start, in: text), hi = index(end, in: text)
        guard lo < hi else { return "" }
        return String(String.UnicodeScalarView(text.unicodeScalars[lo..<hi]))
    }
}

extension TextTiming {
    /// The word or sentence itself.
    public func text(in paragraph: String) -> String { ScalarOffsets.substring(paragraph, start, end) }
}
