import Foundation
import Testing
@testable import LecternKit

@MainActor @Suite("Remote mode") struct RemoteModeTests {
    private func state(_ client: APIClient) -> AppState {
        AppState(client: client, readerMemory: ReaderMemory(defaults: nil))   // no gpuSource: the remote one is chosen
    }
    private func status(_ caller: CallerKind?, gpu: Double? = nil) throws -> StudioStatus {
        var s = try decodeFixture(StudioStatus.self, "status_idle"); s.caller = caller; s.gpuPercent = gpu; return s
    }

    @Test func theStatusSaysWhetherTheAppIsRemote() throws {
        let s = state(remoteClient(StubServer()))
        #expect(s.isRemote)                                      // before the first status: the setting
        s.handle(.event(.status(try status(.local)))); #expect(!s.isRemote)
        s.handle(.event(.status(try status(.remote)))); #expect(s.isRemote && !s.controls.serviceControls)
    }

    @Test func connectingElsewhereForgetsTheOldStudio() throws {
        let s = state(remoteClient(StubServer()))
        s.books = [Book(id: "b_1", title: "Snow", author: "A")]; s.libraryInfo = LibraryInfo(); s.status = try status(.remote)
        s.prefs = try decodeFixture(StudioPrefs.self, "settings")
        s.readings["b_1/s05"] = try decodeFixture(SectionReading.self, "reading_words")
        let before = s.connectionGeneration
        s.adopt(localClient(StubServer()))
        #expect(s.books.isEmpty && s.libraryInfo == nil && s.status == nil && s.prefs == nil && s.readings.isEmpty)
        #expect(s.voices.isEmpty && s.palette == nil && s.passages.isEmpty && s.live == nil && s.alignJobs.isEmpty)
        #expect(!s.isRemote && s.connectionGeneration == before + 1)
    }

    @Test func aSwitchAlsoForgetsChoicesMadeOnTheOldStudio() throws {
        let s = state(remoteClient(StubServer()))
        let book = Book(id: "b_1", title: "Snow", author: "A")
        s.books = [book]; s.selectedBookID = "b_1"; s.page = .book; s.libraryLoaded = true
        s.renderSelections["b_1"] = SectionSelection(order: ["s01"], selected: ["s01"])
        s.renderPages["b_1"] = .setup; s.renderChoosing = ["b_1"]
        s.readerEnded = "b_1/s05"
        s.readerSelection = ReaderSelection(bookID: "b_1", sectionID: "s05", documentID: "d", selection: SentenceSelection())
        s.deletingBookIDs = ["b_1"]; s.queueSheetBookIDs = ["b_1"]; s.alert = "From the old Studio"
        let audio = tempDir().appending(path: "t_1.m4a"); try Data("a".utf8).write(to: audio)
        s.audioFiles["t_1"] = audio
        s.adopt(localClient(StubServer()))
        #expect(!s.libraryLoaded && s.renderSelections.isEmpty && s.renderPages.isEmpty && s.renderChoosing.isEmpty)
        #expect(s.readerEnded == nil && s.readerSelection == nil && s.selectedBookID == nil && s.page == .home)
        #expect(s.deletingBookIDs == nil && s.queueSheetBookIDs == nil && s.alert == nil)
        #expect(s.connection == .connecting && s.gpu.history.values.isEmpty)
        #expect(s.audioFiles.isEmpty && !FileManager.default.fileExists(atPath: audio.path))   // temp audio deleted
    }

