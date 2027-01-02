import MediaPlayer
import Synchronization

/// The Mac's media keys and Control Centre. Only the app itself makes one (`SystemPlayback.ofThisMac`), and it touches
/// nothing until something plays: whichever app told the system last gets the keys.
@MainActor
final class MediaCenter: NowPlayingCenter {
    var onCommand: (@MainActor (SystemCommand) -> Void)?
    private lazy var relay = CommandRelay { [weak self] in self?.onCommand?($0) }
    private var targets: [(command: MPRemoteCommand, target: Any)] = []
    /// The system's commands and what each asks for (where to, for a change of position, comes with its event).
    private lazy var commands: [(MPRemoteCommand, SystemCommand)] = {
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipForwardCommand.preferredIntervals = [15]
        return [(center.playCommand, .play), (center.pauseCommand, .pause), (center.togglePlayPauseCommand, .toggle),
                (center.previousTrackCommand, .previous), (center.nextTrackCommand, .next),
                (center.skipBackwardCommand, .back), (center.skipForwardCommand, .ahead),
                (center.changePlaybackPositionCommand, .move(to: 0))]
    }()

    func show(_ info: SystemNowPlaying?) {
        relay.info = info
        let center = MPNowPlayingInfoCenter.default()
        guard let info else {
            for (command, target) in targets { command.removeTarget(target) }
            targets = []
            for (command, _) in commands { command.isEnabled = false }
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        if targets.isEmpty { targets = commands.map { ($0, Self.target(for: $0, $1, relay)) } }
        for (command, asks) in commands { command.isEnabled = info.allows(asks) }
        center.nowPlayingInfo = Self.dictionary(info)
        center.playbackState = info.isPlaying ? .playing : .paused
    }

    /// Not on the main actor: the system calls it on a thread of its own, where a main-actor closure would trap.
    private nonisolated static func target(for command: MPRemoteCommand, _ asks: SystemCommand, _ relay: CommandRelay) -> Any {
        command.addTarget { event in
            let position = (event as? MPChangePlaybackPositionCommandEvent).map { SystemCommand.move(to: $0.positionTime) }
            return relay.receive(position ?? asks)
        }
    }

    static func dictionary(_ info: SystemNowPlaying) -> [String: Any] {
        let rate: Double = info.isPlaying && !info.isWaiting ? info.rate : 0   // else the system would count on
        var fields: [String: Any] = [
            MPMediaItemPropertyTitle: info.title,
            MPMediaItemPropertyArtist: info.book,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: info.isLive,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: info.rate,
        ]
        if let duration = info.duration {
            fields[MPMediaItemPropertyPlaybackDuration] = duration
            fields[MPNowPlayingInfoPropertyElapsedPlaybackTime] = info.elapsed
        }
        return fields
    }
}

/// Takes the system's commands on any thread: answers at once from what was last shown, and passes on to the main actor
/// what can be done.
final class CommandRelay: Sendable {
    private let shown = Mutex<SystemNowPlaying?>(nil)
    private let send: @MainActor @Sendable (SystemCommand) -> Void

    init(_ send: @escaping @MainActor @Sendable (SystemCommand) -> Void) { self.send = send }

    var info: SystemNowPlaying? {
        get { shown.withLock { $0 } }
        set { shown.withLock { $0 = newValue } }
    }

    func receive(_ command: SystemCommand) -> MPRemoteCommandHandlerStatus {
        guard let info else { return .noActionableNowPlayingItem }
        guard info.allows(command) else { return .commandFailed }
        Task { @MainActor [send] in send(command) }
        return .success
    }
}
