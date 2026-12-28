import SwiftUI

/// The chapter as running text in the reader's layout: its heading, a note under it, the
/// paragraphs, a footer. The Read page (which plays from a sentence and follows the voice) and the
/// passage picker show a chapter with it, so they look the same.
///
/// Selecting: a drag across the text selects every sentence it passes over, whole sentences only
/// (it snaps to them), across paragraphs; the selection is drawn under the text. What a click does
/// is the caller's (`tap`): play, or select a sentence and ⇧-click to extend.
///
/// Long chapters stay light: paragraphs are built lazily, each one's text once, and only the
/// paragraphs whose highlight or selection changed are drawn again.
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
            ReaderChapterHeader(section: section, look: look, playable: titlePlayable,
                                playing: titlePlays, voice: look.heading(isRead: titlePlays, playing: playing), isReadAloud: playing,
                                play: playTitle)
                .id(titleIndex ?? -1)
            notes
            ForEach(bodyIndices, id: \.self) { i in
                let segment = segments[i]
                TimedParagraph(sourceID: sourceID, index: i, segment: segment, mode: .plain, style: style,
                               highlight: cursor?.highlight(forSegment: i) ?? .none, playing: playing, recorder: recorders[i], click: click,
                               selected: selection?.sentences(inSegment: i, count: segment.sentences.count)) { target in
                    tap(i, target)
                }
                .equatable()
                .foregroundStyle(look.ink)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(chapterTextSpace)) } action: { frame in
                    layout.frames[i] = frame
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
        }
        .scrollTargetLayout()
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { -$0.frame(in: .scrollView).minY } action: { top in
            layout.top = top
            layout.findLine(in: look)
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
final class ChapterTextLayout {
    /// Of the paragraphs built now, in the chapter's space: the others needn't be where they were.
    var frames: [Int: CGRect] = [:]
    /// The last ones of paragraphs the lazy stack took away. One that comes back to the same place doesn't say so.
    private var gone: [Int: CGRect] = [:]
    /// With the space above a subheading, which its frame leaves out.
    var heights: [Int: CGFloat] = [:]
    /// The window's top edge, in the chapter's space.
    var top: CGFloat = 0

    func disappeared(_ segment: Int) { gone[segment] = frames.removeValue(forKey: segment) }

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
    /// The look the page is at its place in: until then (it opens, or another size or font moved the lines) what shows on
    /// top isn't where you were reading, and isn't remembered.
    var settled: ReaderLook.LayoutKey?

    /// Remembers the line at the top of the window. `look`: the one the text is laid out in.
    func findLine(in look: ReaderLook) {
        guard settled == look.layoutKey,
              let (segment, frame) = frames.filter({ $0.value.maxY > top && $0.value.height > 0 }).min(by: { $0.key < $1.key }) else { return }
        line = Line(segment: segment, fraction: (top - frame.minY) / frame.height)
    }

    /// Whether the window's top is at a line.
    func isOnTop(_ line: Line) -> Bool { y(of: line).map { abs($0 - top) < 1 } ?? false }

    /// What `scrollTo` needs to take the window's top to a line; nil: its paragraph isn't built.
    ///
    /// The anchor is a point of a paragraph and the same point of the window. That says nothing about a paragraph as tall as
    /// the window, so the one that differs most from it takes the window there.
    func move(to line: Line, viewport: CGFloat) -> (segment: Int, anchor: UnitPoint)? {
        guard line.fraction > 0, let y = y(of: line) else { return nil }
        let built = frames.compactMap { i, frame in heights[i].map { (segment: i, start: frame.maxY - $0, room: $0 - viewport) } }
        guard let by = built.max(by: { abs($0.room) < abs($1.room) }), by.room != 0 else { return nil }
        return (by.segment, UnitPoint(x: 0, y: (y - by.start) / by.room))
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
                .multilineTextAlignment(.center)
                .overlay(alignment: .bottom) {
                    if voice.shape == .underline { Rectangle().fill(palette.tint).frame(height: 2).offset(y: 2) }
                }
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
        .padding(.bottom, 22)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
