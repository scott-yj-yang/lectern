import SwiftUI

/// How a cue looks (mockup colors): line style purple, pause gray, vocal event / emotion orange,
/// span blue underline (with a small blue label after it).
public enum CueStyle: String, Sendable, Hashable, CaseIterable {
    case line, pause, vocal, span, spanLabel

    public init(_ cue: CueMark) {
        switch cue.kind {
        case .line: self = .line
        case .span: self = .span
        case .point, .unknown: self = cue.name.lowercased().contains("pause") ? .pause : .vocal
        }
    }

    public var tint: Color {
        switch self {
        case .line: return Tint.purple
        case .pause: return .gray
        case .vocal: return Tint.orange
        case .span, .spanLabel: return Tint.blue
        }
    }
}

/// One cue drawn inline. `offset` is the cue's start in the paragraph (Unicode scalars).
public struct CuePill: Hashable, Sendable {
    public var kind: CueKind
    public var name: String
    public var offset: Int
    public var segment: Int
    public var style: CueStyle
}

/// Attributes our layout puts on the AttributedString (read back by the view and the tests).
public enum CuePillKey: AttributedStringKey {
    public typealias Value = CuePill
    public static let name = "Lectern.cuePill"
}

/// Anything that is not book text (pills, spacing around them, paragraph breaks, markup).
public enum InsertedTextKey: AttributedStringKey {
    public typealias Value = Bool
    public static let name = "Lectern.inserted"
}

public enum SegmentKey: AttributedStringKey {
    public typealias Value = Int
    public static let name = "Lectern.segment"
}

/// The segment under the player's time.
public enum NowPlayingKey: AttributedStringKey {
    public typealias Value = Bool
    public static let name = "Lectern.nowPlaying"
}

/// Book text inside a span cue (value: the span's name).
public enum SpanCueKey: AttributedStringKey {
    public typealias Value = String
    public static let name = "Lectern.span"
}

/// Book text of a timed word (value: its index in the segment's `words`).
public enum WordIndexKey: AttributedStringKey {
    public typealias Value = Int
    public static let name = "Lectern.word"
}

/// Book text of a timed sentence (value: its index in the segment's `sentences`).
public enum SentenceIndexKey: AttributedStringKey {
    public typealias Value = Int
    public static let name = "Lectern.sentence"
}

private typealias UI = AttributeScopes.SwiftUIAttributes

/// Builds the Tune screen's text from a take's segments: the unchanged book text with cue pills
/// at their offsets, span underlines, and the playing segment marked.
public enum CueLayout {
    /// The book text's fonts: Tune's, or the Read page's (its own face and size).
    public struct Fonts: Equatable, Sendable {
        public var body: Font
        public var heading: Font

        public init(body: Font, heading: Font) {
            self.body = body
            self.heading = heading
        }

        public static let tune = Fonts(body: CueLayout.bodyFont, heading: .system(size: 17, weight: .semibold, design: .serif))
    }

    static let bodyFont = Font.system(size: 16, design: .serif)
    static let pillFont = Font.system(size: 10.5, weight: .semibold)
    static let labelFont = Font.system(size: 9, weight: .semibold)
    static let markupFont = Font.system(size: 13, design: .monospaced)

    /// The segment playing at `time`: the last one that has started (a gap keeps the previous one).
    public static func segmentIndex(at time: Double, in segments: [TakeSegment]) -> Int? {
        guard time.isFinite else { return nil }
        return segments.lastIndex { $0.startS <= time + 1e-6 } ?? (segments.isEmpty ? nil : 0)
    }

    /// All segments as one string, separated by paragraph breaks.
    public static func attributed(_ segments: [TakeSegment], mode: TextMode, highlighted: Int?, fonts: Fonts = .tune) -> AttributedString {
        var out = AttributedString()
        for (i, seg) in segments.enumerated() {
            if i > 0 { out.append(inserted("\n\n", font: fonts.body)) }
            out.append(attributed(segment: seg, index: i, mode: mode, highlighted: highlighted == i, fonts: fonts))
        }
        return out
    }