    @Test func anAnswerFromTheOldStudioIsDroppedAfterASwitch() async throws {
        let old = StubServer(); try await old.on("GET /studio/books", fixture: "books")
        let gate = RequestGate()
        let client = APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()),
                               transport: { request in
                                   if request.url?.path == "/studio/books" { await gate.hold() }   // on its way back
                                   return try await old.handle(request)
                               })
        let s = state(client)
        s.handle(.event(.status(try status(.remote))))
        let load = try #require(s.studioDataTask)
        #expect(await eventually { await gate.held > 0 })
        s.adopt(localClient(StubServer()))
        #expect(load.isCancelled && s.studioDataTask == nil)
        await gate.open()
        await load.value
        #expect(s.books.isEmpty && !s.libraryLoaded && s.selectedBookID == nil && s.studioDataTask == nil)
    }

    @Test func theStudiosFoldersAreNeverSavedOnThisMac() async throws {
        let here = StubServer(); try await here.on("PATCH /studio/settings", fixture: "settings")
        let s = state(remoteClient(StubServer()))
        s.prefs = try decodeFixture(StudioPrefs.self, "settings")
        var draft = SettingsDraft(prefs: s.prefs, generation: s.connectionGeneration)
        draft.prefs?.outputDir = "/Volumes/Studio/Audiobooks"            // edited while connected to the Studio
        #expect(draft.canSave(current: s.prefs, generation: s.connectionGeneration))
        s.adopt(localClient(here))                                       // Settings › Connection › This Mac
        #expect(!draft.canSave(current: s.prefs, generation: s.connectionGeneration))
        await s.updatePrefs(draft.prefs!, generation: draft.generation)  // a Save that raced the switch
        #expect(await here.requests.isEmpty)
        draft.sync(prefs: s.prefs, generation: s.connectionGeneration)
        #expect(draft.prefs == nil && draft.generation == s.connectionGeneration)
    }

    @Test func aRemoteSaveLeavesTheStudiosFoldersOut() async throws {
        var edited = try decodeFixture(StudioPrefs.self, "settings")
        edited.batchHoldoffS = 75; edited.outputDir = "~/Elsewhere"
        let patch = { (server: StubServer) async in await server.requests.first { $0.httpMethod == "PATCH" } }
        let studio = StubServer(); try await studio.on("PATCH /studio/settings", fixture: "settings")
        let remote = state(remoteClient(studio)); remote.prefs = try decodeFixture(StudioPrefs.self, "settings")
        await remote.updatePrefs(edited, generation: remote.connectionGeneration)
        let sent = try #require(bodyJSON(await patch(studio)))
        #expect(sent["output_dir"] == nil && sent["apple_books_dir"] == nil)    // read-only remotely: never sent
        #expect(sent["batch_holdoff_s"] as? Double == 75 && sent["default_voice"] as? String == "drama3-narrator")
        #expect(remote.prefs?.outputDir == "~/Audiobooks")                       // the Studio's answer is shown
        let here = StubServer(); try await here.on("PATCH /studio/settings", fixture: "settings")
        let local = state(localClient(here)); local.prefs = try decodeFixture(StudioPrefs.self, "settings")
        await local.updatePrefs(edited)
        let sentHere = try #require(bodyJSON(await patch(here)))
        #expect(sentHere["output_dir"] as? String == "~/Elsewhere" && sentHere["apple_books_dir"] as? String == edited.appleBooksDir)
    }

    @Test func aDraftFollowsTheSettingsOnlyWhileUntouched() throws {
        let saved = try decodeFixture(StudioPrefs.self, "settings")
        var changed = saved; changed.batchHoldoffS = 90
        var draft = SettingsDraft(prefs: nil, generation: 0)
        draft.sync(prefs: saved, generation: 0); #expect(draft.prefs == saved)          // nil: takes them
        draft.sync(prefs: changed, generation: 0); #expect(draft.prefs == changed)      // untouched: follows
        draft.prefs?.llmModel = "mine"
        draft.sync(prefs: saved, generation: 0); #expect(draft.prefs?.llmModel == "mine")  // touched: kept
        #expect(draft.canSave(current: saved, generation: 0) && !draft.canSave(current: saved, generation: 1))
        draft.sync(prefs: saved, generation: 1); #expect(draft.prefs == saved && draft.generation == 1)
        #expect(!draft.canSave(current: saved, generation: 1))                          // nothing changed
    }

    @Test func aRemoteImportUploadsAndALocalOneSendsThePath() async throws {
        let server = StubServer()
        try await server.on("POST /studio/books/upload", fixture: "book"); try await server.on("POST /studio/books", fixture: "book")
        let file = FileManager.default.temporaryDirectory.appending(path: "imp-\(UUID().uuidString).epub")
        try Data("e".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        await state(remoteClient(server)).importBook(at: file)
        let sent = await server.requests.map { "\($0.httpMethod!) \($0.url!.path)" }
        #expect(sent.contains("POST /studio/books/upload") && !sent.contains("POST /studio/books"))
        #expect(FileManager.default.fileExists(atPath: file.path))                     // the book itself stays
        let localServer = StubServer(); try await localServer.on("POST /studio/books", fixture: "book")
        await state(localClient(localServer)).importBook(at: file)
        let imported = await localServer.requests.first { $0.httpMethod == "POST" && $0.url?.path == "/studio/books" }
        #expect(bodyJSON(imported)?["path"] as? String == file.path)
        #expect(!(await localServer.requests.contains { $0.url?.path == "/studio/books/upload" }))
    }

    @Test(arguments: [200, 413])
    func aRemoteFolderImportLeavesNoZipBehind(_ answer: Int) async throws {
        let name = "Snow-\(UUID().uuidString).epub"
        let folder = tempDir().appending(path: name)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: folder.appending(path: "META-INF"), withIntermediateDirectories: true)
        try Data("<container/>".utf8).write(to: folder.appending(path: "META-INF/container.xml"))
        let server = StubServer()
        if answer == 200 { try await server.on("POST /studio/books/upload", fixture: "book") }
        else { await server.on("POST /studio/books/upload", status: answer, json: #"{"error":{"message":"Too large"}}"#) }
        let zips = Locked<[URL]>([])
        let client = APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()),
                               transport: { request in
                                   if request.url?.path == "/studio/books/upload" { zips.withLock { $0 += uploadZips(named: name) } }
                                   return try await server.handle(request)
                               })
        let s = state(client)
        await s.importBook(at: folder)
        #expect(zips.value.count == 1)                                                   // it was zipped and sent
        #expect(zips.value.allSatisfy { !FileManager.default.fileExists(atPath: $0.deletingLastPathComponent().path) })
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "META-INF/container.xml").path))
        if answer != 200 { #expect(s.alert == "Too large") }
    }

    @Test func aBookTooLargeToUploadSaysSoAndSendsNothing() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "big-\(UUID().uuidString).pdf")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: file) }
        let h = try FileHandle(forWritingTo: file); try h.truncate(atOffset: UInt64(BookUpload.maxBytes) + 1); try h.close()
        let server = StubServer()
        let s = state(remoteClient(server))
        await s.importBook(at: file)
        #expect(s.alert == BookUpload.tooLarge && !s.importing)
        #expect(await server.requests.isEmpty)
    }

    @Test func openingAnICloudBookRemotelyAsksTheStudio() async throws {
        let server = StubServer()
        await server.on("POST /studio/discovered/d_2/import", status: 409, json: #"{"error":{"message":"in iCloud","code":"in_icloud"}}"#)
        await server.on("POST /studio/discovered/d_2/download", json: #"{"requested": true}"#)
        let s = state(remoteClient(server))
        let item = LibraryItem(key: "d_2", kind: "discovered", name: "Cloud.epub", title: "Cloud", availability: .inIcloud)
        s.libraryInfo = LibraryInfo(items: [item])
        let opening = Task { await s.ensureImported(item) }
        let asked = await eventually { await server.requests.contains { $0.url?.path == "/studio/discovered/d_2/download" } }
        opening.cancel()                 // it waits for the Studio's scans next: stop it so nothing outlives the test
        _ = await opening.value
        #expect(asked)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSwitchStopsAnImportWaitingOnTheOldStudio() async throws {
        let server = StubServer()
        await server.on("POST /studio/discovered/d_2/import", status: 409, json: #"{"error":{"message":"in iCloud","code":"in_icloud"}}"#)
        await server.on("POST /studio/discovered/d_2/download", json: #"{"requested": true}"#)
        let s = state(remoteClient(server))
        let item = LibraryItem(key: "d_2", kind: "discovered", name: "Cloud.epub", title: "Cloud", availability: .inIcloud)
        let opening = Task { await s.ensureImported(item) }
        #expect(await eventually { await server.requests.contains { $0.url?.path == "/studio/discovered/d_2/download" } })
        s.adopt(localClient(StubServer()))
        #expect(await opening.value == nil)          // ends at its next wait (one 2 s interval), not after 5 minutes
        #expect(s.importSteps.isEmpty && s.alert == nil)
    }

    @Test func theRemoteGPUGraphFollowsTheStatus() async throws {
        let s = state(remoteClient(StubServer()))
        s.handle(.event(.status(try status(.remote, gpu: 64))))
        await s.gpu.sampleNow()
        #expect(s.gpu.current == 64)
        s.adopt(remoteClient(StubServer()))          // another Studio: the old one's graph and value are gone
        #expect(s.gpu.history.values.isEmpty)
        await s.gpu.sampleNow()
        #expect(s.gpu.current == nil)
    }

    @Test func whatIsShownAndSaidRemotely() {
        #expect(ControlsShown(remote: true) == ControlsShown(serviceControls: false, finderActions: false, folderSettingsEditable: false))
        #expect(ControlsShown(remote: false).serviceControls)
        #expect(ConnectionCopy.serviceDownTitle(remote: true) == "Can't reach the Studio")
        #expect(ConnectionCopy.unreachable(remote: true) == "The Studio isn't answering. Check that it is awake and connected to Tailscale.")
        #expect(ConnectionCopy.serviceDownDetail(remote: true, host: "mac-studio.tailnet.ts.net")
                == "Lectern on mac-studio.tailnet.ts.net isn't answering. Check that the Studio is awake and connected to Tailscale.")
    }

    @Test func anUnreachableStudioIsNamedInMessages() {
        let remote = state(remoteClient(StubServer())), local = state(localClient(StubServer()))
        #expect(remote.message(APIClientError.unreachable("x")) == ConnectionCopy.unreachable(remote: true))
        #expect(local.message(APIClientError.unreachable("x")) == "The Lectern service is not running.")
    }
}

/// The `lectern-upload-*` zips named `name` in the temporary directory (the one an upload is sending).
private func uploadZips(named name: String) -> [URL] {
    let tmp = FileManager.default.temporaryDirectory
    let dirs = (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
    return dirs.filter { $0.lastPathComponent.hasPrefix("lectern-upload-") }
        .map { $0.appending(path: name) }
        .filter { FileManager.default.fileExists(atPath: $0.path) }
}
