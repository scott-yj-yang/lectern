import SwiftUI

/// The take's text with cue pills. While the take plays, the word being spoken is highlighted and
/// its sentence tinted (the sentence, else the whole paragraph, for takes without word timings);
/// clicking a word plays from there. The playing paragraph scrolls into view, and a paragraph
/// taller than the window keeps the voice in view.
///
/// Cost: each paragraph's text is built once (`StaticCueText` is equatable); while playing, a
/// 30 Hz timeline only finds the word (binary search) and redraws the playing paragraph.
struct EnrichedTextView: View {
    var take: Take
    var mode: TextMode
    var player: AudioPlayer
    /// Plays this take from a time (the caller loads it first when another take is loaded).
    var play: (Double) -> Void

    @State private var heights: [Int: CGFloat] = [:]
    @State private var viewport: CGFloat = 0
    /// One click map per paragraph, kept here so timeline ticks allocate nothing.
    @State private var recorders = TextHitRecorders()

    private var isLoaded: Bool { player.takeID == take.id }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !(isLoaded && player.isPlaying))) { _ in
                    let cursor = currentCursor
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(take.segments.enumerated()), id: \.offset) { i, segment in
                            // Equatable: on a tick only the paragraph whose highlight moved updates.
                            SegmentText(takeID: take.id, index: i, segment: segment, mode: mode,
                                        highlight: cursor?.highlight(forSegment: i) ?? .none, recorder: recorders[i]) { target in
                                play(SeekTarget.time(for: target, in: segment))
                            }
                            .equatable()
                            .frame(maxWidth: 720, alignment: .leading)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[i] = $0 }
                            .id(i)
                        }
                        Text(hint)
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 26)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: cursor.map(FollowKey.init)) { old, new in
                        follow(new, from: old, cursor: cursor, proxy: proxy)
                    }
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, height in
                viewport = height
            }
        }
    }

    /// Where the player is in this take (nil when another take or nothing is loaded). While
    /// playing it reads AVPlayer's clock on every timeline tick; paused, the observed position.
    private var currentCursor: PlaybackCursor? {
        guard isLoaded else { return nil }
        return PlaybackCursor(segments: take.segments, time: player.isPlaying ? player.playbackTime() : player.currentTime)
    }

    private var hint: String {
        if take.segments.contains(where: { !$0.words.isEmpty }) { return "Click any word to play from there." }
        if take.segments.contains(where: { !$0.sentences.isEmpty }) { return "Click a sentence to play from there." }
        return "Click a paragraph to play from there."
    }

    /// Scrolls when the paragraph changes; inside a paragraph taller than the window, at each
    /// sentence (or every dozen words), so the spoken word stays in view.
    private func follow(_ key: FollowKey?, from old: FollowKey?, cursor: PlaybackCursor?, proxy: ScrollViewProxy) {
        guard let key, let cursor, take.segments.indices.contains(key.segment) else { return }
        let segment = take.segments[key.segment]
        let tall = viewport > 0 && (heights[key.segment] ?? 0) > viewport * 0.8
        if tall {
            let offset: Int
            switch cursor.highlight {
            case .word(let w, _) where segment.words.indices.contains(w): offset = segment.words[w].start
            case .sentence(let s) where segment.sentences.indices.contains(s): offset = segment.sentences[s].start
            default: offset = 0
            }
            // A point a fraction down the paragraph lands the same fraction down the window.
            let fraction = min(0.9, max(0.08, Double(offset) / Double(max(1, segment.text.unicodeScalars.count))))
            withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(key.segment, anchor: UnitPoint(x: 0, y: fraction)) }
        } else if key.segment != old?.segment {
            withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(key.segment, anchor: .center) }
        }
    }
}

/// When the view should consider scrolling: a new paragraph, or a new sentence in it.
private struct FollowKey: Equatable {
    var segment: Int
    var step: Int

    init(_ cursor: PlaybackCursor) {
        segment = cursor.segment
        switch cursor.highlight {
        case .word(let w, let s): step = s ?? w / 12
        case .sentence(let s): step = s
        default: step = 0
        }
    }
}

/// One paragraph: the text (built once), the renderer that draws the highlight, clicks and hover.
/// Equal when everything but the click action is (that only depends on what is compared).
private struct SegmentText: View, Equatable {
    var takeID: String
    var index: Int
    var segment: TakeSegment
    var mode: TextMode
    var highlight: TextHighlight
    var recorder: TextHitRecorder
    var tap: (TextTarget?) -> Void

    @State private var hovered: TextTarget?
    @Environment(\.colorScheme) private var scheme