    /// One segment (paragraph).
    public static func attributed(segment: TakeSegment, index: Int, mode: TextMode, highlighted: Bool,
                                  fonts: Fonts = .tune) -> AttributedString {
        let scalars = Array(segment.text.unicodeScalars)
        let n = scalars.count
        var out = AttributedString()
        let bodyFont = fonts.body
        let textFont = segment.kind == .heading || segment.kind == .subheading ? fonts.heading : fonts.body

        // Which word / sentence each scalar belongs to (nil maps: the take has no timings).
        let wordAt = Self.indexMap(segment.words, count: n)
        let sentenceAt = Self.indexMap(segment.sentences, count: n)

        /// Book text [from, to), one piece per word / gap so each word can be highlighted.
        func book(_ from: Int, _ to: Int, span: String?) {
            guard to > from else { return }
            var i = from
            while i < to {
                let w = wordAt?[i], s = sentenceAt?[i]
                var j = i + 1
                while j < to, wordAt?[j] == w, sentenceAt?[j] == s { j += 1 }
                var piece = AttributedString(String(String.UnicodeScalarView(scalars[i..<j])))
                piece[UI.FontAttribute.self] = textFont
                if let w { piece[WordIndexKey.self] = w }
                if let s { piece[SentenceIndexKey.self] = s }
                if let span, mode == .cues {
                    piece[SpanCueKey.self] = span
                    piece[UI.UnderlineStyleAttribute.self] = Text.LineStyle(pattern: .solid, color: Tint.blue)
                }
                out.append(piece)
                i = j
            }
        }

        func endsWithSpace() -> Bool { out.characters.last.map { $0.isWhitespace } ?? true }

        func pill(_ cue: CueMark, style: CueStyle, at position: Int) {
            let p = CuePill(kind: cue.kind, name: cue.name, offset: cue.start, segment: index, style: style)
            switch mode {
            case .plain:
                return
            case .changes:
                let markup: String
                switch style {
                case .span: markup = "<\(cue.name)>"
                case .spanLabel: markup = "</\(cue.name)>"
                default: markup = "[\(cue.name)] "
                }
                var s = inserted(markup, font: markupFont)
                s[UI.ForegroundColorAttribute.self] = Tint.green
                s[CuePillKey.self] = p
                out.append(s)
            case .cues:
                if style == .spanLabel {
                    var s = inserted("\u{2009}\(cue.name)", font: labelFont)
                    s[UI.ForegroundColorAttribute.self] = Tint.blue
                    s[UI.BaselineOffsetAttribute.self] = 6
                    s[CuePillKey.self] = p
                    out.append(s)
                    return
                }
                if !endsWithSpace() { out.append(inserted(" ", font: bodyFont)) }
                var s = inserted("\u{2009}\(cue.name)\u{2009}", font: pillFont)
                s[UI.ForegroundColorAttribute.self] = style == .pause ? Color.secondary : style.tint
                s[UI.BaselineOffsetAttribute.self] = 2
                s[CuePillKey.self] = p
                out.append(s)
                if position < n, !scalars[position].properties.isWhitespace { out.append(inserted(" ", font: bodyFont)) }
            }
        }

        if mode == .plain {
            book(0, n, span: nil)
        } else {
            // Events in reading order; at one offset: a span closes, then line, point, span opens.
            var events: [(offset: Int, order: Int, seq: Int, cue: CueMark)] = []
            var spans: [CueMark] = []
            for cue in segment.cues {
                switch cue.kind {
                case .span:
                    guard cue.start >= 0, cue.start < cue.end, cue.end <= n,
                          !spans.contains(where: { $0.start < cue.end && cue.start < $0.end }) else { continue }
                    spans.append(cue)
                    events.append((cue.end, 0, events.count, cue))
                    events.append((cue.start, 3, events.count, cue))
                case .line, .point, .unknown:
                    guard cue.start >= 0, cue.start <= n else { continue }
                    events.append((cue.start, cue.kind == .line ? 1 : 2, events.count, cue))
                }
            }
            events.sort { ($0.offset, $0.order, $0.seq) < ($1.offset, $1.order, $1.seq) }
            var position = 0
            var open: CueMark?
            for event in events {
                book(position, event.offset, span: open?.name)
                position = event.offset
                switch event.order {
                case 0:
                    pill(event.cue, style: .spanLabel, at: position)
                    open = nil
                case 3:
                    if mode == .changes { pill(event.cue, style: .span, at: position) }
                    open = event.cue
                default:
                    pill(event.cue, style: CueStyle(event.cue), at: position)
                }
            }
            book(position, n, span: open?.name)
        }

        out[SegmentKey.self] = index
        if highlighted { out[NowPlayingKey.self] = true }
        return out
    }

