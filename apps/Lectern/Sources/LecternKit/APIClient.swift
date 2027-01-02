import Foundation
import os

/// Why the service (or its Tailscale front) refused a request, with the app's fixed copy for each.
/// The first three come from the service's `error.code`; the last two are the app's reading of a bare 401/403 from a remote
/// service. `remote_not_configured` is not one of them: it has three causes, so the service's own message is shown
/// (`APIClientError.notConfigured`).
public enum Refusal: String, Sendable, Equatable, CaseIterable {
    case remoteKeyRequired = "remote_key_required"
    case localOnly = "local_only"
    case browseOff = "browse_off"
    case badRemoteKey = "bad_remote_key"
    case loginNotAllowed = "login_not_allowed"

    public var message: String {
        switch self {
        case .remoteKeyRequired: return "This key is the Zotero key; paste the remote key from “lectern remote-key”."
        case .localOnly: return "Only the Studio itself can do this."
        case .browseOff: return "The Studio doesn't let other Macs browse its audiobooks. Turn on “Let other Macs browse this folder” in Settings › Library on the Studio."   // the service's own words
        case .badRemoteKey: return "The Studio didn't accept the remote key. Paste it again from “lectern remote-key --show” on the Studio."
        case .loginNotAllowed: return "Your Tailscale login isn't allowed on the Studio (allowed_tailscale_logins in its config/local.toml)."
        }
    }

    /// Codes the service sends; the two app-side cases are never read from an answer.
    static let serviceCodes: [Refusal] = [.remoteKeyRequired, .localOnly, .browseOff]
}

public enum APIClientError: Error, Equatable, LocalizedError, Sendable {
    /// The service did not answer (not running, wrong port, …).
    case unreachable(String)
    /// 401/403: the token file is missing or does not match the service.
    case unauthorized
    /// A refusal with its own fixed message (remote key, login, local-only, Browse off).
    case refused(Refusal)
    /// Any other non-2xx answer, with the service's own message.
    case http(status: Int, message: String)
    case decoding(String)
    /// 403 `remote_not_configured`: remote access is off on the Studio, in the Studio's own words (no allowed login, a
    /// request that didn't come through Serve from your own untagged device, or no remote key yet: each with its fix).
    case notConfigured(String)

    /// `notConfigured`'s copy when the Studio's answer carries no message.
    static let notConfiguredFallback = "The Studio isn't set up for remote access yet: on the Studio, run “lectern remote-key” and add your Tailscale login to allowed_tailscale_logins (docs/TAILSCALE.md)."

    public var errorDescription: String? {
        switch self {
        case .unreachable: return "The Lectern service is not running."
        case .unauthorized: return "The service rejected the API key (~/Library/Application Support/lectern/api.token)."
        case .refused(let refusal): return refusal.message
        case .http(_, let message): return message
        case .decoding(let path): return "The service's answer to \(path) wasn't understood (details in Console)."
        case .notConfigured(let message): return message
        }
    }
}

/// Sends one HTTP request. The default uses URLSession; tests inject a stub.
public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

/// Where the Bearer token comes from: the local service's api.token, or the remote key file. Read on every request.
public struct TokenProvider: Sendable {
    public let fileURL: URL
    public let isRemoteKey: Bool

    public static func apiToken(_ url: URL = APIClient.defaultTokenURL) -> TokenProvider {
        TokenProvider(fileURL: url, isRemoteKey: false)
    }
    public static func remoteKey(_ store: RemoteKeyStore = .standard) -> TokenProvider {
        TokenProvider(fileURL: store.url, isRemoteKey: true)
    }

    public func read() -> String? {
        guard let raw = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }
}

