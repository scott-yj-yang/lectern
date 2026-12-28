import SwiftUI

/// Text timed against one audio file: a take's segments (Tune), or a rendered chapter's (Read).
/// `id` is what each paragraph's drawing is kept for; `audio` is the player item the times are
/// on (nil: nothing to play, like a chapter that isn't rendered yet).
struct TimedText: Equatable {
    var id: String
    var segments: [TakeSegment]
    var audio: AudioPlayer.Item?

    init(id: String, segments: [TakeSegment], audio: AudioPlayer.Item?) {
        self.id = id
        self.segments = segments
        self.audio = audio
    }

    init(take: Take) {
        self.init(id: take.id, segments: take.segments, audio: .take(take.id))
    }

    /// The player has this text's audio loaded.
    @MainActor func isLoaded(in player: AudioPlayer) -> Bool { audio != nil && player.item == audio }

    /// Where the player is in this text (nil when another item or nothing is loaded). While
    /// playing it reads AVPlayer's clock (call it from a timeline); paused, the observed position.
    @MainActor func cursor(in player: AudioPlayer) -> PlaybackCursor? {
        guard isLoaded(in: player) else { return nil }
        return PlaybackCursor(segments: segments, time: player.isPlaying ? player.playbackTime() : player.currentTime)
    }
}

/// The take's text with cue pills. While the take plays, the word being spoken is highlighted and
/// its sentence tinted (the sentence, else the whole paragraph, for takes without word timings);
/// clicking a word plays from there. The playing paragraph scrolls into view, and a paragraph
/// taller than the window keeps the voice in view.
///
/// Cost: each paragraph's text is built once (`StaticCueText` is equatable); while playing, a
/// 30 Hz timeline only finds the word (binary search) and redraws the playing paragraph.
struct EnrichedTextView: View {
    var text: TimedText
    var mode: TextMode
    var player: AudioPlayer
    /// Plays this take from a time (the caller loads it first when another take is loaded).
    var play: (Double) -> Void

    init(take: Take, mode: TextMode, player: AudioPlayer, play: @escaping (Double) -> Void) {
        self.text = TimedText(take: take)
        self.mode = mode
        self.player = player
        self.play = play
    }

    @State private var heights: [Int: CGFloat] = [:]
    @State private var viewport: CGFloat = 0
    /// One click map per paragraph, kept here so timeline ticks allocate nothing.
    @State private var recorders = TextHitRecorders()

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !(text.isLoaded(in: player) && player.isPlaying))) { _ in
                    let cursor = text.cursor(in: player)
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(text.segments.enumerated()), id: \.offset) { i, segment in
                            // Equatable: on a tick only the paragraph whose highlight moved updates.
                            TimedParagraph(sourceID: text.id, index: i, segment: segment, mode: mode, style: .tune,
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
                    .onChange(of: cursor.map(TextFollow.Key.init)) { old, new in
                        guard let new, let cursor, text.segments.indices.contains(new.segment) else { return }
                        TextFollow.scroll(to: cursor, in: text.segments[new.segment], height: heights[new.segment] ?? 0,
                                          viewport: viewport, newParagraph: new.segment != old?.segment, proxy: proxy)
                    }
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, height in
                viewport = height
            }
        }
    }

    private var hint: String {
        if text.segments.contains(where: { !$0.words.isEmpty }) { return "Click any word to play from there." }
        if text.segments.contains(where: { !$0.sentences.isEmpty }) { return "Click a sentence to play from there." }
        return "Click a paragraph to play from there."
    }
}

/// Keeps the voice in view: scrolls when the playing paragraph changes; inside a paragraph taller
/// than the window, at each sentence (or every dozen words), so the spoken word stays in view.
enum TextFollow {
    /// When a view should consider scrolling: a new paragraph, or a new sentence in it.
    struct Key: Equatable {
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

    /// Where to put the playing paragraph, and how long the scroll takes; nil: leave it.
    struct Move: Equatable {
        var anchor: UnitPoint
        var duration: Double
    }

