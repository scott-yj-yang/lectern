import AppKit
import SwiftUI

/// The Read page's Text view: the chapter as Lectern extracted it (the words the narrator read),
/// in a calm reading column (`ChapterTextColumn`, shared with the passage picker). Built on Tune's
/// timed text (`TimedParagraph`, `PlaybackCursor`, `TextFollow`): the sentence being read (and its
/// word, when timed) is highlighted, a click on a sentence plays the chapter from it (a ▶ beside
/// the hovered one), and the page follows the voice until you scroll yourself: sentence by sentence,
/// or a screen at a time (`AdvanceMode`). ↑ ↓, Page Up and Page Down scroll it (`ScrollKeys`).
///
/// Dragging across the text (or ⇧-clicking) selects whole sentences; Tune This Passage (toolbar,
/// context menu) makes them the book's passage. In a chapter with nothing to play, a click selects
/// its sentence.
///
/// Long chapters (10,000+ words) stay light: paragraphs are built lazily, each one's text once;
/// while playing, a 30 Hz timeline only finds the word and redraws the playing paragraph.
struct ReaderTextView: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var book: Book
    var section: BookSection
    var document: ReaderDocument
    var look: ReaderLook

    @State private var recorders = TextHitRecorders()
    /// Each laid-out paragraph's frame and height, for selecting by dragging and following the
    /// voice through tall ones, and the line on top (not view state: measuring a paragraph doesn't
    /// redraw the page).
    @State private var layout = ChapterTextLayout()
    @State private var viewport: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var course = ScrollCourse()
    /// The page has been at its place: from then on, that is what shows on top.
    @State private var opened = false
    /// You scrolled while the page was still going to its place: it stays where you are.
    @State private var scrolled = false

    /// The room over the chapter in the scrolled content.
    private static let margin: CGFloat = 28

    private var advance: AdvanceMode { state.readerPlace(bookID: book.id).advance }

    var body: some View {
        let selection = state.readerSelection(for: document)
        ScrollViewReader { proxy in
            ScrollView {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !state.isReadAloud(document))) { _ in
                    let cursor = state.readerCursor(for: document)
                    ChapterTextColumn(sourceID: document.id, section: section, segments: document.segments,
                                      titleIndex: document.titleIndex, look: look, cursor: cursor,
                                      click: document.isPlayable ? .play : .select, selection: selection?.range,
                                      recorders: recorders, layout: layout, titlePlayable: document.titleIndex != nil,
                                      tap: { i, target in click(segment: i, target: target) },
                                      drag: { from, to in state.changeReaderSelection(document) { $0.drag(from: from, to: to) } },
                                      playTitle: { play(segment: 0, target: nil) }) {
                        notes
                    } footer: {
                        footer
                    }
                    .padding(.trailing, ReaderLook.gutter)
                    .frame(maxWidth: look.measure + 2 * ReaderLook.gutter)
                    .padding(.horizontal, 28)
                    .padding(.top, Self.margin)
                    .padding(.bottom, 80)
                    .frame(maxWidth: .infinity)
                    .contextMenu { selectionMenu(selection) }
                    .onChange(of: cursor) { old, new in
                        guard state.readerFollow.isFollowing, let new else { return }
                        if advance == .scrollByScreen {
                            moveScreen(to: new, proxy: proxy)
                        } else if old.map(TextFollow.Key.init) != TextFollow.Key(new) {
                            follow(new, newParagraph: new.segment != old?.segment, proxy: proxy)
                        }
                    }
                    .onChange(of: state.readerFollow.isFollowing) { _, following in
                        if following { Task { await returnToVoice(proxy: proxy) } }   // "Back to Playing"
                    }
                }
            }
            .scrollIndicators(.automatic)
            .background { ScrollKeys { step, held in scroll(step, held: held, proxy: proxy) } }
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, height in viewport = height }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, height in contentHeight = height }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting {
                    course.stop()
                    scrolled = true
                    state.readerFollow.userScrolled()
                }
            }
            .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.1) { ids in
                guard layout.settled == look.layoutKey, let top = ids.filter({ $0 >= 0 }).min(), document.segments.indices.contains(top) else { return }
                state.rememberReaderParagraph(document.segments[top].paragraphId, bookID: book.id)
            }
            .task(id: look.layoutKey) { await open(proxy: proxy) }   // another size or font moves every line
        }
    }

    /// A click plays from its sentence (and lets go of a selection); ⇧-click selects from the
    /// selection's start to it. With nothing to play, a click selects its sentence.
    private func click(segment i: Int, target: TextTarget?) {
        let extend = NSEvent.modifierFlags.contains(.shift)
        if extend || !document.isPlayable {
            guard let ref = document.sentence(segment: i, target: target) else { return }
            state.changeReaderSelection(document) { $0.click(ref, extend: extend) }
            return
        }
        state.clearReaderSelection()
        play(segment: i, target: target)
    }

    @ViewBuilder private func selectionMenu(_ selection: SentenceSelection?) -> some View {
        Button("Tune This Passage") { Task { await state.tuneReaderSelection(bookID: book.id) } }
            .disabled(selection?.range == nil)
        if selection?.range != nil {
            Button("Clear Selection") { state.clearReaderSelection() }
        } else {
            Text("Drag across sentences (or ⇧-click) to select a passage")
        }
    }

    private func play(segment: Int, target: TextTarget?) {
        Task { await state.playReader(document, segment: segment, target: target) }
    }

    private func follow(_ cursor: PlaybackCursor, newParagraph: Bool, animated: Bool = true, proxy: ScrollViewProxy) {
        guard document.segments.indices.contains(cursor.segment) else { return }
        let segment = document.segments[cursor.segment]
        guard let height = layout.heights[cursor.segment] else {
            // Not laid out yet (the lazy stack builds what is near the window): an animated
            // scroll doesn't get there, a jump does.
            guard let move = TextFollow.move(for: cursor, in: segment, height: 0, viewport: viewport, newParagraph: true) else { return }
            proxy.scrollTo(cursor.segment, anchor: move.anchor)
            return
        }
        TextFollow.scroll(to: cursor, in: segment, height: height, viewport: viewport, newParagraph: newParagraph,
                          animated: animated && !reduceMotion, proxy: proxy)
    }

    /// Scroll a screen at a time: moves the page once what is read has left the window. Whether it was in view.
    @discardableResult
    private func moveScreen(to cursor: PlaybackCursor, animated: Bool = true, proxy: ScrollViewProxy) -> Bool {
        guard viewport > 0 else { return false }
        guard let spoken = spoken(cursor) else {
            proxy.scrollTo(cursor.segment, anchor: .top)   // not laid out yet: near it first
            return false
        }
        let visible = CGRect(x: spoken.minX, y: course.top(from: layout.top) + Self.margin, width: spoken.width, height: viewport)
        guard let offset = ScreenAdvance.offset(spoken: spoken.offsetBy(dx: 0, dy: Self.margin), visible: visible,
                                                contentHeight: contentHeight) else { return true }
        scroll(toTop: offset - Self.margin, duration: animated ? 0.35 : 0, proxy: proxy)
        return false
    }

    /// Where what is read is, in the chapter's space; nil: it isn't laid out.
    private func spoken(_ cursor: PlaybackCursor) -> CGRect? {
        guard cursor.segment == document.titleIndex else {
            return layout.spoken(cursor, map: recorders.existing(cursor.segment)?.map)
        }
        // The heading: all there is over the first paragraph.
        return layout.frames[cursor.segment + 1].map { CGRect(x: $0.minX, y: -Self.margin, width: $0.width, height: $0.minY + Self.margin) }
    }

    /// Scrolls until this place in the chapter is at the window's top.
    private func scroll(toTop top: CGFloat, duration: Double, proxy: ScrollViewProxy) {
        guard let move = layout.move(toTop: top, viewport: viewport) else { return }
        let duration = reduceMotion ? 0 : duration, from = layout.top
        func go() {
            withAnimation(duration > 0 ? .easeInOut(duration: duration) : nil) { proxy.scrollTo(move.segment, anchor: move.anchor) }
        }
        course.start(to: top, duration: duration)
        go()
        // Now and then SwiftUI drops a scroll (seen in windows that are laid out rarely): ask again when nothing moved.
        let begun = course
        Task {
            for _ in 0..<3 {
                try? await Task.sleep(for: .seconds(duration + 0.15))
                guard course == begun, abs(layout.top - from) < 1 else { return }
                go()
            }
        }
    }

    /// A key: you scroll yourself, so the page stops following the voice.
    private func scroll(_ step: ScrollStep, held: Bool, proxy: ScrollViewProxy) {
        guard viewport > 0 else { return }
        let font = look.nsFont(look.body, bold: false), line = font.ascender - font.descender + look.lineSpacing
        let now = course.top(from: layout.top), last = max(0, contentHeight - viewport) - Self.margin
        let top = max(-Self.margin, min(now + step.distance(line: line, viewport: viewport), last))
        guard abs(top - now) >= 1 else { return }   // at the text's start or end
        scrolled = true
        state.readerFollow.userScrolled()
        scroll(toTop: top, duration: held ? 0 : step.duration, proxy: proxy)
    }

    /// Goes to the voice from wherever the page is: first near it, then to it once it is laid out.
    private func returnToVoice(proxy: ScrollViewProxy) async {
        for _ in 0..<8 {
            guard state.readerFollow.isFollowing, let cursor = state.readerCursor(for: document) else { return }
            if advance == .scrollByScreen {
                if moveScreen(to: cursor, proxy: proxy) { return }
            } else {
                let isBuilt = layout.heights[cursor.segment] != nil || cursor.segment == document.titleIndex
                follow(cursor, newParagraph: true, proxy: proxy)
                if isBuilt { return }
            }
            try? await Task.sleep(for: .milliseconds(60))
        }
    }

    /// Goes to your place once the text is laid out: when the page opens, and when another size or font moved the lines.
    private func open(proxy: ScrollViewProxy) async {
        layout.settled = nil
        scrolled = false
        layout.moved = { [state, segments = document.segments, bookID = book.id] line in
            guard segments.indices.contains(line.segment) else { return }
            state.readerMemory.saveSpot(ReaderSpot(paragraphID: segments[line.segment].paragraphId, fraction: line.fraction), bookID: bookID)
        }
        // At least twice: the lazy stack lays out first, and only knows the heights around the place once it has been there.
        var top: CGFloat?
        for pass in 0..<8 {
            try? await Task.sleep(for: .milliseconds(pass == 0 ? 30 : 120))
            guard !Task.isCancelled else { return }
            // There, or as far as the text goes.
            if scrolled || pass > 1 && layout.top == top { break }
            top = layout.top
            if goToPlace(proxy: proxy), pass > 0 { break }
        }
        try? await Task.sleep(for: .milliseconds(200))   // the scroll settles before the top is remembered again
        guard !Task.isCancelled else { return }
        opened = true
        layout.settled = look.layoutKey
        layout.rest = scrolled ? nil : layout.top
        layout.findLine(in: look)
    }

    /// The voice when this chapter plays and the page follows it, else the line you were reading. Whether the page is there
    /// already.
    private func goToPlace(proxy: ScrollViewProxy) -> Bool {
        if state.readerFollow.isFollowing, let cursor = state.readerCursor(for: document) {
            if advance == .scrollByScreen { return moveScreen(to: cursor, animated: false, proxy: proxy) }
            if opened || TextFollow.isTall(layout.heights[cursor.segment] ?? 0, viewport: viewport) {
                follow(cursor, newParagraph: true, animated: opened, proxy: proxy)
            } else {
                proxy.scrollTo(cursor.segment, anchor: UnitPoint(x: 0, y: 0.3))
            }
            return true
        }
        guard let line = opened ? layout.line : startLine else { return true }
        // Above the first paragraph the heading is in view, and stays.
        let first = (document.titleIndex ?? -1) + 1
        guard line.segment > first || line.fraction >= 0, !layout.isOnTop(line) else { return true }
        let move = layout.move(to: line, viewport: viewport) ?? (line.segment, .top)
        proxy.scrollTo(move.segment, anchor: move.anchor)
        return false
    }

    /// Where the page opens when it doesn't follow the voice; nil: at the chapter's start.
    private var startLine: ChapterTextLayout.Line? {
        guard let spot = state.readerMemory.opening(bookID: book.id, sectionID: section.id), let i = document.index(ofParagraph: spot.paragraphID),
              i > 0 || spot.fraction > 0 else { return nil }
        return ChapterTextLayout.Line(segment: i, fraction: spot.fraction)
    }

    /// Under the heading: why there is nothing to play, or that the words are being timed.
    @ViewBuilder private var notes: some View {
        if let problem = state.readingProblem(document) {
            note("exclamationmark.triangle", problem)
        } else if document.isLive {
            let chapter = ChapterState(section)
            let detail = chapter.isInProgress ? " (\(chapter.title.lowercased()))" : ""
            note("waveform.badge.mic", "Not rendered yet\(detail): click a sentence to hear it read live")
                .help("Drama 3 reads it now, as OpenReader does in Zotero: the book's words with no cues. Render it (Render tab) for the audiobook's voice and cues.")
        } else if !document.isPlayable {
            note("speaker.slash", "Nothing to read in this section")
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
        ReaderNextChapter(book: book, section: section, look: look)
            .padding(.leading, ReaderLook.gutter)
            .padding(.top, 36)
    }
}