    /// For each scalar offset, the timing (word or sentence) that covers it; ranges are clamped to
    /// the text and a later timing never overwrites an earlier one. nil when there are no timings.
    static func indexMap(_ timings: [TextTiming], count n: Int) -> [Int?]? {
        guard !timings.isEmpty, n > 0 else { return nil }
        var map = [Int?](repeating: nil, count: n)
        for (k, t) in timings.enumerated() {
            let lo = max(0, t.start), hi = min(n, t.end)
            guard lo < hi else { continue }
            for o in lo..<hi where map[o] == nil { map[o] = k }
        }
        return map
    }

    private static func inserted(_ s: String, font: Font) -> AttributedString {
        var a = AttributedString(s)
        a[InsertedTextKey.self] = true
        a[UI.FontAttribute.self] = font
        return a
    }

    /// The pills in reading order.
    public static func pills(in text: AttributedString) -> [CuePill] {
        var out: [CuePill] = []
        for run in text.runs {
            if let p = run[CuePillKey.self], out.last != p { out.append(p) }
        }
        return out
    }

    /// The book's own words, with everything we inserted removed (must equal the source text).
    public static func bookText(of text: AttributedString) -> String {
        var s = ""
        for run in text.runs where run[InsertedTextKey.self] != true {
            s += String(text[run.range].characters)
        }
        return s
    }

    /// What Drama 3 is sent for this paragraph: `[name] ` for line/point cues, `<name>…</name>` for spans.
    public static func ttsMarkup(_ segment: TakeSegment) -> String {
        String(attributed(segment: segment, index: 0, mode: .changes, highlighted: false).characters)
    }
}

/// Maps a playback position in one take to the same place in another take of the same passage:
/// the same word when both paragraphs have word timings, else the same sentence, else the same
/// fraction through the paragraph; the same fraction of the duration when no paragraph matches.
public enum ABMapping {
    public static func time(in target: Take, from source: Take, at t: Double) -> Double {
        if let i = CueLayout.segmentIndex(at: t, in: source.segments) {
            let seg = source.segments[i]
            if let other = target.segments.first(where: { $0.paragraphId == seg.paragraphId }) {
                if let mapped = same(seg.words, other.words, at: t) ?? same(seg.sentences, other.sentences, at: t) {
                    return mapped
                }
                return other.startS + fraction(t, seg.startS, seg.endS) * (other.endS - other.startS)
            }
        }
        guard let a = source.durationS, a > 0, let b = target.durationS else { return 0 }
        return min(b, max(0, t / a * b))
    }

    /// The same word (or sentence) index, the same fraction through it. Before the first one,
    /// the same lead-in before it.
    private static func same(_ from: [TextTiming], _ to: [TextTiming], at t: Double) -> Double? {
        guard let first = from.first, let toFirst = to.first else { return nil }
        guard let i = TimingLookup.lastStarted(from, at: t) else {
            return max(0, toFirst.t0 - (first.t0 - t))
        }
        let a = from[i], b = to[min(i, to.count - 1)]
        return b.t0 + fraction(t, a.t0, a.t1) * (b.t1 - b.t0)
    }

    private static func fraction(_ t: Double, _ start: Double, _ end: Double) -> Double {
        end > start ? min(1, max(0, (t - start) / (end - start))) : 0
    }
}

/// Time estimates: audio at the pace of the text's language, pauses included, as measured on 19 finished renders
/// (`results/NARRATION_PACE.md`); synthesis at RTF 0.58; enrichment ≈ words / 3,600 minutes (none when the level allows no
/// cues). The service's own estimates go first wherever there are any.
public struct RenderEstimate: Sendable, Equatable {
    public static let wordsPerMinute = 117.0
    /// In Chinese, where a character counts as a word.
    public static let charactersPerMinute = 183.0
    public static let secondsPerWord = 60 / wordsPerMinute
    public static let realTimeFactor = 0.58
    public static let enrichWordsPerMinute = 3_600.0

    public var words: Int
    public var language: VoiceLanguage
    public var enrich: Bool

    public init(words: Int, language: VoiceLanguage = .english, enrich: Bool = true) {
        self.words = words
        self.language = language
        self.enrich = enrich
    }

    public var audioS: Double { Double(words) * 60 / (language == .chinese ? Self.charactersPerMinute : Self.wordsPerMinute) }
    public var narrateS: Double { audioS * Self.realTimeFactor }
    public var enrichS: Double { enrich ? Double(words) / Self.enrichWordsPerMinute * 60 : 0 }
    public var renderS: Double { narrateS + enrichS }
}
