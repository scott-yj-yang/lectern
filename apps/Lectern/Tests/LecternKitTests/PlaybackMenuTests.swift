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

    @Test func withNothingPlayingAllIsOffButTheComparedTakes() {
        #expect(enabled(PreviewData.appState(tab: .chapters)) == [.switchAB])
        let state = PreviewData.appState(tab: .chapters)
        state.comparison = TakeComparison()
        #expect(enabled(state).isEmpty)
    }

    @Test func onTheReadPageItsChapterCanPlay() async {
        let state = PreviewData.appState(tab: .read)
        await state.loadReader(bookID: PreviewData.bookID, sectionID: "s05")
        #expect(enabled(state) == [.play, .slower, .faster, .switchAB])
        await perform(.play, state)
        #expect(state.player.item == .chapter(bookID: PreviewData.bookID, sectionID: "s05") && state.player.isPlaying)
    }

    @Test func aChapterCanAll() async {
        #expect(enabled(await chapter()) == Set(Self.all))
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
        #expect(enabled(state) == Set(Self.all).subtracting([.back, .ahead]))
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
        state.comparison = TakeComparison()
        #expect(!PlaybackCommand.switchAB.isEnabled(in: state))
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
        let studio = CoverableWindow.make(), sheet = CoverableWindow.make(), popover = CoverableWindow.make()
        #expect(KeyWindow.standsAlone(nil))
        #expect(KeyWindow.standsAlone(studio))
        #expect(!KeyWindow.standsAlone(NSPanel()))
        studio.sheetOver = sheet
        #expect(!KeyWindow.standsAlone(studio))
        studio.sheetOver = nil
        sheet.parentOfSheet = studio
        #expect(!KeyWindow.standsAlone(sheet))
        studio.addChildWindow(popover, ordered: .above)
        #expect(!KeyWindow.standsAlone(popover))
        studio.removeChildWindow(popover)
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

/// SwiftUI fills a menu's items in as the menu opens; a key must find them as they are now.
@Suite("Menu keys")
@MainActor
struct MenuKeysTests {
    private final class Filler: NSObject, NSMenuDelegate {
        var fills = 0
        func menuNeedsUpdate(_ menu: NSMenu) { fills += 1 }
    }

    @Test func aCommandKeyBringsTheMenusUpToDate() {
        let (bar, menu, filler) = (NSMenu(), NSMenu(title: "Playback"), Filler())
        menu.delegate = filler
        let item = NSMenuItem()
        item.submenu = menu
        bar.items = [NSMenuItem(), item]
        let window = CoverableWindow.make()
        func press(_ modifiers: NSEvent.ModifierFlags) {
            NSApplication.shared.sendEvent(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 1, windowNumber: window.windowNumber, context: nil,
                characters: "p", charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35)!)
        }
        var keys: MenuKeys? = MenuKeys { bar }
        press(.command)
        #expect(filler.fills == 1)
        press([])
        #expect(filler.fills == 1)
        press([.option, .command])
        #expect(filler.fills == 2)
        _ = keys
        keys = nil
        press(.command)
        #expect(filler.fills == 2)
    }
}