/// The end of a chapter: "· · ·" and the next section as a button you can't miss (it opens it and,
/// while the voice reads this chapter, playback goes on into it anyway).
struct ReaderNextChapter: View {
    @Environment(AppState.self) private var state
    var book: Book
    var section: BookSection
    var look: ReaderLook
    @State private var hovered = false

    var body: some View {
        if let next = ReaderNavigation.neighbor(of: section.id, in: book, offset: 1) {
            VStack(spacing: 14) {
                Text("· · ·").font(look.fonts.body).foregroundStyle(look.secondaryInk)
                Button {
                    Task { await state.openReaderSection(next.id, bookID: book.id) }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Next")
                                .font(.system(size: 10.5, weight: .semibold))
                                .textCase(.uppercase)
                                .tracking(0.8)
                                .foregroundStyle(look.secondaryInk)
                            Text(next.displayTitle)
                                .font(look.fonts.heading)
                                .foregroundStyle(look.ink)
                                .lineLimit(2)
                            Text(Self.detail(next, continues: state.readerContinues, stored: state.playableOffline(in: book)))
                                .font(.system(size: 11))
                                .foregroundStyle(look.secondaryInk)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(look.accent)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .frame(maxWidth: 440)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(look.ink.opacity(hovered ? 0.07 : 0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(look.hairline))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 }
                .help("Open \(next.displayTitle) (⌘])")
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// "Rendered · 41:15", "Not rendered · read live", "Isn't downloaded"; and whether the voice goes on. `stored`: as
    /// `ChapterPlayback`'s.
    static func detail(_ next: BookSection, continues: Bool, stored: Set<String>?) -> String {
        let what: String
        switch ChapterPlayback(next, stored: stored) {
        case .rendered:
            let length = next.rendered?.durationS ?? 0
            what = length > 0 ? "Rendered · \(Format.clock(length))" : "Rendered"
        case .live:
            what = next.include ? "Not rendered · read live" : "Left out of the audiobook · read live"
        case .notDownloaded:
            return "Isn't downloaded"   // the voice passes over it
        }
        return continues && next.include && next.words > 0 ? what + " · plays next" : what
    }
}
