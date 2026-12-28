import SwiftUI

/// What the player under every page shows, and what fits in it.
enum PlaybackBarModel {
    enum Content: Equatable {
        case hidden
        /// The Read page's chapter, before anything plays. `note`: what stands where the scrubber would.
        case ready(sectionID: String, canPlay: Bool, note: String?)
        case playing(NowPlaying)
    }

    static let notRendered = "Read live by Drama 3: not rendered yet"
    static let nothingToRead = "Nothing to read in this section"

    /// What plays (or loads) shows on every page; with nothing playing, the Read page's own chapter. `sectionID` and
    /// `problem`: the page's chapter while its `document` isn't here yet, and why its reading can't be had.
    static func content(nowPlaying: NowPlaying?, page: StudioPage, tab: StudioTab, document: ReaderDocument?,
                        sectionID: String? = nil, problem: String? = nil) -> Content {
        if let nowPlaying { return .playing(nowPlaying) }
        guard page == .book, tab == .read, let section = document?.sectionID ?? sectionID else { return .hidden }
        guard let document else { return .ready(sectionID: section, canPlay: false, note: problem) }
        guard document.isPlayable else { return .ready(sectionID: section, canPlay: false, note: problem ?? nothingToRead) }
        return .ready(sectionID: section, canPlay: true, note: document.isLive ? notRendered : nil)
    }

    /// The Read page offers its own chapter (*Play this chapter*): the bar is taken by another one, or by a take.
    static func offersPage(_ document: ReaderDocument?, nowPlaying: NowPlaying?) -> Bool {
        guard let document, document.isPlayable, let nowPlaying else { return false }
        switch nowPlaying.kind {
        case .chapter(let sectionID), .live(let sectionID):
            return nowPlaying.bookID != document.bookID || sectionID != document.sectionID
        case .take:
            return true
        }
    }

    /// The controls that show at a width. The narrowest the window allows is 700 pt.
    struct Parts: Equatable {
        var subtitle: Bool
        var cover: Bool
        /// Back and ahead 15 s, or a sentence.
        var skips: Bool
        /// The A/B switch names its takes.
        var takeNames: Bool
        /// The width of the title's column, and the least of the one across from it.
        var side: CGFloat
    }

    static func parts(width: CGFloat) -> Parts {
        Parts(subtitle: width >= 760, cover: width >= 720, skips: width >= 680, takeNames: width >= 960,
              side: min(280, max(180, 180 + (width - 760) / 4)))
    }

    /// "Next: …" stands in the subtitle: in a file's last 20 s, and during the last piece of a chapter read live.
    static func namesNext(continues: Bool, time: Double, duration: Double, live: LiveSession?) -> Bool {
        guard continues else { return false }
        if let live { return live.isLast(live.current) }
        return duration > 0 && duration - time < 20
    }

    /// What the voice is doing while a chapter is read live.
    struct LiveLine: Equatable {
        enum State { case reading, waiting, failed }
        var text: String
        /// Without the note on rendering, where that doesn't fit.
        var brief: String
        var state: State

        init(_ brief: String, note: String = "", state: State) {
            text = brief + note
            self.brief = brief
            self.state = state
        }
    }

    /// `session` nil: asked for, not begun yet.
    static func liveLine(session: LiveSession?, isPlaying: Bool, isStarved: Bool, isOffline: Bool, voiceName: String,
                         status: StudioStatus?) -> LiveLine {
        if let failure = session?.failure {   // offline a retry can't help
            return LiveLine(isOffline ? failure : "\(failure) Press ▶ to try again.", state: .failed)
        }
        if session == nil || (isPlaying && (isStarved || session?.isWaiting == true)) {
            let waiting = LiveStatus.waiting(drama3Loaded: LiveStatus.drama3Loaded(status), llmLoaded: status?.llm.loaded ?? false)
            return LiveLine(waiting, note: renderNote(status), state: .waiting)
        }
        return LiveLine("Read live · \(voiceName)", note: renderNote(status), state: .reading)
    }

