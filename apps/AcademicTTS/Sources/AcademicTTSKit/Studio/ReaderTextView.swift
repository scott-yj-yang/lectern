import SwiftUI

/// The Read page's Text view: the chapter as Lectern extracted it (the words the narrator read),
/// in a calm reading column. Built on Tune's timed text (`TimedParagraph`, `PlaybackCursor`,
/// `TextFollow`): the sentence being read (and its word, when timed) is highlighted, a click on
/// a sentence plays the chapter from it (a ▶ beside the hovered one), and the page follows the
/// voice until you scroll yourself.
///
/// Long chapters (10,000+ words) stay light: paragraphs are built lazily, each one's text once;
/// while playing, a 30 Hz timeline only finds the word and redraws the playing paragraph.
struct ReaderTextView: View {
    @Environment(AppState.self) private var state
    var book: Book
    var section: BookSection
    var document: ReaderDocument
    var look: ReaderLook

    @State private var recorders = TextHitRecorders()
    /// Each laid-out paragraph's height, for following the voice through tall ones (not view
    /// state: measuring a paragraph doesn't redraw the page).
    @State private var heights = RowHeights()
    @State private var viewport: CGFloat = 0
    /// Set once the page is at the paragraph it opens at: until then what shows on top (the
    /// heading, first) isn't where you were reading, and isn't remembered.
    @State private var opened = false

    private var text: TimedText { TimedText(id: document.id, segments: document.segments, audio: document.item) }

