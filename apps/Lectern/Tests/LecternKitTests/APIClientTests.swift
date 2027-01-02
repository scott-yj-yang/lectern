import Foundation
import Testing
@testable import LecternKit

/// Records every request and answers from a table keyed by "METHOD /path".
actor StubServer {
    struct Reply: Sendable {
        var status: Int = 200; var body: Data = Data("{}".utf8); var contentType = "application/json"
        var headers: [String: String] = [:]
        var ranged = false

        static func json(_ text: String, status: Int = 200) -> Reply { Reply(status: status, body: Data(text.utf8)) }
        /// Answered like `on(_:ranged:contentType:)`.
        static func ranged(_ bytes: Data, contentType: String) -> Reply { Reply(body: bytes, contentType: contentType, ranged: true) }
    }
    private(set) var requests: [URLRequest] = []
    private var replies: [String: Reply] = [:]
    private var sequences: [String: [Reply]] = [:]
    private var failure: URLError?
    private var hook: (@Sendable (isolated StubServer, URLRequest) -> Void)?

    /// Runs after each request is recorded and before its failure or reply is looked up, so it may change the table
    /// (`replaceRanged`, `on`) or call `failAll` for that very request.
    func onRequest(_ hook: @escaping @Sendable (isolated StubServer, URLRequest) -> Void) { self.hook = hook }

    func on(_ key: String, status: Int = 200, json: String) { set(key, Reply(status: status, body: Data(json.utf8))) }
    func on(_ key: String, status: Int = 200, fixture name: String) throws { set(key, Reply(status: status, body: try fixture(name))) }
    func on(_ key: String, bytes: Data, contentType: String, headers: [String: String] = [:]) {
        set(key, Reply(body: bytes, contentType: contentType, headers: headers))
    }
    /// A body answered with 206 slices for `Range: bytes=a-b` / `bytes=a-` (416 past the end); 200 and all of it without a Range.
    func on(_ key: String, ranged bytes: Data, contentType: String) {
        set(key, .ranged(bytes, contentType: contentType))
    }
    /// Answers in turn: the n-th call to `key` (counted by `calls(key)`, so register it before the calls it answers) gets
    /// `sequence[n]`, and the last one repeats. A sequence wins over the table; registering anything else for `key`
    /// clears it.
    func on(_ key: String, sequence: [Reply]) {
        precondition(!sequence.isEmpty, "a sequence needs a reply")
        sequences[key] = sequence
    }

    private func set(_ key: String, _ reply: Reply) {
        replies[key] = reply
        sequences[key] = nil
    }
    /// Swaps the body of a ranged reply, as when a chapter is re-rendered in place.
    func replaceRanged(_ key: String, bytes: Data) { replies[key]?.body = bytes }
    /// The requests recorded so far for `"METHOD /path"`.
    func calls(_ key: String) -> Int { requests.filter { Self.key(of: $0) == key }.count }
    func failAll(_ error: URLError) { failure = error }
    /// The service is back after `failAll`.
    func recover() { failure = nil }

    static func key(of request: URLRequest) -> String { "\(request.httpMethod ?? "GET") \(request.url?.path ?? "")" }

    private func rangedAnswer(_ reply: Reply, for request: URLRequest) -> (Data, HTTPURLResponse) {
        let total = reply.body.count
        func make(_ status: Int, _ body: Data, _ extra: [String: String]) -> (Data, HTTPURLResponse) {
            let headers = extra.merging(["Content-Type": reply.contentType, "Accept-Ranges": "bytes"]) { a, _ in a }
            return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
        }
        guard let header = request.value(forHTTPHeaderField: "Range"), header.hasPrefix("bytes=") else { return make(200, reply.body, [:]) }
        let parts = header.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let start = Int(parts[0]), start < total else { return make(416, Data(), ["Content-Range": "bytes */\(total)"]) }
        let end = min(Int(parts[1]) ?? (total - 1), total - 1)
        return make(206, reply.body.subdata(in: start..<(end + 1)), ["Content-Range": "bytes \(start)-\(end)/\(total)"])
    }

    func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        hook?(self, request)
        if let failure { throw failure }
        let key = Self.key(of: request)
        let reply = sequences[key].map { $0[min(calls(key) - 1, $0.count - 1)] }
            ?? replies[key] ?? Reply(status: 404, body: Data(#"{"detail":"Not Found"}"#.utf8))
        if reply.ranged { return rangedAnswer(reply, for: request) }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: reply.headers.merging(["Content-Type": reply.contentType]) { a, _ in a })!
        return (reply.body, response)
    }

    var last: URLRequest? { requests.last }
}