    /// What the play button shows. Read live, a piece that couldn't be read leaves the player waiting for it: once
    /// nothing sounds any more, the button offers to try again.
    static func playButton(isLoading: Bool, isPlaying: Bool, isStarved: Bool, live: LiveSession?) -> PlayButton.State {
        if isLoading { return .loading }
        if isStarved, live?.failure != nil { return .paused }
        return isPlaying ? .playing : .paused
    }

    /// " · Rendering pauses while you listen." while a render is under way.
    static func renderNote(_ status: StudioStatus?) -> String {
        LiveStatus.renderActive(status) ? " · " + LiveStatus.renderPauses : ""
    }
}

/// The player's colours: the bar's own, the Read page's theme, or plain ones elsewhere (the menu bar panel).
struct PlaybackLook {
    /// The quieter text is this much of the ink, which keeps it at 4.5:1 or more on every theme (`PlaybackBarTests`).
    static let secondaryOpacity = 0.78

    var ink = Color.primary
    /// Symbols on the ink: the play button's, the time in the scrubber's bubble.
    var cutout = Color(nsColor: .windowBackgroundColor)
    var accent = Tint.blue
    var hairline = Color(nsColor: .separatorColor)
    /// The bar's fill; it also keeps a waveform from showing through the track.
    var background = AnyShapeStyle(Color(nsColor: .windowBackgroundColor))

    var secondary: Color { ink.opacity(Self.secondaryOpacity) }

    init() {}

    /// On `.bar`. The label colour's own black and white: over a material the system fades it, `.primary` and
    /// `labelColor` alike (to 70% black in light, which left the quiet text at 4.67:1).
    init(barInDark dark: Bool) {
        ink = dark ? .white.opacity(0.9) : .black.opacity(0.85)
        background = AnyShapeStyle(.bar)
    }

    init(_ reader: ReaderLook) {
        ink = reader.ink
        cutout = reader.chrome
        accent = reader.accent
        hairline = reader.hairline
        background = AnyShapeStyle(reader.chrome)
    }
}

