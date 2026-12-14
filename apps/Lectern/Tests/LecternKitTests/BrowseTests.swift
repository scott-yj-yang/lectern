import Foundation
import Testing
@testable import LecternKit

/// The `path` query value as the service reads it (form decoding: `+` is a space, then percent escapes).
private func servedPath(_ url: URL) -> String? {
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery ?? ""
    return query.split(separator: "&").lazy.compactMap { pair -> String? in
        let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "path" else { return nil }
        return parts[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }.first
}

/// The names in `folder` (none when it isn't there).
private func names(in folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
}

/// Answers `/studio/files/content` with the bytes of the requested path itself, so each download shows what was asked.
private func serveEachPath(_ server: StubServer) async {
    await server.onRequest { s, request in
        guard request.url?.path == "/studio/files/content", let path = servedPath(request.url!) else { return }
        s.on("GET /studio/files/content", ranged: Data(path.utf8), contentType: "audio/mp4")
    }
}

/// Answers `/studio/files` per path: a one-entry folder for the paths in `found`, the service's 404 for any other.
private func serveListings(_ server: StubServer, found: Set<String>) async {
    await server.onRequest { s, request in
        guard request.url?.path == "/studio/files", let path = servedPath(request.url!) else { return }
        if found.contains(path) {
            let body = try! JSONSerialization.data(withJSONObject: [
                "path": path, "entries": [["name": "01 – Snow.m4a", "kind": "file", "size": 100, "mtime": 1.0]],
            ])
            s.on("GET /studio/files", json: String(decoding: body, as: UTF8.self))
        } else {
            s.on("GET /studio/files", status: 404,
                 json: #"{"error":{"message":"No such file in the audiobooks folder.","type":"invalid_request_error","param":"path","code":null}}"#)
        }
    }
}

/// The folder a listing shows (nil: none).
private func shownPath(_ listing: BrowseListing?) -> String? {
    if case .folder(let folder)? = listing { return folder.path }
    return nil
}

@MainActor @Suite("Browse on Studio") struct BrowseTests {
    /// A remote app whose Browse downloads land in `folder` (a temp folder, never ~/Downloads) and whose reveals are
    /// recorded instead of opening Finder.
    private func browsingState(_ server: StubServer, folder: URL) -> (AppState, Locked<[[URL]]>) {
        let s = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        let revealed = Locked<[[URL]]>([])
        s.browseDownloadsFolder = folder
        s.revealFiles = { urls in revealed.withLock { $0.append(urls) } }
        return (s, revealed)
    }

    private let snow = StudioFile(name: "01 – Snow.m4a", kind: .file, size: 100, mtime: 1)

    // MARK: Models and client

    @Test func decodesTheListingAndTheSwitch() throws {
        let f = try decodeFixture(StudioFolder.self, "studio_files")
        #expect(f.entries.first?.kind == .folder && f.entries.last?.size == 100)
        #expect(f.path == "John Muir – The Yosemite" && f.entries.first?.size == nil && f.entries.last?.mtime == 1765296200.25)
        #expect(f.entries.map(\.id) == ["Extras", "01 – Snow.m4a", "The Yosemite.m4b"])
        #expect(try decodeFixture(StudioPrefs.self, "settings_browse").remoteBrowse)
        #expect(!(try decodeFixture(StudioPrefs.self, "settings").remoteBrowse))
    }

    @Test func aListingFromANewerStudioStillReads() throws {
        let json = #"{"entries":[{"name":"x","kind":"socket","size":"big"},{"kind":"file"},{"name":"y.m4a","kind":"file","size":3,"mtime":1.5,"new":1}]}"#
        let f = try StudioJSON.decode(StudioFolder.self, from: Data(json.utf8))
        #expect(f.path == "")
        #expect(f.entries == [StudioFile(name: "x", kind: .unknown, size: nil, mtime: nil),
                              StudioFile(name: "y.m4a", kind: .file, size: 3, mtime: 1.5)])
    }

    @Test func pathsTravelAsQueryItems() async throws {
        let server = StubServer(); try await server.on("GET /studio/files", fixture: "studio_files")
        _ = try await remoteClient(server).studioFiles(path: "Muir – Yosemite/#1 ?50%")
        let url = try #require(await server.last?.url)
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "Muir – Yosemite/#1 ?50%")
        #expect(url.path == "/studio/files")
        // What the service reads: a `+` in a name stays a `+` (form decoding turns a bare one into a space).
        let odd = "C++ & Me/a=b+c ?#%.m4a"
        _ = try await remoteClient(server).studioFiles(path: odd)
        #expect(servedPath(try #require(await server.last?.url)) == odd)
    }

    @Test func aFileDownloadsFromItsPath() async throws {
        let server = StubServer(); await server.on("GET /studio/files/content", ranged: Data(repeating: 5, count: 1000), contentType: "audio/mp4")
        let dest = tempDir().appending(path: "x.m4a")
        let n = try await remoteClient(server).downloadStudioFile(path: "Muir/C++ – Snow.m4a", to: dest)
        #expect(try n == 1000 && Data(contentsOf: dest) == Data(repeating: 5, count: 1000) && perms(dest) == 0o600)
        let url = try #require(await server.last?.url)
        #expect(url.path == "/studio/files/content" && servedPath(url) == "Muir/C++ – Snow.m4a")
    }

    // MARK: Navigation and names

    @Test func navigationAndStartingPlace() {
        var book = Book(id: "b_1", title: "The Yosemite", author: "John Muir")
        book.output = OutputInfo(folder: "/Users/x/Audiobooks/John Muir – The Yosemite", m4b: nil)
        #expect(BrowseModel.startPath(for: book) == "John Muir – The Yosemite")
        book.output = OutputInfo(folder: nil, m4b: "/Users/x/Audiobooks/John Muir – The Yosemite/The Yosemite.m4b")
        #expect(BrowseModel.startPath(for: book) == "John Muir – The Yosemite")
        book.output = OutputInfo()
        #expect(BrowseModel.startPath(for: book) == "")
        #expect(BrowseModel.parent("a/b") == "a" && BrowseModel.parent("a") == "" && BrowseModel.parent("") == nil)
        #expect(BrowseModel.child("", "a") == "a" && BrowseModel.child("a", "b c") == "a/b c")
        #expect(BrowseModel.crumbs("a/b").map(\.path) == ["", "a", "a/b"])
        #expect(BrowseModel.crumbs("a/b").map(\.name) == ["Audiobooks", "a", "b"])
        #expect(BrowseModel.crumbs("").map(\.path) == [""])
    }

    @Test func downloadsNeverOverwrite() {
        let dir = URL(fileURLWithPath: "/tmp/L")
        let taken: Set<String> = ["/tmp/L/01 – Snow.m4a", "/tmp/L/01 – Snow 2.m4a", "/tmp/L/Notes"]
        #expect(DownloadsFolder.destination(for: "01 – Snow.m4a", in: dir, exists: { taken.contains($0.path) }).lastPathComponent == "01 – Snow 3.m4a")
        #expect(DownloadsFolder.destination(for: "Notes", in: dir, exists: { taken.contains($0.path) }).lastPathComponent == "Notes 2")
        #expect(DownloadsFolder.destination(for: "a/b:c.m4b", in: dir, exists: { _ in false }).lastPathComponent == "a-b-c.m4b")
        #expect(DownloadsFolder.defaultURL.path.hasSuffix("Downloads/Lectern"))
        // Whatever the name, the file lands in the folder and is never hidden.
        for odd in ["..", ".", "", ".hidden.m4a", "../../x"] {
            let dest = DownloadsFolder.destination(for: odd, in: dir, exists: { _ in false })
            #expect(dest.deletingLastPathComponent().path == "/tmp/L" && !dest.lastPathComponent.hasPrefix("."))
            #expect(!dest.lastPathComponent.isEmpty)
        }
    }

    // MARK: The app

    @Test func browsingOpensAtTheBooksFolderAndASwitchClosesIt() {
        let s = AppState(client: remoteClient(StubServer()), readerMemory: ReaderMemory(defaults: nil))
        #expect(s.browseDownloadsFolder == DownloadsFolder.defaultURL)
        var book = Book(id: "b_1", title: "The Yosemite", author: "John Muir")
        book.output = OutputInfo(folder: "/Users/x/Audiobooks/John Muir – The Yosemite")
        s.browse(book: book)
        #expect(s.browsing == BrowseRequest(bookID: "b_1", path: "John Muir – The Yosemite"))
        #expect(s.browsing?.id == "b_1|John Muir – The Yosemite")
        s.adopt(localClient(StubServer()))     // another Studio: its folder isn't this one
        #expect(s.browsing == nil)
    }

    @Test func filesLandPrivateInTheDownloadsFolderAndTheLastIsRevealed() async throws {
        let server = StubServer(); await serveEachPath(server)
        let folder = tempDir().appending(path: "Downloads/Lectern")       // not there yet
        let (s, revealed) = browsingState(server, folder: folder)
        let listing = try decodeFixture(StudioFolder.self, "studio_files")
        await s.downloadFromStudio(listing.entries, in: listing.path)    // the folder entry is not a download
        let snow = folder.appending(path: "01 – Snow.m4a"), m4b = folder.appending(path: "The Yosemite.m4b")
        #expect((try Data(contentsOf: snow)) == Data("John Muir – The Yosemite/01 – Snow.m4a".utf8))
        #expect((try Data(contentsOf: m4b)) == Data("John Muir – The Yosemite/The Yosemite.m4b".utf8))
        #expect(try perms(snow) == 0o600 && perms(m4b) == 0o600 && perms(folder) == 0o700)
        #expect(names(in: folder) == ["01 – Snow.m4a", "The Yosemite.m4b"])
        #expect(revealed.value == [[m4b]] && s.alert == nil)
        let asked = await server.requests.compactMap { $0.url.flatMap(servedPath) }
        #expect(!asked.contains("John Muir – The Yosemite/Extras"))
    }

    @Test func theDownloadsFolderIsMadePrivateEvenWhenItExists() async throws {
        let server = StubServer(); await serveEachPath(server)
        let folder = tempDir().appending(path: "Lectern")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        #expect((try perms(folder)) == 0o755)
        let (s, _) = browsingState(server, folder: folder)
        await s.downloadFromStudio([snow], in: "Muir")
        #expect(try perms(folder) == 0o700 && names(in: folder) == ["01 – Snow.m4a"])
    }

    @Test func anExistingFileIsNeverOverwritten() async throws {
        let server = StubServer(); await serveEachPath(server)
        let folder = tempDir().appending(path: "Lectern")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: folder.appending(path: "01 – Snow.m4a"))
        let (s, revealed) = browsingState(server, folder: folder)
        await s.downloadFromStudio([snow], in: "Muir")
        await s.downloadFromStudio([snow], in: "Muir")
        #expect((try Data(contentsOf: folder.appending(path: "01 – Snow.m4a"))) == Data("mine".utf8))
        #expect((try Data(contentsOf: folder.appending(path: "01 – Snow 2.m4a"))) == Data("Muir/01 – Snow.m4a".utf8))
        #expect(names(in: folder) == ["01 – Snow 2.m4a", "01 – Snow 3.m4a", "01 – Snow.m4a"])
        #expect(revealed.value == [[folder.appending(path: "01 – Snow 2.m4a")], [folder.appending(path: "01 – Snow 3.m4a")]])
    }

    @Test func twoDownloadsAtOnceNeverShareAFile() async throws {
        let server = StubServer(); await serveEachPath(server)
        let folder = tempDir().appending(path: "Lectern")
        let (s, revealed) = browsingState(server, folder: folder)
        async let first: Void = s.downloadFromStudio([snow], in: "Muir")
        async let second: Void = s.downloadFromStudio([snow], in: "Muir")
        _ = await (first, second)
        #expect(names(in: folder) == ["01 – Snow 2.m4a", "01 – Snow.m4a"])
        for name in names(in: folder) {
            #expect(try Data(contentsOf: folder.appending(path: name)) == Data("Muir/01 – Snow.m4a".utf8) && perms(folder.appending(path: name)) == 0o600)
        }
        #expect(Set(revealed.value.flatMap { $0 }.map(\.lastPathComponent)) == ["01 – Snow.m4a", "01 – Snow 2.m4a"] && s.alert == nil)
    }

    @Test func aRefusalShowsItsMessageAndWritesNothing() async throws {
        let server = StubServer()
        await server.on("GET /studio/files/content", status: 403,
                        json: #"{"error":{"message":"Browse on Studio is off; turn it on in Settings on the Studio.","type":"permission_error","param":null,"code":"browse_off"}}"#)
        let folder = tempDir().appending(path: "Lectern")
        let (s, revealed) = browsingState(server, folder: folder)
        await s.downloadFromStudio([snow], in: "Muir")
        #expect(s.alert == Refusal.browseOff.message)
        #expect(s.alert == "Browse on Studio is off; turn it on in Settings on the Studio.")   // one string, the service's
        #expect(names(in: folder).isEmpty && revealed.value.isEmpty)
        // A file the Studio won't serve: its own words, as they are.
        await server.on("GET /studio/files/content", status: 404,
                        json: #"{"error":{"message":"No such file in the audiobooks folder.","type":"invalid_request_error","param":"path","code":null}}"#)
        s.alert = nil
        await s.downloadFromStudio([snow], in: "Muir")
        #expect(s.alert == "No such file in the audiobooks folder.")
        #expect(names(in: folder).isEmpty && revealed.value.isEmpty)
    }

    @Test func aFileReplacedMidDownloadIsFetchedAgainWhole() async throws {
        let server = StubServer(); await server.on("GET /studio/files/content", ranged: Data(repeating: 1, count: 300), contentType: "audio/mp4")
        let swapped = Locked(false)
        await server.onRequest { s, request in
            guard request.value(forHTTPHeaderField: "Range") == "bytes=0-299", !swapped.value else { return }
            swapped.withLock { $0 = true }
            s.replaceRanged("GET /studio/files/content", bytes: Data(repeating: 2, count: 400))   // re-rendered meanwhile
        }
        let folder = tempDir().appending(path: "Lectern")
        let (s, revealed) = browsingState(server, folder: folder)
        await s.downloadFromStudio([snow], in: "Muir")
        #expect((try Data(contentsOf: folder.appending(path: "01 – Snow.m4a"))) == Data(repeating: 2, count: 400))
        #expect(names(in: folder) == ["01 – Snow.m4a"] && revealed.value.count == 1 && s.alert == nil)
    }

    @Test func aFileThatKeepsChangingIsNotSavedAndSaysSo() async throws {
        let server = StubServer(); await server.on("GET /studio/files/content", ranged: Data(repeating: 1, count: 300), contentType: "audio/mp4")
        let size = Locked(300)
        await server.onRequest { s, request in
            guard let range = request.value(forHTTPHeaderField: "Range"), range != "bytes=0-1" else { return }
            let next = size.withLock { $0 += 1; return $0 }
            s.replaceRanged("GET /studio/files/content", bytes: Data(repeating: 3, count: next))   // every read: a new render
        }
        let folder = tempDir().appending(path: "Lectern")
        let (s, revealed) = browsingState(server, folder: folder)
        await s.downloadFromStudio([snow], in: "Muir")
        #expect(s.alert == "This file changed on the Studio while it downloaded. Download it again.")
        #expect(names(in: folder).isEmpty && revealed.value.isEmpty)
    }

    @Test func aRemoteSaveLeavesTheBrowseSwitchOut() async throws {
        var edited = try decodeFixture(StudioPrefs.self, "settings_browse"); edited.batchHoldoffS = 75
        let patch = { (server: StubServer) async in await server.requests.first { $0.httpMethod == "PATCH" } }
        let studio = StubServer(); try await studio.on("PATCH /studio/settings", fixture: "settings_browse")
        let remote = AppState(client: remoteClient(studio), readerMemory: ReaderMemory(defaults: nil))
        remote.prefs = try decodeFixture(StudioPrefs.self, "settings")
        await remote.updatePrefs(edited, generation: remote.connectionGeneration)
        let sent = try #require(bodyJSON(await patch(studio)))
        #expect(sent["remote_browse"] == nil && sent["batch_holdoff_s"] as? Double == 75)   // changed only on the Studio
        #expect(remote.prefs?.remoteBrowse == true)                                        // the Studio's answer shows
        let here = StubServer(); try await here.on("PATCH /studio/settings", fixture: "settings_browse")
        let local = AppState(client: localClient(here), readerMemory: ReaderMemory(defaults: nil))
        local.prefs = try decodeFixture(StudioPrefs.self, "settings")
        await local.updatePrefs(edited)
        #expect(try #require(bodyJSON(await patch(here)))["remote_browse"] as? Bool == true)
    }

    // MARK: Task 27: the sheet, its menu item and its switch

    @Test func theBookMenuOffersBrowseOnlyFromAnotherMacWhoseStudioAllowsIt() {
        var on = PreviewData.prefs; on.remoteBrowse = true
        #expect(BrowseModel.offered(remote: true, prefs: on))
        #expect(!BrowseModel.offered(remote: true, prefs: PreviewData.prefs))   // switched off on the Studio
        #expect(!BrowseModel.offered(remote: true, prefs: nil))                 // its settings not read yet
        #expect(!BrowseModel.offered(remote: false, prefs: on))                 // this Mac: the files are here
        let remote = AppState(client: remoteClient(StubServer()), readerMemory: ReaderMemory(defaults: nil))
        let local = AppState(client: localClient(StubServer()), readerMemory: ReaderMemory(defaults: nil))
        remote.prefs = on
        local.prefs = on
        #expect(remote.offersBrowse && !local.offersBrowse)
        remote.prefs?.remoteBrowse = false
        #expect(!remote.offersBrowse)
    }

    @Test func theSwitchIsChangedOnlyOnTheStudio() {
        #expect(ControlsShown(remote: false).browseSwitchEditable)
        #expect(!ControlsShown(remote: true).browseSwitchEditable)
    }

    @Test func downloadTakesTheSelectedFilesAndDownloadAllEveryFile() throws {
        let entries = try decodeFixture(StudioFolder.self, "studio_files").entries
        #expect(BrowseModel.files(in: entries).map(\.name) == ["01 – Snow.m4a", "The Yosemite.m4b"])
        #expect(BrowseModel.files(in: entries, selected: ["Extras", "The Yosemite.m4b"]).map(\.name) == ["The Yosemite.m4b"])
        #expect(BrowseModel.files(in: entries, selected: ["Extras"]).isEmpty)     // a folder isn't downloaded
        #expect(BrowseModel.files(in: entries, selected: []).isEmpty)
    }

    @Test func theSheetOpensAtTheBooksFolderOrAtTheTopWhenItIsGone() async throws {
        let server = StubServer(); await serveListings(server, found: ["", "Muir"])
        let (s, _) = browsingState(server, folder: tempDir())
        #expect(shownPath(await s.listStudioFolder("Muir", fallBackToTop: true)) == "Muir")
        // Gone on the Studio: the top instead, quietly.
        #expect(shownPath(await s.listStudioFolder("Gone", fallBackToTop: true)) == "")
        #expect(s.alert == nil)
        // A folder opened by hand that is gone says so.
        #expect(await s.listStudioFolder("Gone", fallBackToTop: false) == .failed("No such file in the audiobooks folder."))
        #expect(await server.requests.compactMap { $0.url.flatMap(servedPath) } == ["Muir", "Gone", "", "Gone"])
    }

    @Test func theTopIsTriedOnceAndBrowseOffIsItsRefusal() async throws {
        let server = StubServer(); await serveListings(server, found: [])
        let (s, _) = browsingState(server, folder: tempDir())
        #expect(await s.listStudioFolder("Gone", fallBackToTop: true) == .failed("No such file in the audiobooks folder."))
        #expect(await server.requests.compactMap { $0.url.flatMap(servedPath) } == ["Gone", ""])    // once, no loop
        let off = StubServer()
        await off.on("GET /studio/files", status: 403,
                     json: #"{"error":{"message":"Browse on Studio is off; turn it on in Settings on the Studio.","type":"permission_error","param":null,"code":"browse_off"}}"#)
        let (t, _) = browsingState(off, folder: tempDir())
        #expect(await t.listStudioFolder("Muir", fallBackToTop: true) == .off)
        #expect(await off.requests.count == 1 && t.alert == nil)                    // a refusal is not a missing folder
    }

    @Test func theDemoDownloadsNothing() async throws {
        let server = StubServer()
        let s = AppState(client: remoteClient(server), preview: true, readerMemory: ReaderMemory(defaults: nil))
        let folder = tempDir().appending(path: "Lectern")
        s.browseDownloadsFolder = folder
        s.revealFiles = { _ in Issue.record("the demo showed a download in Finder") }
        await s.downloadFromStudio([snow], in: "Muir")
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(await server.requests.isEmpty)
    }

    /// A read the Studio answers with `browse_off`: the book menu stops offering Browse on Studio at once.
    @Test func browseOffTurnsTheMenuItemOff() async throws {
        let off = StubServer()
        let refusal = #"{"error":{"message":"Browse on Studio is off; turn it on in Settings on the Studio.","type":"permission_error","param":null,"code":"browse_off"}}"#
        await off.on("GET /studio/files", status: 403, json: refusal)
        await off.on("GET /studio/files/content", status: 403, json: refusal)
        let (s, _) = browsingState(off, folder: tempDir())
        s.prefs = try decodeFixture(StudioPrefs.self, "settings_browse")
        #expect(s.offersBrowse)
        #expect(await s.listStudioFolder("Muir", fallBackToTop: true) == .off)
        #expect(s.prefs?.remoteBrowse == false && !s.offersBrowse)
        s.prefs?.remoteBrowse = true
        await s.downloadFromStudio([snow], in: "Muir")
        #expect(s.prefs?.remoteBrowse == false && s.alert == Refusal.browseOff.message)
    }

    /// The connection dropped mid-download: the sheet says so (the window's banner is behind it).
    @Test func aConnectionLostMidDownloadSaysSoInTheSheet() async throws {
        let server = StubServer(); await server.failAll(URLError(.networkConnectionLost))
        let folder = tempDir().appending(path: "Lectern")
        let (s, revealed) = browsingState(server, folder: folder)
        await s.downloadFromStudio([snow], in: "Muir")
        #expect(s.alert == ConnectionCopy.unreachable(remote: true))
        #expect(names(in: folder).isEmpty && revealed.value.isEmpty)
    }

    @Test func theDemoListsItsFoldersWithoutAsking() async throws {
        let server = StubServer()
        let s = AppState(client: remoteClient(server), preview: true, readerMemory: ReaderMemory(defaults: nil))
        let demo = PreviewData.studioFolder
        #expect(await s.listStudioFolder(demo.path, fallBackToTop: true) == .folder(demo))
        guard case .folder(let top)? = await s.listStudioFolder("", fallBackToTop: false) else {
            Issue.record("no top folder"); return
        }
        #expect(top.path == "" && top.entries.contains { $0.name == demo.path && $0.kind == .folder })
        #expect(await server.requests.isEmpty)
        // The book's chapter files and its m4b, each with a size.
        #expect(demo.entries.allSatisfy { $0.kind == .file && ($0.size ?? 0) > 0 })
        #expect(demo.entries.filter { $0.name.hasSuffix(".m4a") }.count == 10 && demo.entries.last?.name.hasSuffix(".m4b") == true)
    }

    @Test func progressComesForEachFileInOrderAndEndsWithTheDownload() async throws {
        let server = StubServer(); await serveEachPath(server)
        let (s, _) = browsingState(server, folder: tempDir().appending(path: "Lectern"))
        let listing = try decodeFixture(StudioFolder.self, "studio_files")
        let seen = Locked<[BrowseProgress]>([])
        await s.downloadFromStudio(listing.entries, in: listing.path) { progress in seen.withLock { $0.append(progress) } }
        let snowBytes = Int64("John Muir – The Yosemite/01 – Snow.m4a".utf8.count)
        let m4bBytes = Int64("John Muir – The Yosemite/The Yosemite.m4b".utf8.count)
        #expect(seen.value == [
            BrowseProgress(name: "01 – Snow.m4a", index: 1, count: 2, written: 0, total: 4_812_345),     // the listing's size first
            BrowseProgress(name: "01 – Snow.m4a", index: 1, count: 2, written: snowBytes, total: snowBytes),
            BrowseProgress(name: "The Yosemite.m4b", index: 2, count: 2, written: 0, total: 100),
            BrowseProgress(name: "The Yosemite.m4b", index: 2, count: 2, written: m4bBytes, total: m4bBytes),
        ])
        #expect(seen.value.last?.fraction == 1 && seen.value.first?.fraction == 0)
        let delivered = seen.value.count
        for _ in 0..<20 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(seen.value.count == delivered)          // nothing comes after the download returned
    }

    @Test func anEarlierDownloadNamedLikeAPartFileIsKept() async throws {
        let server = StubServer(); await serveEachPath(server)
        let folder = tempDir().appending(path: "Lectern")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: folder.appending(path: "01 – Snow.m4a.part"))   // once downloaded under that name
        let (s, revealed) = browsingState(server, folder: folder)
        await s.downloadFromStudio([snow], in: "Muir")
        #expect((try Data(contentsOf: folder.appending(path: "01 – Snow.m4a.part"))) == Data("mine".utf8))
        #expect(names(in: folder) == ["01 – Snow 2.m4a", "01 – Snow.m4a.part"])
        #expect(revealed.value == [[folder.appending(path: "01 – Snow 2.m4a")]] && s.alert == nil)
        // A link named like the .part counts as there, even one that points nowhere (lstat).
        try FileManager.default.createSymbolicLink(atPath: folder.appending(path: "x.m4a.part").path,
                                                   withDestinationPath: folder.appending(path: "nowhere").path)
        #expect(try DownloadsFolder.reserve("x.m4a", in: folder).lastPathComponent == "x 2.m4a")
    }

    @Test func stoppingADownloadKeepsWhatWasSavedAndLeavesNothingHalfDone() async throws {
        let server = StubServer(); await serveEachPath(server)
        let gate = RequestGate()
        let client = APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()),
                               transport: { request in
                                   if request.url.flatMap(servedPath)?.hasSuffix(".m4b") == true { await gate.hold() }
                                   return try await server.handle(request)
                               })
        let folder = tempDir().appending(path: "Lectern")
        let s = AppState(client: client, readerMemory: ReaderMemory(defaults: nil))
        let revealed = Locked<[[URL]]>([])
        s.browseDownloadsFolder = folder
        s.revealFiles = { urls in revealed.withLock { $0.append(urls) } }
        let listing = try decodeFixture(StudioFolder.self, "studio_files")
        let run = Task { await s.downloadFromStudio(listing.entries, in: listing.path) }
        #expect(await eventually { await gate.held == 1 })        // the chapter is saved, the m4b on its way
        run.cancel()                                                // the sheet closed
        await gate.open()
        await run.value
        #expect(names(in: folder) == ["01 – Snow.m4a"])             // no placeholder and no .part for the m4b
        #expect(revealed.value.isEmpty && s.alert == nil)
    }
}
