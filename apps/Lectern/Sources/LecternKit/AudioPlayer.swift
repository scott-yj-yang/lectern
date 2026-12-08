import AVFoundation
import Foundation
import Observation

/// Plays a downloaded take or chapter file (never a URL carrying the token).
@MainActor @Observable
public final class AudioPlayer {
    public enum Item: Equatable, Sendable {
        case take(String)
        case chapter(bookID: String, sectionID: String)
    }

    public private(set) var item: Item?
    public private(set) var title = ""
    public private(set) var isPlaying = false
    public private(set) var currentTime: Double = 0
    public private(set) var duration: Double = 0
    /// Peak envelope for the scrubber (takes only; empty for long chapters).
    public private(set) var waveform: [Float] = []
    public var rate: Float = 1 {
        didSet { if isPlaying { player.rate = rate } }
    }

    /// Called when an item plays to its end (the Read page goes on to the next chapter).
    @ObservationIgnored public var onFinish: (@MainActor (Item) -> Void)?

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?

    public init() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
                                                      queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
    }

    public var takeID: String? {
        if case .take(let id)? = item { return id }
        return nil
    }

    /// Set by `showPreview` (previews and `--snapshot`): a position without audio.
    @ObservationIgnored private var isPreview = false
    /// Where a seek is going until AVPlayer has got there (its clock still reports the old time
    /// for a moment, which would flash the previous word).
    @ObservationIgnored private var seekTarget: Double?

    /// The exact position from AVPlayer's clock (not the 10 Hz `currentTime`), for the word
    /// highlight, which polls it at 30 Hz while playing. Not observed: read it from a timeline.
    public func playbackTime() -> Double {
        if let seekTarget { return seekTarget }
        guard !isPreview, player.currentItem != nil else { return currentTime }
        let t = player.currentTime().seconds
        return t.isFinite ? t : currentTime
    }

    /// Previews and snapshots: pretend a take is loaded at `time` without loading audio.
    public func showPreview(take: Take, at time: Double, playing: Bool) {
        player.replaceCurrentItem(with: nil)
        isPreview = true
        item = .take(take.id)
        title = take.displayName
        duration = take.durationS ?? 0
        currentTime = time
        isPlaying = playing
        waveform = (0..<96).map { i in
            let x = Double(i)
            return Float(0.35 + 0.45 * abs(sin(x * 0.37) * cos(x * 0.11)) + 0.15 * abs(sin(x * 1.7)))
        }
    }

    /// Previews and snapshots: pretend a chapter (or any item) is loaded at `time`.
    public func showPreview(item: Item, title: String, duration: Double, at time: Double, playing: Bool) {
        player.replaceCurrentItem(with: nil)
        isPreview = true
        self.item = item
        self.title = title
        self.duration = duration
        currentTime = time
        isPlaying = playing
        waveform = []
    }

    public func load(file: URL, item: Item, title: String, startAt: Double = 0, autoplay: Bool = true,
                     waveform wantsWaveform: Bool = false) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        isPreview = false
        seekTarget = nil
        let playerItem = AVPlayerItem(url: file)
        player.replaceCurrentItem(with: playerItem)
        self.item = item
        self.title = title
        self.currentTime = startAt
        self.duration = 0
        self.waveform = []
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: playerItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didEnd() }
        }
        Task { [weak self] in
            let seconds = (try? await playerItem.asset.load(.duration))?.seconds ?? 0
            self?.duration = seconds.isFinite ? seconds : 0
        }
        if wantsWaveform {
            Task { [weak self] in
                let peaks = await Waveform.peaks(of: file)
                if self?.item == item { self?.waveform = peaks }
            }
        }
        if startAt > 0 { seek(to: startAt) }
        if autoplay { play() }
    }

    public func play() {
        guard player.currentItem != nil else { return }
        if duration > 0, currentTime >= duration - 0.05 { seek(to: 0) }
        player.playImmediately(atRate: rate)
        isPlaying = true
    }

    public func pause() {
        player.pause()
        isPlaying = false
    }

    public func togglePlay() { isPlaying ? pause() : play() }

    public func seek(to seconds: Double) {
        let t = max(0, duration > 0 ? min(seconds, duration) : seconds)
        currentTime = t
        guard player.currentItem != nil, !isPreview else { return }
        seekTarget = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                if self?.seekTarget == t { self?.seekTarget = nil }
            }
        }
        Task { [weak self] in  // never trust the clock less than this long (an item that fails to load)
            try? await Task.sleep(for: .seconds(2))
            if self?.seekTarget == t { self?.seekTarget = nil }
        }
    }

    public func stop() {
        pause()
        isPreview = false
        seekTarget = nil
        player.replaceCurrentItem(with: nil)
        item = nil
        title = ""
        currentTime = 0
        duration = 0
        waveform = []
    }

    private func tick(_ seconds: Double) {
        guard seconds.isFinite, player.currentItem != nil else { return }
        if seekTarget == nil { currentTime = seconds }  // mid-seek the clock still reads the old time
        isPlaying = player.rate != 0
    }

    private func didEnd() {
        isPlaying = false
        currentTime = duration
        if let item { onFinish?(item) }
    }
}

/// A coarse peak envelope of an audio file for the player's waveform scrubber.
public enum Waveform {
    public static func peaks(of url: URL, buckets: Int = 96) async -> [Float] {
        await Task.detached(priority: .utility) { compute(url, buckets: buckets) }.value
    }

    nonisolated static func compute(_ url: URL, buckets: Int) -> [Float] {
        guard buckets > 0, let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else { return [] }
        var peaks = [Float](repeating: 0, count: buckets)
        let perBucket = max(1, Double(file.length) / Double(buckets))
        var position: Int64 = 0
        while position < file.length {
            do { try file.read(into: buffer, frameCount: buffer.frameCapacity) } catch { break }
            let n = Int(buffer.frameLength)
            guard n > 0, let channel = buffer.floatChannelData?[0] else { break }
            for i in 0..<n {
                let b = min(buckets - 1, Int(Double(position + Int64(i)) / perBucket))
                peaks[b] = max(peaks[b], abs(channel[i]))
            }
            position += Int64(n)
        }
        let top = peaks.max() ?? 0
        return top > 0 ? peaks.map { $0 / top } : peaks
    }
}
