import AVFoundation
import Foundation
import Observation

/// Plays a take or chapter file, a take or chapter streamed from the Studio (`StreamingAudio`; never a
/// URL carrying the token), or a chapter read live: its pieces (`LivePlan`) queued back to back as
/// they come from the service, so the next one starts without a gap (an `AVQueuePlayer` loads it ahead).
@MainActor @Observable
public final class AudioPlayer {
    public enum Item: Equatable, Sendable {
        case take(String)
        case chapter(bookID: String, sectionID: String)
        /// A chapter read live (live-reading round): `piece` says which of its pieces is playing.
        case live(bookID: String, sectionID: String)
        /// A voice reading its sample in a language, or a new voice (a candidate) reading its own. `short`: the short
        /// sentences in a voice's own language, where its sample is the recording it was made from (`StudioVoice.shortSample`).
        case sample(id: String, language: VoiceLanguage, short: Bool = false)

        public var isLive: Bool {
            if case .live = self { return true }
            return false
        }

        /// The chapter it plays (rendered or live); nil for a take or a sample.
        public var chapter: (bookID: String, sectionID: String)? {
            switch self {
            case .chapter(let bookID, let sectionID), .live(let bookID, let sectionID): return (bookID, sectionID)
            case .take, .sample: return nil
            }
        }
    }

    /// The speeds offered, one list for every kind of audio.
    public nonisolated static let rates: [Float] = [0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2]

    /// The next speed offered, slower (-1) or faster (+1); nil at the end of the list.
    func rate(steps: Int) -> Float? {
        steps < 0 ? Self.rates.last { $0 < rate } : Self.rates.first { $0 > rate }
    }

    public private(set) var item: Item?
    /// Where the loaded take or chapter plays from (nil for live pieces, previews and when stopped).
    public private(set) var source: AudioSource? {
        didSet { if case .file(let old)? = oldValue, source != oldValue { AudioFiles.drop(old) } }
    }
    public private(set) var title = ""
    public private(set) var isPlaying = false { didSet { if oldValue, !isPlaying { onPause?() } } }
    /// Play was asked for last, not a pause, and the audio hasn't come to its end. What AVPlayer says of itself comes late
    /// (`tick`), and audio that fails stops without a pause.
    @ObservationIgnored private(set) var isMeantToPlay = false
    /// When AVPlayer was last told to play.
    @ObservationIgnored var playedAt = ContinuousClock.now
    /// Meant to play, and not stopped by AVPlayer itself (as when the output device goes): what replaces this audio plays
    /// on. A rate of 0 is no stop just after Play (AVPlayer says it late), nor when the item failed (its watch is over): that
    /// one was cut off.
    var goesOn: Bool {
        guard isMeantToPlay else { return false }
        return player.rate != 0 || ranOut || failureWatch == nil || .now - playedAt < .seconds(1)
    }
    public private(set) var currentTime: Double = 0 { didSet { noticeEnd() } }
    public private(set) var duration: Double = 0 { didSet { noticeEnd() } }
    /// In the last 20 s of a file or stream. It changes only when the answer does, so a view can ask without being drawn
    /// again with the position.
    public private(set) var isNearEnd = false
    /// Counts the times the audio went somewhere else than on: loaded, moved to, let go after a drag, or going on after a
    /// wait for the stream. For whoever shows the time without watching the clock (Control Centre).
    private(set) var jumps = 0
    /// The sound waits for its data (a stream's next piece), so its clock stands still. Under a held thumb it says what was
    /// before.
    private(set) var isStalled = false
    /// Peak envelope for the scrubber (takes only; empty for long chapters).
    public private(set) var waveform: [Float] = []
    public var rate: Float = 1 {
        didSet {
            if isPlaying { player.rate = rate }
            if rate != oldValue { onRateChange?(rate) }
        }
    }
    /// The speed was changed (it is remembered).
    @ObservationIgnored public var onRateChange: (@MainActor (Float) -> Void)?

