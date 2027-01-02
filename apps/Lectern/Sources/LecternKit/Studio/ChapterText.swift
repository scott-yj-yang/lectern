import SwiftUI

/// The chapter as running text in the reader's layout: its heading, a note under it (with the space over it), the
/// paragraphs, a footer. The Read page (which plays from a sentence and follows the voice) and the
/// passage picker show a chapter with it, so they look the same.
///
/// Selecting: a drag across the text selects every sentence it passes over, whole sentences only
/// (it snaps to them), across paragraphs; the selection is drawn under the text. What a click does
/// is the caller's (`tap`): play, or select a sentence and ⇧-click to extend.
///
/// Long chapters stay light: paragraphs are built lazily, each one's text once, and only the
/// paragraphs whose highlight or selection changed are drawn again. (A plain stack took 15 s to open 1,500 paragraphs, this
/// one 0.05 s.) The lazy stack can end up blank, though: a scroll view with this in it is `neverBlank`.
struct ChapterTextColumn<Notes: View, Footer: View>: View {

    var sourceID: String
    var section: BookSection
    var segments: [TakeSegment]
    /// A rendered chapter's spoken title (shown as the heading, not as a paragraph).
    var titleIndex: Int?
    var look: ReaderLook
    /// What is playing here (nil: nothing).
    var cursor: PlaybackCursor?
    /// The voice reads it now (it isn't paused).
    var playing: Bool
    var click: TimedParagraph.Click
    var selection: SentenceRange?
    var recorders: TextHitRecorders
    var layout: ChapterTextLayout
    var titlePlayable: Bool
    var tap: (Int, TextTarget?) -> Void
    var drag: (SentenceRef, SentenceRef) -> Void
    var playTitle: () -> Void
    var notes: Notes
    var footer: Footer

    init(sourceID: String, section: BookSection, segments: [TakeSegment], titleIndex: Int? = nil, look: ReaderLook,
         cursor: PlaybackCursor? = nil, playing: Bool = false, click: TimedParagraph.Click, selection: SentenceRange?, recorders: TextHitRecorders,
         layout: ChapterTextLayout, titlePlayable: Bool = false, tap: @escaping (Int, TextTarget?) -> Void,
         drag: @escaping (SentenceRef, SentenceRef) -> Void, playTitle: @escaping () -> Void = {},
         @ViewBuilder notes: () -> Notes, @ViewBuilder footer: () -> Footer) {
        self.sourceID = sourceID
        self.section = section
        self.segments = segments
        self.titleIndex = titleIndex
        self.look = look
        self.cursor = cursor
        self.playing = playing
        self.click = click
        self.selection = selection
        self.recorders = recorders
        self.layout = layout
        self.titlePlayable = titlePlayable
        self.tap = tap
        self.drag = drag
        self.playTitle = playTitle
        self.notes = notes()
        self.footer = footer()
    }

