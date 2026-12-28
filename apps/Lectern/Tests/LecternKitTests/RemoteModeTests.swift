import AppKit
import Foundation
import Testing
@testable import LecternKit

@MainActor @Suite("Remote mode") struct RemoteModeTests {
    /// No gpuSource: the remote one is chosen. Imports wait 10 ms between scans, and asking this Mac's iCloud (the
    /// real Apple Books folder, `brctl`) is a tripwire.
    private func state(_ client: APIClient) -> AppState {
        let s = AppState(client: client, readerMemory: ReaderMemory(defaults: nil))
        s.importPollInterval = 0.01
        s.requestLocalICloudDownload = { _, _ in
            Issue.record("This Mac's iCloud was asked for a book: tests never touch the real Apple Books folder")
            throw CocoaError(.featureUnsupported)
        }
        return s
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
        // Everything else read from the old Studio, so each reset below is seen to happen.
        s.voices = [Voice(id: "studio-voice", name: "Studio", model: "drama3")]
        s.palette = try decodeFixture(Palette.self, "palette")
        s.passages["b_1"] = Passage(sectionId: "s05", start: 0, end: 1, title: "Snow", words: 10)
        let text = SectionText(id: "s05", title: "", paragraphs: [])
        s.live = LiveSession(document: ReaderDocument(bookID: "b_1", text: text, title: ""), current: 0)
        s.alignJobs["j_align"] = "b_1/s05"; s.alignAsked = ["b_1/s05"]
        s.covers["b_1"] = NSImage(size: NSSize(width: 1, height: 1))
        s.sectionTexts["b_1/s05"] = try decodeFixture(SectionText.self, "section")
        let takes = try decodeFixture(TakesResponse.self, "takes").takes
        let take = try #require(takes.first)
        s.takes["b_1"] = takes; s.selectedTakeID = take.id; s.comparison.toggle(take)
        let job = try decodeFixture(JobSummary.self, "job")
        s.jobs[job.id] = job; s.queue = try decodeFixture(RenderQueue.self, "queue")
        s.importSteps["d_1"] = .preparing; s.librarySelection = ["b_1"]; s.libraryFetchedAt = 1
        s.readingProblems["b_1/s05"] = "Its narrated files are gone."
        s.readerItem = .chapter(bookID: "b_1", sectionID: "s05")
        s.liveAhead["d#0"] = LiveAudio(sentences: [], durationS: 1, file: nil)
        s.selectedSectionID = "s05"
        #expect(!s.voices.isEmpty && s.palette != nil && !s.passages.isEmpty && s.live != nil && s.comparison != TakeComparison())
        let before = s.connectionGeneration
        s.adopt(localClient(StubServer()))
        #expect(s.books.isEmpty && s.libraryInfo == nil && s.status == nil && s.prefs == nil && s.readings.isEmpty)
        #expect(s.voices.isEmpty && s.palette == nil && s.passages.isEmpty && s.live == nil && s.alignJobs.isEmpty)
        #expect(s.alignAsked.isEmpty && s.covers.isEmpty && s.sectionTexts.isEmpty && s.selectedSectionID == nil)
        #expect(s.takes.isEmpty && s.selectedTakeID == nil && s.comparison == TakeComparison())
        #expect(s.jobs.isEmpty && s.queue == nil && s.importSteps.isEmpty && s.librarySelection.isEmpty && s.libraryFetchedAt == nil)
        #expect(s.readingProblems.isEmpty && s.readerItem == nil && s.liveAhead.isEmpty)
        #expect(!s.isRemote && s.connectionGeneration == before + 1)
    }

