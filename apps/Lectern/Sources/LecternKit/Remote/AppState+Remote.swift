import Foundation

/// Remote mode in `AppState` (spec 2026-12-09-remote-client §2, §6): the app on another Mac uses the Studio's service
/// over Tailscale. Everything here follows `client.isRemote` (the connection setting's client), confirmed by the
/// status's `caller` once one has come.
extension AppState {
    /// The service sees this app as another Mac: its status's `caller` says so; until a status has come (or from a
    /// service that doesn't say), the client this app was given does.
    public var isRemote: Bool {
        switch status?.caller {
        case .local?: return false
        case .remote?: return true
        default: return client.isRemote
        }
    }

    /// The Studio-only controls shown now.
    public var controls: ControlsShown { ControlsShown(remote: isRemote) }

    /// Talks to another service from now on (Settings › Connection): the old one's stream ends, everything read from
    /// it is forgotten, and the new one's stream opens.
    public func connect(client: APIClient) {
        stop()
        adopt(isPreview ? client.cutOff() : client)
        start()
    }

    /// Asks the same service again, now. What was read from it and what is typed stay, which `connect(client:)` forgets.
    func retryConnection() {
        stop()
        if workOffline { setWorkOffline(false) } else { start() }
    }

    /// Where the GPU graph's readings come from for a client: the Studio's status for a remote one (its IOKit isn't
    /// on this Mac), this Mac's IOKit otherwise.
    static func gpuSource(for client: APIClient, statusGPU: StatusGPUSource) -> any GPUUtilizationSource {
        client.isRemote ? statusGPU : IOKitGPUSource()
    }

    /// Sends a book file to the Studio (`POST /studio/books/upload`): an Apple Books folder is zipped first, off the
    /// main actor (`ditto` is waited for), and the temp folder the zip was made in is removed whether the upload
    /// worked or not. The book itself is never touched.
    func uploadBook(at url: URL) async throws -> Book {
        let file = try await Task.detached(priority: .userInitiated) { try BookUpload.file(for: url) }.value
        defer { BookUpload.discard(file, madeFor: url) }
        return try await client.uploadBook(fileURL: file, name: url.lastPathComponent)
    }
}