/// Talks to the Lectern service (plan: API contract). Every request carries the Bearer token
/// read from the service's token file; the token never goes into a URL (audio is downloaded with
/// the header into a temp file and then played from disk).
public actor APIClient {
    public static let defaultBaseURL = URL(string: "http://127.0.0.1:8000")!
    public static var defaultTokenURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/lectern/api.token")
    }

    public nonisolated let baseURL: URL
    public nonisolated let tokenProvider: TokenProvider
    /// The file the token is read from (api.token, or remote.key for a remote client).
    public nonisolated var tokenURL: URL { tokenProvider.fileURL }
    /// True when this client talks to another Mac with the remote key.
    public nonisolated var isRemote: Bool { tokenProvider.isRemoteKey }
    /// Where fetched audio waits to be played: in `lectern-audio` there, and what is read live in `lectern-live`.
    nonisolated let folder: URL
    private let transport: HTTPTransport

    /// `folder`: the temporary one, but for tests, which would otherwise write over each other's files and the app's.
    public init(baseURL: URL = APIClient.defaultBaseURL, token: TokenProvider, folder: URL = FileManager.default.temporaryDirectory,
                transport: HTTPTransport? = nil) {
        self.baseURL = baseURL
        self.tokenProvider = token
        self.folder = folder
        self.transport = transport ?? Self.urlSessionTransport()
    }

    public init(baseURL: URL = APIClient.defaultBaseURL, tokenURL: URL = APIClient.defaultTokenURL,
                folder: URL = FileManager.default.temporaryDirectory, transport: HTTPTransport? = nil) {
        self.init(baseURL: baseURL, token: .apiToken(tokenURL), folder: folder, transport: transport)
    }

    /// The same service, which is never asked: what a demo connects to.
    public nonisolated func cutOff() -> APIClient {
        APIClient(baseURL: baseURL, token: tokenProvider, folder: folder) { _ in throw URLError(.cannotConnectToHost) }
    }

    private static func urlSessionTransport() -> HTTPTransport {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        return { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http)
        }
    }

    // MARK: Requests

    /// The token, re-read every time so a rotated key is picked up without restarting the app.
    public nonisolated func token() -> String? { tokenProvider.read() }

    /// Absolute URL of a route (no credentials in it). Query values are percent-encoded by `URLComponents`, and `+` as
    /// well: the service reads the query as a form, where a bare `+` is a space (a file named "C++" would be lost).
    public nonisolated func url(path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.path = (components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path) + path
        components.queryItems = query.isEmpty ? nil : query
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    /// Kept for the plan's interface name: the absolute URL of an audio route. Never add the token
    /// to it; use `downloadAudio(path:)` to fetch the file.
    public nonisolated func audioURL(path: String) -> URL { url(path: path) }

    public nonisolated func request(_ method: String, _ path: String, query: [URLQueryItem] = [],
                                    body: Data? = nil, accept: String = "application/json",
                                    timeout: TimeInterval = 60) -> URLRequest {
        var req = URLRequest(url: url(path: path, query: query), timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue(accept, forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token = token() { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return req
    }

    func perform(_ request: URLRequest) async throws -> Data {
        try await performWithResponse(request).0
    }

    func performWithResponse(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data, response: HTTPURLResponse
        do {
            (data, response) = try await transport(request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw APIClientError.unreachable(error.localizedDescription)
        }
        switch response.statusCode {
        case 200..<300: return (data, response)
        case 401, 403: throw Self.authError(status: response.statusCode, data: data, remote: isRemote)
        default: throw APIClientError.http(status: response.statusCode, message: Self.message(from: data, status: response.statusCode, remote: isRemote))
        }
    }

    /// A 401/403: a code the service knows becomes its refusal (`remote_not_configured`: the service's own message);
    /// else a remote client reads a bare 401 as a refused remote key and a bare 403 as a login the Studio doesn't allow; a
    /// local client keeps `.unauthorized` (the api.token).
    static func authError(status: Int, data: Data, remote: Bool) -> APIClientError {
        if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let error = obj["error"] as? [String: Any], let code = error["code"] as? String {
            if code == "remote_not_configured" {
                let said = (error["message"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                return .notConfigured(said ?? APIClientError.notConfiguredFallback)
            }
            if let refusal = Refusal.serviceCodes.first(where: { $0.rawValue == code }) { return .refused(refusal) }
        }
        if remote { return .refused(status == 401 ? .badRemoteKey : .loginNotAllowed) }
        return .unauthorized
    }

    /// FastAPI `{"detail": "…"}` / `{"detail": [{"msg": …}]}` or the service's `{"error": {"message": …}}`. A 502, 503 or
    /// 504 without one, from another Mac, is not the service's: Tailscale Serve answers for it while it is stopped.
    static func message(from data: Data, status: Int, remote: Bool) -> String {
        if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if let detail = obj["detail"] as? String { return detail }
            if let details = obj["detail"] as? [[String: Any]] {
                let msgs = details.compactMap { $0["msg"] as? String }
                if !msgs.isEmpty { return msgs.joined(separator: "; ") }
            }
            if let error = obj["error"] as? [String: Any], let message = error["message"] as? String { return message }
            if let message = obj["message"] as? String { return message }
        }
        if remote, 502...504 ~= status { return ConnectionCopy.studioStopped }
        return HTTPURLResponse.localizedString(forStatusCode: status).capitalizedFirst
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data, _ path: String) throws -> T {
        do {
            return try StudioJSON.decode(type, from: data)
        } catch {
            // The full DecodingError goes to the unified log; the UI gets the route only.
            Self.log.error("Can't decode \(path, privacy: .public): \(String(describing: error), privacy: .public)")
            throw APIClientError.decoding(path)
        }
    }

    static let log = Logger(subsystem: "local.lectern.app", category: "api")

    private func get<T: Decodable>(_ type: T.Type, _ path: String, query: [URLQueryItem] = []) async throws -> T {
        try decode(type, try await perform(request("GET", path, query: query)), path)
    }

    private func send<T: Decodable>(_ type: T.Type, _ method: String, _ path: String,
                                    json body: some Encodable, timeout: TimeInterval = 60) async throws -> T {
        let data = try StudioJSON.encode(body)
        return try decode(type, try await perform(request(method, path, body: data, timeout: timeout)), path)
    }

    private func sendIgnoringBody(_ method: String, _ path: String, json body: some Encodable,
                                  timeout: TimeInterval = 60) async throws {
        _ = try await perform(request(method, path, body: try StudioJSON.encode(body), timeout: timeout))
    }

    // MARK: Status

    /// `/studio/status`; against a service without the Studio (0.1) it maps `/admin/status`.
    public func status() async throws -> StudioStatus {
        do {
            return try await get(StudioStatus.self, "/studio/status")
        } catch APIClientError.http(404, _) {
            let legacy = try await get(LegacyAdminStatus.self, "/admin/status")
            return StudioStatus(legacy: legacy)
        }
    }

    public func voices() async throws -> [Voice] {
        try await get(VoicesResponse.self, "/v1/audio/voices").voices
    }

    // MARK: Books

    public func books() async throws -> [Book] {
        try await get(BooksResponse.self, "/studio/books").books
    }

    public func importBook(path: String) async throws -> Book {
        try await send(Book.self, "POST", "/studio/books", json: ImportBody(path: path), timeout: 300)
    }

    /// Sends a book file to the Studio (`POST /studio/books/upload`, the raw bytes; the name travels percent-encoded
    /// in `X-Filename`). The answer is the same as an import's.
    public func uploadBook(fileURL: URL, name: String) async throws -> Book {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/&")
        var req = request("POST", "/studio/books/upload", timeout: 600)
        req.httpBody = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(name.addingPercentEncoding(withAllowedCharacters: allowed) ?? "", forHTTPHeaderField: "X-Filename")
        return try decode(Book.self, try await perform(req), "/studio/books/upload")
    }

    public func book(id: String) async throws -> Book {
        try await get(Book.self, "/studio/books/\(id)")
    }

    public func deleteBook(id: String) async throws {
        _ = try await perform(request("DELETE", "/studio/books/\(id)"))
    }

    public func setIncluded(bookID: String, _ include: [String: Bool]) async throws -> Book {
        try await send(Book.self, "PATCH", "/studio/books/\(bookID)/sections", json: IncludeBody(include: include))
    }

    public func section(bookID: String, sectionID: String) async throws -> SectionText {
        try await get(SectionText.self, "/studio/books/\(bookID)/sections/\(sectionID)")
    }

    public enum PassageMode: String, Sendable { case suggest, random }

    public func passages(bookID: String, mode: PassageMode) async throws -> [Passage] {
        try await get(PassagesResponse.self, "/studio/books/\(bookID)/passages",
                      query: [URLQueryItem(name: "mode", value: mode.rawValue)]).passages
    }

    public func coverData(bookID: String) async throws -> Data {
        try await perform(request("GET", "/studio/books/\(bookID)/cover", accept: "image/*"))
    }

    // MARK: Library (reading status, tags, Apple Books)

    public func library() async throws -> LibraryInfo {
        try await get(LibraryInfo.self, "/studio/library")
    }

    /// Sets (or, with nil, clears) an item's reading status.
    public func setStatus(_ key: String, _ status: ReadingStatus?) async throws -> LibraryItem {
        try await send(LibraryItem.self, "PATCH", "/studio/library/\(key)", json: StatusBody(status: status))
    }

    public func setTags(_ key: String, _ tags: [String]) async throws -> LibraryItem {
        try await send(LibraryItem.self, "PATCH", "/studio/library/\(key)", json: TagsBody(tags: tags))
    }

    /// One PATCH of an item's status and/or tags. `status`: `.none` leaves it, `.some(nil)` clears it. `changedAt`
    /// (when the change was made, e.g. offline): the Studio keeps a record changed later and answers `stale`.
    public func patchLibrary(_ key: String, status: ReadingStatus??, tags: [String]?, changedAt: Double?) async throws -> LibraryItem {
        try await send(LibraryItem.self, "PATCH", "/studio/library/\(key)",
                       json: LibraryPatchBody(status: status, tags: tags, changedAt: changedAt))
    }

    /// Records that the book was opened now (Library › sort by Recently Opened).
    public func markOpened(_ key: String) async throws -> LibraryItem {
        try await send(LibraryItem.self, "PATCH", "/studio/library/\(key)", json: OpenedBody(opened: true))
    }

    /// `status`: `.none` leaves each status as it is, `.some(nil)` clears it, `.some(x)` sets it.
    public func batchLibrary(keys: [String], status: ReadingStatus??, addTags: [String], removeTags: [String]) async throws -> [LibraryItem] {
        try await send(LibraryItemsResponse.self, "POST", "/studio/library/batch",
                       json: LibraryBatchBody(keys: keys, status: status, addTags: addTags, removeTags: removeTags)).items
    }

    /// Renames a tag on every item (merging into `to` where it exists); the number of items changed.
    public func renameTag(from: String, to: String) async throws -> Int {
        try await send(ChangedResponse.self, "POST", "/studio/library/tags/rename", json: TagRenameBody(from: from, to: to)).changed
    }

    public func deleteTag(_ name: String) async throws -> Int {
        try decode(ChangedResponse.self, try await perform(request("DELETE", "/studio/library/tags/\(name)")),
                   "/studio/library/tags").changed
    }

    /// Scans the Apple Books folder now (the service answers when the scan is done).
    public func scanAppleBooks() async throws {
        try await sendIgnoringBody("POST", "/studio/discovery/scan", json: Empty(), timeout: 120)
    }

    /// Imports a listed Apple Books book (opening it); the same book on a second call.
    public func importDiscovered(_ key: String) async throws -> Book {
        try await send(Book.self, "POST", "/studio/discovered/\(key)/import", json: Empty(), timeout: 300)
    }

    /// Asks the Studio's iCloud to download a listed book that is not on its disk; whether it started.
    public func requestDiscoveredDownload(_ key: String) async throws -> Bool {
        try await send(RequestedResponse.self, "POST", "/studio/discovered/\(key)/download", json: Empty()).requested
    }

    /// Removes a listed book from the library (Apple Books keeps it; scans don't bring it back).
    public func removeDiscovered(_ key: String) async throws {
        _ = try await perform(request("DELETE", "/studio/discovered/\(key)"))
    }

    /// Shows every removed listed book again; how many.
    public func unhideDiscovered() async throws -> Int {
        try await send(ShownResponse.self, "POST", "/studio/discovered/unhide", json: Empty()).shown
    }

    public func discoveredCoverData(_ key: String) async throws -> Data {
        try await perform(request("GET", "/studio/discovered/\(key)/cover", accept: "image/*"))
    }

    // MARK: Reader

    /// A chapter as the Read page plays it: its newest rendered file and the timed segments, or
    /// `rendered: false` when it has none.
    public func reading(bookID: String, sectionID: String) async throws -> SectionReading {
        try await get(SectionReading.self, "/studio/books/\(bookID)/sections/\(sectionID)/reading")
    }

    /// Queues (or returns the existing) batch job that times the words of a rendered chapter.
    public func align(bookID: String, sectionID: String) async throws -> JobSummary {
        try await send(JobSummary.self, "POST", "/studio/books/\(bookID)/sections/\(sectionID)/align", json: Empty())
    }

    /// Reads sentences [startSentence, endSentence) of a paragraph (or the spoken title, `sNN.title`)
    /// now (live reading): Drama 3 on the service's interactive lane, like OpenReader. `voice` nil:
    /// the book's voice. Long timeout: Drama 3 may have to load first (and a render's LLM unload).
    public func live(bookID: String, sectionID: String, paragraphID: String, startSentence: Int, endSentence: Int,
                     voice: String?) async throws -> LivePiece {
        try await send(LivePiece.self, "POST", "/studio/books/\(bookID)/sections/\(sectionID)/live",
                       json: LiveBody(paragraphId: paragraphID, startSentence: startSentence, endSentence: endSentence, voice: voice),
                       timeout: 300)
    }

    /// A book page or one of its EPUB resources (`/studio/books/{id}/pages/{sid}`,
    /// `/studio/books/{id}/epub/{path}`), for the Read page's Original view.
    public func bookResource(path: String) async throws -> BookResource {
        let (data, response) = try await performWithResponse(request("GET", path, accept: "*/*"))
        let mime = response.value(forHTTPHeaderField: "Content-Type")?
            .split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) }
        var location = response.value(forHTTPHeaderField: "Content-Location")
        if location == nil, let epubPath = response.value(forHTTPHeaderField: "X-Epub-Path"),
           let book = path.split(separator: "/").dropFirst(2).first {
            location = "/studio/books/\(book)/epub/\(epubPath)"
        }
        return BookResource(data: data, mimeType: mime, location: location)
    }

    // MARK: Takes

    public func createTake(bookID: String, passage: Passage, settings: StyleSettings) async throws -> JobSummary {
        try await send(JobSummary.self, "POST", "/studio/books/\(bookID)/takes", json: TakeBody(passage: passage, settings: settings))
    }

    public func takes(bookID: String) async throws -> [Take] {
        try await get(TakesResponse.self, "/studio/books/\(bookID)/takes").takes
    }

    public func take(id: String) async throws -> Take {
        try await get(Take.self, "/studio/takes/\(id)")
    }

    public func setFavorite(takeID: String, _ favorite: Bool) async throws -> Take {
        try await send(Take.self, "PATCH", "/studio/takes/\(takeID)", json: FavoriteBody(favorite: favorite))
    }

    /// Names a take; nil (or blank) gives it back its "Take N" label. Sends `{"name": … | null}`.
    public func renameTake(takeID: String, name: String?) async throws -> Take {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await send(Take.self, "PATCH", "/studio/takes/\(takeID)",
                              json: RenameBody(name: trimmed?.isEmpty == false ? trimmed : nil))
    }

    /// Removes a take and its audio; returns the deleted id (`{"deleted": "<id>"}`).
    @discardableResult
    public func deleteTake(takeID: String) async throws -> String {
        let data = try await perform(request("DELETE", "/studio/takes/\(takeID)"))
        return (try? StudioJSON.decode(DeletedTake.self, from: data))?.deleted ?? takeID
    }

    // MARK: Renders and jobs

    /// `settings: nil` with `fromTake` renders with that take's settings; `sections: nil` renders
    /// every included section (the app always sends the sections it shows as selected).
    public func startRender(bookID: String, settings: StyleSettings?, sections: [String]?, fromTake: String?) async throws -> JobSummary {
        try await send(JobSummary.self, "POST", "/studio/books/\(bookID)/renders",
                       json: RenderBody(settings: settings, sections: sections, fromTake: fromTake))
    }

    public func jobs() async throws -> [JobSummary] {
        try await get(JobsResponse.self, "/studio/jobs").jobs
    }

    public func job(id: String) async throws -> JobSummary {
        try await get(JobSummary.self, "/studio/jobs/\(id)")
    }

    public func pause(jobID: String) async throws -> JobSummary {
        try await send(JobSummary.self, "POST", "/studio/jobs/\(jobID)/pause", json: Empty())
    }

    public func resume(jobID: String) async throws -> JobSummary {
        try await send(JobSummary.self, "POST", "/studio/jobs/\(jobID)/resume", json: Empty())
    }

    public func cancel(jobID: String) async throws -> JobSummary {
        try await send(JobSummary.self, "POST", "/studio/jobs/\(jobID)/cancel", json: Empty())
    }

    // MARK: Queue

    /// Unfinished render/calibrate jobs in the order they will run, with estimates.
    public func queue() async throws -> RenderQueue {
        try await get(RenderQueue.self, "/studio/queue")
    }

    /// Puts the given unfinished jobs in this order (others keep their order after them). Never
    /// interrupts the running render; it decides what runs next.
    public func reorderQueue(jobIDs: [String]) async throws -> RenderQueue {
        try await send(RenderQueue.self, "POST", "/studio/queue/order", json: OrderBody(jobIds: jobIDs))
    }

    /// Pauses the whole queue: the running render stops after its paragraph and waits.
    public func holdQueue() async throws -> RenderQueue {
        try await send(RenderQueue.self, "POST", "/studio/queue/hold", json: Empty())
    }

    public func releaseQueue() async throws -> RenderQueue {
        try await send(RenderQueue.self, "POST", "/studio/queue/release", json: Empty())
    }

    // MARK: Palette and settings

    public func palette() async throws -> Palette {
        try await get(Palette.self, "/studio/palette")
    }

    public func prefs() async throws -> StudioPrefs {
        try await get(StudioPrefs.self, "/studio/settings")
    }

    /// Saves one setting (the service changes only the key it is sent) and answers with all of them.
    public func patchPrefs(_ change: PrefChange) async throws -> StudioPrefs {
        try await send(StudioPrefs.self, "PATCH", "/studio/settings", json: change)
    }

    // MARK: Voices

    public func voiceLibrary() async throws -> VoiceLibrary {
        try await get(VoiceLibrary.self, "/studio/voices")
    }

    /// Has the Studio make a voice's sample and keep it; it answers when the sample is ready. Long timeout: Drama 3 may
    /// have to load first. `short`: the short sentences also in the voice's own language, from a service that lists a
    /// `shortSample`; it isn't sent otherwise, an older one refuses a key it doesn't know.
    public func makeSample(voiceID: String, language: VoiceLanguage, short: Bool = false) async throws {
        try await sendIgnoringBody("POST", "/studio/voices/\(voiceID)/sample", json: SampleBody(language: language, short: short ? true : nil),
                                   timeout: 300)
    }

    /// A voice's sample in a temp file (404: not made yet).
    public func sampleAudio(voiceID: String, language: VoiceLanguage, short: Bool = false) async throws -> URL {
        try await downloadSample(path: "/studio/voices/\(voiceID)/sample", query: [URLQueryItem(name: "language", value: language.rawValue)]
                                 + (short ? [URLQueryItem(name: "short", value: "true")] : []))
    }

    public func candidateAudio(id: String) async throws -> URL {
        try await downloadSample(path: "/studio/voices/candidates/\(id)/audio")
    }

    public func keepCandidate(id: String, name: String) async throws -> StudioVoice {
        try await send(StudioVoice.self, "POST", "/studio/voices/candidates/\(id)/keep", json: VoiceNameBody(name))
    }

    public func discardCandidate(id: String) async throws {
        try await sendIgnoringBody("POST", "/studio/voices/candidates/\(id)/discard", json: Empty())
    }

    /// Undoes `discardCandidate`. Without the route the service's 404 has no words of its own.
    public func restoreCandidate(id: String) async throws {
        do { try await sendIgnoringBody("POST", "/studio/voices/candidates/\(id)/restore", json: Empty()) } catch APIClientError.http(404, "Not Found") {
            throw APIClientError.http(status: 404, message: VoiceUndo.needsUpdate)
        }
    }

    public func renameVoice(id: String, name: String) async throws {
        try await sendIgnoringBody("PATCH", "/studio/voices/\(id)", json: VoiceNameBody(name))
    }

    public func removeVoice(id: String) async throws {
        _ = try await perform(request("DELETE", "/studio/voices/\(id)"))
    }

    /// Queues a job that makes new voices (409: its model isn't installed).
    public func makeVoices(_ new: NewVoices) async throws -> JobSummary {
        try await send(JobSummary.self, "POST", "/studio/voices/make", json: new)
    }

    // MARK: Browse on Studio

    /// A folder of the Studio's audiobooks folder (`GET /studio/files`); `path` is relative to it ("" is the top) and
    /// travels as a query item.
    public func studioFiles(path: String) async throws -> StudioFolder {
        try await get(StudioFolder.self, "/studio/files", query: [URLQueryItem(name: "path", value: path)])
    }

    /// Downloads a file of the Studio's audiobooks folder (`GET /studio/files/content`, in ranges) to `destination`
    /// (0600, through `<destination>.part`), replacing what is there; returns the byte count. `progress` gets the bytes
    /// written and the file's length after each range.
    @discardableResult
    public func downloadStudioFile(path: String, to destination: URL,
                                   progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws -> Int64 {
        try await downloadFile(path: "/studio/files/content", query: [URLQueryItem(name: "path", value: path)], to: destination,
                               progress: progress)
    }

    /// Applies and persists the idle-unload time for every model (like the old menu's submenu).
    public func setIdlePolicy(seconds: Int) async throws {
        try await sendIgnoringBody("POST", "/studio/policy", json: PolicyBody(idleUnloadS: seconds))
    }

    // MARK: Models (existing admin routes)

    /// Loads Drama 3 with the default voice and runs a short synthesis.
    public func warmup() async throws {
        try await sendIgnoringBody("POST", "/admin/warmup", json: Empty(), timeout: 600)
    }

    /// Unloads every TTS model.
    public func unloadModels() async throws {
        try await sendIgnoringBody("POST", "/admin/unload", json: Empty(), timeout: 120)
    }

    // MARK: Audio

    /// Downloads `/studio/takes/{id}/audio` or a chapter's audio with the Authorization header into a temp file and returns
    /// its URL (AVPlayer then plays the local file). It is named for what it holds: AVFoundation goes by the extension.
    public func downloadAudio(path: String) async throws -> URL {
        let (data, suffix) = try await audio(path)
        try FileManager.default.createDirectory(at: audioFolder, withIntermediateDirectories: true)
        let name = path.split(separator: "/").map(String.init).filter { $0 != "studio" && $0 != "audio" }.joined(separator: "-")
        let file = audioFolder.appendingPathComponent(name.isEmpty ? UUID().uuidString : name).appendingPathExtension(suffix)
        try data.write(to: file, options: .atomic)
        return file
    }

    /// The same for a voice's sample, which goes once the player has let go of it (`AudioFiles.drop`).
    private func downloadSample(path: String, query: [URLQueryItem] = []) async throws -> URL {
        let (data, suffix) = try await audio(path, query: query)
        let file = try AudioFiles.newSample(in: audioFolder).appendingPathExtension(suffix)
        try data.write(to: file, options: .atomic)
        return file
    }

    private var audioFolder: URL { folder.appendingPathComponent("lectern-audio", isDirectory: true) }

    private func audio(_ path: String, query: [URLQueryItem] = []) async throws -> (Data, suffix: String) {
        let (data, response) = try await performWithResponse(request("GET", path, query: query, accept: "audio/*", timeout: 300))
        return (data, AudioFiles.suffix(type: response.value(forHTTPHeaderField: "Content-Type"), data: data))
    }

    /// The SSE request for `/studio/events` (used by `EventStream`).
    public nonisolated func eventsRequest() -> URLRequest {
        var req = request("GET", "/studio/events", accept: "text/event-stream", timeout: 45)
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        return req
    }
}

/// A page or EPUB resource of a book. `location`: a page's own place in the EPUB as a service
/// route (`Content-Location: /studio/books/{id}/epub/<percent-encoded path>`), which its
/// relative URLs resolve against.
public struct BookResource: Sendable, Equatable {
    public var data: Data
    public var mimeType: String?
    public var location: String?

    public init(data: Data, mimeType: String?, location: String? = nil) {
        self.data = data
        self.mimeType = mimeType
        self.location = location
    }
}

// MARK: - Request bodies

private struct Empty: Encodable {}
private struct LiveBody: Encodable { let paragraphId: String; let startSentence: Int; let endSentence: Int; let voice: String? }
private struct ImportBody: Encodable { let path: String }
private struct IncludeBody: Encodable { let include: [String: Bool] }
private struct TakeBody: Encodable { let passage: Passage; let settings: StyleSettings }
private struct FavoriteBody: Encodable { let favorite: Bool }
private struct DeletedTake: Decodable { let deleted: String }

private struct RenameBody: Encodable {
    let name: String?
    enum CodingKeys: String, CodingKey { case name }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)  // explicit null: back to "Take N"
    }
}
private struct PolicyBody: Encodable { let idleUnloadS: Int }
private struct SampleBody: Encodable {
    let language: VoiceLanguage
    let short: Bool?
}
private struct VoiceNameBody: Encodable {
    let name: String
    init(_ name: String) { self.name = name.trimmingCharacters(in: .whitespacesAndNewlines) }
}

private struct StatusBody: Encodable {
    let status: ReadingStatus?
    enum CodingKeys: String, CodingKey { case status }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(status, forKey: .status)  // explicit null: "No status"
    }
}
private struct TagsBody: Encodable { let tags: [String] }
private struct OpenedBody: Encodable { let opened: Bool }
private struct TagRenameBody: Encodable { let from: String; let to: String }
private struct ChangedResponse: Decodable { let changed: Int }
private struct ShownResponse: Decodable { let shown: Int }
private struct RequestedResponse: Decodable {
    let requested: Bool
    private enum CodingKeys: String, CodingKey { case requested }
    init(from decoder: any Decoder) throws {
        requested = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Bool.self, forKey: .requested) ?? false
    }
}
private struct LibraryItemsResponse: Decodable {
    let items: [LibraryItem]
    init(from decoder: any Decoder) throws {
        items = try decoder.container(keyedBy: CodingKeys.self).lenientList(LibraryItem.self, forKey: .items)
    }
    enum CodingKeys: String, CodingKey { case items }
}