    nonisolated static func == (a: SegmentText, b: SegmentText) -> Bool {
        a.takeID == b.takeID && a.index == b.index && a.mode == b.mode && a.highlight == b.highlight
            && a.recorder === b.recorder && a.segment == b.segment
    }

    var body: some View {
        StaticCueText(takeID: takeID, index: index, segment: segment, mode: mode)
            .equatable()
            .textRenderer(CueTextRenderer(highlight: highlight, hovered: hovered, palette: .for(scheme), recorder: recorder))
            .contentShape(Rectangle())
            .onTapGesture { point in tap(recorder.map.target(at: point, lineGap: CueText.lineSpacing)) }
            .onContinuousHover { phase in
                let target: TextTarget?
                switch phase {
                case .active(let point): target = recorder.map.target(at: point, lineGap: CueText.lineSpacing)
                case .ended: target = nil
                }
                if target != hovered { hovered = target }
            }
            .help(segment.words.isEmpty ? (segment.sentences.isEmpty ? "Play from this paragraph" : "Play from this sentence")
                                        : "Play from this word")
            .accessibilityAction { tap(nil) }
            .accessibilityHint("Plays the take from this paragraph")
    }
}

/// The paragraph's text, rebuilt only when the take, paragraph or mode changes.
private struct StaticCueText: View, Equatable {
    var takeID: String
    var index: Int
    var segment: TakeSegment
    var mode: TextMode

    var body: some View {
        CueText(attributed: CueLayout.attributed(segment: segment, index: index, mode: mode, highlighted: false))
    }
}

/// The click maps of a take's paragraphs, created on first use.
final class TextHitRecorders {
    private var byIndex: [Int: TextHitRecorder] = [:]

    subscript(index: Int) -> TextHitRecorder {
        if let recorder = byIndex[index] { return recorder }
        let recorder = TextHitRecorder()
        byIndex[index] = recorder
        return recorder
    }
}

/// The laid-out word boxes of one paragraph, written while it is drawn and read on a click.
final class TextHitRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var current = TextHitMap()

    var map: TextHitMap { lock.withLock { current } }

    func update(_ boxes: [TextHitMap.Box]) {
        lock.withLock { current = TextHitMap(boxes: boxes) }
    }
}

/// Custom text attributes the renderer reads (SwiftUI `Text` can't carry AttributedString keys).
struct PillMark: TextAttribute { var style: CueStyle }
struct SpanMark: TextAttribute {}
struct TimingMark: TextAttribute {
    var word: Int?
    var sentence: Int?
}

/// Reading-highlight colors: a yellow marker for the spoken word (dark ink on it in both
/// appearances), a faint wash of the same yellow on its sentence. Two shared instances, so an
/// unchanged paragraph's renderer compares equal and isn't redrawn.
struct HighlightPalette: Equatable, Sendable {
    let isDark: Bool
    let word: Color
    let wordInk: Color = .black
    let sentence: Color
    let paragraph: Color = Color.primary.opacity(0.07)
    let hover: Color = Color.primary.opacity(0.1)

    init(_ scheme: ColorScheme) {
        isDark = scheme == .dark
        word = Color(hex: isDark ? 0xFFD60A : 0xFFD426)
        sentence = Color(hex: 0xFFCC00, opacity: isDark ? 0.14 : 0.2)
    }

    static let light = HighlightPalette(.light)
    static let dark = HighlightPalette(.dark)
    static func `for`(_ scheme: ColorScheme) -> HighlightPalette { scheme == .dark ? dark : light }

    static func == (a: HighlightPalette, b: HighlightPalette) -> Bool { a.isDark == b.isDark }
}

/// Draws an AttributedString from `CueLayout` as one `Text` with a custom attribute per piece
/// (pills, spans, words).
struct CueText: View {
    static let lineSpacing: CGFloat = 9
    var attributed: AttributedString

