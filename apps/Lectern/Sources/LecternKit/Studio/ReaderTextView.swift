import AppKit
import SwiftUI

/// The Read page's Text view: the chapter as Lectern extracted it (the words the narrator read),
/// in a calm reading column (`ChapterTextColumn`, shared with the passage picker). Built on Tune's
/// timed text (`TimedParagraph`, `PlaybackCursor`, `TextFollow`): the sentence being read (and its
/// word, when timed) is highlighted in the style you chose, a click on a sentence plays the chapter from it (a ▶ beside
/// the hovered one), and the page follows the voice until you scroll yourself: sentence by sentence,
/// or a screen at a time (`AdvanceMode`). ↑ ↓, Page Up and Page Down scroll it (`ScrollKeys`).
///
/// Dragging across the text (or ⇧-clicking) selects whole sentences; Tune this passage (toolbar,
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
    /// The mouse; a test has its own.
    var pointer = PointerRest.mouse

    @State private var recorders = TextHitRecorders()
    /// Each laid-out paragraph's frame and height, for selecting by dragging and following the
    /// voice through tall ones, and the line on top (not view state: measuring a paragraph doesn't
    /// redraw the page).
    @State private var layout = ChapterTextLayout()
    @State private var contentHeight: CGFloat = 0
    /// How often the window or what is beside the text made the column another width (`ChapterTextLayout.wraps`).
    @State private var wraps = 0
    /// How often the page was blank and goes back to its place.
    @State private var blanks = 0
    @State private var course = ScrollCourse()
    @State private var goingToVoice: Task<Void, Never>?
    /// The page has been at its place: from then on, that is what shows on top.
    @State private var opened = false
    /// You scrolled while the page was still going to its place: it stays where you are.
    @State private var scrolled = false

    /// The room over the chapter in the scrolled content.
    private static let margin: CGFloat = 28

    private var advance: AdvanceMode { state.readerPlace(bookID: book.id).advance }
    private var viewport: CGFloat { layout.viewport }
    /// How far down the window's top goes, in the chapter's space.
    private var end: CGFloat { max(0, contentHeight - viewport) - Self.margin }

    var body: some View {
        let selection = state.readerSelection(for: document)
        ScrollViewReader { proxy in
            ScrollView {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !state.isReadAloud(document))) { _ in
                    let cursor = state.readerCursor(for: document)
                    ChapterTextColumn(sourceID: document.id, section: section, segments: document.segments,
                                      titleIndex: document.titleIndex, look: look, cursor: cursor,
                                      playing: state.isReadAloud(document), click: document.isPlayable ? .play : .select, selection: selection?.range,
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
                        // Paused, no next word comes to put the page right: `goToVoice` looks again.
                        if advance == .scrollByScreen {
                            if !moveScreen(to: new, proxy: proxy) { goToVoice(proxy: proxy) }
                        } else if old.map(TextFollow.Key.init) != TextFollow.Key(new) {
                            let knew = follow(new, newParagraph: new.segment != old?.segment, proxy: proxy)
                            if !knew || !state.isReadAloud(document) { goToVoice(proxy: proxy) }
                        }
                    }
                    .onChange(of: state.readerFollow.isFollowing) { _, following in
                        if following { goToVoice(proxy: proxy) }   // "Back to playing"
                    }
                }
            }
            .scrollIndicators(.automatic)
            .background { ScrollKeys { step, held in scroll(step, held: held, proxy: proxy) } }
            .neverBlank(layout, paragraphs: ((document.titleIndex ?? -1) + 1)..<document.segments.count, proxy: proxy,
                        place: { state.readerFollow.isFollowing ? state.readerCursor(for: document)?.segment : nil }) { blanks += 1 }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, height in contentHeight = height }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting {
                    course.stop()
                    scrolled = true
                    state.readerFollow.userScrolled()
                }
            }
            .onChange(of: document, initial: true) { _, document in rememberPlace(in: document) }   // its words can be timed later
            .task(id: Lines(look: look.layoutKey, wraps: wraps, blanks: blanks)) { await open(proxy: proxy) }
        }
    }

    /// What decides where the lines are: another size, font or width moves every one. Or the page had none to show.
    private struct Lines: Equatable {
        var look: ReaderLook.LayoutKey
        var wraps: Int
        var blanks: Int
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
        Button("Tune this passage") { Task { await state.tuneReaderSelection(bookID: book.id) } }
            .disabled(selection?.range == nil)
        if selection?.range != nil {
            Button("Clear selection") { state.clearReaderSelection() }
        } else {
            Text("Drag across sentences (or ⇧-click) to select a passage")
        }
    }

    private func play(segment: Int, target: TextTarget?) {
        Task { await state.playReader(document, segment: segment, target: target) }
    }

    /// Scroll with the voice: takes the page along. Whether it knew where to: not to a paragraph that isn't built.
    @discardableResult
    private func follow(_ cursor: PlaybackCursor, newParagraph: Bool, animated: Bool = true, proxy: ScrollViewProxy) -> Bool {
        guard document.segments.indices.contains(cursor.segment) else { return true }
        course.stop()
        let segment = document.segments[cursor.segment]
        let height = layout.heights[cursor.segment] ?? 0
        guard layout.frames[cursor.segment] != nil, height > 0 else {
            // Not laid out (the lazy stack builds what is near the window): an animated
            // scroll doesn't get there, a jump does.
            if let move = TextFollow.move(for: cursor, in: segment, height: height, viewport: viewport, newParagraph: true) {
                proxy.scrollTo(cursor.segment, anchor: move.anchor)
            }
            return cursor.segment == document.titleIndex   // the heading, which has no height here
        }
        TextFollow.scroll(to: cursor, in: segment, height: height, viewport: viewport, newParagraph: newParagraph,
                          animated: animated && !reduceMotion, proxy: proxy)
        return true
    }

    /// Scroll a screen at a time: moves the page once what is read has left the window. Whether it was in view.
    private func moveScreen(to cursor: PlaybackCursor, animated: Bool = true, proxy: ScrollViewProxy) -> Bool {
        guard viewport > 0 else { return false }
        guard let spoken = spoken(cursor) else {
            course.stop()
            proxy.scrollTo(cursor.segment, anchor: .top)   // not laid out yet: near it first
            return false
        }
        let visible = CGRect(x: spoken.minX, y: course.top(from: layout.top) + Self.margin, width: spoken.width, height: viewport)
        guard let offset = ScreenAdvance.offset(spoken: spoken.offsetBy(dx: 0, dy: Self.margin), visible: visible,
                                                contentHeight: contentHeight, line: look.lineHeight) else {
            return isDrawn(cursor.segment)
        }
        scroll(toTop: offset - Self.margin, duration: animated ? 0.35 : 0, proxy: proxy)
        return false
    }

    /// Whether it is known where a paragraph's words are, not only where it is.
    private func isDrawn(_ segment: Int) -> Bool {
        segment == document.titleIndex || recorders.existing(segment)?.map.boxes.isEmpty == false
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
        let duration = reduceMotion ? 0 : duration
        func go() {
            withAnimation(duration > 0 ? .easeInOut(duration: duration) : nil) { proxy.scrollTo(move.segment, anchor: move.anchor) }
        }
        course.start(to: top, from: layout.top, duration: duration)
        go()
        // Now and then SwiftUI drops a scroll, or finishes the one before over it (seen in windows that are laid out rarely):
        // ask again.
        let begun = course
        Task {
            for attempt in 0..<4 {
                try? await Task.sleep(for: .seconds(duration + 0.15))
                guard course == begun else { return }
                if layout.isDone(move, viewport: viewport) { break }
                if attempt < 3 { go() }
            }
            course.stop()
        }
    }

    /// A key: you scroll yourself, so the page stops following the voice.
    private func scroll(_ step: ScrollStep, held: Bool, proxy: ScrollViewProxy) {
        guard viewport > 0 else { return }
        let now = course.top(from: layout.top)
        let top = max(-Self.margin, min(now + step.distance(line: look.lineHeight, viewport: viewport), end))
        guard abs(top - now) >= 1 else { return }   // at the text's start or end
        scrolled = true
        state.readerFollow.userScrolled()
        pointer.letGo()   // it was left where it is: what comes under it isn't pointed at
        scroll(toTop: top, duration: held ? 0 : step.duration, proxy: proxy)
    }

    /// Goes to the voice from wherever the page is: first near it, then to it once it is laid out.
    private func goToVoice(proxy: ScrollViewProxy) {
        goingToVoice?.cancel()
        goingToVoice = Task {
            for _ in 0..<8 {
                guard !Task.isCancelled, state.readerFollow.isFollowing, let cursor = state.readerCursor(for: document) else { return }
                let isThere = advance == .scrollByScreen ? moveScreen(to: cursor, proxy: proxy) : follow(cursor, newParagraph: true, proxy: proxy)
                if isThere {
                    guard advance == .scrollWithVoice else { return }
                    // The heights it went by may have been the lazy stack's guesses, and SwiftUI drops a scroll now and then.
                    try? await Task.sleep(for: .seconds(reduceMotion ? 0.06 : 0.45))
                    if shows(cursor) { return }
                    continue
                }
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
    }

    /// Your place is the line on top, from when the page has opened.
    private func rememberPlace(in document: ReaderDocument) {
        layout.wrapped = { wraps = $0 }
        layout.moved = { [state, recorders, weak layout] line, reading in
            let map = recorders.existing(line.segment)?.map, word = layout?.firstWord(on: line, map: map)
            let character = word == nil ? layout?.firstCharacter(on: line, map: map) : nil
            guard let (spot, paragraph) = document.place(at: line, word: word, character: character, reading: reading) else { return }
            state.readerMemory.saveSpot(spot, reading: paragraph, bookID: document.bookID)
        }
    }

    /// Goes to your place once the text is laid out: when the page opens, and when another size, font or width moved the lines.
    private func open(proxy: ScrollViewProxy) async {
        layout.settled = nil
        let wraps = layout.wraps
        scrolled = false
        course.stop()
        // At least twice: the lazy stack lays out first, and only knows the heights around the place once it has been there.
        // A page that doesn't move needn't be there: until it is laid out, no scroll moves it.
        var looksThere = 0
        for pass in 0..<8 {
            try? await Task.sleep(for: .milliseconds(pass == 0 ? 30 : 120))
            guard !Task.isCancelled else { return }
            if scrolled { break }   // meanwhile: it isn't taken back
            looksThere = goToPlace(proxy: proxy) ? looksThere + 1 : 0
            if looksThere > 1 { break }
        }
        try? await Task.sleep(for: .milliseconds(200))   // the scroll settles before the top is remembered again
        guard !Task.isCancelled, wraps == layout.wraps else { return }
        opened = true
        layout.settled = look.layoutKey
        layout.rest = scrolled ? nil : layout.top
        layout.findLine(in: look)
        // At the voice it is a new place: stopped there, Play goes on from here.
        if !scrolled, state.readerFollow.isFollowing, let cursor = state.readerCursor(for: document), let line = layout.line {
            layout.moved?(line, cursor.segment)
        }
    }

    /// The voice when this chapter plays and the page follows it, else the line you were reading. Whether the page was there
    /// already.
    private func goToPlace(proxy: ScrollViewProxy) -> Bool {
        if state.readerFollow.isFollowing, let cursor = state.readerCursor(for: document) {
            if advance == .scrollByScreen { return moveScreen(to: cursor, animated: false, proxy: proxy) }
            if layout.top > -Self.margin, shows(cursor) { return true }   // asked for again, the lazy stack may end up elsewhere
            if opened || TextFollow.isTall(layout.heights[cursor.segment] ?? 0, viewport: viewport) {
                follow(cursor, newParagraph: true, animated: false, proxy: proxy)
            } else {
                proxy.scrollTo(cursor.segment, anchor: UnitPoint(x: 0, y: 0.3))
            }
            return shows(cursor)
        }
        guard let line = opened ? layout.line : startLine else { return true }
        // Above the first paragraph the heading is in view, and stays.
        let first = (document.titleIndex ?? -1) + 1
        guard line.segment > first || line.fraction >= 0, !layout.isOnTop(line, end: end) else { return true }
        let move = layout.move(to: line, viewport: viewport) ?? (line.segment, .top)
        proxy.scrollTo(move.segment, anchor: move.anchor)
        return false
    }

    /// Whether the line being read is in the window; the first one where only its sentence or paragraph is known.
    private func shows(_ cursor: PlaybackCursor) -> Bool {
        guard isDrawn(cursor.segment), let spoken = spoken(cursor) else { return false }
        return spoken.minY > layout.top - 1 && spoken.minY + min(spoken.height, look.lineHeight) < layout.top + viewport + 1
    }

    /// Where the page opens when it doesn't follow the voice; nil: at the chapter's start.
    private var startLine: ChapterTextLayout.Line? {
        guard let spot = state.readerMemory.opening(bookID: book.id, sectionID: section.id), let i = document.index(ofParagraph: spot.paragraphID),
              i > 0 || spot.fraction > 0 else { return nil }
        return ChapterTextLayout.Line(segment: i, fraction: spot.fraction)
    }

    /// The note, in the room between the heading and the text: it takes none of its own, so no line moves when it comes or goes.
    @ViewBuilder private var notes: some View {
        if let note {
            Color.clear.frame(height: 0)
                .overlay { label(note).fixedSize(horizontal: false, vertical: true).offset(y: (look.paragraphSpacing - ReaderChapterHeader.below) / 2) }
        }
    }

    private typealias Note = (symbol: String, text: String, help: String)

    /// Why there is nothing to play, or that the words are being timed.
    private var note: Note? {
        if let problem = state.readingProblem(document) { return ("exclamationmark.triangle", problem, "") }
        if document.isLive {
            let chapter = ChapterState(section)
            let detail = chapter.isInProgress ? " (\(chapter.title.lowercased()))" : ""
            return ("waveform.badge.mic", "Not rendered yet\(detail): click a sentence to hear it read live",
                    "Drama 3 reads it now, as OpenReader does in Zotero: the book's words with no cues. Render it (Render tab) for the audiobook's voice and cues.")
        }
        guard document.isPlayable else { return ("speaker.slash", "Nothing to read in this section", "") }
        if document.untimedLength != nil {
            return ("text.alignleft", PlaybackBarModel.untimed, state.readingProblems[AppState.readingKey(book.id, section.id)] ?? "")
        }
        guard document.timing != .words else { return nil }
        return document.aligning ? ("hourglass", "Timing the words… until then, a click plays from the start of its paragraph", "")
                                 : ("text.alignleft", "Timed by paragraph: a click plays from the start of its paragraph", "")
    }

    private func label(_ note: Note) -> some View {
        Label(note.text, systemImage: note.symbol)
            .font(.system(size: 12))
            .foregroundStyle(look.secondaryInk)
            .lineLimit(1)   // there is room for one
            .minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity)
            .padding(.leading, ReaderLook.gutter)
            .help(note.help.isEmpty ? note.text : note.help)
    }

    /// The end of the chapter: on to the next section.
    @ViewBuilder private var footer: some View {
        ReaderNextChapter(book: book, section: section, look: look)
            .padding(.leading, ReaderLook.gutter)
            .padding(.top, 36)
    }
}