private func tokenFile(_ contents: String?) throws -> URL {
    let url = tempDir().appendingPathComponent("api.token")
    if let contents { try contents.write(to: url, atomically: true, encoding: .utf8) }
    return url
}

private func client(_ server: StubServer, token: String? = "secret-123\n") throws -> APIClient {
    APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: try tokenFile(token),
              transport: { request in try await server.handle(request) })
}

@Suite("API client")
struct APIClientTests {

    @Test func sendsBearerTokenFromTheTokenFile() async throws {
        let server = StubServer()
        try await server.on("GET /studio/status", fixture: "status")
        let status = try await client(server).status()
        #expect(status.job?.id == "j_20261204_0941_ab12")
        let req = try #require(await server.last)
        #expect(req.url?.absoluteString == "http://127.0.0.1:8000/studio/status")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer secret-123")
        #expect(req.url?.query == nil)
    }

    @Test func defaultsMatchTheService() {
        #expect(APIClient.defaultBaseURL.absoluteString == "http://127.0.0.1:8000")
        #expect(APIClient.defaultTokenURL.path.hasSuffix("Library/Application Support/lectern/api.token"))
    }

    @Test func missingTokenSendsNoHeaderAndReports401Clearly() async throws {
        let server = StubServer()
        await server.on("GET /studio/books", status: 401, json: #"{"error":{"message":"Missing or invalid API key","type":"authentication_error"}}"#)
        await #expect(throws: APIClientError.unauthorized) {
            _ = try await client(server, token: nil).books()
        }
        #expect(await server.last?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func createTakePostsPassageAndSettings() async throws {
        let server = StubServer()
        try await server.on("POST /studio/books/b_ab12cd34/takes", fixture: "job_paused_take")
        let passage = Passage(sectionId: "s05", start: 0, end: 1, title: "Ch. 3 · A Ride on an Avalanche", words: 468)
        let settings = StyleSettings(voice: "drama3-narrator", expressiveness: 55, direction: "Calm.",
                                     advanced: AdvancedSettings(paragraphPauseS: 0.75, readTitles: true, allowedKinds: nil))
        let job = try await client(server).createTake(bookID: "b_ab12cd34", passage: passage, settings: settings)
        #expect(job.kind == .take)
        let req = await server.last
        #expect(req?.httpMethod == "POST")
        #expect(req?.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(bodyJSON(req))
        let p = try #require(body["passage"] as? [String: Any])
        #expect(p["section_id"] as? String == "s05")
        #expect(p["end"] as? Int == 1)
        let s = try #require(body["settings"] as? [String: Any])
        #expect(s["expressiveness"] as? Int == 55)
        let adv = try #require(s["advanced"] as? [String: Any])
        #expect(adv["paragraph_pause_s"] as? Double == 0.75)
        #expect(adv["read_titles"] as? Bool == true)
        #expect(adv["allowed_kinds"] is NSNull)
    }

    @Test func setIncludedPatchesSections() async throws {
        let server = StubServer()
        try await server.on("PATCH /studio/books/b_ab12cd34/sections", fixture: "book")
        let book = try await client(server).setIncluded(bookID: "b_ab12cd34", ["s02": true, "s22": false])
        #expect(book.id == "b_ab12cd34")
        let include = try #require(bodyJSON(await server.last)?["include"] as? [String: Bool])
        #expect(include == ["s02": true, "s22": false])
    }