    /// A point a fraction down a tall paragraph lands the same fraction down the window, but not at its very edges (the
    /// fraction is right to the line only); a paragraph that fits is centered when it starts playing.
    static func move(for cursor: PlaybackCursor, in segment: TakeSegment, height: CGFloat, viewport: CGFloat,
                     newParagraph: Bool) -> Move? {
        guard isTall(height, viewport: viewport) else { return newParagraph ? Move(anchor: .center, duration: 0.3) : nil }
        let offset: Int
        switch cursor.highlight {
        case .word(let w, _) where segment.words.indices.contains(w): offset = segment.words[w].start
        case .sentence(let s) where segment.sentences.indices.contains(s): offset = segment.sentences[s].start
        default: offset = 0
        }
        let fraction = Double(offset) / Double(max(1, segment.text.unicodeScalars.count)), inWindow = min(0.9, max(0.12, fraction))
        // The anchor is one point of both, so for two that differ: the one the window's top gets to the right place with.
        let anchor = height > viewport ? (fraction * height - inWindow * viewport) / (height - viewport) : inWindow
        return Move(anchor: UnitPoint(x: 0, y: anchor), duration: 0.35)
    }

    static func isTall(_ height: CGFloat, viewport: CGFloat) -> Bool { viewport > 0 && height > viewport * 0.8 }

    @MainActor
    static func scroll(to cursor: PlaybackCursor, in segment: TakeSegment, height: CGFloat, viewport: CGFloat,
                       newParagraph: Bool, animated: Bool = true, proxy: ScrollViewProxy) {
        guard let move = move(for: cursor, in: segment, height: height, viewport: viewport, newParagraph: newParagraph) else { return }
        withAnimation(animated ? .easeInOut(duration: move.duration) : nil) { proxy.scrollTo(cursor.segment, anchor: move.anchor) }
    }
}

/// How a timed paragraph looks and what a click on it picks. Tune: words, cue pills, the system
/// serif. Read: sentences, a ▶ in a margin beside the hovered sentence, the reader's face, size
/// and theme.
struct TimedTextStyle: Equatable {
    var fonts: CueLayout.Fonts = .tune
    var lineSpacing: CGFloat = CueText.lineSpacing
    /// nil: the light or dark palette, from the color scheme.
    var palette: HighlightPalette?
    var granularity: TextTarget.Granularity = .word
    /// A margin this wide left of the text, where a ▶ shows beside the hovered sentence (0: none).
    var gutter: CGFloat = 0
    var accessibilityHint = "Plays the take from this paragraph"

    static let tune = TimedTextStyle()
}

/// One paragraph: the text (built once), the renderer that draws the highlight and the selected
/// sentences, clicks and hover. Equal when everything but the click action is (that only depends
/// on what is compared).
struct TimedParagraph: View, Equatable {
    /// What a click on the text does: play from there (hover shows the word or sentence, and the
    /// ▶ in the margin when there is one), select a sentence (hover shows it), or nothing.
    enum Click: Equatable {
        case play, select, none
    }

    var sourceID: String
    var index: Int
    var segment: TakeSegment
    var mode: TextMode
    var style: TimedTextStyle
    var highlight: TextHighlight
    var recorder: TextHitRecorder
    var click: Click = .play
    /// The sentences of this paragraph in the selection (passage picker; nil: none).
    var selected: ClosedRange<Int>? = nil
    var tap: (TextTarget?) -> Void

    @State private var hovered: TextTarget?
    @Environment(\.colorScheme) private var scheme

    nonisolated static func == (a: TimedParagraph, b: TimedParagraph) -> Bool {
        a.sourceID == b.sourceID && a.index == b.index && a.mode == b.mode && a.highlight == b.highlight
            && a.recorder === b.recorder && a.click == b.click && a.selected == b.selected && a.style == b.style
            && a.segment == b.segment
    }

    var body: some View {
        let text = StaticCueText(sourceID: sourceID, index: index, segment: segment, mode: mode, fonts: style.fonts,
                                 lineSpacing: style.lineSpacing)
            .equatable()
            .textRenderer(CueTextRenderer(highlight: highlight, hovered: click != .none ? hovered : nil, selected: selected,
                                          palette: style.palette ?? .for(scheme), recorder: recorder))
            .padding(.leading, style.gutter)
            .overlay(alignment: .topLeading) { playMarker }
        if click != .none {
            text
                .contentShape(Rectangle())
                .onTapGesture { point in tap(target(at: point)) }
                .onContinuousHover { phase in
                    let target: TextTarget?
                    switch phase {
                    case .active(let point): target = self.target(at: point)
                    case .ended: target = nil
                    }
                    if target != hovered { hovered = target }
                }
                .help(help)
                .accessibilityAction { tap(nil) }
                .accessibilityHint(click == .select ? "Selects this sentence" : style.accessibilityHint)
        } else {
            text
        }
    }

