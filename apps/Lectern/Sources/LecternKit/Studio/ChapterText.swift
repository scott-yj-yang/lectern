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
         cursor: PlaybackCursor? = nil, click: TimedParagraph.Click, selection: SentenceRange?, recorders: TextHitRecorders,
         layout: ChapterTextLayout, titlePlayable: Bool = false, tap: @escaping (Int, TextTarget?) -> Void,
         drag: @escaping (SentenceRef, SentenceRef) -> Void, playTitle: @escaping () -> Void = {},
         @ViewBuilder notes: () -> Notes, @ViewBuilder footer: () -> Footer) {
        self.sourceID = sourceID
        self.section = section
        self.segments = segments
        self.titleIndex = titleIndex
        self.look = look
        self.cursor = cursor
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
        LazyVStack(alignment: .leading, spacing: look.paragraphSpacing) {
            ReaderChapterHeader(section: section, look: look, playable: titlePlayable,
                                playing: titleIndex != nil && cursor?.segment == titleIndex, play: playTitle)
                .id(titleIndex ?? -1)
            notes
            ForEach(bodyIndices, id: \.self) { i in
                let segment = segments[i]
                TimedParagraph(sourceID: sourceID, index: i, segment: segment, mode: .plain, style: style,
                               highlight: cursor?.highlight(forSegment: i) ?? .none, recorder: recorders[i], click: click,
                               selected: selection?.sentences(inSegment: i, count: segment.sentences.count)) { target in
                    tap(i, target)
                }
                .equatable()
                .foregroundStyle(look.ink)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(chapterTextSpace)) } action: { layout.frames[i] = $0 }
                .onDisappear { layout.frames[i] = nil }   // only laid-out paragraphs are where they say
                .padding(.top, segment.kind == .subheading || segment.kind == .heading ? look.paragraphSpacing * 0.8 : 0)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { layout.heights[i] = $0 }
                .id(i)
            }
            footer
        }
        .scrollTargetLayout()
        .contentShape(Rectangle())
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
/// following the voice through tall ones). A reference: recording a layout doesn't redraw the page.
final class ChapterTextLayout {
    var frames: [Int: CGRect] = [:]
    var heights: [Int: CGFloat] = [:]
}

/// "CHAPTER 3" over "Snow-Storms". When the narrator read the title, it plays from it on a click
/// and is tinted while it is read.
struct ReaderChapterHeader: View {
    var section: BookSection
    var look: ReaderLook
    var playable: Bool
    var playing: Bool
    var play: () -> Void
    @State private var hovered = false

    var body: some View {
        let label = section.label.trimmingCharacters(in: .whitespaces)
        VStack(spacing: 10) {
            if !label.isEmpty, label != section.title {
                Text(label.uppercased())
                    .font(look.labelFont)
                    .tracking(2)
                    .foregroundStyle(look.secondaryInk)
            }
            Text(section.title)
                .spacedForHan(section.title)
                .font(look.titleFont)
                .foregroundStyle(look.ink)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(playing ? look.palette.sentence : (hovered && playable ? look.palette.hover : .clear)))
        .overlay(alignment: .leading) {
            if hovered && playable && !playing {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(look.palette.marker)
                    .offset(x: -26)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if playable { play() } }
        .onHover { hovered = $0 }
        .help(playable ? "Play the chapter from its title" : "")
        .frame(maxWidth: .infinity)
        .padding(.leading, ReaderLook.gutter)
        .padding(.top, 36)
        .padding(.bottom, 22)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