/// The one player, under every page of the Studio: what is playing on the left (a click goes there), the transport over
/// the scrubber in the middle, speed, A/B or the live voice, and ✕ on the right. On the Read page, before anything
/// plays, it offers the page's chapter. Nothing here reads the player's clock but the smallest views.
package struct PlaybackBar: View {
    package static let height: CGFloat = 76

    @Environment(AppState.self) private var state
    @Environment(\.colorScheme) private var appScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The time on the right is the whole length, not what is left.
    @State private var showsTotal = false

    package init() {}

    package var body: some View {
        let page = readPage
        let content = PlaybackBarModel.content(nowPlaying: state.nowPlaying, page: state.page, tab: state.tab,
                                               document: page?.document, sectionID: page?.section.id, problem: page?.problem)
        let shows = content != .hidden
        // The page above gets its height at once, so it is laid out once; only the bar slides, over its last lines.
        Color.clear
            .frame(height: shows ? Self.height : 0)
            .overlay(alignment: .bottom) {
                ZStack {
                    if shows { bar(content, page: page).transition(.move(edge: .bottom)) }
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: shows)
            }
    }

    /// The Read page showing now, and its chapter.
    private struct ReadPage {
        var book: Book
        var section: BookSection
        var document: ReaderDocument?
        var problem: String?
        var look: ReaderLook
    }

    private var readPage: ReadPage? {
        guard state.page == .book, state.tab == .read, let book = state.selectedBook,
              let section = state.readerSection(of: book) else { return nil }
        let place = state.readerPlace(bookID: book.id)
        return ReadPage(book: book, section: section, document: state.readerDocument(bookID: book.id, sectionID: section.id),
                        problem: state.readingProblems[AppState.readingKey(book.id, section.id)],
                        look: ReaderLook(theme: place.theme ?? .matching(dark: appScheme == .dark), size: place.textSize))
    }

    private func bar(_ content: PlaybackBarModel.Content, page: ReadPage?) -> some View {
        let look = page.map { PlaybackLook($0.look) } ?? PlaybackLook(barInDark: appScheme == .dark)
        return GeometryReader { geo in
            let parts = PlaybackBarModel.parts(width: geo.size.width)
            HStack(spacing: 20) {
                switch content {
                case .hidden:
                    EmptyView()
                case .playing(let now):
                    PlayingTitle(now: now, look: look, parts: parts)
                        .frame(width: parts.side, alignment: .leading)
                    middle(parts) {
                        PlayingTransport(now: now, look: look, showsSkips: parts.skips)
                    } line: {
                        if case .live = now.kind {
                            LiveProgress(look: look)
                        } else {
                            PlaybackScrubber(look: look, isLoaded: !now.isLoading, canSeek: now.canSeek, length: length(now),
                                             showsTotal: $showsTotal)
                                .id(now.kind)   // a drag ends with the audio it was in
                        }
                    }
                    PlayingControls(now: now, namesTakes: parts.takeNames)
                        .fixedSize()
                        .frame(minWidth: parts.side, alignment: .trailing)
                case .ready(_, let canPlay, let note):
                    if let page { ready(page, canPlay: canPlay, note: note, look: look, parts: parts) }
                }
            }
            .padding(.horizontal, 16)
            .frame(width: geo.size.width, height: Self.height)
        }
        .frame(height: Self.height)
        .foregroundStyle(look.ink)
        .background(look.background)
        .overlay(alignment: .top) { Rectangle().fill(look.hairline).frame(height: 1) }
        .environment(\.colorScheme, page?.look.colorScheme ?? appScheme)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Player")
    }

    /// The transport over the scrubber (or the line that stands for it).
    private func middle(_ parts: PlaybackBarModel.Parts, @ViewBuilder transport: () -> some View,
                        @ViewBuilder line: () -> some View) -> some View {
        VStack(spacing: -4) {
            transport()
            line().frame(height: PlaybackScrubber.height)
        }
        .padding(.top, 8)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func ready(_ page: ReadPage, canPlay: Bool, note: String?, look: PlaybackLook, parts: PlaybackBarModel.Parts) -> some View {
        PlaybackTitle(book: page.book.title, cover: state.covers[page.book.id], title: page.section.shortTitle,
                      subtitle: page.book.title, look: look, parts: parts)
            .accessibilityElement(children: .combine)
            .frame(width: parts.side, alignment: .leading)
        let isLive = page.document?.isLive == true
        middle(parts) {
            TransportRow(isLive: isLive, showsSkips: parts.skips) {
                ReadyPlayButton(document: page.document, canPlay: canPlay, look: look)
            }
        } line: {
            if let note {
                PlaybackNote(line: .init(note, note: isLive && canPlay ? PlaybackBarModel.renderNote(state.status) : "", state: .reading),
                             look: look)
            } else {
                PlaybackScrubber(look: look, isLoaded: false, canSeek: false, length: page.document?.audio?.durationS ?? 0,
                                 showsTotal: $showsTotal)
            }
        }
        HStack(spacing: 8) {
            SpeedMenu()
            if isLive { VoiceMenu(bookID: page.book.id) }
        }
        .fixedSize()
        .frame(minWidth: parts.side, alignment: .trailing)
    }

    /// The length to show until the player knows its own.
    private func length(_ now: NowPlaying) -> Double {
        switch now.kind {
        case .chapter(let sectionID), .live(let sectionID):
            state.book(id: now.bookID)?.sections.first { $0.id == sectionID }?.rendered?.durationS ?? 0
        case .take(let id):
            state.take(id: id)?.durationS ?? 0
        }
    }
}

// MARK: - What is playing

/// The cover, the title and a line under it.
private struct PlaybackTitle: View {
    /// The book's, on a cover made for one that has none.
    var book: String
    var cover: NSImage?
    var title: String
    var subtitle: String
    var look: PlaybackLook
    var parts: PlaybackBarModel.Parts

    var body: some View {
        HStack(spacing: 11) {
            if parts.cover { BookCover(title: book, image: cover, width: 40, aspect: 40.0 / 54.0) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                if parts.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(look.secondary)
                        .lineLimit(1)
                }
            }
            .multilineTextAlignment(.leading)
        }
    }
}