    /// What is under a point of this view. In the margin (left of the text), the ▶ there belongs
    /// to the sentence already hovered; else the line's first sentence.
    private func target(at point: CGPoint) -> TextTarget? {
        let p = CGPoint(x: point.x - style.gutter, y: point.y)
        let map = recorder.map
        if p.x < 0, style.gutter > 0 {
            if let hovered { return hovered }
            return map.target(at: CGPoint(x: 0, y: p.y), lineGap: style.lineSpacing, granularity: style.granularity)
        }
        return map.target(at: p, lineGap: style.lineSpacing, granularity: style.granularity)
    }

    /// The ▶ in the margin beside the hovered sentence's first line (where its click map puts it).
    /// Not drawn by the text's renderer: a renderer that draws outside the text is laid out wider
    /// than the text was measured, and its lines no longer fill the paragraph's height.
    @ViewBuilder private var playMarker: some View {
        if click == .play, style.gutter > 0, case .sentence(let s)? = hovered, let first = recorder.map.firstBox(ofSentence: s) {
            Image(systemName: "play.circle.fill")
                .font(.system(size: 17))
                .foregroundStyle((style.palette ?? .for(scheme)).marker)
                .position(x: style.gutter / 2, y: first.rect.midY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var help: String {
        if click == .select { return "Click to select this sentence · drag or ⇧-click to select more" }
        if style.granularity == .sentence {
            return segment.sentences.isEmpty ? "Play from this paragraph" : "Play from this sentence"
        }
        return segment.words.isEmpty ? (segment.sentences.isEmpty ? "Play from this paragraph" : "Play from this sentence")
                                     : "Play from this word"
    }
}

/// The paragraph's text, rebuilt only when the source, paragraph, mode or fonts change.
private struct StaticCueText: View, Equatable {
    var sourceID: String
    var index: Int
    var segment: TakeSegment
    var mode: TextMode
    var fonts: CueLayout.Fonts
    var lineSpacing: CGFloat

    var body: some View {
        CueText(attributed: CueLayout.attributed(segment: segment, index: index, mode: mode, highlighted: false, fonts: fonts),
                spacing: lineSpacing)
    }
}

/// The click maps of a text's paragraphs, created on first use.
final class TextHitRecorders {
    private var byIndex: [Int: TextHitRecorder] = [:]

    subscript(index: Int) -> TextHitRecorder {
        if let recorder = byIndex[index] { return recorder }
        let recorder = TextHitRecorder()
        byIndex[index] = recorder
        return recorder
    }

    /// The paragraph's click map if it has been drawn.
    func existing(_ index: Int) -> TextHitRecorder? { byIndex[index] }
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
    /// How far the word's box reaches past this piece (the renderer can't see its text).
    var wordPadding: CGFloat
}

/// Reading-highlight colors: a yellow marker for the spoken word (dark ink on it in both
/// appearances), a faint wash of the same yellow on its sentence; selected sentences in a calm
/// blue, like selected text. Shared instances, so an unchanged paragraph's renderer compares equal
/// and isn't redrawn (equal by name).
struct HighlightPalette: Equatable, Sendable {
    let name: String
    let isDark: Bool
    let word: Color
    let wordInk: Color
    let sentence: Color
    let paragraph: Color
    let hover: Color
    /// The ▶ beside a hovered sentence.
    let marker: Color
    /// Selected sentences (passage picker).
    let selection: Color

    init(_ scheme: ColorScheme) {
        let dark = scheme == .dark
        self.init(name: dark ? "dark" : "light", isDark: dark, word: Color(hex: dark ? 0xFFD60A : 0xFFD426),
                  sentence: Color(hex: 0xFFCC00, opacity: dark ? 0.14 : 0.2))
    }

    init(name: String, isDark: Bool, word: Color, wordInk: Color = .black, sentence: Color,
         paragraph: Color = Color.primary.opacity(0.07), hover: Color = Color.primary.opacity(0.1), marker: Color = Tint.blue,
         selection: Color? = nil) {
        self.name = name
        self.isDark = isDark
        self.word = word
        self.wordInk = wordInk
        self.sentence = sentence
        self.paragraph = paragraph
        self.hover = hover
        self.marker = marker
        self.selection = selection ?? Tint.blue.opacity(isDark ? 0.34 : 0.2)
    }

    static let light = HighlightPalette(.light)
    static let dark = HighlightPalette(.dark)
    static func `for`(_ scheme: ColorScheme) -> HighlightPalette { scheme == .dark ? dark : light }

    static func == (a: HighlightPalette, b: HighlightPalette) -> Bool { a.name == b.name }
}

/// Draws an AttributedString from `CueLayout` as one `Text` with a custom attribute per piece
/// (pills, spans, words).
struct CueText: View {
    nonisolated static let lineSpacing: CGFloat = 9
    var attributed: AttributedString
    var spacing: CGFloat = CueText.lineSpacing

    var body: some View {
        Self.text(attributed)
            .spacedForHan(String(attributed.characters))
            .lineSpacing(spacing)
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
            if word != nil || sentence != nil {
                let padding = HighlightShape.wordPadding(String(attributed[run.range].characters))
                piece = piece.customAttribute(TimingMark(word: word, sentence: sentence, wordPadding: padding))
            }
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
    /// Selected sentences: one band per line, under everything else.
    var selected: ClosedRange<Int>?
    var palette: HighlightPalette
    var recorder: TextHitRecorder?

    static func == (a: CueTextRenderer, b: CueTextRenderer) -> Bool {
        a.highlight == b.highlight && a.hovered == b.hovered && a.selected == b.selected && a.palette == b.palette
            && a.recorder === b.recorder
    }

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        var boxes: [TextHitMap.Box] = []
        var spoken: [(rect: CGRect, padding: CGFloat)] = []
        var hover: [CGRect] = []
        // The selection, then the sentence (or paragraph) wash: one band per line each. The
        // selection's bands meet between lines, like selected text.
        let lineRects = layout.map { $0.typographicBounds.rect }
        for (n, line) in layout.enumerated() {
            var band: CGRect?
            var hoverBand: CGRect?
            var selectionBand: CGRect?
            for run in line {
                let rect = run.typographicBounds.rect
                let mark = run[TimingMark.self]
                boxes.append(TextHitMap.Box(rect: rect, word: mark?.word, sentence: mark?.sentence, line: n))
                if washed(mark) { band = band.map { $0.union(rect) } ?? rect }
                if let w = highlight.word, let mark, mark.word == w { spoken.append((rect, mark.wordPadding)) }
                if isHovered(mark) { hoverBand = hoverBand.map { $0.union(rect) } ?? rect }
                if let s = mark?.sentence, selected?.contains(s) == true { selectionBand = selectionBand.map { $0.union(rect) } ?? rect }
            }
            if let selectionBand {
                let top = n > 0 ? (lineRects[n - 1].maxY + lineRects[n].minY) / 2 : lineRects[n].minY - 3
                let bottom = n + 1 < lineRects.count ? (lineRects[n].maxY + lineRects[n + 1].minY) / 2 : lineRects[n].maxY + 3
                let rect = CGRect(x: selectionBand.minX - 2, y: top, width: selectionBand.width + 4, height: bottom - top)
                ctx.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(palette.selection))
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
        for (rect, padding) in spoken {
            ctx.fill(Path(roundedRect: rect.insetBy(dx: -padding, dy: -1), cornerRadius: 4), with: .color(palette.word))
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
        case .sentence(let s)?: return mark?.sentence == s && highlight.sentence != s && selected?.contains(s) != true
        case nil: return false
        }
    }
}

#Preview("Enriched text") {
    EnrichedTextView(take: PreviewData.takes[0], mode: .cues, player: AudioPlayer(), play: { _ in })
        .frame(width: 640, height: 520)
}
