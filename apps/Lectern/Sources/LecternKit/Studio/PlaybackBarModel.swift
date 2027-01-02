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
    /// On the page of a chapter that plays its finished file without its text's times.
    static let untimed = "Its words can't be timed: a click plays from about there"

    /// A click can play it now. Offline only stored chapters play: one that isn't downloaded has its text, but it is the
    /// Studio that would read it aloud.
    static func canPlay(_ document: ReaderDocument, isOffline: Bool) -> Bool {
        document.isPlayable && !(isOffline && document.audio == nil)
    }

    /// What plays (or loads) shows on every page; with nothing playing, the Read page's own chapter. `sectionID` and
    /// `problem`: the page's chapter while its `document` isn't here yet, and why its reading can't be had.
    static func content(nowPlaying: NowPlaying?, page: StudioPage, tab: StudioTab, document: ReaderDocument?,
                        sectionID: String? = nil, problem: String? = nil, isOffline: Bool) -> Content {
        if let nowPlaying { return .playing(nowPlaying) }
        guard page == .book, tab == .read, let section = document?.sectionID ?? sectionID else { return .hidden }
        guard let document else { return .ready(sectionID: section, canPlay: false, note: problem) }
        guard canPlay(document, isOffline: isOffline) else {
            return .ready(sectionID: section, canPlay: false,
                          note: problem ?? (document.isPlayable ? AppState.notDownloaded : nothingToRead))
        }
        return .ready(sectionID: section, canPlay: true, note: document.isLive ? notRendered : nil)
    }

    /// The Read page offers its own chapter (*Play this chapter*): the bar is taken by another one, a take or a voice's sample.
    static func offersPage(_ document: ReaderDocument?, nowPlaying: NowPlaying?, isOffline: Bool) -> Bool {
        guard let document, canPlay(document, isOffline: isOffline), let nowPlaying else { return false }
        switch nowPlaying.kind {
        case .chapter(let sectionID), .live(let sectionID):
            return nowPlaying.bookID != document.bookID || sectionID != document.sectionID
        case .take, .sample:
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

    /// "Next: …" stands in the subtitle: near a file's end (`AudioPlayer.isNearEnd`), and during the last piece of a chapter
    /// read live.
    static func namesNext(continues: Bool, isNearEnd: Bool, live: LiveSession?) -> Bool {
        continues && (live.map { $0.isLast($0.current) } ?? isNearEnd)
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