/// The title of what is playing: a click goes to it.
private struct PlayingTitle: View {
    @Environment(AppState.self) private var state
    var now: NowPlaying
    var look: PlaybackLook
    var parts: PlaybackBarModel.Parts

    var body: some View {
        Button { Task { await state.returnToPlaying() } } label: {
            NextTitle(now: now, look: look, parts: parts)
        }
        .buttonStyle(TitleActionStyle(minHeight: 54))
        .help("Go to what's playing")
    }
}

/// The title of what is playing, here and in the menu bar panel. The whole block is the target; a tint says so under the
/// pointer. It reaches past the text on every side, so the text stays in line with the margin.
struct TitleActionStyle: ButtonStyle {
    var minHeight: CGFloat

    func makeBody(configuration: Configuration) -> some View { TitleBody(minHeight: minHeight, configuration: configuration) }

    private struct TitleBody: View {
        var minHeight: CGFloat
        var configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.controlPose) private var pose

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous).inset(by: -6)
            configuration.label
                .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
                .background {
                    shape.fill(.primary.opacity(configuration.isPressed || pose.pressed ? 0.14 : hovering || pose.hovered ? 0.07 : 0))
                }
                .contentShape([.interaction, .focusEffect], shape)
                .overlay { if pose.focused { FocusRing(shape: shape) } }
                .onHover { hovering = $0 }
        }
    }
}

/// The playing title, with "Next: …" for its subtitle near the end (in the title's place when the subtitle doesn't
/// fit). It reads the player's clock, so it is a view of its own.
private struct NextTitle: View {
    @Environment(AppState.self) private var state
    var now: NowPlaying
    var look: PlaybackLook
    var parts: PlaybackBarModel.Parts

    var body: some View {
        let next = next.map { "Next: \($0)" }
        PlaybackTitle(book: state.book(id: now.bookID)?.title ?? now.title, cover: now.bookID.flatMap { state.covers[$0] },
                      title: parts.subtitle ? now.title : next ?? now.title, subtitle: next ?? now.subtitle,
                      look: look, parts: parts)
    }

    private var next: String? {
        guard !now.isLoading, let id = now.next else { return nil }
        let isLive = if case .live = now.kind { true } else { false }
        guard PlaybackBarModel.namesNext(continues: state.readerContinues, time: state.player.currentTime,
                                         duration: state.player.duration, live: isLive ? state.live : nil) else { return nil }
        return state.book(id: now.bookID)?.sections.first { $0.id == id }?.shortTitle
    }
}

// MARK: - Transport

/// Previous chapter, back, the play button, ahead, next chapter. Without actions (nothing plays) they are off.
private struct TransportRow<Play: View>: View {
    @Environment(AppState.self) private var state
    var isLive: Bool
    var showsSkips: Bool
    var canSkip = false
    var hasPrevious = false
    var hasNext = false
    /// The next chapter's title.
    var next: String?
    @ViewBuilder var play: Play

    var body: some View {
        HStack(spacing: 8) {
            button("Previous chapter", "backward.end.fill", size: 32, enabled: hasPrevious) { await state.playNeighbor(-1) }
            if showsSkips {
                button(isLive ? "Previous sentence" : "Back 15 seconds", isLive ? "backward.frame.fill" : "gobackward.15",
                       size: isLive ? 32 : 36, enabled: canSkip) { state.skip(by: -15) }
            }
            play
            if showsSkips {
                button(isLive ? "Next sentence" : "Ahead 15 seconds", isLive ? "forward.frame.fill" : "goforward.15",
                       size: isLive ? 32 : 36, enabled: canSkip) { state.skip(by: 15) }
            }
            button("Next chapter", "forward.end.fill", size: 32, help: next.map { "Next chapter: \($0)" }, enabled: hasNext) {
                await state.playNeighbor(1)
            }
        }
    }

