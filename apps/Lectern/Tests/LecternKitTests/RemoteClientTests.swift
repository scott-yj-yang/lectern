import Foundation
import Testing
@testable import LecternKit

@Suite("Remote client") struct RemoteClientTests {
    @Test(arguments: Refusal.allCases.filter { ![.badRemoteKey, .loginNotAllowed].contains($0) })
    func refusalCodesBecomeTheirOwnMessages(_ refusal: Refusal) async throws {
        let server = StubServer()
        await server.on("GET /studio/books", status: 403, json: #"{"error":{"message":"x","type":"permission_error","code":"\#(refusal.rawValue)"}}"#)
        await #expect(throws: APIClientError.refused(refusal)) { _ = try await remoteClient(server).books() }
    }

    /// `remote_not_configured` has three causes on the Studio, each with its own remedy: the Studio's own message says
    /// which (the app's one fixed sentence gave a tagged device advice that couldn't help).
    @Test(arguments: [
        "Remote access to the Studio is off: add your Tailscale login to [auth] allowed_tailscale_logins on the Studio.",
        "Remote access to the Studio works only through Tailscale Serve from your own (untagged) device.",
        "The Studio has no remote key yet: run `lectern remote-key` on the Studio.",
    ])
    func notConfiguredSaysTheStudiosOwnWords(_ said: String) async throws {
        let server = StubServer()
        let body = try JSONSerialization.data(withJSONObject: ["error": ["message": said, "type": "permission_error",
                                                                         "code": "remote_not_configured"]])
        await server.on("GET /studio/books", status: 403, json: String(decoding: body, as: UTF8.self))
        await #expect(throws: APIClientError.notConfigured(said)) { _ = try await remoteClient(server).books() }
        #expect(APIClientError.notConfigured(said).errorDescription == said)
    }

    @Test func notConfiguredWithoutAMessageHasTheAppsCopy() {
        let error = APIClient.authError(status: 403, data: Data(#"{"error":{"code":"remote_not_configured"}}"#.utf8), remote: true)
        #expect(error == .notConfigured(APIClientError.notConfiguredFallback))
    }

    @Test func theZoteroKeyMessageIsTheSpecsNotTheServers() async {
        #expect(Refusal.remoteKeyRequired.message == "This key is the Zotero key; paste the remote key from `lectern remote-key`.")
        let error = APIClient.authError(status: 403, data: Data(
            #"{"error":{"message":"This is the Zotero key; the Studio needs the remote key from `lectern remote-key`.","code":"remote_key_required"}}"#.utf8), remote: true)
        #expect(error.errorDescription == Refusal.remoteKeyRequired.message)
    }

    @Test func theFixedCopyOfTheOtherRefusals() {
        #expect(Refusal.localOnly.message == "Only the Studio itself can do this.")
        #expect(Refusal.browseOff.message == "Browse on Studio is off; turn it on in Settings on the Studio.")   // the service's words
        #expect(Refusal.badRemoteKey.message == "The Studio didn't accept the remote key. Paste it again from `lectern remote-key --show` on the Studio.")
        #expect(Refusal.loginNotAllowed.message == "Your Tailscale login isn't allowed on the Studio (allowed_tailscale_logins in its config/local.toml).")
    }

    @Test func aRemote401IsABadRemoteKeyAndALocal401IsTheAPIToken() async throws {
        let server = StubServer()
        await server.on("GET /studio/books", status: 401, json: #"{"error":{"message":"Missing or invalid API key"}}"#)
        await #expect(throws: APIClientError.refused(.badRemoteKey)) { _ = try await remoteClient(server).books() }
        await #expect(throws: APIClientError.unauthorized) { _ = try await localClient(server).books() }
        await server.on("GET /studio/books", status: 403, json: #"{"error":{"message":"not allowed","type":"permission_error"}}"#)
        await #expect(throws: APIClientError.refused(.loginNotAllowed)) { _ = try await remoteClient(server).books() }
        await #expect(throws: APIClientError.unauthorized) { _ = try await localClient(server).books() }
    }

    @Test func aKnownCodeWinsOnALocalClientToo() async throws {
        let server = StubServer()
        await server.on("GET /studio/books", status: 403, json: #"{"error":{"message":"x","code":"local_only"}}"#)
        await #expect(throws: APIClientError.refused(.localOnly)) { _ = try await localClient(server).books() }
    }

    @Test func uploadSendsTheFileUnderItsName() async throws {
        let server = StubServer(); try await server.on("POST /studio/books/upload", fixture: "book")
        let file = FileManager.default.temporaryDirectory.appending(path: "up-\(UUID().uuidString).epub")
        try Data("epub-bytes".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await remoteClient(server).uploadBook(fileURL: file, name: "Snow & Ice — été.epub")
        let req = try #require(await server.last)
        #expect(req.httpBody == Data("epub-bytes".utf8))
        #expect(req.value(forHTTPHeaderField: "X-Filename") == "Snow%20%26%20Ice%20%E2%80%94%20%C3%A9t%C3%A9.epub")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream" && req.timeoutInterval == 600)
    }

    @Test func aSlashInTheNameIsEncodedToo() async throws {
        let server = StubServer(); try await server.on("POST /studio/books/upload", fixture: "book")
        let file = FileManager.default.temporaryDirectory.appending(path: "up-\(UUID().uuidString).pdf")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await remoteClient(server).uploadBook(fileURL: file, name: "a/b.pdf")
        #expect(await server.last?.value(forHTTPHeaderField: "X-Filename") == "a%2Fb.pdf")
    }

    @Test func filesOver300MBAreNotSent() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "big-\(UUID().uuidString).pdf")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: file) }
        let h = try FileHandle(forWritingTo: file); try h.truncate(atOffset: UInt64(BookUpload.maxBytes) + 1); try h.close()
        #expect(throws: ImportFailure(message: BookUpload.tooLarge)) { _ = try BookUpload.file(for: file) }
    }

    @Test func aFileOfExactlyTheLimitIsSentAsIs() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "edge-\(UUID().uuidString).pdf")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: file) }
        let h = try FileHandle(forWritingTo: file); try h.truncate(atOffset: UInt64(BookUpload.maxBytes)); try h.close()
        #expect(try BookUpload.file(for: file) == file)
    }

    @Test func anAppleBooksFolderIsZippedBeforeItIsSent() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "f-\(UUID().uuidString)")
        let folder = root.appending(path: "Snow.epub")
        try FileManager.default.createDirectory(at: folder.appending(path: "META-INF"), withIntermediateDirectories: true)
        try Data("<container/>".utf8).write(to: folder.appending(path: "META-INF/container.xml"))
        let zip = try BookUpload.file(for: folder)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: zip.deletingLastPathComponent()) }
        #expect(zip.lastPathComponent == "Snow.epub" && !zip.hasDirectoryPath)
        let out = FileManager.default.temporaryDirectory.appending(path: "x-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: out) }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); p.arguments = ["-x", "-k", zip.path, out.path]
        try p.run(); p.waitUntilExit()
        #expect(FileManager.default.fileExists(atPath: out.appending(path: "META-INF/container.xml").path))
    }

    @Test func askingTheStudioToDownloadFromICloud() async throws {
        let server = StubServer(); try await server.on("POST /studio/discovered/d_2/download", fixture: "discovered_download")
        #expect(try await remoteClient(server).requestDiscoveredDownload("d_2"))
    }

    @Test func patchingWithATimeSendsIt() async throws {
        let server = StubServer(); try await server.on("PATCH /studio/library/b_off1", fixture: "library_item_stale")
        _ = try await remoteClient(server).patchLibrary("b_off1", status: .some(nil), tags: nil, changedAt: 1500)
        let body = try #require(bodyJSON(await server.last))
        #expect(body["status"] is NSNull && body["changed_at"] as? Double == 1500 && body["tags"] == nil)
    }
}