private struct LibraryPatchBody: Encodable {
    let status: ReadingStatus??
    let tags: [String]?
    let changedAt: Double?
    enum CodingKeys: String, CodingKey { case status, tags, changedAt }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if case .some(let status) = status { try c.encode(status, forKey: .status) }  // an explicit null clears it
        if let tags { try c.encode(tags, forKey: .tags) }
        if let changedAt { try c.encode(changedAt, forKey: .changedAt) }
    }
}

private struct LibraryBatchBody: Encodable {
    let keys: [String]
    let status: ReadingStatus??
    let addTags: [String]
    let removeTags: [String]
    enum CodingKeys: String, CodingKey { case keys, status, addTags, removeTags }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(keys, forKey: .keys)
        if case .some(let status) = status { try c.encode(status, forKey: .status) }  // left out: keep each status
        try c.encode(addTags, forKey: .addTags)
        try c.encode(removeTags, forKey: .removeTags)
    }
}
private struct OrderBody: Encodable { let jobIds: [String] }

private struct RenderBody: Encodable {
    let settings: StyleSettings?
    let sections: [String]?
    let fromTake: String?

    enum CodingKeys: String, CodingKey { case settings, sections, fromTake }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(settings, forKey: .settings)  // null = the take's settings (from_take)
        try c.encode(sections, forKey: .sections)  // null = every included section
        try c.encode(fromTake, forKey: .fromTake)
    }
}
