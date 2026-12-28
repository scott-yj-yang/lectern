import AppKit
import SwiftUI

/// The Playback menu: the player's controls by keyboard, from any page. (Go › Previous / Next Chapter turn the Read
/// page; these play.)
public struct PlaybackCommands: Commands {
    var state: AppState

    public init(state: AppState) {
        self.state = state
    }

    public var body: some Commands {
        CommandMenu("Playback") {
            ForEach(PlaybackCommand.groups, id: \.self) { group in
                if group != PlaybackCommand.groups.first { Divider() }
                ForEach(group, id: \.self) { PlaybackItem(state: state, command: $0, keyWindow: .shared) }
            }
        }
    }
}

private struct PlaybackItem: View {
    @Environment(\.openWindow) private var openWindow
    var state: AppState
    var command: PlaybackCommand
    var keyWindow: KeyWindow

    var body: some View {
        Button(command.title(in: state)) {
            Task { await command.perform(in: state) { openWindow(id: "studio") } }
        }
        .keyboardShortcut(command.shortcut(in: state, standsAlone: keyWindow.standsAlone))
        .disabled(!command.isEnabled(in: state))
    }
}

/// An item of the Playback menu. Nothing here reads the player's clock: the menu is made again when an answer changes.
@MainActor
enum PlaybackCommand: CaseIterable {
    case play, back, ahead, previous, next, slower, faster, switchAB, showPlaying, stop

    static let groups: [[PlaybackCommand]] = [
        [.play], [.back, .ahead, .previous, .next], [.slower, .faster], [.switchAB, .showPlaying], [.stop],
    ]

    func title(in state: AppState) -> String {
        switch self {
        case .play:
            switch state.playButton {
            case .paused: "Play"
            case .playing: "Pause"
            case .loading: "Cancel Loading"
            }
        case .back: readsLive(state) ? "Previous Sentence" : "Back 15 Seconds"
        case .ahead: readsLive(state) ? "Next Sentence" : "Ahead 15 Seconds"
        case .previous: "Play Previous Chapter"
        case .next: "Play Next Chapter"
        case .slower: "Slower"
        case .faster: "Faster"
        case .switchAB: "Switch A and B"
        case .showPlaying: "Go to What's Playing"
        case .stop: "Stop"
        }
    }

    private func readsLive(_ state: AppState) -> Bool { state.nowPlaying?.isLive ?? state.offeredPage?.isLive ?? false }

    var shortcut: KeyboardShortcut {
        switch self {
        case .play: KeyboardShortcut("p")
        case .back: KeyboardShortcut(.leftArrow, modifiers: [.option, .command])
        case .ahead: KeyboardShortcut(.rightArrow, modifiers: [.option, .command])
        case .previous: KeyboardShortcut(.leftArrow, modifiers: [.control, .command])
        case .next: KeyboardShortcut(.rightArrow, modifiers: [.control, .command])
        case .slower: KeyboardShortcut(.downArrow, modifiers: [.option, .command])
        case .faster: KeyboardShortcut(.upArrow, modifiers: [.option, .command])
        case .switchAB: KeyboardShortcut("b")
        case .showPlaying: KeyboardShortcut("l")
        case .stop: KeyboardShortcut(".")
        }
    }

    /// The shortcut now. A menu item takes its key even when it is off, and ⌘. is Cancel in a sheet, an alert or an open
    /// panel: Stop has it only while there is something to stop and the key window `standsAlone`.
    func shortcut(in state: AppState, standsAlone: Bool) -> KeyboardShortcut? {
        self == .stop && !(standsAlone && isEnabled(in: state)) ? nil : shortcut
    }

    func isEnabled(in state: AppState) -> Bool {
        switch self {
        case .play: state.hasSomethingToPlay
        case .back, .ahead: state.nowPlaying?.canSkip == true
        case .previous: state.nowPlaying?.canPlayPrevious == true
        case .next: state.nowPlaying?.canPlayNext == true
        case .slower: state.hasSomethingToPlay && state.player.rate(steps: -1) != nil
        case .faster: state.hasSomethingToPlay && state.player.rate(steps: 1) != nil
        case .switchAB: state.canSwitchAB
        case .showPlaying: state.nowPlaying.flatMap { state.book(id: $0.bookID) } != nil
        case .stop: state.nowPlaying != nil
        }
    }

    func perform(in state: AppState, openStudio: () -> Void) async {
        switch self {
        case .play: await state.playOrPause()
        case .back: state.skip(by: -15)
        case .ahead: state.skip(by: 15)
        case .previous: await state.playNeighbor(-1)
        case .next: await state.playNeighbor(1)
        case .slower: if let rate = state.player.rate(steps: -1) { state.player.rate = rate }
        case .faster: if let rate = state.player.rate(steps: 1) { state.player.rate = rate }
        case .switchAB: await state.toggleABSide()
        case .showPlaying: await state.showPlayingInStudio(openStudio)
        case .stop: state.stopPlayback()
        }
    }
}

/// Whether the window that gets the keys is one of its own, with nothing over it.
@MainActor @Observable
final class KeyWindow {
    static let shared = KeyWindow()

    private(set) var standsAlone = true
    @ObservationIgnored private let window: @MainActor () -> NSWindow?

    init(center: NotificationCenter = .default, _ window: @escaping @MainActor () -> NSWindow? = { NSApp.keyWindow }) {
        self.window = window
        look()
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.willBeginSheetNotification,
                     NSWindow.didEndSheetNotification] {
            // Once the change is through: a sheet that ends is still its window's while that one becomes key.
            _ = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.look() }
            }
        }
    }

    private func look() {
        let alone = Self.standsAlone(window())
        if alone != standsAlone { standsAlone = alone }
    }

    static func standsAlone(_ window: NSWindow?) -> Bool {
        guard let window else { return true }
        return window.sheetParent == nil && window.parent == nil && !(window is NSPanel) && !SpaceBar.isCovered(window)
    }
}
