import AVFoundation
import Foundation

/// Chapter and take audio streamed from the Studio: an `AVURLAsset` on a custom scheme whose resource loader turns
/// AVPlayer's loading requests into Range GETs (`RangeStreamer`). The key goes only in the Authorization header.
public enum StreamingAudio {
    public static let scheme = "lectern-stream"

    /// `lectern-stream://studio<path>`: the route only, with no key and no service address.
    public static func url(forPath path: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "studio"
        components.path = path.hasPrefix("/") ? path : "/" + path
        return components.url!
    }

    /// The route in a stream URL; nil for any other URL.
    public static func path(of url: URL) -> String? {
        guard url.scheme == scheme, url.host() == "studio" else { return nil }
        let path = url.path(percentEncoded: false)
        return path.isEmpty ? nil : path
    }

    /// An asset that streams `path` through `client`. The asset holds its loader weakly: keep `loader` for as long as
    /// it plays (`AudioPlayer.load(asset:retaining:…)` does). If the Studio replaces the file mid-stream (a
    /// re-render), `onChanged` is called once, on the main actor, and the stream fails.
    ///
    /// A file replaced before the stream's first request can't be seen that way (its length is the new file's from the
    /// start): `confirm` is asked once the stream knows the length, while the reads go on, whether the file is still
    /// the one the caller expects (the reader fetches the chapter's reading again). `false` counts as a change.
    @MainActor public static func asset(path: String, client: APIClient,
                                        onChanged: (@MainActor @Sendable () -> Void)? = nil,
                                        confirm: (@MainActor @Sendable () async -> Bool)? = nil) -> (asset: AVURLAsset, loader: AnyObject) {
        let asset = AVURLAsset(url: url(forPath: path))
        let loader = StreamingResourceLoader(streamer: RangeStreamer(path: path, client: client), onChanged: onChanged,
                                             confirm: confirm)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        return (asset, loader)
    }
}

/// Serves one stream's loading requests, each with its own task. Releasing the loader cancels the reads in flight.
final class StreamingResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    /// AVFoundation calls the delegate methods on this queue, so `tasks` is only touched here (and in `deinit`).
    let queue = DispatchQueue(label: "local.lectern.stream")
    private let session: StreamSession
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(streamer: RangeStreamer, onChanged: (@MainActor @Sendable () -> Void)?,
         confirm: (@MainActor @Sendable () async -> Bool)? = nil) {
        session = StreamSession(streamer: streamer, onChanged: onChanged, confirm: confirm)
    }

    /// Why the stream failed (the first error a request failed with: a refusal, a lost connection, a change); nil
    /// while none has. `AudioPlayer` reports it when the item fails: AVFoundation's own error doesn't say.
    var failure: (any Error)? { session.failure }

    deinit {
        for task in tasks.values { task.cancel() }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        let id = ObjectIdentifier(loadingRequest)
        let request = LoadingRequest(base: loadingRequest), session = session, queue = queue
        let forget: @Sendable () -> Void = { [weak self] in self?.tasks[id] = nil }
        tasks[id] = Task {
            await session.serve(request)
            // Runs after the insertion above (same serial queue), and the request stays alive until then, so `id`
            // can't name a newer request yet.
            queue.async(execute: forget)
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        tasks.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }
}

/// AVFoundation's loading request is not Sendable; each one is used only by the task that serves it.
struct LoadingRequest: @unchecked Sendable {
    let base: AVAssetResourceLoadingRequest
}

/// What one stream's loading requests share: the file's length and type, fetched once, and whether the file was seen
/// to change. Changes key on the length (`RangeStreamer.read`): a re-render, or a repackage that keeps the job id; or
/// on the caller's `confirm` (a file replaced before the first request).
private final class StreamSession: @unchecked Sendable {
    private let streamer: RangeStreamer
    private let onChanged: (@MainActor @Sendable () -> Void)?
    private let confirm: (@MainActor @Sendable () async -> Bool)?
    private let lock = NSLock()
    private var infoFetch: Task<StreamInfo, any Error>?
    /// Started by the first change: calls `onChanged` once. Every request failed by the change waits for it.
    private var changeReport: Task<Void, Never>?
    /// Started by the first length fetched: asks `confirm` once.
    private var confirmation: Task<Void, Never>?
    private var firstFailure: (any Error)?

    init(streamer: RangeStreamer, onChanged: (@MainActor @Sendable () -> Void)?,
         confirm: (@MainActor @Sendable () async -> Bool)?) {
        self.streamer = streamer
        self.onChanged = onChanged
        self.confirm = confirm
    }

    private var hasChanged: Bool { lock.withLock { changeReport != nil } }

    var failure: (any Error)? { lock.withLock { firstFailure } }

    /// Kept for `failure` unless the request was cancelled (a seek, the player let go of the stream).
    private func fail(_ request: AVAssetResourceLoadingRequest, with error: any Error) {
        guard !request.isCancelled else { return }
        if !(error is CancellationError) { lock.withLock { if firstFailure == nil { firstFailure = error } } }
        request.finishLoading(with: error)
    }

    func serve(_ box: LoadingRequest) async {
        let request = box.base
        do {
            // Once the file has changed, no request gets more bytes: they could come from the other render.
            if hasChanged { throw RangeStreamError.changed }
            let info = try await streamInfo()
            if let content = request.contentInformationRequest {
                content.contentType = info.uti
                content.contentLength = info.length
                content.isByteRangeAccessSupported = true
            }
            if let data = request.dataRequest {
                let offset = data.currentOffset   // starts at requestedOffset
                let length = data.requestsAllDataToEndOfResource
                    ? nil : Int64(data.requestedLength) - (offset - data.requestedOffset)
                try await streamer.read(offset: offset, length: length, total: info.length) { chunk in
                    guard !box.base.isCancelled, !self.hasChanged else { return false }
                    box.base.dataRequest?.respond(with: chunk)
                    return true
                }
                if hasChanged { throw RangeStreamError.changed }   // another request saw it while this one read
            }
            if !request.isCancelled { request.finishLoading() }
        } catch RangeStreamError.changed {
            await reportChange()   // before the failure, so whoever sees the stream fail already knows why
            fail(request, with: RangeStreamError.changed)
        } catch {
            fail(request, with: error)
        }
    }

    /// The first change calls `onChanged` on the main actor; later ones wait for that same call.
    private func reportChange() async {
        let report = lock.withLock {
            if let changeReport { return changeReport }
            let onChanged = self.onChanged
            let report = Task { await MainActor.run { if let onChanged { onChanged() } } }
            changeReport = report
            return report
        }
        await report.value
    }

    /// Length and type from the first request; a failed fetch is tried again by the next one.
    private func streamInfo() async throws -> StreamInfo {
        let fetch = lock.withLock {
            if let infoFetch { return infoFetch }
            let streamer = self.streamer
            let fetch = Task { try await streamer.info() }
            infoFetch = fetch
            return fetch
        }
        do {
            let info = try await fetch.value
            confirmOnce()
            return info
        } catch {
            lock.withLock { if infoFetch == fetch { infoFetch = nil } }
            throw error
        }
    }

    /// Asks `confirm` once, in the background (the reads go on); `false` is a change. The task holds the session
    /// weakly: a stream the player let go of reports nothing.
    private func confirmOnce() {
        guard let confirm else { return }
        lock.withLock {
            guard confirmation == nil else { return }
            confirmation = Task { [weak self] in
                guard await confirm() == false else { return }
                await self?.reportChange()
            }
        }
    }
}
