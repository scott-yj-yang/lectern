import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// The Playback menu: each item does what the player's own button does, and is off when that is.
@Suite("Playback menu")
@MainActor
struct PlaybackMenuTests {
    private static let all = PlaybackCommand.allCases

    private func titles(_ state: AppState) -> [String] { Self.all.map { $0.title(in: state) } }
    private func enabled(_ state: AppState) -> Set<PlaybackCommand> { Set(Self.all.filter { $0.isEnabled(in: state) }) }

    /// Chapter 3 of the demo's book, playing at `time`.
    private func chapter(at time: Double = 256) async -> AppState {
        let state = PreviewData.appState(tab: .chapters)
        await state.playChapter(bookID: PreviewData.bookID, sectionID: "s05", title: "")
        state.player.seek(to: time)
        return state
    }

    /// Chapter 7, which isn't rendered, read live from its first sentence.
    private func live() async throws -> AppState {
        let state = PreviewData.appState(tab: .chapters)
        await state.loadReader(bookID: PreviewData.bookID, sectionID: "s09")
        let document = try #require(state.readerDocument(bookID: PreviewData.bookID, sectionID: "s09"))
        await state.playReader(document, segment: 2, target: .sentence(5))
        try #require(state.player.item?.isLive == true)
        return state
    }

    private func perform(_ command: PlaybackCommand, _ state: AppState) async {
        await command.perform(in: state) { Issue.record("Opened the Studio") }
    }

    // MARK: Titles and keys