    var body: some View {
        let style = look.textStyle   // one for all paragraphs: its fonts are looked up each time
        let playing = playing && cursor != nil, titlePlays = titleIndex != nil && cursor?.segment == titleIndex
        LazyVStack(alignment: .leading, spacing: look.paragraphSpacing) {
            // One piece of the stack with a note or without: a piece less over the window, and it loses its place.
            VStack(spacing: 0) {
                ReaderChapterHeader(section: section, look: look, playable: titlePlayable,
                                    playing: titlePlays, voice: look.heading(isRead: titlePlays, playing: playing), isReadAloud: playing,
                                    play: playTitle)
                notes
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(chapterTextSpace)) } action: { layout.ends[.heading] = $0 }
            .onAppear { layout.appeared(.heading) }
            .onDisappear { layout.disappeared(.heading) }
            .id(titleIndex ?? -1)
            ForEach(bodyIndices, id: \.self) { i in
                let segment = segments[i]
                TimedParagraph(sourceID: sourceID, index: i, segment: segment, mode: .plain, style: style,
                               highlight: cursor?.highlight(forSegment: i) ?? .none, playing: playing, recorder: recorders[i], click: click,
                               selected: selection?.sentences(inSegment: i, count: segment.sentences.count)) { target in
                    tap(i, target)
                }
                .equatable()
                .foregroundStyle(look.ink)
                .onGeometryChange(for: ChapterTextLayout.Placed.self) {
                    .init(frame: $0.frame(in: .named(chapterTextSpace)), column: $0.bounds(of: .named(chapterTextSpace))?.width)
                } action: { placed in
                    layout.place(i, placed)
                    layout.findLine(in: look)
                }
                .onAppear {
                    layout.appeared(i)
                    layout.findLine(in: look)
                }
                .onDisappear { layout.disappeared(i) }
                .padding(.top, segment.kind == .subheading || segment.kind == .heading ? look.paragraphSpacing * 0.8 : 0)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { layout.heights[i] = $0 }
                .id(i)
            }
            footer
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(chapterTextSpace)) } action: { layout.ends[.footer] = $0 }
                .onAppear { layout.appeared(.footer) }
                .onDisappear { layout.disappeared(.footer) }
                .id(ChapterTextLayout.End.footer)
        }
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { -$0.frame(in: .scrollView).minY } action: { top in
            layout.top = top
            layout.findLine(in: look)
            layout.changed()
        }
        .coordinateSpace(.named(chapterTextSpace))
        .simultaneousGesture(selectByDragging)
    }

    /// The paragraphs under the heading (the spoken title is the heading).
    private var bodyIndices: [Int] {
        let first = (titleIndex ?? -1) + 1
        return first < segments.count ? Array(first..<segments.count) : []
    }

    private var selectByDragging: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(chapterTextSpace))
            .onChanged { value in
                guard let from = sentence(at: value.startLocation), let to = sentence(at: value.location) else { return }
                drag(from, to)
            }
    }

    private func sentence(at point: CGPoint) -> SentenceRef? {
        let first = (titleIndex ?? -1) + 1
        return SentenceHitTest.sentence(at: point, frames: layout.frames.filter { $0.key >= first && $0.key < segments.count },
                                        inset: ReaderLook.gutter) { recorders.existing($0)?.map }
    }
}

/// The coordinate space a chapter's paragraph frames and drags are measured in.
private let chapterTextSpace = "chapter-text"

/// Where a chapter's paragraphs were laid out: frames (for dragging across them) and heights (for
/// following the voice through tall ones), and the line at the top of the window. A reference:
/// recording a layout doesn't redraw the page.
@MainActor final class ChapterTextLayout {
    /// Of the paragraphs built now, in the chapter's space: the others needn't be where they were.
    var frames: [Int: CGRect] = [:]
    /// The last ones of paragraphs the lazy stack took away. One that comes back to the same place doesn't say so.
    private var gone: [Int: CGRect] = [:]
    /// With the space above a subheading, which its frame leaves out.
    var heights: [Int: CGFloat] = [:]
    /// The window's top edge, in the chapter's space.
    var top: CGFloat = 0
    /// The window's height.
    var viewport: CGFloat = 0

    /// Where a paragraph is, and how wide the column is there: in another one its lines are others.
    struct Placed: Equatable {
        var frame: CGRect
        var column: CGFloat?
    }

    /// How wide it was for each paragraph, and the last time that the lines moved for it. (The column itself isn't asked: it
    /// told of a width it had only for a moment.)
    private var columns: [Int: CGFloat] = [:]
    private var column: CGFloat?
    /// How often another width has moved the lines.
    private(set) var wraps = 0
    /// Told `wraps` when that happens.
    var wrapped: ((Int) -> Void)?

    func place(_ segment: Int, _ placed: Placed) {
        // A paragraph far off may say so later than the others: once is enough.
        let isMoved = frames[segment] != nil && columns[segment] != nil && columns[segment] != placed.column && placed.column != column
        (frames[segment], columns[segment]) = (placed.frame, placed.column)
        if isMoved || column == nil { column = placed.column }
        changed()
        guard isMoved else { return }
        gone = [:]
        settled = nil
        wraps += 1
        wrapped?(wraps)
    }

