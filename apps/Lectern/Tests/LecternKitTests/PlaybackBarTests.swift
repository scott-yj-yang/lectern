import Foundation
import SwiftUI
import Testing
@testable import LecternKit

/// The player under every page: what it shows (`PlaybackBarModel`), what fits, the words while a chapter is read live,
/// and the scrubber's arithmetic (`PlaybackScrub`).
@Suite("Playback bar")
@MainActor
struct PlaybackBarTests {
    private static let bookID = PreviewData.bookID

    private static func now(_ kind: NowPlaying.Kind = .chapter(sectionID: "s03"), bookID: String? = bookID,
                            isLoading: Bool = false) -> NowPlaying {
        NowPlaying(kind: kind, bookID: bookID, title: "Ch. 1", subtitle: "The Yosemite", isLoading: isLoading,
                   canSeek: !isLoading)
    }

    /// Chapter 3, rendered, as the Read page shows it.
    private static var rendered: ReaderDocument {
        ReaderDocument(bookID: bookID, reading: PreviewData.reading(bookID: bookID, sectionID: "s05"))
    }

    /// Chapter 7, not rendered: read live.
    private static var live: ReaderDocument { ReaderDocument(bookID: bookID, text: PreviewData.bigTreesText, title: "Chapter 7.") }

    private static var empty: ReaderDocument {
        ReaderDocument(bookID: bookID, text: SectionText(id: "s20", title: "", paragraphs: []), title: "")
    }

    // MARK: What the bar shows

    @Test(arguments: [StudioPage.home, .rendering, .library, .book], StudioTab.allCases)
    func whatPlaysShowsOnEveryPage(_ page: StudioPage, _ tab: StudioTab) {
        for now in [Self.now(), Self.now(.take(id: "t_4")), Self.now(.live(sectionID: "s09")), Self.now(isLoading: true)] {
            #expect(PlaybackBarModel.content(nowPlaying: now, page: page, tab: tab, document: nil) == .playing(now))
        }
    }

    /// Another book plays while the Read page shows a chapter: the bar is the playing one's.
    @Test func onTheReadPageTheBarShowsWhatPlaysNotThePagesChapter() {
        let other = Self.now(.chapter(sectionID: "s02"), bookID: "b_other")
        #expect(PlaybackBarModel.content(nowPlaying: other, page: .book, tab: .read, document: Self.rendered) == .playing(other))
    }

    @Test func nothingPlayingHidesTheBarAwayFromTheReadPage() {
        for page in [StudioPage.home, .rendering, .library] {
            #expect(PlaybackBarModel.content(nowPlaying: nil, page: page, tab: .read, document: Self.rendered) == .hidden)
        }
        for tab in [StudioTab.chapters, .tune, .render] {
            #expect(PlaybackBarModel.content(nowPlaying: nil, page: .book, tab: tab, document: Self.rendered) == .hidden)
        }
    }