    @Test func theItemsInTheirOrder() async {
        #expect(titles(await chapter()) == [
            "Pause", "Back 15 Seconds", "Ahead 15 Seconds", "Play Previous Chapter", "Play Next Chapter", "Slower", "Faster",
            "Switch A and B", "Go to What's Playing", "Stop",
        ])
        #expect(PlaybackCommand.groups.flatMap(\.self) == Self.all)
    }

    @Test func thePlayItemSaysWhatTheButtonDoes() async {
        let state = await chapter()
        state.player.pause()
        #expect(PlaybackCommand.play.title(in: state) == "Play")
        PreviewData.showLoading("s09", on: state)
        #expect(PlaybackCommand.play.title(in: state) == "Cancel Loading")
    }

    @Test func liveReadingStepsBySentence() async throws {
        let state = try await live()
        #expect(PlaybackCommand.back.title(in: state) == "Previous Sentence")
        #expect(PlaybackCommand.ahead.title(in: state) == "Next Sentence")
        let before = state.live?.current, sentence = state.live?.startSentence
        await perform(.ahead, state)
        #expect(await eventually { state.live?.current != before || state.live?.startSentence != sentence })
    }

    @Test func theKeys() {
        let option: EventModifiers = [.option, .command], control: EventModifiers = [.control, .command]
        #expect(Self.all.map(\.shortcut) == [
            KeyboardShortcut("p"), KeyboardShortcut(.leftArrow, modifiers: option), KeyboardShortcut(.rightArrow, modifiers: option),
            KeyboardShortcut(.leftArrow, modifiers: control), KeyboardShortcut(.rightArrow, modifiers: control),
            KeyboardShortcut(.downArrow, modifiers: option), KeyboardShortcut(.upArrow, modifiers: option),
            KeyboardShortcut("b"), KeyboardShortcut("l"), KeyboardShortcut("."),
        ])
    }

    // MARK: On and off

    @Test func withNothingPlayingAllIsOff() {
        #expect(enabled(PreviewData.appState(tab: .chapters)).isEmpty)
    }

    /// The compared takes are in sight on their book's Tune page, whatever plays.
    @Test func onTheTunePageOfTheComparedTakesOneCanSwitch() async {
        let state = PreviewData.appState(tab: .tune)
        #expect(enabled(state) == [.switchAB])
        state.player.showPreview(take: PreviewData.takes[0], at: 3, playing: true)
        #expect(enabled(state).contains(.switchAB))
        await state.playChapter(bookID: PreviewData.bookID, sectionID: "s05", title: "")
        #expect(enabled(state).contains(.switchAB))
    }

    @Test(arguments: ["another tab", "Library", "another book", "offline", "nothing compared"])
    func whereTheComparedTakesAreOutOfSightTheKeyDoesNothing(_ place: String) async {
        let state = PreviewData.appState(tab: .tune, remote: place == "offline")
        switch place {
        case "another tab": state.tab = .chapters
        case "Library": state.page = .library
        case "another book": state.selectedBookID = PreviewData.secondBook.id
        case "offline": state.workOffline = true
        default: state.comparison = TakeComparison()
        }
        #expect(!enabled(state).contains(.switchAB))
        state.player.showPreview(take: PreviewData.takes[0], at: 3, playing: true)   // not one of the two
        #expect(!enabled(state).contains(.switchAB))
        await state.playChapter(bookID: PreviewData.bookID, sectionID: "s05", title: "")
        #expect(!enabled(state).contains(.switchAB))
    }

    /// The player shows the switch then, on every page.
    @Test func withAComparedTakeInThePlayerOneCanSwitchAnywhere() {
        let state = PreviewData.appState(tab: .chapters)
        state.page = .library
        for take in PreviewData.takes[2...3] {
            state.player.showPreview(take: take, at: 3, playing: true)
            #expect(enabled(state).contains(.switchAB))
        }
        state.player.stop()
        #expect(!enabled(state).contains(.switchAB))
        state.pendingPlayback = PendingPlayback(item: .take(PreviewData.takes[2].id), title: "", bookID: PreviewData.bookID, autoplay: true,
                                                marksReading: false)
        #expect(enabled(state).contains(.switchAB))
    }

    @Test func onTheReadPageItsChapterCanPlay() async {
        let state = PreviewData.appState(tab: .read)
        await state.loadReader(bookID: PreviewData.bookID, sectionID: "s05")
        #expect(enabled(state) == [.play, .slower, .faster])
        await perform(.play, state)
        #expect(state.player.item == .chapter(bookID: PreviewData.bookID, sectionID: "s05") && state.player.isPlaying)
    }

    @Test func aChapterCanAllButSwitch() async {
        #expect(enabled(await chapter()) == Set(Self.all).subtracting([.switchAB]))
    }

    @Test func aTakeHasNoChapters() {
        let state = PreviewData.appState()
        state.player.showPreview(take: PreviewData.takes[2], at: 3, playing: true)
        #expect(enabled(state) == Set(Self.all).subtracting([.previous, .next]))
    }

    /// As in the bar: the chapter that loads can be left for another, stopped, or gone to.
    @Test func whileLoadingNothingSeeks() {
        let state = PreviewData.appState(tab: .chapters)
        PreviewData.showLoading("s05", on: state)
        #expect(enabled(state) == Set(Self.all).subtracting([.back, .ahead, .switchAB]))
    }

    @Test func whatHasNoBookLeftCannotBeGoneTo() async {
        let state = await chapter()
        state.books = []
        #expect(!enabled(state).contains(.showPlaying))
        #expect(enabled(state).isSuperset(of: [.play, .stop]))
    }

    /// The menu is made again when what plays changes, not ten times a second.
    @Test func theClockMovingLeavesTheMenuAlone() async {
        let state = await chapter()
        let changed = Locked(false)
        withObservationTracking {
            for command in Self.all { _ = (command.title(in: state), command.isEnabled(in: state), command.shortcut(in: state, standsAlone: true)) }
        } onChange: { changed.withLock { $0 = true } }
        state.player.seek(to: 300)
        #expect(!changed.value)
        state.player.pause()
        #expect(changed.value)
    }

    // MARK: What they do

    @Test func playPauses() async {
        let state = await chapter()
        await perform(.play, state)
        #expect(!state.player.isPlaying)
    }

    @Test func backAndAheadMoveFifteenSeconds() async {
        let state = await chapter(at: 100)
        await perform(.ahead, state)
        #expect(state.player.currentTime == 115)
        await perform(.back, state)
        await perform(.back, state)
        #expect(state.player.currentTime == 85)
    }

    @Test func theChaptersBesideTheOnePlaying() async {
        let state = await chapter(at: 100)
        await perform(.previous, state)
        #expect(state.player.currentTime == 0)
        await perform(.next, state)
        #expect(state.player.item?.chapter?.sectionID != "s05")
    }

    @Test func slowerAndFasterStepThroughTheSpeeds() async {
        let state = await chapter()
        var seen: [Float] = []
        while PlaybackCommand.faster.isEnabled(in: state), seen.count < 20 {
            await perform(.faster, state)
            seen.append(state.player.rate)
        }
        #expect(seen == [1.1, 1.25, 1.5, 1.75, 2])
        seen = []
        while PlaybackCommand.slower.isEnabled(in: state), seen.count < 20 {
            await perform(.slower, state)
            seen.append(state.player.rate)
        }
        #expect(seen == Array(AudioPlayer.rates.reversed().dropFirst()))
        state.player.rate = 1.3   // remembered from another version
        await perform(.faster, state)
        #expect(state.player.rate == 1.5)
        state.player.rate = 1.3
        await perform(.slower, state)
        #expect(state.player.rate == 1.25)
    }

    @Test func switchPlaysTheOtherTake() async {
        let state = PreviewData.appState()
        await perform(.switchAB, state)
        #expect(state.player.takeID == state.comparison.a)
        await perform(.switchAB, state)
        #expect(state.player.takeID == state.comparison.b)
    }

    /// The item is on where the compared takes show, so the key plays them, though another book's take plays.
    @Test func overAnotherBooksTakeItPlaysTheFirstOfTheTwoInSight() async {
        let state = PreviewData.appState(tab: .tune)
        var other = PreviewData.takes[0]
        (other.id, other.bookId) = ("t_other", PreviewData.secondBook.id)
        state.takes[other.bookId] = [other]
        state.player.showPreview(take: other, at: 3, playing: true)
        #expect(enabled(state).contains(.switchAB))
        await perform(.switchAB, state)
        #expect(state.player.takeID == state.comparison.a && state.player.currentTime == 0 && state.player.isPlaying)
    }

    @Test func goToOpensTheStudioAtWhatPlays() async {
        let state = await chapter()
        state.page = .library
        var opened = 0
        await PlaybackCommand.showPlaying.perform(in: state) { opened += 1 }
        #expect(opened == 1)
        #expect(state.page == .book && state.tab == .read)
    }

    @Test func stopEmptiesThePlayer() async {
        let state = await chapter()
        await perform(.stop, state)
        #expect(state.nowPlaying == nil)
    }

    // MARK: ⌘. is Cancel in a sheet

    /// A menu item takes its key even when it is off, so Stop has one only while it can stop something, and only when
    /// no sheet, popover or panel wants it.
    @Test func stopLeavesItsKeyToSheets() async {
        let state = await chapter()
        #expect(PlaybackCommand.stop.shortcut(in: state, standsAlone: true) == KeyboardShortcut("."))
        #expect(PlaybackCommand.stop.shortcut(in: state, standsAlone: false) == nil)
        #expect(PlaybackCommand.play.shortcut(in: state, standsAlone: false) == KeyboardShortcut("p"))
        state.stopPlayback()
        #expect(PlaybackCommand.stop.shortcut(in: state, standsAlone: true) == nil)
        #expect(PlaybackCommand.play.shortcut(in: state, standsAlone: true) == KeyboardShortcut("p"))
    }

    @Test func whichWindowsStandAlone() {
        let studio = CoverableWindow.make(), sheet = CoverableWindow.make(), popover = PopoverWindow()
        #expect(KeyWindow.standsAlone(nil))
        #expect(KeyWindow.standsAlone(studio))
        #expect(!KeyWindow.standsAlone(NSPanel()))
        studio.sheetOver = sheet
        #expect(!KeyWindow.standsAlone(studio))
        studio.sheetOver = nil
        sheet.parentOfSheet = studio
        #expect(!KeyWindow.standsAlone(sheet))
        #expect(!KeyWindow.standsAlone(popover))
        popover.shows = true
        studio.over = [popover]
        #expect(!KeyWindow.standsAlone(studio))
    }

    /// The toolbar's own window over the Studio's, and the keys in it: a click in its search field.
    @Test func aFullScreenWindowAndItsToolbarStandAlone() {
        let studio = CoverableWindow.make(), toolbar = CoverableWindow.make()
        toolbar.shows = true
        studio.over = [toolbar]
        toolbar.below = studio
        #expect(KeyWindow.standsAlone(studio))
        #expect(KeyWindow.standsAlone(toolbar))
    }

    @Test func itFollowsTheKeyWindow() async {
        let center = NotificationCenter()
        let studio = CoverableWindow.make(), panel = NSPanel()
        final class Key { var window: NSWindow? }
        let key = Key()
        key.window = studio
        let watch = KeyWindow(center: center) { key.window }
        #expect(watch.standsAlone)
        key.window = panel
        center.post(name: NSWindow.didBecomeKeyNotification, object: panel)
        #expect(await eventually { !watch.standsAlone })
        key.window = studio
        center.post(name: NSWindow.didBecomeKeyNotification, object: studio)
        #expect(await eventually { watch.standsAlone })
    }
}