    func disappeared(_ segment: Int) {
        gone[segment] = frames.removeValue(forKey: segment)
        changed()
    }

    func appeared(_ segment: Int) {
        if let frame = gone.removeValue(forKey: segment), frames[segment] == nil { frames[segment] = frame }
    }

    /// A place in a paragraph: how much of the paragraph's height is above it (negative: in the space over the paragraph).
    struct Line: Equatable {
        var segment: Int
        var fraction: CGFloat
    }

    /// The line at the top of the window, or was when the text was laid out anew.
    private(set) var line: Line?
    /// Where the window's top was then.
    private var lineTop: CGFloat = 0
    /// The look the page is at its place in: until then (it opens, or another size, font or width moved the lines) what shows
    /// on top isn't where you were reading, and isn't remembered.
    var settled: ReaderLook.LayoutKey? {
        didSet {
            holdsLine = false
            changed()
        }
    }
    /// The page was blank and is on its way back to `line`: what shows meanwhile isn't where you read.
    var holdsLine = false

    /// Where the page went to when it opened or its look changed: while it stays there, you are where you were.
    var rest: CGFloat?
    /// Told the line on top once the page moved from `rest`, and the paragraph you are reading there.
    var moved: ((Line, _ reading: Int) -> Void)?

    /// Remembers the line at the top of the window. `look`: the one the text is laid out in.
    func findLine(in look: ReaderLook) {
        guard settled == look.layoutKey, !holdsLine, !isBlank,
              let (segment, frame) = frames.filter({ $0.value.maxY > top && $0.value.height > 0 }).min(by: { $0.key < $1.key }) else { return }
        let line = Line(segment: segment, fraction: (top - frame.minY) / frame.height)
        (self.line, lineTop) = (line, top)
        if let rest, abs(top - rest) < 1 { return }
        rest = nil
        moved?(line, paragraphRead ?? segment)
    }

    /// The first paragraph that shows more than a last bit: a tenth of itself, or of the window when it is taller than that.
    private var paragraphRead: Int? {
        frames.filter { _, frame in
            min(frame.maxY, top + viewport) - max(frame.minY, top) >= min(frame.height, viewport) / 10
        }.keys.min()
    }

    // MARK: Nothing in the window

    /// What is over the paragraphs and under them.
    enum End: Hashable { case heading, footer }

    /// Where they are, or were last, and which are built.
    var ends: [End: CGRect] = [:] { didSet { changed() } }
    private var built: Set<End> = []
    /// The height of all that scrolls, as far as the lazy stack knows or guesses it: it goes on changing its mind for seconds
    /// while nothing moves. And whether the window is at its end.
    var contentHeight: CGFloat = 0 { didSet { look() } }
    var isAtEnd = false
    /// Told that the window has shown nothing for a moment, each time that it still does, and then that it shows text again.
    var blank: ((_ times: Int, _ isOver: Bool) -> Void)?
    private var blanks = 0
    private var lastChange = ContinuousClock.now
    private var watch: Task<Void, Never>?

    func appeared(_ end: End) { built.insert(end) }

    func disappeared(_ end: End) {
        built.remove(end)
        changed()
    }

    /// Nothing of the chapter is in the window. The lazy stack goes by heights it guesses: after a jump, or when they changed,
    /// the window can be past its last paragraph. Then it builds none, and no scroll, width or colour brings any back: only
    /// being sent to one does.
    var isBlank: Bool {
        func shows(_ frame: CGRect) -> Bool { frame.height > 0 && frame.maxY > top && frame.minY < top + viewport }
        return viewport > 0 && !frames.values.contains(where: shows) && !built.contains { ends[$0].map(shows) == true }
    }

    /// The window is where it was when `line` was found, or as near as it gets in what has become shorter: you didn't scroll.
    var isAtItsLine: Bool {
        guard line != nil else { return false }
        return abs(top - lineTop) < 1 || rest.map { abs(top - $0) < 1 } == true || isAtEnd && top < lineTop
    }