    var body: some View {
        Self.text(attributed)
            .lineSpacing(Self.lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func text(_ attributed: AttributedString) -> Text {
        var pieces: [Text] = []
        for run in attributed.runs {
            var piece = Text(AttributedString(attributed[run.range]))
            if let pill = run[CuePillKey.self], pill.style != .spanLabel {
                piece = piece.customAttribute(PillMark(style: pill.style))
            }
            if run[SpanCueKey.self] != nil { piece = piece.customAttribute(SpanMark()) }
            let word = run[WordIndexKey.self], sentence = run[SentenceIndexKey.self]
            if word != nil || sentence != nil { piece = piece.customAttribute(TimingMark(word: word, sentence: sentence)) }
            pieces.append(piece)
        }
        return join(pieces)
    }

    /// Concatenates pieces 16 at a time, then the groups, and so on: a shallow tree even for a
    /// 500-word paragraph (one interpolation of hundreds of pieces overflows the formatter, and a
    /// left fold nests a thousand deep).
    static func join(_ pieces: [Text], groupSize: Int = 16) -> Text {
        var level = pieces
        while level.count > 1 {
            level = stride(from: 0, to: level.count, by: groupSize).map { i in
                let group = level[i..<min(i + groupSize, level.count)]
                var interpolation = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: group.count)
                for piece in group { interpolation.appendInterpolation(piece) }
                return Text(LocalizedStringKey(stringInterpolation: interpolation))
            }
        }
        return level.first ?? Text(verbatim: "")
    }
}

struct CueTextRenderer: TextRenderer, Equatable {
    var highlight: TextHighlight = .none
    var hovered: TextTarget?
    var palette: HighlightPalette
    var recorder: TextHitRecorder?

    static func == (a: CueTextRenderer, b: CueTextRenderer) -> Bool {
        a.highlight == b.highlight && a.hovered == b.hovered && a.palette == b.palette && a.recorder === b.recorder
    }

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        var boxes: [TextHitMap.Box] = []
        var spoken: [CGRect] = []
        var hover: [CGRect] = []
        // The sentence (or paragraph) wash: one rounded band per line.
        for (n, line) in layout.enumerated() {
            var band: CGRect?
            var hoverBand: CGRect?
            for run in line {
                let rect = run.typographicBounds.rect
                let mark = run[TimingMark.self]
                boxes.append(TextHitMap.Box(rect: rect, word: mark?.word, sentence: mark?.sentence, line: n))
                if washed(mark) { band = band.map { $0.union(rect) } ?? rect }
                if let w = highlight.word, mark?.word == w { spoken.append(rect) }
                if isHovered(mark) { hoverBand = hoverBand.map { $0.union(rect) } ?? rect }
            }
            if let band {
                ctx.fill(Path(roundedRect: band.insetBy(dx: -3, dy: -3), cornerRadius: 5),
                         with: .color(highlight == .paragraph ? palette.paragraph : palette.sentence))
            }
            if let hoverBand { hover.append(hoverBand) }
        }
        recorder?.update(boxes)
        for rect in hover {
            ctx.fill(Path(roundedRect: rect.insetBy(dx: -2.5, dy: -1), cornerRadius: 4), with: .color(palette.hover))
        }
        // Span tint and cue pills.
        for line in layout {
            for run in line {
                let rect = run.typographicBounds.rect
                if run[SpanMark.self] != nil {
                    ctx.fill(Path(roundedRect: rect.insetBy(dx: 0, dy: -1), cornerRadius: 2), with: .color(Tint.blue.opacity(0.16)))
                }
                if let pill = run[PillMark.self] {
                    let background: Color = pill.style == .pause ? .primary.opacity(0.1) : pill.style.tint.opacity(0.22)
                    ctx.fill(Path(roundedRect: rect.insetBy(dx: 0, dy: -1), cornerRadius: 5), with: .color(background))
                }
            }
        }
        // The word being spoken.
        for rect in spoken {
            ctx.fill(Path(roundedRect: rect.insetBy(dx: -2.5, dy: -1), cornerRadius: 4), with: .color(palette.word))
        }
        // Glyphs on top; the spoken word in dark ink so it reads on the marker in dark mode too.
        for line in layout {
            for run in line {
                if let w = highlight.word, run[TimingMark.self]?.word == w {
                    var ink = ctx
                    ink.addFilter(.colorMultiply(palette.wordInk))
                    ink.draw(run)
                } else {
                    ctx.draw(run)
                }
            }
        }
    }

    private func washed(_ mark: TimingMark?) -> Bool {
        switch highlight {
        case .paragraph: return true
        case .sentence(let s): return mark?.sentence == s
        case .word(_, let s?): return mark?.sentence == s
        default: return false
        }
    }

    private func isHovered(_ mark: TimingMark?) -> Bool {
        switch hovered {
        case .word(let w)?: return mark?.word == w && highlight.word != w
        case .sentence(let s)?: return mark?.sentence == s && highlight.sentence != s
        case nil: return false
        }
    }
}

#Preview("Enriched text") {
    EnrichedTextView(take: PreviewData.takes[0], mode: .cues, player: AudioPlayer(), play: { _ in })
        .frame(width: 640, height: 520)
}