    @Test func onTheReadPageThePagesChapterIsReady() {
        #expect(PlaybackBarModel.content(nowPlaying: nil, page: .book, tab: .read, document: Self.rendered)
            == .ready(sectionID: "s05", canPlay: true, note: nil))
        #expect(PlaybackBarModel.content(nowPlaying: nil, page: .book, tab: .read, document: Self.live)
            == .ready(sectionID: "s09", canPlay: true, note: "Read live by Drama 3: not rendered yet"))
    }

    @Test func aChapterWithNothingToPlaySaysWhy() {
        #expect(PlaybackBarModel.content(nowPlaying: nil, page: .book, tab: .read, document: Self.empty)
            == .ready(sectionID: "s20", canPlay: false, note: "Nothing to read in this section"))
        #expect(PlaybackBarModel.content(nowPlaying: nil, page: .book, tab: .read, document: Self.empty, problem: "Not downloaded.")
            == .ready(sectionID: "s20", canPlay: false, note: "Not downloaded."))
        // A chapter that can play says nothing of it.
        #expect(PlaybackBarModel.content(nowPlaying: nil, page: .book, tab: .read, document: Self.rendered, problem: "Not downloaded.")
            == .ready(sectionID: "s05", canPlay: true, note: nil))
    }

    /// While a chapter's text loads the bar stays, with nothing to press yet; a book with no chapters has no bar.
    @Test func whileThePageLoadsTheBarStays() {
        #expect(PlaybackBarModel.content(nowPlaying: nil, page: .book, tab: .read, document: nil, sectionID: "s05")
            == .ready(sectionID: "s05", canPlay: false, note: nil))
        #expect(PlaybackBarModel.content(nowPlaying: nil, page: .book, tab: .read, document: nil, sectionID: "s05", problem: "Gone.")
            == .ready(sectionID: "s05", canPlay: false, note: "Gone."))
        #expect(PlaybackBarModel.content(nowPlaying: nil, page: .book, tab: .read, document: nil) == .hidden)
    }

    // MARK: Play this chapter

    @Test func thePageOffersItsOwnChapterOnlyWhileSomethingElsePlays() {
        #expect(!PlaybackBarModel.offersPage(Self.rendered, nowPlaying: nil))                                 // the bar does
        #expect(!PlaybackBarModel.offersPage(Self.rendered, nowPlaying: Self.now(.chapter(sectionID: "s05"))))
        #expect(!PlaybackBarModel.offersPage(Self.rendered, nowPlaying: Self.now(.live(sectionID: "s05"))))   // rendered since
        #expect(PlaybackBarModel.offersPage(Self.rendered, nowPlaying: Self.now(.chapter(sectionID: "s03"))))
        #expect(PlaybackBarModel.offersPage(Self.rendered, nowPlaying: Self.now(.chapter(sectionID: "s05"), bookID: "b_other")))
        #expect(PlaybackBarModel.offersPage(Self.live, nowPlaying: Self.now(.take(id: "t_4"))))
        #expect(!PlaybackBarModel.offersPage(Self.empty, nowPlaying: Self.now()))
        #expect(!PlaybackBarModel.offersPage(nil, nowPlaying: Self.now()))
    }

    @Test func playThisChapterPlaysThePagesChapterInsteadOfPausingTheOther() async throws {
        let state = PreviewData.appState(tab: .read)
        await state.playChapter(bookID: Self.bookID, sectionID: "s03", title: "1")
        await state.openReaderSection("s05", bookID: Self.bookID)
        let page = try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s05"))
        state.rememberReaderParagraph(page.segments[3].paragraphId, bookID: Self.bookID)
        await state.playPage(page)
        #expect(state.player.item == .chapter(bookID: Self.bookID, sectionID: "s05"))
        #expect(state.player.isPlaying)
        #expect(state.player.currentTime == page.segments[3].startS)   // from the paragraph being read
        await state.openReaderSection("s09", bookID: Self.bookID)
        await state.playPage(try #require(state.readerDocument(bookID: Self.bookID, sectionID: "s09")))
        #expect(state.player.item == .live(bookID: Self.bookID, sectionID: "s09"))
    }

    // MARK: What fits

    @Test func theSubtitleGoesFirstThenTheCoverThenTheSkips() {
        func parts(_ width: CGFloat) -> [Bool] {
            let p = PlaybackBarModel.parts(width: width)
            return [p.subtitle, p.cover, p.skips]
        }
        #expect(parts(1000) == [true, true, true])
        #expect(parts(760) == [true, true, true])
        #expect(parts(759) == [false, true, true])
        #expect(parts(700) == [false, false, true])
        #expect(parts(600) == [false, false, false])
        #expect(PlaybackBarModel.parts(width: 1000).takeNames && !PlaybackBarModel.parts(width: 760).takeNames)
    }

    @Test func theLeftColumnGrowsFrom180To280() {
        #expect(PlaybackBarModel.parts(width: 600).side == 180)
        #expect(PlaybackBarModel.parts(width: 760).side == 180)
        #expect((181..<280).contains(PlaybackBarModel.parts(width: 1000).side))
        #expect(PlaybackBarModel.parts(width: 2000).side == 280)
    }

    // MARK: "Next: …"

    @Test func theNextChapterIsNamedInTheLast20Seconds() {
        func names(_ time: Double, of duration: Double, continues: Bool = true) -> Bool {
            PlaybackBarModel.namesNext(continues: continues, time: time, duration: duration, live: nil)
        }
        #expect(names(581, of: 600))
        #expect(!names(579, of: 600))
        #expect(!names(581, of: 600, continues: false))
        #expect(!names(0, of: 0))                       // length not known yet
    }

    @Test func readLiveTheNextChapterIsNamedDuringTheLastPiece() {
        var session = Self.session
        #expect(!PlaybackBarModel.namesNext(continues: true, time: 0, duration: 4, live: session))   // 4 s: the piece's length
        session.current = session.plan.pieces.count - 1
        #expect(PlaybackBarModel.namesNext(continues: true, time: 0, duration: 400, live: session))
        #expect(!PlaybackBarModel.namesNext(continues: false, time: 0, duration: 400, live: session))
    }

    // MARK: Live

    private static var session: LiveSession {
        LiveSession(bookID: bookID, sectionID: "s09", documentID: live.id, plan: LivePlan(segments: live.segments), current: 0)
    }

    private static var idle: StudioStatus { PreviewData.idleStatus }

    private func line(_ session: LiveSession?, isPlaying: Bool = true, isStarved: Bool = false, isOffline: Bool = false,
                      status: StudioStatus? = idle) -> PlaybackBarModel.LiveLine {
        PlaybackBarModel.liveLine(session: session, isPlaying: isPlaying, isStarved: isStarved, isOffline: isOffline,
                                  voiceName: "Narrator", status: status)
    }

    @Test func readingLiveSaysWithWhichVoice() {
        var session = Self.session
        session.ready[0] = LiveAudio(sentences: [], durationS: 3, file: nil)
        #expect(line(session) == .init("Read live · Narrator", state: .reading))
        #expect(line(session, status: PreviewData.status).text == "Read live · Narrator · Rendering pauses while you listen.")
        #expect(line(session, status: PreviewData.status).brief == "Read live · Narrator")   // where that doesn't fit
    }

    @Test func waitingForAPieceSaysWhatItWaitsFor() {
        let session = Self.session
        #expect(line(session).state == .waiting)
        #expect(line(session).text == LiveStatus.waiting(drama3Loaded: LiveStatus.drama3Loaded(Self.idle), llmLoaded: Self.idle.llm.loaded))
        #expect(line(session, status: nil).text == "Loading the voice…")
        #expect(line(nil).state == .waiting)                      // asked for, nothing begun yet
        #expect(line(session, isPlaying: false).state == .reading)     // paused: it waits for you
        var ready = session
        ready.ready[0] = LiveAudio(sentences: [], durationS: 3, file: nil)
        #expect(line(ready, isStarved: true).state == .waiting)
    }

    @Test func aFailedPieceSaysWhyAndHowToTryAgain() {
        var session = Self.session
        session.failure = "Server busy."
        #expect(line(session, isStarved: true) == .init("Server busy. Press ▶ to try again.", state: .failed))
        #expect(line(session, isOffline: true) == .init("Server busy.", state: .failed))   // a retry can't help
    }

    // MARK: A/B

    /// The note says "Press ▶ to try again", so that is what the button shows once nothing sounds any more. A piece ahead
    /// that failed leaves the one playing its pause.
    @Test func thePlayButtonOffersToTryAFailedPieceAgain() {
        func shows(_ session: LiveSession?, isLoading: Bool = false, isPlaying: Bool = true, isStarved: Bool = false) -> PlayButton.State {
            PlaybackBarModel.playButton(isLoading: isLoading, isPlaying: isPlaying, isStarved: isStarved, live: session)
        }
        var failed = Self.session
        failed.failure = "Server busy."
        #expect(shows(failed, isStarved: true) == .paused)
        #expect(shows(failed) == .playing)
        #expect(shows(Self.session, isStarved: true) == .playing)   // waiting for a piece: a click pauses
        #expect(shows(nil) == .playing)
        #expect(shows(nil, isPlaying: false) == .paused)
        #expect(shows(nil, isLoading: true, isPlaying: false) == .loading)
    }

    @Test func theABSwitchShowsForATakeWithACounterpart() throws {
        let state = PreviewData.appState()
        let (a, b) = try #require(state.comparedTakes(bookID: Self.bookID))
        let lone = try #require(state.takes(for: Self.bookID).first { ![a.id, b.id].contains($0.id) })
        #expect(state.comparedPair(for: Self.now(.take(id: a.id)))?.b.id == b.id)
        state.selectedBookID = "b_other"                                                     // the playing take's book
        #expect(state.comparedPair(for: Self.now(.take(id: b.id)))?.a.id == a.id)
        #expect(state.comparedPair(for: Self.now(.take(id: lone.id))) == nil)
        #expect(state.comparedPair(for: Self.now()) == nil)
        state.comparison.remove(b.id)
        #expect(state.comparedPair(for: Self.now(.take(id: a.id))) == nil)
    }

    // MARK: Scrubber

    @Test func aStreamSeeksOnReleaseAFileWhileDragging() {
        #expect(!PlaybackScrub.seeksWhileDragging(.stream(path: "/x")))
        #expect(PlaybackScrub.seeksWhileDragging(.file(URL(fileURLWithPath: "/x.m4a"))))
        #expect(PlaybackScrub.seeksWhileDragging(.download(path: "/x")))     // plays from a temp file
    }

    @Test func aPointOnTheTrackIsATimeWithinTheAudio() {
        #expect(PlaybackScrub.time(x: 50, width: 200, duration: 100) == 25)
        #expect(PlaybackScrub.time(x: -8, width: 200, duration: 100) == 0)
        #expect(PlaybackScrub.time(x: 260, width: 200, duration: 100) == 100)
        #expect(PlaybackScrub.time(x: 5, width: 0, duration: 100) == 0)
        #expect(PlaybackScrub.fraction(time: 25, duration: 100) == 0.25)
        #expect(PlaybackScrub.fraction(time: 25, duration: 0) == 0)
        #expect(PlaybackScrub.fraction(time: 120, duration: 100) == 1)
    }

    @Test func theTimesBesideTheTrack() {
        #expect(PlaybackScrub.value(time: 62, duration: 1330) == "1:02 of 22:10")      // what VoiceOver says
        #expect(PlaybackScrub.trailing(time: 62, duration: 1330, showsTotal: false) == "−21:08")
        #expect(PlaybackScrub.trailing(time: 62, duration: 1330, showsTotal: true) == "22:10")
        #expect(PlaybackScrub.trailing(time: 0, duration: 0, showsTotal: false) == "–:––")
        #expect(PlaybackScrub.trailing(time: 0, duration: 0, showsTotal: true) == "–:––")
    }

    /// The arrow keys and VoiceOver move by a fiftieth of the audio, 5 to 30 s.
    @Test func aStepIsAFiftiethWithin5And30Seconds() {
        #expect(PlaybackScrub.step(duration: 71) == 5)
        #expect(PlaybackScrub.step(duration: 750) == 15)
        #expect(PlaybackScrub.step(duration: 4262) == 30)
    }

    /// The bubble with the time stays over the track at both ends.
    @Test func theBubbleStaysOverTheTrack() {
        #expect(PlaybackScrub.bubbleOffset(fraction: 0, width: 200, bubble: 50) == 0)
        #expect(PlaybackScrub.bubbleOffset(fraction: 0.5, width: 200, bubble: 50) == 75)
        #expect(PlaybackScrub.bubbleOffset(fraction: 1, width: 200, bubble: 50) == 150)
    }

    @Test func speedsAsText() {
        #expect(AudioPlayer.rates.map(Format.speed) == ["0.75×", "0.9×", "1×", "1.1×", "1.25×", "1.5×", "1.75×", "2×"])
    }

    // MARK: Colours

    /// Every text colour of the bar on the Read page's themes.
    @Test(arguments: ReaderTheme.allCases)
    func theBarsTextIsReadableInEveryTheme(_ theme: ReaderTheme) {
        let colors = ReaderLook(theme: theme, size: 17).colors
        #expect(contrast(colors.ink, over: colors.chrome) >= 4.5)
        #expect(contrast(colors.ink, over: colors.chrome, opacity: PlaybackLook.secondaryOpacity) >= 4.5)
        #expect(contrast(colors.chrome, over: colors.ink) >= 4.5)   // the play symbol, and the time in the bubble
    }

    private func contrast(_ text: UInt32, over background: UInt32, opacity: Double = 1) -> Double {
        func luminance(_ channel: (Int) -> Double) -> Double {
            zip([16, 8, 0], [0.2126, 0.7152, 0.0722]).reduce(0) { sum, part in
                let v = channel(part.0) / 255
                return sum + part.1 * (v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4))
            }
        }
        func value(_ color: UInt32, _ shift: Int) -> Double { Double((color >> UInt32(shift)) & 0xFF) }
        let pair = [luminance { value(text, $0) * opacity + value(background, $0) * (1 - opacity) },
                    luminance { value(background, $0) }].sorted()
        return (pair[1] + 0.05) / (pair[0] + 0.05)
    }

    // MARK: From the menu bar

    /// The panel's title opens the Studio at what is playing, not on its landing page; the next time it opens it lands
    /// as usual.
    @Test func theStudioOpensAtWhatIsPlayingWhenAskedTo() async {
        let state = PreviewData.appState(status: PreviewData.idleStatus)
        await state.playChapter(bookID: Self.bookID, sectionID: "s05", title: "3")
        state.goHome()
        await state.showPlayingInStudio {}
        state.studioOpened()
        #expect(state.page == .book && state.tab == .read)
        state.studioClosed()
        state.studioOpened()
        #expect(state.page == .home)
    }

    /// A window that comes up at once doesn't pass by Home either.
    @Test func aWindowThatOpensAtOnceSkipsItsLandingPage() async {
        let state = PreviewData.appState(status: PreviewData.idleStatus)
        await state.playChapter(bookID: Self.bookID, sectionID: "s05", title: "3")
        state.goLibrary()
        var pageOnOpening: StudioPage?
        await state.showPlayingInStudio {
            state.studioOpened()
            pageOnOpening = state.page
        }
        #expect(pageOnOpening == .library)
        #expect(state.page == .book && state.tab == .read)
    }

    /// Already open: it goes there, and a later opening lands as usual.
    @Test func anOpenStudioGoesToWhatIsPlaying() async {
        let state = PreviewData.appState(status: PreviewData.idleStatus)
        await state.playChapter(bookID: Self.bookID, sectionID: "s05", title: "3")
        state.studioOpened()
        #expect(state.page == .home)
        await state.showPlayingInStudio {}
        #expect(state.page == .book && state.tab == .read)
        state.studioClosed()
        state.studioOpened()
        #expect(state.page == .home)
    }
}
