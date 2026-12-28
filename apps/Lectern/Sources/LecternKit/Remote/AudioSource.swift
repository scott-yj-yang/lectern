import Foundation

/// Where the audio a player loads comes from: a file on this Mac, a stream of Range requests to the Studio
/// (`StreamingAudio`), or a route downloaded to a temp file first. Paths are service routes, never URLs with the key.
public enum AudioSource: Equatable, Sendable {
    case file(URL)
    case stream(path: String)
    case download(path: String)
}

/// Which `AudioSource` a chapter or take plays from (spec 2026-12-09-remote-client §3).
public enum AudioSourcing {
    /// In order: a downloaded copy (`downloaded`, the offline library); remote, the chapter's route streamed (a remote
    /// client never opens `localFile`: it is a path on the Studio, even when the same path exists here); local, the
    /// rendered file when it can be read, else its route downloaded; else nothing to play.
    public static func chapter(localFile: String?, route: String?, remote: Bool, downloaded: URL? = nil,
                               isReadable: (String) -> Bool = { FileManager.default.isReadableFile(atPath: $0) }) -> AudioSource? {
        if let downloaded { return .file(downloaded) }
        if remote { return route.map { .stream(path: $0) } }
        if let localFile, isReadable(localFile) { return .file(URL(fileURLWithPath: localFile)) }
        return route.map { .download(path: $0) }
    }

    /// A take is streamed from another Mac and downloaded on this one.
    public static func take(route: String, remote: Bool) -> AudioSource {
        remote ? .stream(path: route) : .download(path: route)
    }
}

extension AppState {
    /// Loads a take or chapter into the player from `source`: a file as it is, a route downloaded first, or a stream.
    /// `waveform`: the scrubber's envelope (files only). A stream calls `onChanged` (on the main actor, once) when the
    /// Studio replaces its file mid-stream (without one, playback stops and an alert says why), and asks `confirm` once
    /// it knows the file's length whether the file is still the one expected (`StreamingAudio.asset`).
    public func play(_ source: AudioSource, item: AudioPlayer.Item, title: String, startAt: Double = 0,
                     autoplay: Bool = true, waveform: Bool = false,
                     onChanged: (@MainActor @Sendable () -> Void)? = nil,
                     confirm: (@MainActor @Sendable () async -> Bool)? = nil) async throws {
        let request = newPlaybackRequest()
        defer { finishPlayback(request) }
        try await load(source, item: item, title: title, startAt: startAt, autoplay: autoplay, waveform: waveform,
                       onChanged: onChanged, confirm: confirm, request: request)
    }

    /// `play(_:)` as part of `request`. False when a later click or a stop took over while the file came: nothing loaded.
    @discardableResult
    func load(_ source: AudioSource, item: AudioPlayer.Item, title: String, startAt: Double = 0, autoplay: Bool = true,
              waveform: Bool = false, onChanged: (@MainActor @Sendable () -> Void)? = nil,
              confirm: (@MainActor @Sendable () async -> Bool)? = nil, marksReading: Bool = true,
              request: Int) async throws -> Bool {
        /// The request's audio is about to replace what the player holds (false: it is no longer wanted).
        func takeOver() -> Bool {
            guard request == playbackRequest else { return false }
            finishPlayback(request)
            readerRender = nil   // `startReader` says which render it loaded, after this
            return true
        }
        switch source {
        case .file(let file):
            guard takeOver() else { return false }
            player.load(file: file, item: item, title: title, startAt: startAt, autoplay: autoplay, waveform: waveform)
        case .download(let path):
            if let (bookID, _) = item.chapter {
                awaitPlayback(item, title: title, bookID: bookID, autoplay: autoplay, marksReading: marksReading,
                              request: request)
            }
            let file: URL
            do { file = try await fromService { try await $0.downloadAudio(path: path) } } catch {
                guard request == playbackRequest else { return false }
                throw error
            }
            guard takeOver() else { return false }
            player.load(file: file, item: item, title: title, startAt: startAt, autoplay: autoplay, waveform: waveform)
        case .stream(let path):
            guard takeOver() else { return false }
            let changed = onChanged ?? { [weak self] in
                guard let self, self.player.item == item, self.player.source == source else { return }
                self.player.stop()
                self.report(RangeStreamError.changed)
            }
            let (asset, loader) = StreamingAudio.asset(path: path, client: client, onChanged: changed, confirm: confirm)
            player.load(asset: asset, retaining: loader, source: source, item: item, title: title, startAt: startAt,
                        autoplay: autoplay)
        }
        return true
    }

    /// The take or chapter loaded now couldn't be played, or stopped short: it is unloaded (a failed item plays nothing
    /// more, so the next Play loads it again) and `report` says why: a refused stream its refusal's copy (a rotated
    /// remote key, by code), a lost Studio the unreachable copy. A changed file is the stream's `onChanged`'s. Offline,
    /// a chapter the Read page streamed now reads from the store (its stored copy plays next).
    func playbackFailed(_ item: AudioPlayer.Item, error: any Error) {
        guard player.item == item else { return }
        if case .changed? = error as? RangeStreamError { return }
        player.stop()
        report(error)
        if isOffline, case .chapter(let bookID, let sectionID) = item, readings[Self.readingKey(bookID, sectionID)] != nil {
            showStoredReading(bookID: bookID, sectionID: sectionID)
        }
    }
}