    @Test func startRenderSendsExplicitNulls() async throws {
        let server = StubServer()
        try await server.on("POST /studio/books/b_ab12cd34/renders", fixture: "job")
        let settings = StyleSettings.defaults(voice: "drama3-narrator")
        _ = try await client(server).startRender(bookID: "b_ab12cd34", settings: settings, sections: nil, fromTake: "t_0004")
        let body = try #require(bodyJSON(await server.last))
        #expect(body["sections"] is NSNull)
        #expect(body["from_take"] as? String == "t_0004")
        #expect((body["settings"] as? [String: Any])?["voice"] as? String == "drama3-narrator")
    }

    @Test func routesAndMethods() async throws {
        let server = StubServer()
        try await server.on("GET /studio/books", fixture: "books")
        try await server.on("POST /studio/books", fixture: "book")
        try await server.on("GET /studio/books/b_ab12cd34", fixture: "book")
        try await server.on("GET /studio/books/b_ab12cd34/sections/s05", fixture: "section")
        try await server.on("GET /studio/books/b_ab12cd34/passages", fixture: "passages")
        try await server.on("GET /studio/books/b_ab12cd34/takes", fixture: "takes")
        try await server.on("GET /studio/takes/t_0004", fixture: "take")
        try await server.on("PATCH /studio/takes/t_0004", fixture: "take")
        try await server.on("GET /studio/jobs", fixture: "jobs")
        try await server.on("POST /studio/jobs/j1/pause", fixture: "job")
        try await server.on("POST /studio/jobs/j1/resume", fixture: "job")
        try await server.on("POST /studio/jobs/j1/cancel", fixture: "job")
        try await server.on("GET /studio/palette", fixture: "palette")
        try await server.on("GET /studio/settings", fixture: "settings")
        try await server.on("PATCH /studio/settings", fixture: "settings")
        try await server.on("GET /v1/audio/voices", fixture: "offered_voices")
        await server.on("POST /studio/policy", json: #"{"policy":[]}"#)
        await server.on("POST /admin/warmup", json: #"{"voice":"drama3-narrator"}"#)
        await server.on("POST /admin/unload", json: #"{"unloaded":["drama3-bf16"]}"#)
        await server.on("DELETE /studio/books/b_ab12cd34", json: #"{"deleted":true}"#)

        let c = try client(server)
        #expect(try await c.books().count == 2)
        _ = try await c.importBook(path: "/Users/scottyang/Developer/books/The Yosemite - John Muir.epub")
        #expect(bodyJSON(await server.last)?["path"] as? String == "/Users/scottyang/Developer/books/The Yosemite - John Muir.epub")
        _ = try await c.book(id: "b_ab12cd34")
        #expect(try await c.section(bookID: "b_ab12cd34", sectionID: "s05").paragraphs.count == 3)
        #expect(try await c.passages(bookID: "b_ab12cd34", mode: .random).count == 3)
        #expect(await server.last?.url?.query == "mode=random")
        #expect(try await c.takes(bookID: "b_ab12cd34").count == 2)
        _ = try await c.take(id: "t_0004")
        _ = try await c.setFavorite(takeID: "t_0004", true)
        #expect(bodyJSON(await server.last)?["favorite"] as? Bool == true)
        #expect(try await c.jobs().count == 2)
        _ = try await c.pause(jobID: "j1")
        _ = try await c.resume(jobID: "j1")
        _ = try await c.cancel(jobID: "j1")
        #expect(await server.last?.url?.path == "/studio/jobs/j1/cancel")
        #expect(try await c.palette().calibrated)
        _ = try await c.prefs()
        _ = try await c.patchPrefs(.asrCheck(false))
        #expect(bodyJSON(await server.last)?["asr_check"] as? Bool == false)
        #expect(try await c.voices().first?.id == "drama3-narrator")
        try await c.setIdlePolicy(seconds: 1800)
        #expect(bodyJSON(await server.last)?["idle_unload_s"] as? Int == 1800)
        try await c.warmup()
        #expect(await server.last?.url?.path == "/admin/warmup")
        #expect(bodyJSON(await server.last)?.isEmpty == true)
        try await c.unloadModels()
        #expect(await server.last?.url?.path == "/admin/unload")
        #expect(bodyJSON(await server.last)?.isEmpty == true)
        try await c.deleteBook(id: "b_ab12cd34")
        #expect(await server.last?.httpMethod == "DELETE")

        let methods = await server.requests.map { "\($0.httpMethod ?? "?") \($0.url?.path ?? "")" }
        #expect(methods.contains("PATCH /studio/takes/t_0004"))
        #expect(methods.contains("PATCH /studio/settings"))
        #expect(await server.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer secret-123" })
    }

    @Test func errorMessagesFromTheServiceSurface() async throws {
        let server = StubServer()
        await server.on("POST /studio/books", status: 422, json: #"{"detail":"This EPUB is DRM-protected"}"#)
        await server.on("GET /studio/books", status: 503, json: #"{"error":{"message":"Queue full","type":"server_error"}}"#)
        let c = try client(server)
        await #expect(throws: APIClientError.http(status: 422, message: "This EPUB is DRM-protected")) {
            _ = try await c.importBook(path: "/tmp/locked.epub")
        }
        await #expect(throws: APIClientError.http(status: 503, message: "Queue full")) {
            _ = try await c.books()
        }
    }

    @Test func unreachableServiceIsDistinguished() async throws {
        let server = StubServer()
        await server.failAll(URLError(.cannotConnectToHost))
        do {
            _ = try await client(server).status()
            Issue.record("expected an error")
        } catch let error as APIClientError {
            guard case .unreachable = error else { Issue.record("got \(error)"); return }
        }
    }

    @Test func audioIsDownloadedWithTheHeaderIntoATempFile() async throws {
        let server = StubServer()
        let bytes = Data((0..<4096).map { UInt8($0 % 251) })
        await server.on("GET /studio/takes/t_0004/audio", bytes: bytes, contentType: "audio/mp4")
        let file = try await client(server).downloadAudio(path: "/studio/takes/t_0004/audio")
        #expect(file.isFileURL)
        #expect(file.pathExtension == "m4a")
        #expect(try Data(contentsOf: file) == bytes)
        let req = try #require(await server.last)
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer secret-123")
        #expect(req.url?.absoluteString.contains("token") == false)
        #expect(req.url?.absoluteString.contains("secret") == false)
    }

    /// AVFoundation goes by a file's name: a voice's recording that somebody added may be an MP3 or a FLAC.
    @Test func audioIsNamedForWhatTheServiceSaysItIs() async throws {
        let server = StubServer(), route = "GET /studio/voices/v/sample"
        func name(_ type: String, _ data: Data = Data("x".utf8)) async throws -> String {
            await server.on(route, bytes: data, contentType: type)
            let file = try await client(server).sampleAudio(voiceID: "v", language: .english)
            defer { AudioFiles.drop(file) }
            #expect(try Data(contentsOf: file) == data)
            return file.pathExtension
        }
        for (type, suffix) in ["audio/wav": "wav", "audio/mpeg": "mp3", "audio/flac": "flac", "audio/mp4": "m4a", "Audio/X-WAV; rate=8": "wav"] {
            #expect(try await name(type) == suffix, "\(type)")
        }
        #expect(try await name("application/octet-stream") == "m4a")   // an older service, of what it doesn't know
        #expect(try await name("application/octet-stream", Data("RIFF....WAVE".utf8)) == "wav")
    }

    @Test func statusFallsBackToTheLegacyAdminStatus() async throws {
        let server = StubServer()
        try await server.on("GET /admin/status", fixture: "admin_status_legacy")
        let status = try await client(server).status()
        #expect(status.isLegacy)
        #expect(status.models.loaded.first?.key == "drama3-bf16")
        let paths = await server.requests.map { $0.url?.path ?? "" }
        #expect(paths == ["/studio/status", "/admin/status"])
    }

    @Test func aStubSequenceAnswersInTurnRepeatsItsLastAndYieldsToANewReply() async throws {
        let server = StubServer()
        let c = try client(server)
        await server.on("GET /studio/books/b_1", json: #"{"id":"table"}"#)
        await server.on("GET /studio/books/b_1", sequence: [.json(#"{"id":"one"}"#), .json(#"{"id":"two"}"#)])
        let first = try await c.book(id: "b_1").id, second = try await c.book(id: "b_1").id, third = try await c.book(id: "b_1").id
        #expect([first, second, third] == ["one", "two", "two"])
        await server.on("GET /studio/books/b_1", json: #"{"id":"again"}"#)
        let fourth = try await c.book(id: "b_1").id
        #expect(fourth == "again")
        await server.on("GET /studio/books/b_1", sequence: [.json(#"{"error":{"message":"gone"}}"#, status: 404)])
        await #expect(throws: APIClientError.http(status: 404, message: "gone")) { _ = try await c.book(id: "b_1") }
    }
}

@Suite("Service control")
struct ServiceControlTests {
    @Test func projectRootComesFromInfoPlist() {
        let url = ServiceControl.lecternExecutable(infoDictionary: ["LecternProjectRoot": "/opt/lectern"])
        #expect(url.path == "/opt/lectern/.venv/bin/lectern")
    }

    @Test func projectRootFallsBackForSwiftRun() {
        let url = ServiceControl.lecternExecutable(infoDictionary: [:])
        #expect(url.path == "/Users/scottyang/Developer/tts/.venv/bin/lectern")
    }

    /// A stand-in for `lectern` that says `output` and fails.
    private func failingCommand(in folder: URL, saying output: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let command = folder.appendingPathComponent("lectern")
        try Data("#!/bin/sh\necho '\(output)'\nexit 1\n".utf8).write(to: command)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
        return command
    }

    /// `uv sync` and `lectern menubar --client` (docs/TAILSCALE.md) put the command on a Mac that has no service.
    @Test func theServiceIsInstalledWithItsCommandAndItsLaunchAgent() throws {
        let folder = tempDir()
        let command = try failingCommand(in: folder, saying: ""), agent = folder.appendingPathComponent("agent.plist")
        #expect(!ServiceControl.isInstalled(command: command, agent: agent))
        try Data().write(to: agent)
        #expect(ServiceControl.isInstalled(command: command, agent: agent))
        try FileManager.default.removeItem(at: command)
        #expect(!ServiceControl.isInstalled(command: command, agent: agent))
    }

    /// The agent the app looks for is the one the service's installer writes.
    @Test func theLaunchAgentIsTheOneLecternInstallWrites() {
        let agent = ServiceControl.launchAgent
        #expect(agent.path.hasSuffix("/Library/LaunchAgents/local.lectern.gateway.plist"))
        var repository = URL(filePath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        #expect(FileManager.default.fileExists(atPath: repository.appending(path: "launchd/\(agent.lastPathComponent).in").path))
    }

    /// Without the launch agent the command is still run: why it refuses is its own to say.
    @Test func aRefusedStartSaysWhatTheCommandSaid() async throws {
        let folder = tempDir()
        let command = try failingCommand(in: folder, saying: "not installed: run `lectern install`")
        let refused = await #expect(throws: ServiceControlError.self) { try await ServiceControl.run(.start, executable: command) }
        #expect(refused?.message == "not installed: run `lectern install`")
        let nowhere = folder.appendingPathComponent("gone")
        let missing = await #expect(throws: ServiceControlError.self) { try await ServiceControl.run(.start, executable: nowhere) }
        #expect(missing?.message == "Can't find the lectern command at \(nowhere.path).")
    }

    @Test func setStatusAlwaysSendsTheStatusNullIncluded() async throws {
        let server = StubServer()
        await server.on("PATCH /studio/library/b_1", json: #"{"key":"b_1","kind":"book","title":"T"}"#)
        let item = try await client(server).setStatus("b_1", nil)
        #expect(item.key == "b_1")
        let body = try #require(bodyJSON(await server.last))
        #expect(body.keys.sorted() == ["status"] && body["status"] is NSNull)
        _ = try await client(server).setStatus("b_1", .toRead)
        #expect(bodyJSON(await server.last)?["status"] as? String == "to_read")
    }

    @Test func batchLeavesOutAStatusItWasNotGiven() async throws {
        let server = StubServer()
        await server.on("POST /studio/library/batch", json: #"{"items":[{"key":"a","kind":"book","title":"A"}]}"#)
        let items = try await client(server).batchLibrary(keys: ["a"], status: .none, addTags: ["x"], removeTags: [])
        #expect(items.map(\.key) == ["a"])
        let body = try #require(bodyJSON(await server.last))
        #expect(body["status"] == nil && body["add_tags"] as? [String] == ["x"] && body["keys"] as? [String] == ["a"])
        _ = try await client(server).batchLibrary(keys: ["a"], status: .some(nil), addTags: [], removeTags: ["y"])
        #expect(bodyJSON(await server.last)?["status"] is NSNull)
        _ = try await client(server).batchLibrary(keys: ["a"], status: .some(.finished), addTags: [], removeTags: [])
        #expect(bodyJSON(await server.last)?["status"] as? String == "finished")
    }

    @Test func importingABookStillInICloudSaysSo() async throws {
        let server = StubServer()
        await server.on("POST /studio/discovered/d_1/import", status: 409,
                        json: #"{"error":{"message":"This book is still in iCloud. Download it first.","code":"in_icloud"}}"#)
        await #expect(throws: APIClientError.http(status: 409, message: "This book is still in iCloud. Download it first.")) {
            _ = try await client(server).importDiscovered("d_1")
        }
    }

    @Test func libraryRoutesAndMethods() async throws {
        let server = StubServer()
        try await server.on("GET /studio/library", fixture: "library")
        await server.on("PATCH /studio/library/d_1", json: #"{"key":"d_1","kind":"discovered","title":"T"}"#)
        await server.on("POST /studio/library/tags/rename", json: #"{"changed":2}"#)
        await server.on("DELETE /studio/library/tags/Book club", json: #"{"changed":1}"#)
        await server.on("POST /studio/discovery/scan", json: #"{"entries":3}"#)
        try await server.on("POST /studio/discovered/d_1/import", fixture: "book")
        await server.on("DELETE /studio/discovered/d_1", json: #"{"removed":"d_1"}"#)
        await server.on("POST /studio/discovered/unhide", json: #"{"shown":4}"#)
        await server.on("GET /studio/discovered/d_1/cover", bytes: Data([0xff, 0xd8]), contentType: "image/jpeg")
        let c = try client(server)
        #expect(try await c.library().items.count == 3)
        _ = try await c.setTags("d_1", ["A", "B"])
        #expect(bodyJSON(await server.last)?["tags"] as? [String] == ["A", "B"])
        _ = try await c.markOpened("d_1")
        let opened = bodyJSON(await server.last)
        #expect(opened?["opened"] as? Bool == true && opened?["status"] == nil)
        #expect(try await c.renameTag(from: "later", to: "Soon") == 2)
        let rename = bodyJSON(await server.last)
        #expect(rename?["from"] as? String == "later" && rename?["to"] as? String == "Soon")
        #expect(try await c.deleteTag("Book club") == 1)
        try await c.scanAppleBooks()
        #expect(try await c.importDiscovered("d_1").id == "b_ab12cd34")
        #expect(await server.last?.timeoutInterval == 300)
        try await c.removeDiscovered("d_1")
        #expect(try await c.unhideDiscovered() == 4)
        #expect(try await c.discoveredCoverData("d_1") == Data([0xff, 0xd8]))
    }

    @Test func logLocation() {
        #expect(ServiceControl.logURL.path.hasSuffix("Library/Logs/lectern/lectern.log"))
    }
}