    /// The paragraph where the window is, by its share of the height: nothing else tells while none is built.
    func guess(among paragraphs: Range<Int>) -> Int {
        guard contentHeight > 0 else { return paragraphs.lowerBound }
        return max(paragraphs.lowerBound, min(paragraphs.upperBound - 1, paragraphs.lowerBound + Int(max(0, top / contentHeight) * CGFloat(paragraphs.count))))
    }

    /// What `scrollTo` needs, sent to the heading, to have the window's top where it was with `line` under it.
    var headingAnchor: UnitPoint {
        guard let heading = ends[.heading], viewport - heading.height > 1 else { return .top }
        return UnitPoint(x: 0, y: (heading.minY - lineTop) / (viewport - heading.height))
    }

    /// Something moved, came or went.
    func changed() {
        lastChange = .now
        look()
    }

    /// Looks whether anything is in the window, once nothing has moved for a moment, or after half a second all the same.
    private func look() {
        guard watch == nil, blank != nil else { return }
        let begun = ContinuousClock.now, rest = Duration.milliseconds(100)
        watch = Task { [weak self] in
            while let since = self?.lastChange.duration(to: .now), since < rest, begun.duration(to: .now) < .milliseconds(500) {
                try? await Task.sleep(for: rest - since)
            }
            self?.watch = nil
            self?.lookForText()
        }
    }

    private func lookForText() {
        guard isBlank else {
            if blanks > 0 { blank?(blanks, true) }
            blanks = 0
            return
        }
        guard settled != nil, blanks < 6 else { return }   // the page is on its way to its place; or nothing helps
        blanks += 1
        blank?(blanks, false)
        changed()
    }

    /// The first word on a line; nil: its paragraph's words aren't timed, or not drawn yet. `map`: its paragraph's.
    func firstWord(on line: Line, map: TextHitMap?) -> Int? {
        guard let map, let frame = frames[line.segment] else { return nil }
        return TextHitMap(boxes: map.boxes.filter { $0.word != nil }).line(at: frame.height * line.fraction).compactMap(\.word).min()
    }

    /// The first character on a line, in the paragraph's text (UTF-16); nil: its paragraph isn't drawn yet.
    func firstCharacter(on line: Line, map: TextHitMap?) -> Int? {
        guard let map, let frame = frames[line.segment] else { return nil }
        return map.line(at: frame.height * line.fraction).first?.offset
    }

    /// Whether the window's top is at a line, or as near as it gets: `end` is how far down it goes.
    func isOnTop(_ line: Line, end: CGFloat) -> Bool { y(of: line).map { abs(min($0, end) - top) < 1 } ?? false }

    /// What `scrollTo` needs to take the window's top to a line; nil: its paragraph isn't built.
    ///
    /// The anchor is a point of a paragraph and the same point of the window. That says nothing about a paragraph as tall as
    /// the window, so one that differs from it takes the window there; the nearest, for a far one is taken away on the
    /// way, and then its height is a guess.
    func move(to line: Line, viewport: CGFloat) -> (segment: Int, anchor: UnitPoint)? {
        guard line.fraction > 0, let y = y(of: line) else { return nil }
        return move(toTop: y, viewport: viewport)
    }

    /// The same for any place `y` in the chapter's space; nil: nothing is built to go by.
    func move(toTop y: CGFloat, viewport: CGFloat) -> (segment: Int, anchor: UnitPoint)? {
        let built = frames.compactMap { i, frame in
            heights[i].map { (segment: i, start: frame.maxY - $0, room: $0 - viewport, away: max(frame.maxY - $0 - y, y - frame.maxY, 0)) }
        }
        let nearest = built.filter { abs($0.room) > viewport / 4 }.min { $0.away < $1.away }
        guard let by = nearest ?? built.max(by: { abs($0.room) < abs($1.room) }), by.room != 0 else { return nil }
        return (by.segment, UnitPoint(x: 0, y: (y - by.start) / by.room))
    }