    @Test func aSwitchForgetsTheOldStudiosVoices() async throws {
        let s = state(remoteClient(StubServer()))
        var theirs = StyleSettings.defaults(voice: "studio-only")            // a voice only the Studio has
        theirs.direction = "for that book"
        s.setTuneDraft(theirs, bookID: "b_1"); s.setBookStyle(.custom(theirs), bookID: "b_1")
        let here = StubServer()
        await here.on("GET /studio/settings", json: #"{"batch_holdoff_s":60,"enrich_holdoff_s":300,"output_dir":"~/A","asr_check":true,"llm_model":"m","default_voice":"here-voice"}"#)
        s.adopt(localClient(here))
        #expect(s.tuneDraft("b_1") == .defaults() && s.bookStyle("b_1").settings == .defaults())
        await s.loadStudioData()
        #expect(s.tuneDraft("b_1").voice == "here-voice" && s.bookStyle("b_1").settings.voice == "here-voice")   // this Mac's default voice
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
        s.styleEdit = StyleEdit(bookID: "b_1")
        let audio = tempDir().appending(path: "t_1.m4a"); try Data("a".utf8).write(to: audio)
        s.audioFiles["t_1"] = audio
        s.adopt(localClient(StubServer()))
        #expect(!s.libraryLoaded && s.renderSelections.isEmpty && s.renderPages.isEmpty && s.renderChoosing.isEmpty)
        #expect(s.readerEnded == nil && s.readerSelection == nil && s.selectedBookID == nil && s.page == .home)
        #expect(s.deletingBookIDs == nil && s.queueSheetBookIDs == nil && s.alert == nil && s.styleEdit == nil)
        #expect(s.connection == .connecting && s.gpu.history.values.isEmpty)
        #expect(s.audioFiles.isEmpty && !FileManager.default.fileExists(atPath: audio.path))   // temp audio deleted
    }

    @Test func anAnswerFromTheOldStudioIsDroppedAfterASwitch() async throws {
        let old = StubServer(); try await old.on("GET /studio/books", fixture: "books")
        let gate = RequestGate()
        let s = state(gatedClient(old, holding: "/studio/books", gate: gate))
        s.handle(.event(.status(try status(.remote))))
        let load = try #require(s.studioDataTask)
        #expect(await eventually { await gate.held > 0 })
        s.adopt(localClient(StubServer()))
        #expect(load.isCancelled && s.studioDataTask == nil)
        await gate.open()
        await load.value
        #expect(s.books.isEmpty && !s.libraryLoaded && s.selectedBookID == nil && s.studioDataTask == nil)
    }

    @Test(arguments: [true, false])
    func aQueueAnswerFromTheOldStudioIsDropped(_ oldHasQueue: Bool) async throws {
        let old = StubServer()
        if oldHasQueue { try await old.on("GET /studio/queue", fixture: "queue") }        // else 404: an older service
        let gate = RequestGate()
        let s = state(gatedClient(old, holding: "/studio/queue", gate: gate))
        let refresh = Task { await s.refreshQueue() }
        #expect(await eventually { await gate.held > 0 })
        s.adopt(localClient(StubServer()))
        await gate.open()
        await refresh.value
        #expect(s.queue == nil && s.jobs.isEmpty && s.queueSupported && s.alert == nil)
    }

    @Test func aReadingFromTheOldStudioIsDroppedAndNoAlignIsAsked() async throws {
        let path = "/studio/books/b_ab12cd34/sections/s05/reading"
        let old = StubServer(); try await old.on("GET \(path)", fixture: "reading_sentences")   // sentence timings: wants aligning
        let gate = RequestGate()
        let s = state(gatedClient(old, holding: path, gate: gate))
        let load = Task { await s.loadReading(bookID: "b_ab12cd34", sectionID: "s05") }
        #expect(await eventually { await gate.held > 0 })
        let here = StubServer()
        s.adopt(localClient(here))
        await gate.open()
        await load.value
        #expect(s.readings.isEmpty && s.alignAsked.isEmpty && s.jobs.isEmpty)
        #expect(await here.requests.isEmpty)                                     // no align asked of this Mac's service
    }

    @Test func anErrorFromTheOldStudioIsNotShownOnTheNewOne() async throws {
        let old = StubServer()                                                    // answers 404 to the book
        let gate = RequestGate()
        let s = state(gatedClient(old, holding: "/studio/books/b_1", gate: gate))
        let load = Task { await s.reloadBook(id: "b_1") }
        #expect(await eventually { await gate.held > 0 })
        s.adopt(localClient(StubServer()))
        await gate.open()
        await load.value
        #expect(s.alert == nil && s.books.isEmpty)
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

    @Test func aChangeMadeOnTheStudioIsNeverSentToThisMac() async throws {
        let here = StubServer(); try await here.on("PATCH /studio/settings", fixture: "settings")
        let studio = StubServer()
        let s = state(remoteClient(studio))
        s.prefs = try decodeFixture(StudioPrefs.self, "settings")
        let made = s.connectionGeneration
        s.adopt(localClient(here))                                       // Settings › Connection › This Mac
        for change in [PrefChange.outputDir("/Volumes/Studio/Audiobooks"), .batchHoldoffS(75)] {
            #expect(await s.changePref(change, generation: made) == nil)  // dropped: no error on the new one either
        }
        #expect(await here.requests.isEmpty)
        #expect(await studio.requests.isEmpty)
        #expect(s.prefs == nil)
    }

    @Test(arguments: [PrefChange.outputDir("~/Elsewhere"), .appleBooksDir("~/Elsewhere"), .remoteBrowse(true)])
    func theStudiosOwnSettingsAreRefusedHereWithoutAsking(_ change: PrefChange) async throws {
        let studio = StubServer(); try await studio.on("PATCH /studio/settings", fixture: "settings")
        let remote = state(remoteClient(studio)); remote.prefs = try decodeFixture(StudioPrefs.self, "settings")
        let editor = SettingsEditor(state: remote)
        editor.change(change)
        #expect(editor.errors == [change.key: "This can only be changed on the Studio."] && editor.shown == remote.prefs)
        await editor.flush()
        #expect(await remote.changePref(change, generation: remote.connectionGeneration) == editor.errors[change.key])
        #expect(await studio.requests.isEmpty)
        editor.change(.batchHoldoffS(75))                                 // any other setting is the Studio's to save
        await editor.flush()
        #expect(bodyJSON(await studio.last)?.keys.sorted() == ["batch_holdoff_s"])
        let here = StubServer(); try await here.on("PATCH /studio/settings", fixture: "settings")
        let local = state(localClient(here)); local.prefs = try decodeFixture(StudioPrefs.self, "settings")
        #expect(await local.changePref(change, generation: local.connectionGeneration) == nil)
        #expect(bodyJSON(await here.last)?.keys.sorted() == [change.key.rawValue])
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

    @Test func aSwitchStopsAnImportWaitingOnTheOldStudio() async throws {
        let server = StubServer()
        await server.on("POST /studio/discovered/d_2/import", status: 409, json: #"{"error":{"message":"in iCloud","code":"in_icloud"}}"#)
        await server.on("POST /studio/discovered/d_2/download", json: #"{"requested": true}"#)
        let s = state(remoteClient(server))
        let item = LibraryItem(key: "d_2", kind: "discovered", name: "Cloud.epub", title: "Cloud", availability: .inIcloud)
        let done = Locked(false)
        let opening = Task { let id = await s.ensureImported(item); done.withLock { $0 = true }; return id }
        #expect(await eventually { await server.requests.contains { $0.url?.path == "/studio/discovered/d_2/download" } })
        s.adopt(localClient(StubServer()))
        let stopped = await eventually { done.value }    // at its next wait, not after the importer's 5 minutes
        opening.cancel()                                   // matters only if it didn't stop: nothing outlives the test
        #expect(stopped)
        #expect(await opening.value == nil)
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
        #expect(ControlsShown(remote: true) == ControlsShown(serviceControls: false, finderActions: false, folderSettingsEditable: false,
                                                            browseSwitchEditable: false))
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

    @Test func theAppStatesKeyStoreFollowsTheClient() {
        let given = RemoteKeyStore(url: tempDir().appending(path: "given.key"))
        let local = AppState(client: localClient(StubServer()), preview: true, remoteKeyStore: given)
        #expect(local.remoteKeyStore.url == given.url)
        let client = remoteClient(StubServer())
        let remote = AppState(client: client, preview: true, remoteKeyStore: given)
        #expect(remote.remoteKeyStore.url == client.tokenProvider.fileURL)
        #expect(given.read() == nil)   // creating the state read and wrote nothing
    }

    @Test func theRemotePreviewHasItsOwnSavedKey() {
        let s = PreviewData.appState(remote: true)
        #expect(s.isRemote && s.status?.caller == .remote && !s.controls.finderActions)
        #expect(s.remoteKeyStore.read() == "demo-remote-key")
        #expect(s.remoteKeyStore.url != RemoteKeyStore.standard.url)
        #expect(s.client.baseURL.absoluteString == "https://mac-studio.example.ts.net")
        #expect(!PreviewData.appState().isRemote)
        // Demo and snapshot runs never look at this Mac's real remote.key.
        let plain = PreviewData.appState()
        #expect(plain.remoteKeyStore.url != RemoteKeyStore.standard.url && plain.remoteKeyStore.read() == nil)
        // Remote previews reuse one path, so runs don't pile up key files.
        #expect(PreviewData.appState(remote: true).remoteKeyStore.url == s.remoteKeyStore.url)
    }

    @Test func aLiveReadingProblemNamesTheStudioWhenRemote() {
        #expect(AppState.liveProblem(APIClientError.unreachable("x"), remote: true) == ConnectionCopy.unreachable(remote: true))
        #expect(AppState.liveProblem(APIClientError.unreachable("x")) == "The Lectern service is not running.")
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

