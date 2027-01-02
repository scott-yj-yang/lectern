import Foundation
import Observation

/// What Control Centre and the media keys are told of the player.
struct SystemNowPlaying: Equatable, Sendable {
    var title: String
    /// The book's title ("The Yosemite, take 4").
    var book: String
    /// nil: not known yet, or read live.
    var duration: Double?
    var elapsed: Double
    var rate: Double
    /// What the player's button says: loading counts as playing (a press cancels it).
    var isPlaying: Bool
    /// Playing, but the sound waits for data from the Studio: the clock stands still.
    var isWaiting = false
    var isLive = false
    var canSeek = false
    var hasPrevious = false
    var hasNext = false

    /// Whether a command can do anything now.
    func allows(_ command: SystemCommand) -> Bool {
        switch command {
        case .toggle: true
        case .play: !isPlaying
        case .pause: isPlaying
        case .previous: hasPrevious
        case .next: hasNext
        case .back, .ahead, .move: canSeek
        }
    }
}

/// What a media key, a headset or Control Centre asks for.
enum SystemCommand: Equatable, Sendable {
    case play, pause, toggle, next, previous, back, ahead, move(to: Double)
}

/// The system's centre for what is playing: `MediaCenter` in the app, a fake in tests.
@MainActor
protocol NowPlayingCenter: AnyObject {
    var onCommand: (@MainActor (SystemCommand) -> Void)? { get set }
    /// nil: nothing plays any more.
    func show(_ info: SystemNowPlaying?)
}

extension SystemNowPlaying {
    /// The player now, but for `elapsed` (0): the clock isn't observed.
    @MainActor
    init?(_ state: AppState) {
        guard let now = state.nowPlaying else { return nil }
        self.init(title: now.title, book: now.subtitle,
                  duration: now.canSeek && state.player.duration > 0 ? state.player.duration : nil, elapsed: 0,
                  rate: Double(state.player.rate), isPlaying: state.playButton != .paused,
                  isWaiting: now.canSeek && state.player.isPlaying && state.player.isStalled, isLive: now.isLive, canSeek: now.canSeek,
                  hasPrevious: now.isLive ? now.canSkip : now.canPlayPrevious, hasNext: now.isLive ? now.canSkip : now.canPlayNext)
    }
}

/// Tells the system what plays, and does what it asks. It tells it when something changes or the audio jumps, never as
/// the clock moves: between two updates the system counts the time itself.
@MainActor
public final class SystemPlayback {
    private let state: AppState
    private let center: any NowPlayingCenter
    /// What the centre was last told (without the time), and the player's `jumps` then.
    private var told: (info: SystemNowPlaying?, jumps: Int)
    /// How often it looked at the player.
    private(set) var looks = 0

    init(state: AppState, center: any NowPlayingCenter) {
        (self.state, self.center) = (state, center)
        told = (nil, state.player.jumps)
    }

    /// The app's own, with the Mac's media keys and Control Centre (`LaunchIntent.takesMediaKeys`).
    public static func ofThisMac(_ state: AppState) -> SystemPlayback { SystemPlayback(state: state, center: MediaCenter()) }

    public func start() {
        center.onCommand = { [weak self] command in Task { await self?.perform(command) } }
        look()
    }

    private func look() {
        looks += 1
        let now = withObservationTracking {
            (info: SystemNowPlaying(state), jumps: state.player.jumps)
        } onChange: { [weak self] in
            Task { @MainActor in self?.look() }
        }
        guard now.info != told.info || (now.jumps != told.jumps && now.info != nil) else { return }
        told = now
        var info = now.info
        if info?.canSeek == true { info?.elapsed = state.player.playbackTime() }
        center.show(info)
    }

    /// As the player's own buttons. Read live, previous and next are sentences.
    private func perform(_ command: SystemCommand) async {
        guard let now = SystemNowPlaying(state), now.allows(command) else { return }
        switch command {
        case .play, .pause, .toggle: await state.playOrPause()
        case .back: state.skip(by: -15)
        case .ahead: state.skip(by: 15)
        case .previous: if now.isLive { state.skip(by: -15) } else { await state.playNeighbor(-1) }
        case .next: if now.isLive { state.skip(by: 15) } else { await state.playNeighbor(1) }
        case .move(let seconds): state.player.seek(to: seconds)
        }
    }
}