    /// Whether `scrollTo` has taken the window there. Not by where that was when it was asked: the paragraphs above may have
    /// been measured since. When the paragraph isn't built any more, the window did leave.
    func isDone(_ move: (segment: Int, anchor: UnitPoint), viewport: CGFloat) -> Bool {
        guard let frame = frames[move.segment], let height = heights[move.segment] else { return true }
        return abs(frame.maxY - height + move.anchor.y * (height - viewport) - top) < 1
    }

    /// Where what is read is, in the chapter's space: the line of the word, else its whole sentence or paragraph, for the
    /// voice can be anywhere in it. nil: it isn't built. `map`: its paragraph's.
    func spoken(_ cursor: PlaybackCursor, map: TextHitMap?) -> CGRect? {
        guard let frame = frames[cursor.segment] else { return nil }
        guard let map, !map.boxes.isEmpty else { return frame }
        let pieces: [TextHitMap.Box]
        if let word = cursor.highlight.word, let line = map.boxes.first(where: { $0.word == word })?.line {
            pieces = map.boxes.filter { $0.line == line }
        } else if let sentence = cursor.highlight.sentence {
            pieces = map.boxes.filter { $0.sentence == sentence }
        } else {
            pieces = []
        }
        guard let first = pieces.first else { return frame }
        return pieces.dropFirst().reduce(first.rect) { $0.union($1.rect) }.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    /// Where a line is, in the chapter's space. One in the space over its paragraph: where that space starts.
    private func y(of line: Line) -> CGFloat? {
        guard let frame = frames[line.segment] else { return nil }
        return line.fraction > 0 ? frame.minY + frame.height * line.fraction : frame.maxY - (heights[line.segment] ?? frame.height)
    }
}

/// "CHAPTER 3" over "Snow-Storms". When the narrator read the title, it plays from it on a click
/// and shows that it is read as the highlight style says (`voice`).
struct ReaderChapterHeader: View {
    var section: BookSection
    var look: ReaderLook
    var playable: Bool
    var playing: Bool
    var voice: PieceLook
    /// The voice reads the chapter now, the title or another part of it.
    var isReadAloud = false
    var play: () -> Void
    /// The title, while the pointer is on it.
    @State private var pointed: TextTarget?
    /// The room under it.
    static let below: CGFloat = 22

    var body: some View {
        let label = section.label.trimmingCharacters(in: .whitespaces), palette = look.palette, hovered = pointed != nil
        let isDimmed = voice.ink == .dimmed && !(hovered && playable), dimmed = look.ink.opacity(palette.dimmed)
        VStack(spacing: 10) {
            if !label.isEmpty, label != section.title {
                Text(label.uppercased())
                    .font(look.labelFont)
                    .tracking(2)
                    .foregroundStyle(isDimmed ? dimmed : voice.wash ? look.ink : look.secondaryInk)   // which is too faint on the wash
            }
            Text(section.title)
                .spacedForHan(section.title)
                .font(look.titleFont)
                .foregroundStyle(isDimmed ? dimmed : voice.ink == .tint ? palette.tint : look.ink)
                .underline(voice.shape == .underline || voice.shape == .hairline, color: palette.tint)   // each of its lines
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(voice.wash ? palette.sentence : (hovered && playable ? palette.hover : .clear))
            .strokeBorder(voice.shape == .outline ? palette.tint : .clear, lineWidth: 1.5))
        .overlay(alignment: .leading) {
            if hovered && playable && !playing {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(palette.marker)
                    .offset(x: -26)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard playable else { return }
            play()
            PointerRest.mouse.letGo()
            pointed = nil
        }
        .pointing(.mouse, at: $pointed, playing: isReadAloud) { _ in .sentence(0) }
        .help(playable ? "Play the chapter from its title" : "")
        .frame(maxWidth: .infinity)
        .padding(.leading, ReaderLook.gutter)
        .padding(.top, 36)
        .padding(.bottom, Self.below)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
