import SwiftUI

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
                                               document: page?.document, sectionID: page?.section.id, problem: page?.problem,
                                               isOffline: state.isOffline)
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
        let document = state.readerDocument(bookID: book.id, sectionID: section.id)
        return ReadPage(book: book, section: section, document: document,
                        problem: state.readingProblems[AppState.readingKey(book.id, section.id)] ?? document.flatMap(state.readingProblem),
                        look: ReaderLook(state.readerPlace(bookID: book.id), appScheme: appScheme))
    }

    /// One title column, transport, line and set of controls whatever plays, or before anything does: the button that
    /// starts a chapter is the one that then cancels and pauses it, and keeps the keyboard's and VoiceOver's focus.
    private func bar(_ content: PlaybackBarModel.Content, page: ReadPage?) -> some View {
        let look = page.map { PlaybackLook($0.look) } ?? PlaybackLook(barInDark: appScheme == .dark)
        let now: NowPlaying? = if case .playing(let now) = content { now } else { nil }
        let offered = state.offeredPage
        let isLive = now?.isLive ?? (page?.document?.isLive == true)
        return GeometryReader { geo in
            let parts = PlaybackBarModel.parts(width: geo.size.width)
            HStack(spacing: 20) {
                Group {
                    if let now {
                        PlayingTitle(now: now, look: look, parts: parts)
                    } else if let page {
                        PlaybackTitle(book: page.book.title, cover: state.covers[page.book.id], title: page.section.shortTitle,
                                      subtitle: page.book.title, look: look, parts: parts)
                            .accessibilityElement(children: .combine)
                    }
                }
                .frame(width: parts.side, alignment: .leading)
                VStack(spacing: -4) {
                    PlaybackTransport(now: now, offered: offered, isLive: isLive, showsSkips: parts.skips, look: look)
                    line(content, page: page, look: look).frame(height: PlaybackScrubber.height)
                }
                .padding(.top, 8)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                PlaybackControls(now: now, liveBookID: isLive ? now?.bookID ?? offered?.bookID : nil, namesTakes: parts.takeNames)
                    .fixedSize()
                    .frame(minWidth: parts.side, alignment: .trailing)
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

    /// Under the transport: the scrubber, or the words that stand for it.
    @ViewBuilder
    private func line(_ content: PlaybackBarModel.Content, page: ReadPage?, look: PlaybackLook) -> some View {
        switch content {
        case .playing(let now) where now.isLive:
            LiveProgress(look: look)
        case .ready(_, let canPlay, let note?):
            PlaybackNote(line: .init(note, note: canPlay ? PlaybackBarModel.renderNote(state.status) : "", state: .reading), look: look)
        default:
            let track = track(content, page: page)
            PlaybackScrubber(look: look, isLoaded: track.isLoaded, canSeek: track.canSeek, length: track.length, showsTotal: $showsTotal)
                .id(track.audio)   // a drag ends with the audio it was in
        }
    }

    /// What the scrubber stands for.
    private func track(_ content: PlaybackBarModel.Content,
                       page: ReadPage?) -> (audio: NowPlaying.Kind?, isLoaded: Bool, canSeek: Bool, length: Double) {
        switch content {
        case .playing(let now): (now.kind, !now.isLoading, now.canSeek, length(now))
        case .ready(let sectionID, _, _): (.chapter(sectionID: sectionID), false, false, page?.document?.audio?.durationS ?? page?.document?.untimedLength ?? 0)
        case .hidden: (nil, false, false, 0)
        }
    }

    /// The length to show until the player knows its own.
    private func length(_ now: NowPlaying) -> Double {
        switch now.kind {
        case .chapter(let sectionID), .live(let sectionID):
            state.book(id: now.bookID)?.sections.first { $0.id == sectionID }?.rendered?.durationS ?? 0
        case .take(let id):
            state.take(id: id)?.durationS ?? 0
        case .sample(let id, _):
            state.voiceLibrary?.candidates.first { $0.id == id }?.seconds ?? 0
        }
    }
}

// MARK: - What is playing

/// The cover, the title and a line under it.
private struct PlaybackTitle: View {
    /// The book's, on a cover made for one that has none; nil for a voice.
    var book: String?
    var cover: NSImage?
    var title: String
    var subtitle: String
    var look: PlaybackLook
    var parts: PlaybackBarModel.Parts

    var body: some View {
        HStack(spacing: 11) {
            if parts.cover {
                if let book { BookCover(title: book, image: cover, width: 40, aspect: 40.0 / 54.0) } else { VoiceMark(width: 40) }
            }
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

/// The title of what is playing: a click goes to it (off when its book is no longer listed). Near the end "Next: …" is
/// its subtitle (or stands in the title's place, when the subtitle doesn't fit).
private struct PlayingTitle: View {
    @Environment(AppState.self) private var state
    var now: NowPlaying
    var look: PlaybackLook
    var parts: PlaybackBarModel.Parts

    var body: some View {
        let next = state.nextNamed(now)   // it changes near the end only, not with the position
        let hint = next.map { "Next: \($0.shortTitle)" }
        Button { Task { await state.returnToPlaying() } } label: {
            PlaybackTitle(book: now.isSample ? nil : state.book(id: now.bookID)?.title ?? now.title,
                          cover: now.bookID.flatMap { state.covers[$0] },
                          title: parts.subtitle ? now.title : hint ?? now.title, subtitle: hint ?? now.subtitle,
                          look: look, parts: parts)
        }
        .buttonStyle(TitleActionStyle(minHeight: 54))
        .disabled(!state.canReturnToPlaying)
        .help(next.map { "Go to what's playing. At the end of this chapter the voice goes on into \($0.displayTitle) (Read page, ⋯ › Continue to next chapter)" }
              ?? (state.canReturnToPlaying ? "Go to what's playing" : ""))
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
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.controlPose) private var pose

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous).inset(by: -6)
            configuration.label
                .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
                .background {
                    shape.fill(.primary.opacity(configuration.isPressed || pose.pressed ? 0.14 : isEnabled && (hovering || pose.hovered) ? 0.07 : 0))
                }
                .contentShape([.interaction, .focusEffect], shape)
                .overlay { if pose.focused { FocusRing(shape: shape) } }
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Transport

/// Previous chapter, back, the play button, ahead, next chapter. Before anything plays only the play button is on.
private struct PlaybackTransport: View {
    @Environment(AppState.self) private var state
    var now: NowPlaying?
    /// The Read page's chapter, when nothing plays and it can.
    var offered: ReaderDocument?
    var isLive: Bool
    var showsSkips: Bool
    var look: PlaybackLook

    var body: some View {
        let canSkip = now?.canSkip == true
        let next = now?.next.flatMap { id in state.book(id: now?.bookID)?.sections.first { $0.id == id }?.shortTitle }
        HStack(spacing: 8) {
            button("Previous chapter", "backward.end.fill", size: 32, enabled: now?.canPlayPrevious == true) {
                await state.playNeighbor(-1)
            }
            if showsSkips {
                button(isLive ? "Previous sentence" : "Back 15 seconds", isLive ? "backward.frame.fill" : "gobackward.15",
                       size: isLive ? 32 : 36, enabled: canSkip) { state.skip(by: -15) }
            }
            PlaybackPlayButton(now: now, offered: offered, look: look)
            if showsSkips {
                button(isLive ? "Next sentence" : "Ahead 15 seconds", isLive ? "forward.frame.fill" : "goforward.15",
                       size: isLive ? 32 : 36, enabled: canSkip) { state.skip(by: 15) }
            }
            button("Next chapter", "forward.end.fill", size: 32, help: next.map { "Next chapter: \($0)" }, enabled: now?.canPlayNext == true) {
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

/// Plays and pauses what is loaded, and cancels what is loading; with nothing playing, starts the Read page's chapter
/// from the paragraph being read.
struct PlaybackPlayButton: View {
    @Environment(AppState.self) private var state
    var now: NowPlaying?
    var offered: ReaderDocument?
    var look: PlaybackLook

    var body: some View {
        PlayButton(state: state.playButton, look: look, help: help) { await state.playOrPause() }
            .disabled(now == nil && offered == nil)
    }

    private var help: String? {
        guard now == nil, let offered else { return nil }
        return offered.isLive ? "Read aloud from the paragraph you are reading" : "Play from the paragraph you are reading"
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
                // One image whatever it shows: accessibility makes the button of it, and a new one, or a second one as
                // the loading mark is under Reduce Motion, would lose VoiceOver's place.
                Image(systemName: state == .paused ? "play.fill" : "pause.fill")
                    .foregroundStyle(state == .loading ? .clear : look.cutout)
                    .offset(x: state == .paused ? size / 32 : 0)   // a triangle looks centred a little right
            }
        }
        .buttonStyle(PlayActionStyle(size: size, cutout: look.cutout))
        .help(help ?? (state == .loading ? "Loading… Click to cancel" : title))
        .overlay { if state == .loading { LoadingArc(color: look.cutout).allowsHitTesting(false).accessibilityHidden(true) } }
    }

    private var title: String {
        switch state {
        case .loading: "Cancel loading"
        case .playing: "Pause"
        case .paused: "Play"
        }
    }
}

/// A spinner in the bar's own colours (the system's draws grey on the ink, and dark on the Read page's Night theme);
/// under Reduce Motion a still hourglass.
struct LoadingArc: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlPose) private var pose
    var color: Color
    var size: CGFloat = 16

    var body: some View {
        Group {
            if reduceMotion || pose.still {
                Image(systemName: "hourglass").font(.system(size: size, weight: .semibold)).foregroundStyle(color)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    Circle()
                        .trim(from: 0, to: 0.72)
                        .stroke(color, style: StrokeStyle(lineWidth: size * 0.15, lineCap: .round))
                        .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) * 400))
                }
            }
        }
        .frame(width: size, height: size)
    }
}