    /// Called when the audio stops, whoever stopped it and whether it can go on, while it is still loaded.
    @ObservationIgnored var onPause: (@MainActor () -> Void)?
    /// Called when an item plays to its end (the Read page goes on to the next chapter).
    @ObservationIgnored public var onFinish: (@MainActor (Item) -> Void)?
    /// Live: called when a piece has played to its end (or couldn't be played), with its index.
    @ObservationIgnored public var onPieceEnded: (@MainActor (Item, Int) -> Void)?
    /// Called once when the loaded take or chapter can't be played or stops short: a stream says why (refused, the
    /// Studio lost, the file changed), else AVFoundation's error for the item.
    @ObservationIgnored public var onFailed: (@MainActor (Item, any Error) -> Void)?

    /// Live: the piece playing (nil while none is: waiting for the next one, or not live).
    public private(set) var piece: Int?
    /// Live: everything queued has been played; the next piece hasn't come yet.
    public private(set) var isStarved = false

    /// (Tests stop it as macOS would, and read its rate.)
    @ObservationIgnored let player = AVQueuePlayer()
    /// A stream's resource loader: its asset holds it weakly, so it is kept here until `stop()` or the next load.
    @ObservationIgnored private var streamLoader: AnyObject?
    /// Watches the loaded take or chapter for a failure (until `stop()` or the next load).
    @ObservationIgnored private var failureWatch: (item: ObjectIdentifier, status: NSKeyValueObservation, failed: any NSObjectProtocol)?
    @ObservationIgnored private var timeObserver: Any?
    /// Watches for AVPlayer waiting for its audio, and going on.
    @ObservationIgnored private var waitWatch: NSKeyValueObservation?
    @ObservationIgnored private var isWaiting = false
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    /// Live: the queued pieces in order (the first is playing), with their observers.
    @ObservationIgnored private var queued: [(index: Int, item: AVPlayerItem, observers: [any NSObjectProtocol], status: NSKeyValueObservation)] = []
    /// The scrubber's thumb is held (`hold`): the end of the audio waits for its release.
    @ObservationIgnored private var isHeld = false
    /// The audio came to its end under the held thumb.
    @ObservationIgnored private(set) var ranOut = false
    /// Where an end came too early and was passed over as old news. A second one there is the end of a file cut short.
    @ObservationIgnored private var earlyEnd: Double?
    /// Previews: the live piece shown.
    @ObservationIgnored private var previewPiece: Int?