    private func button(_ title: String, _ symbol: String, size: CGFloat, help: String? = nil, enabled: Bool,
                        action: @escaping () async -> Void) -> some View {
        Button(title, systemImage: symbol) { Task { await action() } }
            .buttonStyle(IconActionStyle(size: size))
            .disabled(!enabled)
            .help(help ?? title)
    }
}

private struct PlayingTransport: View {
    @Environment(AppState.self) private var state
    var now: NowPlaying
    var look: PlaybackLook
    var showsSkips: Bool

    var body: some View {
        let isTake = if case .take = now.kind { true } else { false }
        let isLive = if case .live = now.kind { true } else { false }
        TransportRow(isLive: isLive, showsSkips: showsSkips, canSkip: !now.isLoading,
                     // With none before it, or well into it, previous starts the chapter again.
                     hasPrevious: !isTake && (now.previous != nil || !now.isLoading), hasNext: now.next != nil,
                     next: now.next.flatMap { id in state.book(id: now.bookID)?.sections.first { $0.id == id }?.shortTitle }) {
            PlayingPlayButton(isLoading: now.isLoading, look: look)
        }
    }
}

/// Play and pause of what is loaded; while it loads, a spinner that a click cancels.
struct PlayingPlayButton: View {
    @Environment(AppState.self) private var state
    var isLoading: Bool
    var look: PlaybackLook
    var size: CGFloat = 40

    var body: some View {
        PlayButton(state: PlaybackBarModel.playButton(isLoading: isLoading, isPlaying: state.player.isPlaying,
                                                      isStarved: state.player.isStarved, live: state.live), look: look, size: size) {
            await state.togglePlayback()
        }
    }
}

/// Plays the Read page's chapter from the paragraph being read.
private struct ReadyPlayButton: View {
    @Environment(AppState.self) private var state
    var document: ReaderDocument?
    var canPlay: Bool
    var look: PlaybackLook

    var body: some View {
        PlayButton(state: .paused, look: look, help: help) { if let document { await state.playPage(document) } }
            .disabled(!canPlay)
    }

    private var help: String {
        guard canPlay else { return document == nil ? "Play" : PlaybackBarModel.nothingToRead }
        return document?.isLive == true ? "Read aloud from the paragraph you are reading" : "Play from the paragraph you are reading"
    }
}

/// The filled round button, 40 pt: the first thing one sees.
struct PlayButton: View {
    enum State { case paused, playing, loading }

    var state: State
    var look = PlaybackLook()
    var size: CGFloat = 40
    var help: String?
    var action: () async -> Void

    var body: some View {
        Button { Task { await action() } } label: {
            Label {
                Text(title)
            } icon: {
                switch state {
                case .loading: LoadingArc(color: look.cutout)
                case .playing: Image(systemName: "pause.fill")
                case .paused: Image(systemName: "play.fill").offset(x: size / 32)   // a triangle looks centred a little right
                }
            }
        }
        .buttonStyle(PlayActionStyle(size: size, cutout: look.cutout))
        .help(help ?? (state == .loading ? "Loading… Click to cancel" : title))
    }

    private var title: String {
        switch state {
        case .loading: "Cancel loading"
        case .playing: "Pause"
        case .paused: "Play"
        }
    }
}

/// A spinner in the bar's own colours (the system's draws grey on the ink, and dark on the Read page's Night theme).
struct LoadingArc: View {
    var color: Color
    var size: CGFloat = 16

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
            Circle()
                .trim(from: 0, to: 0.72)
                .stroke(color, style: StrokeStyle(lineWidth: size * 0.15, lineCap: .round))
                .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) * 400))
        }
        .frame(width: size, height: size)
    }
}