extension ReaderDocument {
    /// What is remembered when a line is on top, and the paragraph read there. Over the first paragraph both are the title,
    /// for the heading is in view. `word`: the line's first; where none is timed, `character`: its first one (UTF-16).
    func place(at line: ChapterTextLayout.Line, word: Int?, character: Int? = nil, reading: Int) -> (spot: ReaderSpot, paragraphID: String)? {
        guard segments.indices.contains(line.segment), segments.indices.contains(reading) else { return nil }
        if let titleIndex, line.segment == titleIndex + 1, line.fraction < 0 {
            let title = segments[titleIndex].paragraphId
            return (ReaderSpot(paragraphID: title), title)
        }
        let segment = segments[line.segment], units = segment.text.utf16
        let first = word.flatMap { segment.words.indices.contains($0) ? segment.words[$0].start : nil }
            ?? character.flatMap { units.index(units.startIndex, offsetBy: $0, limitedBy: units.endIndex) }.map { ScalarOffsets.offset(of: $0, in: segment.text) }
        return (ReaderSpot(paragraphID: segment.paragraphId, fraction: line.fraction, character: first), segments[reading].paragraphId)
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
        case .needsStudio:
            return "Not rendered · needs the Studio"   // and over this one
        }
        return continues && next.include && next.words > 0 ? what + " · plays next" : what
    }
}