    public init() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
                                                      queue: .main) { [weak self] time in
            MainActor.assumeIsolated { if let self { self.tick(time.seconds, rate: self.player.rate) } }
        }
        waitWatch = player.observe(\.timeControlStatus) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in self?.noticeWait(status) }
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
    /// Numbers the seeks. A newer one ends the one before it at once, and that end says nothing of where the audio is.
    @ObservationIgnored private var seeks = 0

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
        clearPieces()
        player.removeAllItems()
        dropSource()
        isPreview = true
        item = .take(take.id)
        title = take.displayName
        duration = take.durationS ?? 0
        currentTime = time
        (isPlaying, isMeantToPlay) = (playing, playing)
        waveform = (0..<96).map { i in
            let x = Double(i)
            return Float(0.35 + 0.45 * abs(sin(x * 0.37) * cos(x * 0.11)) + 0.15 * abs(sin(x * 1.7)))
        }
    }

    /// Previews and snapshots: pretend a chapter (or any item) is loaded at `time`; for a live
    /// chapter, `piece` is the piece playing (nil: waiting for it).
    public func showPreview(item: Item, title: String, duration: Double, at time: Double, playing: Bool, piece: Int? = nil) {
        clearPieces()
        player.removeAllItems()
        dropSource()
        isPreview = true
        self.item = item
        self.title = title
        self.duration = duration
        currentTime = time
        (isPlaying, isMeantToPlay) = (playing, playing)
        waveform = []
        previewPiece = piece
        self.piece = piece
        isStarved = item.isLive && piece == nil
    }

    /// Plays a file on this Mac; `waveform` computes the scrubber's envelope (files only: a stream has none).
    public func load(file: URL, item: Item, title: String, startAt: Double = 0, autoplay: Bool = true,
                     waveform wantsWaveform: Bool = false) {
        load(asset: AVURLAsset(url: file), retaining: nil, source: .file(file), item: item, title: title,
             startAt: startAt, autoplay: autoplay)
        if wantsWaveform {
            Task { [weak self] in
                let peaks = await Waveform.peaks(of: file)
                // Still this file: the same take loaded again as a stream has no envelope.
                if self?.item == item, self?.source == .file(file) { self?.waveform = peaks }
            }
        }
    }

    /// Plays `asset`, keeping `loader` (a stream's resource loader, which the asset holds only weakly) until `stop()`
    /// or the next load.
    public func load(asset: AVURLAsset, retaining loader: AnyObject?, source: AudioSource, item: Item, title: String,
                     startAt: Double = 0, autoplay: Bool = true) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        clearPieces()
        isPreview = false
        seekTarget = nil
        letGo()
        let playerItem = AVPlayerItem(asset: asset)
        player.removeAllItems()
        player.actionAtItemEnd = .pause   // the queue would drop it at its end: nothing left to play again or move in
        streamLoader = loader
        self.source = source
        watchFailure(of: playerItem)
        player.insert(playerItem, after: nil)
        self.item = item
        self.title = title
        self.currentTime = startAt
        self.duration = 0
        self.waveform = []
        jumps += 1
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: playerItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didEnd() }
        }
        Task { [weak self] in
            let seconds = (try? await playerItem.asset.load(.duration))?.seconds ?? 0
            self?.duration = seconds.isFinite ? seconds : 0
        }
        if startAt > 0 { seek(to: startAt) }
        if autoplay { play() } else { pause() }
    }

    public func play() {
        if item?.isLive == true, player.currentItem == nil {
            (isPlaying, isMeantToPlay) = (true, true)   // waiting for a piece: it plays when it comes
            return
        }
        guard player.currentItem != nil else { return }
        if isAtEnd(currentTime) { seek(to: 0) }
        earlyEnd = nil
        playedAt = .now
        player.playImmediately(atRate: rate)
        (isPlaying, isMeantToPlay) = (true, true)
    }

    public func pause() {
        ranOut = false
        player.pause()
        (isPlaying, isMeantToPlay) = (false, false)
    }

    public func togglePlay() { isPlaying ? pause() : play() }

    public func seek(to seconds: Double) {
        let t = max(0, duration > 0 ? min(seconds, duration) : seconds)
        currentTime = t
        if !isHeld { jumps += 1 }
        guard player.currentItem != nil, !isPreview else { return }
        seekTarget = t
        seeks += 1
        let seek = seeks
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            // At once, not a turn later: the news of the end may be next in line, and is judged by it (`didEnd`).
            if Thread.isMainThread { MainActor.assumeIsolated { self?.seekEnded(seek) } } else { Task { @MainActor in self?.seekEnded(seek) } }
        }
        Task { [weak self] in  // never trust the clock less than this long (an item that fails to load)
            try? await Task.sleep(for: .seconds(2))
            self?.seekEnded(seek)
        }
    }

    private func seekEnded(_ seek: Int) { if seek == seeks { seekTarget = nil } }

    // MARK: The scrubber's thumb

    /// The thumb is held. Until its release the end of the audio, dragged to or played to, isn't over: the next chapter
    /// would start under the pointer.
    public func hold() { isHeld = true }

    /// The audio follows the held thumb.
    public func drag(to seconds: Double) {
        hold()
        seek(to: seconds)
        if ranOut, !isAtEnd(currentTime) { playOn() }
    }

    /// The thumb is let go: the audio goes on from there, and at the very end it is over, as when it plays out. nil: the
    /// drag was cancelled, and the audio stays where it is.
    public func release(at seconds: Double?) {
        guard isHeld else { return }
        isHeld = false
        tellWait()
        if let seconds { seek(to: seconds) } else { jumps += 1 }
        guard ranOut else { return }   // still sounding: at the very end AVPlayer says so
        if isAtEnd(currentTime) {
            ranOut = false
            didEnd()
        } else {
            playOn()
        }
    }

    /// The audio had run out under the thumb, which moved back: it sounds again.
    private func playOn() {
        ranOut = false
        playedAt = .now
        player.playImmediately(atRate: rate)
        isPlaying = true
    }

    private func letGo() {
        (isHeld, ranOut) = (false, false)
        tellWait()
    }

    private func isAtEnd(_ seconds: Double) -> Bool { duration > 0 && seconds >= duration - 0.05 }

    nonisolated static func isNearEnd(time: Double, duration: Double) -> Bool { duration > 0 && duration - time < 20 }

    private func noticeEnd() {
        let near = Self.isNearEnd(time: currentTime, duration: duration)
        if near != isNearEnd { isNearEnd = near }
    }

    public func stop() {
        pause()
        isPreview = false
        seekTarget = nil
        letGo()
        clearPieces()
        player.removeAllItems()
        dropSource()
        item = nil
        title = ""
        currentTime = 0
        duration = 0
        waveform = []
    }

    /// AVPlayer's clock, ten times a second while it plays, and its rate then.
    func tick(_ seconds: Double, rate: Float) {
        guard seconds.isFinite, player.currentItem != nil else { return }
        if seekTarget == nil { currentTime = seconds }  // mid-seek the clock still reads the old time
        // Paused while it starts, AVPlayer goes back to its rate for a moment: only what is meant to play does.
        isPlaying = isMeantToPlay && (rate != 0 || ranOut)   // run out under the thumb it goes on when the thumb moves back
        if isPlaying, rate != 0, rate != self.rate { player.rate = self.rate }   // chosen while it still said it was paused
    }

    /// The clock stood still while the audio waited, so whoever counted on is ahead of it.
    private func noticeWait(_ status: AVPlayer.TimeControlStatus) {
        if isWaiting, status == .playing, !isHeld { jumps += 1 }   // under the thumb, its release counts
        isWaiting = status == .waitingToPlayAtSpecifiedRate
        if !isHeld { tellWait() }
    }

    private func tellWait() {
        let stalls = isWaiting && player.currentItem != nil   // given a speed with nothing to play, AVPlayer waits too
        if isStalled != stalls { isStalled = stalls }
    }

    // MARK: Live pieces

    /// Starts a live chapter (or jumps in it): nothing queued yet, playing as soon as a piece comes. `playing` false: only
    /// once Play is pressed.
    public func beginLive(item: Item, title: String, playing: Bool = true) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        clearPieces()
        if !playing { player.pause() }
        player.removeAllItems()
        dropSource()
        isPreview = false
        seekTarget = nil
        letGo()
        player.actionAtItemEnd = .advance   // from piece to piece
        previewPiece = nil
        self.item = item
        self.title = title
        currentTime = 0
        duration = 0
        waveform = []
        piece = nil
        isStarved = true
        (isPlaying, isMeantToPlay) = (playing, playing)
    }

    /// The pieces queued, the playing one first.
    public var queuedPieces: [Int] { queued.map(\.index) }

    /// Queues a live piece after the others. The first one plays at once (from `startAt`) unless
    /// you paused.
    public func appendPiece(_ index: Int, file: URL, startAt: Double = 0) {
        guard item?.isLive == true, !isPreview else { return }
        let playerItem = AVPlayerItem(url: file)
        let id = ObjectIdentifier(playerItem)
        let center = NotificationCenter.default
        let ended = center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pieceEnded(id) }
        }
        let failed = center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: playerItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pieceEnded(id) }
        }
        let status = playerItem.observe(\.status) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            Task { @MainActor in self?.pieceEnded(id) }   // a piece that can't be read is skipped
        }
        let wasEmpty = queued.isEmpty
        queued.append((index, playerItem, [ended, failed], status))
        player.insert(playerItem, after: player.items().last)
        guard wasEmpty else { return }
        isStarved = false
        piece = index
        currentTime = startAt
        duration = 0
        if startAt > 0 { seek(to: startAt) }
        if isPlaying { player.playImmediately(atRate: rate) }
    }

    /// Live: the piece playing and the time in it (AVPlayer's clock, for the highlight).
    public func livePosition() -> (piece: Int, time: Double)? {
        guard item?.isLive == true else { return nil }
        if isPreview { return previewPiece.map { ($0, currentTime) } }
        guard let first = queued.first, player.currentItem === first.item else { return nil }
        return (first.index, playbackTime())
    }

    /// Tests: the playing live piece comes to its end, without waiting for AVFoundation to say so.
    func endPlayingPiece() {
        if let first = queued.first { pieceEnded(ObjectIdentifier(first.item)) }
    }

    private func pieceEnded(_ id: ObjectIdentifier) {
        guard let position = queued.firstIndex(where: { ObjectIdentifier($0.item) == id }), let item else { return }
        let ended = queued[position]
        let playerItem = ended.item
        // Pieces before it were skipped by AVQueuePlayer too (they failed): drop them as well.
        for entry in queued[...position] { forget(entry) }
        queued.removeFirst(position + 1)
        if player.items().contains(playerItem) { player.remove(playerItem) }
        seekTarget = nil
        currentTime = 0
        duration = 0
        if let next = queued.first {
            piece = next.index
            if isPlaying, player.rate == 0 { player.playImmediately(atRate: rate) }
        } else {
            piece = nil
            isStarved = true   // `isPlaying` keeps saying what you want: the next piece plays when it comes
        }
        onPieceEnded?(item, ended.index)
    }

    private func forget(_ entry: (index: Int, item: AVPlayerItem, observers: [any NSObjectProtocol], status: NSKeyValueObservation)) {
        for observer in entry.observers { NotificationCenter.default.removeObserver(observer) }
        entry.status.invalidate()
    }

    /// Forgets the loaded take or chapter's source and stops watching it; releasing a stream's loader cancels its reads.
    private func dropSource() {
        forgetFailureWatch()
        streamLoader = nil
        source = nil
    }

    /// Watches `playerItem` for a failure: its status (it can't be loaded) or a stop short of its end (a stream cut off).
    private func watchFailure(of playerItem: AVPlayerItem) {
        forgetFailureWatch()
        let id = ObjectIdentifier(playerItem)
        let status = playerItem.observe(\.status) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            let error = observed.error
            Task { @MainActor in self?.itemFailed(id, error) }
        }
        let failed = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification,
                                                            object: playerItem, queue: .main) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? any Error
            MainActor.assumeIsolated { self?.itemFailed(id, error) }
        }
        failureWatch = (id, status, failed)
    }

    private func forgetFailureWatch() {
        guard let watch = failureWatch else { return }
        watch.status.invalidate()
        NotificationCenter.default.removeObserver(watch.failed)
        failureWatch = nil
    }

    /// The item loaded now failed (once: the watch ends): the stream's own reason first.
    private func itemFailed(_ id: ObjectIdentifier, _ itemError: (any Error)?) {
        guard failureWatch?.item == id, let item else { return }
        forgetFailureWatch()
        isPlaying = false
        let error = (streamLoader as? StreamingResourceLoader)?.failure ?? itemError
            ?? NSError(domain: AVFoundationErrorDomain, code: AVError.Code.unknown.rawValue)
        onFailed?(item, error)
    }

    private func clearPieces() {
        for entry in queued { forget(entry) }
        queued = []
        piece = nil
        isStarved = false
        previewPiece = nil
    }

    func didEnd() {
        guard isMeantToPlay else { return }   // paused in its last moment: the news comes after
        let place = playbackTime()            // moved back in that moment: where to, AVPlayer's clock may not be there yet
        if place < duration - 1, earlyEnd.map({ abs(place - $0) < 0.1 }) != true {   // and when it was played again
            earlyEnd = place
            return playOn()
        }
        currentTime = duration
        if isHeld {
            ranOut = true
            return
        }
        (isPlaying, isMeantToPlay) = (false, false)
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