    var body: some View {
        let player = state.player
        let text = self.text
        ScrollViewReader { proxy in
            ScrollView {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !(text.isLoaded(in: player) && player.isPlaying))) { _ in
                    let cursor = text.cursor(in: player)
                    LazyVStack(alignment: .leading, spacing: look.paragraphSpacing) {
                        ReaderChapterHeader(section: section, look: look, playable: document.titleIndex != nil,
                                            playing: document.titleIndex != nil && cursor?.segment == document.titleIndex) {
                            play(segment: 0, target: nil)
                        }
                        .id(document.titleIndex ?? -1)
                        notes
                        ForEach(bodyIndices, id: \.self) { i in
                            let segment = document.segments[i]
                            TimedParagraph(sourceID: document.id, index: i, segment: segment, mode: .plain, style: look.textStyle,
                                           highlight: cursor?.highlight(forSegment: i) ?? .none, recorder: recorders[i],
                                           playable: document.isPlayable) { target in
                                play(segment: i, target: target)
                            }
                            .equatable()
                            .foregroundStyle(look.ink)
                            .padding(.top, segment.kind == .subheading || segment.kind == .heading ? look.paragraphSpacing * 0.8 : 0)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[i] = $0 }
                            .id(i)
                        }
                        footer
                    }
                    .scrollTargetLayout()
                    .padding(.trailing, ReaderLook.gutter)
                    .frame(maxWidth: ReaderLook.measure + 2 * ReaderLook.gutter)
                    .padding(.horizontal, 28)
                    .padding(.top, 28)
                    .padding(.bottom, 80)
                    .frame(maxWidth: .infinity)
                    .onChange(of: cursor.map(TextFollow.Key.init)) { old, new in
                        guard state.readerFollow.isFollowing, let new, let cursor else { return }
                        follow(cursor, newParagraph: new.segment != old?.segment, proxy: proxy)
                    }
                    .onChange(of: state.readerFollow.isFollowing) { _, following in
                        // "Back to playing".
                        if following, let cursor { follow(cursor, newParagraph: true, proxy: proxy) }
                    }
                }
            }
            .scrollIndicators(.automatic)
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, height in viewport = height }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { state.readerFollow.userScrolled() }
            }
            .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.1) { ids in
                guard opened, let top = ids.filter({ $0 >= 0 }).min(), document.segments.indices.contains(top) else { return }
                state.rememberReaderParagraph(document.segments[top].paragraphId, bookID: book.id)
            }
            .task { await open(proxy: proxy) }
        }
    }

    /// The paragraphs under the heading (the spoken title is the heading).
    private var bodyIndices: [Int] {
        let first = (document.titleIndex ?? -1) + 1
        return Array(first..<document.segments.count)
    }

    private func play(segment: Int, target: TextTarget?) {
        guard let start = document.startTime(segment: segment, target: target) else { return }
        Task { await state.playReader(document, at: start) }
    }

    private func follow(_ cursor: PlaybackCursor, newParagraph: Bool, proxy: ScrollViewProxy) {
        guard document.segments.indices.contains(cursor.segment) else { return }
        let segment = document.segments[cursor.segment]
        guard let height = heights[cursor.segment] else {
            // Not laid out yet (the lazy stack builds what is near the window): an animated
            // scroll doesn't get there, a jump does.
            guard let move = TextFollow.move(for: cursor, in: segment, height: 0, viewport: viewport, newParagraph: true) else { return }
            proxy.scrollTo(cursor.segment, anchor: move.anchor)
            return
        }
        TextFollow.scroll(to: cursor, in: segment, height: height, viewport: viewport, newParagraph: newParagraph, proxy: proxy)
    }

    /// Opens at the voice when this chapter plays and the page follows it, else at the paragraph
    /// you were reading.
    private func open(proxy: ScrollViewProxy) async {
        defer { opened = true }
        try? await Task.sleep(for: .milliseconds(30))  // the lazy stack lays out first
        if state.readerFollow.isFollowing, let cursor = text.cursor(in: state.player) {
            proxy.scrollTo(cursor.segment, anchor: UnitPoint(x: 0, y: 0.3))
        } else if let id = ReaderNavigation.openingParagraph(remembered: state.readerMemory.paragraph(bookID: book.id), sectionID: section.id),
                  let i = document.index(ofParagraph: id), i > 0 {
            proxy.scrollTo(i, anchor: .top)
        }
        try? await Task.sleep(for: .milliseconds(300))   // the scroll settles before the top is remembered again
    }

    /// Under the heading: why there is nothing to play, or that the words are being timed.
    @ViewBuilder private var notes: some View {
        if let problem = state.readingProblems[AppState.readingKey(book.id, section.id)], !document.isPlayable {
            note("exclamationmark.triangle", problem)
        } else if !document.isPlayable {
            let chapter = ChapterState(section)
            let detail = chapter.isInProgress ? " · \(chapter.title)" : ""
            note("speaker.slash", "Not rendered yet\(detail)")
                .help("Render this chapter (Render tab) to listen to it here, following the text")
        } else if document.timing != .words {
            note(document.aligning ? "hourglass" : "text.alignleft",
                 document.aligning ? "Timing the words… until then, a click plays from the start of its paragraph"
                                   : "Timed by paragraph: a click plays from the start of its paragraph")
        }
    }

    private func note(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 12))
            .foregroundStyle(look.secondaryInk)
            .frame(maxWidth: .infinity)
            .padding(.leading, ReaderLook.gutter)
            .padding(.bottom, 6)
    }

    /// The end of the chapter: on to the next section.
    @ViewBuilder private var footer: some View {
        if let next = ReaderNavigation.neighbor(of: section.id, in: book, offset: 1) {
            VStack(spacing: 14) {
                Text("· · ·").font(look.fonts.body).foregroundStyle(look.secondaryInk)
                Button {
                    Task { await state.openReaderSection(next.id, bookID: book.id) }
                } label: {
                    HStack(spacing: 6) {
                        Text("Next: \(next.displayTitle)")
                        Image(systemName: "arrow.right")
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(look.accent)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .padding(.leading, ReaderLook.gutter)
            .padding(.top, 36)
        }
    }
}

/// "CHAPTER 3" over "Snow-Storms". When the narrator read the title, it plays from it on a click
/// and is tinted while it is read.
private struct ReaderChapterHeader: View {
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

/// Row heights a view reads when it needs them (a reference: writing one doesn't redraw).
final class RowHeights {
    private var byIndex: [Int: CGFloat] = [:]

    subscript(index: Int) -> CGFloat? {
        get { byIndex[index] }
        set { byIndex[index] = newValue }
    }
}
