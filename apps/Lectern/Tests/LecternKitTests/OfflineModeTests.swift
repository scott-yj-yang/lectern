import Foundation
import Testing
@testable import LecternKit

@MainActor @Suite("Offline mode") struct OfflineModeTests {

    @Test func noStoreUnlessAskedAndMakingOneTouchesNoDisk() {
        #expect(AppState(client: remoteClient(StubServer()), readerMemory: ReaderMemory(defaults: nil)).offline == nil)
        let base = tempDir().appending(path: "Offline")
        let s = AppState(client: remoteClient(StubServer()), readerMemory: ReaderMemory(defaults: nil), offlineBase: base)
        #expect(s.offline != nil && !FileManager.default.fileExists(atPath: base.path))
        #expect(AppState(client: localClient(StubServer()), readerMemory: ReaderMemory(defaults: nil), offlineBase: base).offline == nil)
    }

    @Test func aRemoteAppWithoutTheStudioIsOfflineALocalOneNever() throws {
        let (s, _) = try offlineAppState()
        s.handle(.connection(.unreachable("no route"))); #expect(s.isOffline)
        let local = AppState(client: localClient(StubServer()), readerMemory: ReaderMemory(defaults: nil), offlineBase: tempDir())
        local.handle(.connection(.unreachable("no route"))); #expect(!local.isOffline)
    }

    @Test func offlineTheLibraryIsTheDownloadedBooks() throws {
        let (s, _) = try offlineAppState()
        s.handle(.connection(.unreachable("x")))
        #expect(s.books.map(\.id) == ["b_off1"] && s.libraryInfo?.items.map(\.key) == ["b_off1"])
    }

    @Test func offlineTheReaderPlaysTheStoredChapter() async throws {
        let (s, store) = try offlineAppState(); s.setWorkOffline(true)
        await s.loadReading(bookID: "b_off1", sectionID: "s01")
        let doc = try #require(s.readerDocument(bookID: "b_off1", sectionID: "s01"))
        await s.playReader(doc, at: 0)
        #expect(s.player.source == .file(store.chapterAudio(bookID: "b_off1", sectionID: "s01")!))
    }

    @Test func offlinePagesAndResourcesComeFromTheStore() async throws {
        let (s, _) = try offlineAppState(); s.setWorkOffline(true)
        let fetch = s.bookPageFetcher()
        let (page, _) = try await fetch("/studio/books/b_off1/pages/s01")
        #expect(String(decoding: page, as: UTF8.self).contains(#"<base href="lectern-book://book/studio/books/b_off1/epub/OEBPS/ch1.xhtml">"#))
        let (css, mime) = try await fetch("/studio/books/b_off1/epub/OEBPS/css/style.css")
        #expect(!css.isEmpty && mime == "text/css")
        await #expect(throws: (any Error).self) { _ = try await fetch("/studio/books/b_off1/epub/OEBPS/ch1.xhtml") }
    }

    @Test func onlineAStaleCopyIsNotPlayedForTheNewRender() async throws {
        let (s, store) = try offlineAppState()                        // s01 stored with j_1
        let doc = ReaderDocument(bookID: "b_off1", reading: offlineReading("s01", jobID: "j_2"))
        await s.playReader(doc, at: 0)
        #expect(s.player.source == .stream(path: "/studio/books/b_off1/chapters/s01/audio"))
        await s.playReader(ReaderDocument(bookID: "b_off1", reading: offlineReading("s01", jobID: "j_1")), at: 0)
        #expect(s.player.source == .file(store.chapterAudio(bookID: "b_off1", sectionID: "s01")!))
    }

    // MARK: Beyond the plan's list

    /// A repackage keeps the job id: the stored copy is another render when its length differs (the stored reading's
    /// 3-decimal length against the online reading's, never the manifest's rounded one).
    @Test func onlineARepackagedChapterStreamsTheStudiosFile() async throws {
        let (s, _) = try offlineAppState()                             // s01 stored: j_1, 2 s
        await s.playReader(ReaderDocument(bookID: "b_off1", reading: offlineReading("s01", jobID: "j_1", durationS: 2.25)), at: 0)
        #expect(s.player.source == .stream(path: "/studio/books/b_off1/chapters/s01/audio"))
    }

    /// The same render, loaded from another source (a stream, then the stored copy once it is downloaded): a click
    /// loads the stored copy rather than seeking in the stream.
    @Test func theSameRenderFromAnotherSourceIsLoadedNotSeeked() async throws {
        let route = "/studio/books/b_off1/chapters/s01/audio"
        let server = StubServer()
        await server.on("GET \(route)", ranged: try m4a(seconds: 2, amplitude: 0), contentType: "audio/mp4")
        await server.on("GET /studio/books/b_off1/sections/s01/reading", json: try readingJSON("s01", "j_1"))
        let (s, store) = try offlineAppState(server)
        let audio = store.root.appending(path: "b_off1/chapters/s01.m4a"), aside = tempDir().appending(path: "s01.m4a")
        try FileManager.default.moveItem(at: audio, to: aside)        // not downloaded yet: streamed
        let doc = ReaderDocument(bookID: "b_off1", reading: offlineReading("s01", jobID: "j_1"))
        await s.playReader(doc, at: 0, autoplay: false)
        #expect(s.player.source == .stream(path: route))
        #expect(await eventually { s.player.duration > 0 })            // the stream is loaded and stays
        try FileManager.default.moveItem(at: aside, to: audio)        // now it is downloaded
        await s.playReader(doc, at: 0.5, autoplay: false)
        #expect(s.player.source == .file(audio))
    }

    @Test func offlineAChapterNotDownloadedSaysSo() async throws {
        let (s, _) = try offlineAppState(); s.setWorkOffline(true)
        await s.loadReading(bookID: "b_off1", sectionID: "s02")
        #expect(s.reading(bookID: "b_off1", sectionID: "s02")?.isPlayable == false)
        #expect(s.readingProblems["b_off1/s02"] == "Not rendered: reading it needs the Studio.")   // there is nothing to download
        s.books = [offlineBook(rendered: ["s01": "j_1", "s02": "j_1"])]
        await s.loadReading(bookID: "b_off1", sectionID: "s02")
        #expect(s.readingProblems["b_off1/s02"] == "This chapter isn't downloaded.")
        await s.loadReading(bookID: "b_off1", sectionID: "s01")
        #expect(s.reading(bookID: "b_off1", sectionID: "s01")?.audio?.jobId == "j_1" && s.readingProblems["b_off1/s01"] == nil)
    }

    /// Readings read from the Studio before the connection went are the stored ones once offline (the stored copy plays).
    @Test func goingOfflineTheReadingsAreTheStoredOnes() async throws {
        let (s, store) = try offlineAppState()
        s.readings["b_off1/s01"] = offlineReading("s01", jobID: "j_2")   // the Studio's newer render
        s.handle(.connection(.unreachable("x")))
        let doc = try #require(s.readerDocument(bookID: "b_off1", sectionID: "s01"))
        #expect(doc.audio?.jobId == "j_1")
        await s.playReader(doc, at: 0)
        #expect(s.player.source == .file(store.chapterAudio(bookID: "b_off1", sectionID: "s01")!))
    }

    @Test func offlineTheTextAndCoverComeFromTheStore() async throws {
        let server = StubServer()
        let (s, store) = try offlineAppState(server); s.setWorkOffline(true)
        await s.loadSection(bookID: "b_off1", sectionID: "s01")
        #expect(s.sectionText(bookID: "b_off1", sectionID: "s01")?.id == "s01")
        try store.write(try coverPNG(), "cover", bookID: "b_off1")
        await s.loadCover(bookID: "b_off1")
        #expect(s.covers["b_off1"] != nil)
        #expect(await server.requests.isEmpty)
    }

    @Test func offlineAChapterFromTheChapterListPlaysTheStoredCopy() async throws {
        let (s, store) = try offlineAppState(); s.setWorkOffline(true)
        await s.playChapter(bookID: "b_off1", sectionID: "s01", title: "Chapter 1")
        #expect(s.player.source == .file(store.chapterAudio(bookID: "b_off1", sectionID: "s01")!))
    }

    /// With nothing playing, a click in the text of a chapter that isn't downloaded, or was never rendered, says so; no player
    /// opens over it.
    @Test(arguments: [true, false]) func offlineAClickInAChapterThatIsntHereOpensNothing(isRendered: Bool) async throws {
        let server = StubServer()
        let (s, store) = try offlineAppState(server); s.setWorkOffline(true)
        if isRendered { s.books = [offlineBook(rendered: ["s01": "j_1", "s02": "j_1"])] }
        try store.write(Data(#"{"id":"s02","title":"s02","paragraphs":[{"id":"s02.p001","kind":"text","text":"One. Two."}]}"#.utf8),
                        "sections/s02.json", bookID: "b_off1")
        await s.loadReader(bookID: "b_off1", sectionID: "s02")
        let doc = try #require(s.readerDocument(bookID: "b_off1", sectionID: "s02"))
        #expect(doc.isLive)
        await s.playReader(doc, segment: 0, target: nil)
        #expect(s.alert == (isRendered ? "This chapter isn't downloaded." : "Not rendered: reading it needs the Studio."))
        #expect(s.live == nil && s.player.item == nil && s.nowPlaying == nil)
        #expect(await server.requests.filter { $0.url?.path.hasSuffix("/live") == true }.isEmpty)
    }

    /// The Studio goes while it reads a chapter live, and nothing of it is here to play: the chapter stays in the player, which
    /// says what a click there needs.
    @Test func aChapterReadLiveWhenTheStudioGoesNeedsIt() async throws {
        let server = StubServer()
        await server.on("POST /studio/books/b_off1/sections/s02/live", status: 503, json: #"{"error": {"message": "Server busy."}}"#)
        let (s, _) = try offlineAppState(server)
        defer { s.stopPlayback() }
        s.books = [offlineBook(rendered: ["s01": "j_1"])]
        s.sectionTexts["b_off1/s02"] = SectionText(id: "s02", title: "Two", paragraphs: [
            SectionParagraph(id: "s02.p001", kind: .text, text: "One. Two.")])
        let doc = try #require(s.readerDocument(bookID: "b_off1", sectionID: "s02"))
        await s.playReader(doc, segment: 0, target: nil)
        s.connection = .unreachable("lost")
        await s.playReader(doc, segment: 1, target: nil)
        #expect(s.live?.failure == "Needs the Studio" && s.alert == nil)
        #expect(s.player.item == .live(bookID: "b_off1", sectionID: "s02"))
    }

    /// A downloaded chapter plays on when you ask for one that isn't downloaded: from the page's own button, or by a
    /// click on one of its sentences.
    @Test(arguments: ["Play this chapter", "a sentence"])
    func offlineAChapterThatCannotPlayLeavesTheOnePlaying(_ how: String) async throws {
        let (s, store) = try offlineAppState(); s.setWorkOffline(true)
        defer { s.stopPlayback() }
        try store.write(LongSilence.audio, "chapters/s01.m4a", bookID: "b_off1")
        try store.write(Data(#"{"id":"s02","title":"s02","paragraphs":[{"id":"s02.p001","kind":"text","text":"One. Two."}]}"#.utf8),
                        "sections/s02.json", bookID: "b_off1")
        await s.playChapter(bookID: "b_off1", sectionID: "s01", title: "1")
        let playing = AudioPlayer.Item.chapter(bookID: "b_off1", sectionID: "s01")
        #expect(s.player.item == playing && s.player.isPlaying)
        await s.openReaderSection("s02", bookID: "b_off1")
        let page = try #require(s.readerDocument(bookID: "b_off1", sectionID: "s02"))
        #expect(page.isLive && page.isPlayable && !s.canPlay(page))
        if how == "a sentence" { await s.playReader(page, segment: 0, target: nil) } else { await s.playPage(page) }
        #expect(s.player.item == playing && s.player.isPlaying)
        #expect(s.player.source == .file(store.chapterAudio(bookID: "b_off1", sectionID: "s01")!))
        #expect(s.live == nil && s.nowPlaying?.isLoading == false)
        #expect(s.alert == "Not rendered: reading it needs the Studio.")
    }

    @Test func workOfflineIsOfflineWhileTheStudioAnswers() throws {
        let (s, _) = try offlineAppState()
        s.connection = .live
        #expect(!s.isOffline)
        s.setWorkOffline(true)
        #expect(s.isOffline && s.books.map(\.id) == ["b_off1"])
    }

    @Test func onlineTheLibraryIsSavedForOfflineOnceABookIsStored() async throws {
        let server = StubServer()
        let info = LibraryInfo(items: [LibraryItem(key: "b_off1", title: "Offline", status: .reading),
                                       LibraryItem(key: "b_2", title: "Other")])
        await server.on("GET /studio/library", json: try jsonText(info))
        let (s, store) = try offlineAppState(server)
        await s.refreshLibrary()
        #expect(store.library()?.items.map(\.key) == ["b_off1", "b_2"])
        s.handle(.connection(.unreachable("x")))
        #expect(s.libraryInfo?.items.map(\.key) == ["b_off1"] && s.libraryItem(bookID: "b_off1")?.status == .reading)
    }

    /// The Library page asks every few seconds while a listed book is in iCloud: an answer the same as the last one
    /// saved isn't written to the stored library again, a changed one is.
    @Test func anUnchangedLibraryIsNotSavedAgain() async throws {
        let server = StubServer()
        let info = LibraryInfo(items: [LibraryItem(key: "b_off1", title: "Offline"), LibraryItem(key: "b_2", title: "Other")])
        await server.on("GET /studio/library", json: try jsonText(info))
        let (s, store) = try offlineAppState(server)
        await s.refreshLibrary()
        #expect(store.library() == info)
        let marker = LibraryInfo(items: [LibraryItem(key: "b_off1", title: "Marker")])
        try store.saveLibrary(marker)                  // stands in for "not written again"
        let fetchedAt = try #require(s.libraryFetchedAt)
        try await Task.sleep(for: .milliseconds(5))
        await s.refreshLibrary()
        #expect(store.library() == marker && s.libraryInfo == info)
        #expect(try #require(s.libraryFetchedAt) > fetchedAt)   // still counts as fresh
        var changed = info
        changed.items[1].title = "Renamed"
        await server.on("GET /studio/library", json: try jsonText(changed))
        await s.refreshLibrary()
        #expect(store.library() == changed && s.libraryInfo == changed)
    }

    // MARK: Download state

    @Test func storedChaptersAndBadgesAreShownAndAStaleOneOnlineOnly() throws {
        let (s, _) = try offlineAppState()
        s.books = [offlineBook(rendered: ["s01": "j_2", "s02": "j_1"])]      // the Studio re-rendered s01
        s.refreshDownloadState()
        #expect(s.chapterDownloads["b_off1/s01"] == .updateAvailable(bytes: 300_000))
        #expect(s.downloadBadges["b_off1"] == .updateAvailable(1))
        #expect(s.downloadsTotalBytes > 300_000)
        s.handle(.connection(.unreachable("x")))                              // the stored listing; nothing to update from
        #expect(s.chapterDownloads["b_off1/s01"] == .downloaded(bytes: 300_000))
        #expect(s.downloadBadges["b_off1"] == .downloaded)
    }

    @Test func aRunningDownloadShowsAndEndsStored() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let gate = RequestGate()
        let client = gatedClient(server, holding: "/studio/books/b_off1/chapters/s02/audio", gate: gate)
        let (s, _) = try offlineAppState(server, client: client)
        s.downloads?.downloadChapters(["s02", "s03"], bookID: "b_off1")
        #expect(await eventually { s.chapterDownloads["b_off1/s02"] == .downloading(0) })
        #expect(s.chapterDownloads["b_off1/s03"] == .queued)
        await gate.open()
        await s.downloads?.idle()
        #expect(await eventually { s.chapterDownloads["b_off1/s02"] == .downloaded(bytes: 300_000) })
        #expect(s.chapterDownloads["b_off1/s03"] == nil)                       // not rendered on the Studio: failed
    }

    // MARK: Connections

    @Test func reconnectingResumesDownloads() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let down = Locked(true)
        let client = APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()),
                               transport: { request in
                                   if down.value { throw URLError(.notConnectedToInternet) }
                                   return try await server.handle(request)
                               })
        let (s, store) = try offlineAppState(server, client: client)
        s.downloads?.downloadChapters(["s02"], bookID: "b_off1")
        await s.downloads?.idle()                                            // stopped: the Studio can't be reached
        #expect(s.downloads?.queue == [.chapter(bookID: "b_off1", sectionID: "s02")])
        s.handle(.connection(.unreachable("no route")))
        #expect(s.isOffline)
        down.withLock { $0 = false }
        s.handle(.connection(.live))
        #expect(await eventually { store.chapterAudio(bookID: "b_off1", sectionID: "s02") != nil })
    }

    @Test func anotherStudioGetsItsOwnStoreAndTheOldDownloadStopsQueued() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let gate = RequestGate()
        let (s, old) = try offlineAppState(server, client: gatedClient(server, holding: "/studio/books/b_off1/chapters/s02/audio", gate: gate))
        let oldDownloads = try #require(s.downloads)
        oldDownloads.downloadChapters(["s02"], bookID: "b_off1")
        #expect(await eventually { await gate.held == 1 })
        s.workOffline = true

        s.adopt(remoteClient(StubServer(), base: "https://other.example.ts.net"))
        await gate.open()
        await oldDownloads.idle()
        #expect(old.manifest(bookID: "b_off1")?.chapters["s02"] == nil)       // stopped before it was stored
        #expect(try savedQueue(old).jobs == [.chapter(bookID: "b_off1", sectionID: "s02")])   // and kept for later
        #expect(s.offline != nil && s.offline?.root != old.root && s.downloads !== oldDownloads)
        #expect(!s.workOffline && s.chapterDownloads.isEmpty && s.downloadBadges.isEmpty)

        s.adopt(localClient(StubServer()))
        #expect(s.offline == nil && s.downloads == nil)
    }

    /// The same Studio again (Connect with a new key): the stopped manager lets go of the store before a new one takes
    /// it, so two never write it at once; the new one then picks the queue up.
    @Test func theSameStudioAgainWaitsForTheStoppedDownloadToLetGo() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let gate = RequestGate()
        let (s, store) = try offlineAppState(server, client: gatedClient(server, holding: "/studio/books/b_off1/chapters/s02/audio", gate: gate))
        let old = try #require(s.downloads)
        old.downloadChapters(["s02"], bookID: "b_off1")
        #expect(await eventually { await gate.held == 1 })
        s.adopt(remoteClient(server))                                    // https://studio.example.ts.net again
        #expect(s.offline?.root == store.root && s.downloads == nil)
        await gate.open()
        #expect(await eventually { s.downloads != nil })
        #expect(s.downloads !== old && store.chapterAudio(bookID: "b_off1", sectionID: "s02") == nil)
        s.downloads?.resume()                                            // as `start()` does
        await s.downloads?.idle()
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s02") != nil)
    }
}

// MARK: - Fix round 1

extension OfflineModeTests {
    /// A remote client to https://studio.example.ts.net whose requests fail as unreachable while `down` holds.
    private func flakyClient(_ server: StubServer, down: Locked<Bool>) -> APIClient {
        APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()),
                  transport: { request in
                      if down.value { throw URLError(.notConnectedToInternet) }
                      return try await server.handle(request)
                  })
    }

    /// The Studio is awake and its service is stopped: nothing can be had from it, so the downloaded books come up by
    /// themselves, and go once the service runs. The Settings window still says what to do.
    @Test(arguments: [false, true]) func aStoppedServiceOnTheStudioIsOfflineToo(_ wasAsleep: Bool) async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let down = Locked(true)
        let (s, store) = try offlineAppState(server, client: flakyClient(server, down: down))
        s.downloads?.downloadChapters(["s02"], bookID: "b_off1")
        await s.downloads?.idle()                                            // stopped: no Studio
        (s.status, s.connection) = (PreviewData.status, .live)
        s.books = [offlineBook(rendered: ["s01": "j_1"]), offlineBook(id: "b_2", rendered: [:])]
        if wasAsleep { s.handle(.connection(.unreachable("no route"))) }
        for _ in 0..<2 {
            s.handle(.problem(ConnectionCopy.studioStopped))                 // every 4 s
            #expect(s.isOffline && s.books.map(\.id) == ["b_off1"])
            #expect(s.alert == nil && !s.serviceUp && s.serviceSummary.text == "Offline")
        }
        #expect(s.connectionLine.text == ConnectionCopy.studioStopped && s.settingsNotice?.text == ConnectionCopy.studioStopped)
        down.withLock { $0 = false }
        s.handle(.connection(.live))
        s.handle(.event(.status(PreviewData.status)))
        #expect(!s.isOffline && s.connectionProblem == nil)
        #expect(await eventually { s.books.map(\.id) != ["b_off1"] || store.chapterAudio(bookID: "b_off1", sectionID: "s02") != nil })
    }

    /// A download under way when the service stops waits for it, as it does for a Studio that is asleep.
    @Test func aDownloadWaitsForAStoppedService() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let isStopped = Locked(true)
        let (s, store) = try offlineAppState(server, client: APIClient(baseURL: URL(string: "https://studio.example.ts.net")!,
                                                                       token: .remoteKey(remoteKeyStore()), transport: { request in
            if isStopped.value { return (Data(), HTTPURLResponse(url: request.url!, statusCode: 502, httpVersion: nil, headerFields: nil)!) }
            return try await server.handle(request)
        }))
        s.downloads?.downloadChapters(["s02"], bookID: "b_off1")
        await s.downloads?.idle()
        #expect(s.downloads?.queue.isEmpty == false && s.downloads?.lastError == nil)
        s.handle(.problem(ConnectionCopy.studioStopped))
        isStopped.withLock { $0 = false }
        s.handle(.event(.status(PreviewData.status)))
        #expect(await eventually { store.chapterAudio(bookID: "b_off1", sectionID: "s02") != nil })
    }

    /// Without a store (another Mac that never has one) it is said as any refusal is.
    @Test func aStoppedServiceWithoutAStoreIsAProblem() {
        let s = AppState(client: remoteClient(StubServer()), readerMemory: ReaderMemory(defaults: nil))
        s.handle(.problem(ConnectionCopy.studioStopped))
        #expect(!s.isOffline && s.alert == ConnectionCopy.studioStopped && s.serviceIsAway)
    }

    /// I1: a poll the Studio answers with an error (a rotated key) means it is back: offline ends
    /// as on any answer, and the next drop shows the store again.
    @Test func anAnswerWithAProblemEndsOfflineAndTheNextDropShowsTheStoreAgain() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let down = Locked(true)
        let (s, store) = try offlineAppState(server, client: flakyClient(server, down: down))
        s.downloads?.downloadChapters(["s02"], bookID: "b_off1")
        await s.downloads?.idle()                                            // stopped: no Studio
        s.handle(.connection(.unreachable("no route")))
        down.withLock { $0 = false }
        s.handle(.problem("Missing or invalid API key"))
        #expect(!s.isOffline)
        #expect(await eventually { store.chapterAudio(bookID: "b_off1", sectionID: "s02") != nil })   // downloads went on
        s.books = [offlineBook(rendered: ["s01": "j_1"]), offlineBook(id: "b_2", rendered: [:])]      // the Studio's list
        s.handle(.connection(.unreachable("again")))
        #expect(s.books.map(\.id) == ["b_off1"])
    }

    /// I2: a drop may be brief (one request that timed out says "unreachable"). The book you had selected comes back with
    /// the Studio, a stream plays on (one that really lost the Studio fails by itself), and an open chapter that isn't
    /// downloaded shows its stored text.
    @Test func aBriefDropKeepsYourPlace() async throws {
        let route = "/studio/books/b_off1/chapters/s02/audio"
        let server = StubServer()
        await server.on("GET \(route)", ranged: try m4a(seconds: 2, amplitude: 0), contentType: "audio/mp4")
        await server.on("GET /studio/books/b_off1/sections/s02/reading", json: try readingJSON("s02", "j_1"))
        await server.on("GET /studio/books/b_off1/sections/s03/reading", json: try readingJSON("s03", "j_1"))
        let listing = [offlineBook(rendered: ["s01": "j_1", "s02": "j_1", "s03": "j_1"]), offlineBook(id: "b_2", rendered: [:])]
        await server.on("GET /studio/books", json: #"{"books": \#(try jsonText(listing))}"#)
        let (s, store) = try offlineAppState(server)
        try store.write(Data(#"{"id":"s03","title":"s03","paragraphs":[{"id":"s03.p001","kind":"text","text":"Three."}]}"#.utf8),
                        "sections/s03.json", bookID: "b_off1")
        s.books = listing; s.selectedBookID = "b_2"; s.connection = .live
        s.readings["b_off1/s03"] = offlineReading("s03", jobID: "j_1")         // open on the Read page, not downloaded
        s.readings["b_off1/s02"] = offlineReading("s02", jobID: "j_1")         // playing, streamed (not downloaded)
        await s.playReader(ReaderDocument(bookID: "b_off1", reading: offlineReading("s02", jobID: "j_1")), at: 0, autoplay: false)
        #expect(s.player.source == .stream(path: route))

        for _ in 0..<2 {                                                       // gone, back, gone again
            s.handle(.connection(.unreachable("blip")))
            #expect(s.player.source == .stream(path: route) && s.readings["b_off1/s02"]?.audio?.jobId == "j_1")
            #expect(s.readerDocument(bookID: "b_off1", sectionID: "s03")?.isLive == true)   // its stored text
            #expect(s.selectedBookID == "b_off1")
            s.handle(.connection(.polling))
        }
        await s.refreshBooks()
        #expect(s.selectedBookID == "b_2")
    }

    /// The page of the chapter that streams, opened again while the Studio was gone for a moment, showed what is stored: an
    /// older render, or nothing to play. Back online it shows what plays, and the stream goes on.
    @Test(arguments: ["s01", "s02"]) func aBriefDropGivesThePageItsReadingBack(_ section: String) async throws {
        let route = "/studio/books/b_off1/chapters/\(section)/audio", key = "b_off1/\(section)"
        let server = StubServer()
        await server.on("GET \(route)", ranged: try m4a(seconds: 2, amplitude: 0), contentType: "audio/mp4")
        await server.on("GET /studio/books/b_off1/sections/\(section)/reading", json: try readingJSON(section, "j_2"))
        let (s, _) = try offlineAppState(server)
        s.connection = .live
        s.readings[key] = offlineReading(section, jobID: "j_2")
        await s.playReader(ReaderDocument(bookID: "b_off1", reading: offlineReading(section, jobID: "j_2")), at: 0, autoplay: false)
        s.handle(.connection(.unreachable("blip")))
        #expect(s.readings[key]?.audio?.jobId == "j_2")
        await s.openReaderSection(section, bookID: "b_off1")
        #expect(s.readings[key]?.audio?.jobId == (section == "s01" ? "j_1" : nil))
        s.handle(.connection(.polling))
        #expect(await eventually(within: 20) { s.readings[key]?.audio?.jobId == "j_2" && s.readingProblems[key] == nil })
        #expect(s.player.source == .stream(path: route) && s.readerRender?.audio.jobId == "j_2" && !s.player.isPlaying)
    }

    /// I2: a stream that did lose the Studio fails; offline its chapter then plays the stored copy.
    @Test func aStreamThatLostTheStudioGivesWayToTheStoredCopy() async throws {
        let route = "/studio/books/b_off1/chapters/s01/audio"
        let server = StubServer()
        await server.on("GET \(route)", ranged: try m4a(seconds: 2, amplitude: 0), contentType: "audio/mp4")
        let (s, store) = try offlineAppState(server)
        s.connection = .live
        s.readings["b_off1/s01"] = offlineReading("s01", jobID: "j_2")         // the Studio's newer render, streamed
        try await s.hold(.stream(path: route), item: .chapter(bookID: "b_off1", sectionID: "s01"))
        s.handle(.connection(.unreachable("x")))
        s.playbackFailed(.chapter(bookID: "b_off1", sectionID: "s01"), error: APIClientError.unreachable("lost"))
        let doc = try #require(s.readerDocument(bookID: "b_off1", sectionID: "s01"))
        #expect(doc.audio?.jobId == "j_1")
        await s.playReader(doc, at: 0, autoplay: false)
        #expect(s.player.source == .file(store.chapterAudio(bookID: "b_off1", sectionID: "s01")!))
    }

    /// I3: A → B → A while A's download unwinds: the new manager on A waits for the stopped one, though B came between.
    @Test func backToTheFirstStudioWaitsForItsStoppedDownload() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let gate = RequestGate()
        let (s, store) = try offlineAppState(server, client: gatedClient(server, holding: "/studio/books/b_off1/chapters/s02/audio", gate: gate))
        let first = try #require(s.downloads)
        first.downloadChapters(["s02"], bookID: "b_off1")
        #expect(await eventually { await gate.held == 1 })
        s.adopt(remoteClient(StubServer(), base: "https://other.example.ts.net"))
        #expect(s.downloads != nil)                                            // another store: at once
        s.adopt(remoteClient(server))
        #expect(s.offline?.root == store.root && s.downloads == nil)
        await gate.open()
        await first.idle()
        #expect(await eventually { s.downloads != nil })
    }

    /// I3: connecting to the same Studio twice in a row: the second waits for the first stopped manager too.
    @Test func twoQuickConnectsToTheSameStudioBothWait() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let gate = RequestGate()
        let (s, _) = try offlineAppState(server, client: gatedClient(server, holding: "/studio/books/b_off1/chapters/s02/audio", gate: gate))
        let first = try #require(s.downloads)
        first.downloadChapters(["s02"], bookID: "b_off1")
        #expect(await eventually { await gate.held == 1 })
        s.adopt(remoteClient(server))
        s.adopt(remoteClient(server))
        #expect(s.downloads == nil)
        await gate.open()
        #expect(await eventually { s.downloads != nil })
        #expect(s.downloads !== first)
    }

    /// Ruling 4 with I3: a manager that comes in while Work Offline is on (it waited for a stopped one) is held too.
    @Test func aManagerThatComesInWhileWorkingOfflineWaits() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let gate = RequestGate()
        let (s, store) = try offlineAppState(server, client: gatedClient(server, holding: "/studio/books/b_off1/chapters/s02/audio", gate: gate))
        s.downloads?.downloadChapters(["s02"], bookID: "b_off1")
        #expect(await eventually { await gate.held == 1 })
        s.adopt(remoteClient(server))                                        // waits for the stopped manager
        s.setWorkOffline(true)
        await gate.open()
        #expect(await eventually { s.downloads != nil })
        s.downloads?.downloadChapters(["s02"], bookID: "b_off1")
        await s.downloads?.idle()
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s02") == nil && s.downloads?.current == nil)
    }

    /// Ruling 4: Work Offline stops the downloads (the running one stays queued); turning it off resumes them.
    @Test func workOfflineStopsDownloadsAndTurningItOffResumesThem() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let gate = RequestGate()
        let (s, store) = try offlineAppState(server, client: gatedClient(server, holding: "/studio/books/b_off1/chapters/s02/audio", gate: gate))
        s.liveUpdates = { _ in AsyncStream { $0.finish() } }                    // no event stream in tests
        s.downloads?.downloadChapters(["s02"], bookID: "b_off1")
        #expect(await eventually { await gate.held == 1 })
        s.setWorkOffline(true)
        await gate.open()
        await s.downloads?.idle()
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s02") == nil)
        #expect(s.downloads?.queue == [.chapter(bookID: "b_off1", sectionID: "s02")])
        s.downloads?.downloadChapters(["s01"], bookID: "b_off1")             // asked for while offline: waits
        #expect(s.downloads?.current == nil)
        s.setWorkOffline(false)
        await s.downloads?.idle()
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s02") != nil)
        s.stop(); s.gpu.stop()
    }

    /// M1: the Original view's fetcher reads the store or the Studio as the connection is when the page asks.
    @Test func thePageFetcherFollowsTheConnectionPerRequest() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_off1/pages/s01", bytes: Data(#"<p data-pid="p1">Studio.</p>"#.utf8),
                        contentType: "text/html",
                        headers: ["Content-Location": "/studio/books/b_off1/epub/OEBPS/ch1.xhtml"])
        let (s, _) = try offlineAppState(server)
        s.connection = .live
        let builtOnline = s.bookPageFetcher()
        s.handle(.connection(.unreachable("x")))
        let (stored, _) = try await builtOnline("/studio/books/b_off1/pages/s01")
        #expect(String(decoding: stored, as: UTF8.self).contains("One."))
        #expect(await server.calls("GET /studio/books/b_off1/pages/s01") == 0)
        let builtOffline = s.bookPageFetcher()
        s.handle(.connection(.polling))
        let (served, _) = try await builtOffline("/studio/books/b_off1/pages/s01")
        #expect(String(decoding: served, as: UTF8.self).contains("Studio."))
    }

    /// M2: offline the library's tags are those of the stored books.
    @Test func offlineTheLibrarysTagsAreTheStoredBooksOnes() async throws {
        let (s, store) = try offlineAppState()
        try store.saveLibrary(LibraryInfo(tags: ["Later", "sierra"], items: [
            LibraryItem(key: "b_off1", title: "Offline", tags: ["sierra"]), LibraryItem(key: "b_2", title: "Other", tags: ["Later"])]))
        s.handle(.connection(.unreachable("x")))
        #expect(s.libraryInfo?.tags == ["sierra"])
    }
}

/// A 1×1 PNG (a cover's bytes; NSImage reads it).
private func coverPNG() throws -> Data {
    try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
}

// MARK: - Final review

extension OfflineModeTests {
    private func alignJob(_ status: JobStatus) throws -> StubServer.Reply {
        var j = try decodeFixture(JobSummary.self, "job"); j.id = "a_1"; j.kind = .align; j.status = status
        return .json(try jsonText(j))
    }

    /// The store's s01 (j_1) as a download made while word timing was off left it: paragraph timings.
    private func storedWithParagraphs(_ store: OfflineStore) throws {
        try store.write(encoded(offlineReading("s01", jobID: "j_1", timing: .paragraphs)), "chapters/s01.reading.json", bookID: "b_off1")
        var manifest = try #require(store.manifest(bookID: "b_off1"))
        manifest.chapters["s01"]?.timing = .paragraphs
        try store.saveManifest(manifest)
    }

    /// C6: the Studio listing a stored chapter's render asks for its words (one align at a time, after downloads);
    /// offline nothing is asked.
    @Test func aListedBookGetsBetterTimingsForItsStoredChapters() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_off1/sections/s01/reading",
                        sequence: [.json(try readingJSON("s01", "j_1", timing: .paragraphs)),
                                   .json(try readingJSON("s01", "j_1", timing: .words))])
        await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try alignJob(.done)])
        let (s, store) = try offlineAppState(server)
        try storedWithParagraphs(store)
        s.handle(.connection(.unreachable("x")))
        s.refreshDownloadState()                                                  // offline: the Studio isn't asked
        await s.downloads?.idle()
        #expect(await server.requests.isEmpty)
        s.handle(.connection(.polling))
        s.books = [offlineBook(rendered: ["s01": "j_1"])]                         // the Studio's listing (refreshBooks)
        s.refreshDownloadState(bookID: "b_off1")
        await s.downloads?.idle()
        #expect(await server.calls("POST /studio/books/b_off1/sections/s01/align") == 1)
        #expect(store.manifest(bookID: "b_off1")?.chapters["s01"]?.timing == .words)
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.timing == .words)
    }

    /// I3: a chapter request that fails on its own (a Wi-Fi hand-off) while the app stays online: the queue goes on by
    /// itself at a later connection or status update, not at once (no tight loop).
    @Test func aDownloadThatLostTheStudioOnceGoesOnWhileTheAppStaysOnline() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let audio = "/studio/books/b_off1/chapters/s02/audio"
        let tries = Locked(0)
        let client = APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()),
                               transport: { request in
                                   if request.url!.path == audio, tries.withLock({ $0 += 1; return $0 }) == 1 {
                                       throw URLError(.networkConnectionLost)
                                   }
                                   return try await server.handle(request)
                               })
        let (s, store) = try offlineAppState(server, client: client)
        let clock = Locked(100.0)
        s.downloads?.uptime = { clock.value }
        s.handle(.connection(.live))
        s.loadedStudioData = true                                                 // no Studio data to load in this test
        s.downloads?.downloadChapters(["s02"], bookID: "b_off1")
        await s.downloads?.idle()
        #expect(tries.value == 1 && !s.isOffline && s.downloads?.queue.isEmpty == false)   // stalled; the app never heard
        s.handle(.event(.status(try decodeFixture(StudioStatus.self, "status_idle"))))
        s.handle(.connection(.live))
        await s.downloads?.idle()
        #expect(tries.value == 1)                                                 // too soon: not tried again yet
        clock.withLock { $0 += 30 }
        s.handle(.event(.status(try decodeFixture(StudioStatus.self, "status_idle"))))
        await s.downloads?.idle()
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s02") != nil && s.downloads?.queue.isEmpty == true)
    }

    /// I4: a download that fails says so, in the window's banner (which the Browse sheet shows too), with no name in it.
    @Test func aFailedDownloadIsShown() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        await server.on("GET /studio/books/b_off1/sections/s03/reading",
                        json: #"{"section_id":"s03","rendered":false,"audio":null,"timing":"paragraphs","segments":[]}"#)
        let (s, _) = try offlineAppState(server)
        s.downloads?.downloadChapters(["s03"], bookID: "b_off1")
        await s.downloads?.idle()
        #expect(s.alert == "A download didn't finish: This chapter isn't rendered on the Studio.")
        #expect(s.downloads?.lastError == "This chapter isn't rendered on the Studio.")
        s.alert = nil
        await server.on("GET /studio/books/b_off1/sections/s02/reading", status: 401, json: #"{"error":{"message":"Missing or invalid API key"}}"#)
        s.downloads?.downloadChapters(["s02"], bookID: "b_off1")
        await s.downloads?.idle()
        #expect(s.alert == "Downloads stopped: \(Refusal.badRemoteKey.message)")
    }

    /// M2: changes made offline before the library was ever saved are kept: the library is saved with the first book.
    @Test func theLibraryIsSavedWithTheFirstStoredBook() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let s = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil), offlineBase: tempDir())
        let store = try #require(s.offline)
        s.libraryInfo = LibraryInfo(items: [LibraryItem(key: "b_off1", kind: "book", title: "Offline"),
                                            LibraryItem(key: "b_2", kind: "book", title: "Other")])   // read online
        s.downloads?.downloadBook("b_off1")
        await s.downloads?.idle()
        #expect(store.library()?.items.map(\.key) == ["b_off1", "b_2"])
        s.setWorkOffline(true)
        await s.setReadingStatus(.finished, keys: ["b_off1"])
        #expect(PendingChanges(store: store).load().map(\.status) == [.finished])
        #expect(s.libraryItem(bookID: "b_off1")?.status == .finished)
    }

    /// M4: back online, every reading the store stood in for is read from the Studio again, not only the chapters that
    /// weren't downloaded: a stale copy isn't played online.
    @Test func backOnlineStoredReadingsAreReadAgain() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_off1/sections/s01/reading", json: try readingJSON("s01", "j_2"))
        let (s, _) = try offlineAppState(server)
        s.connection = .live
        s.readings["b_off1/s01"] = offlineReading("s01", jobID: "j_2")           // the Studio's newer render
        s.handle(.connection(.unreachable("blip")))
        #expect(s.readings["b_off1/s01"]?.audio?.jobId == "j_1")                  // the stored copy, offline
        s.handle(.connection(.polling))
        #expect(await eventually { s.readings["b_off1/s01"]?.audio?.jobId == "j_2" })
    }

    /// M4: the stored copy playing when the Studio is back, re-rendered there since: it goes on in the Studio's render.
    @Test func backOnlineAStaleStoredCopyPlayingGivesWayToTheStudiosRender() async throws {
        let route = "/studio/books/b_off1/chapters/s01/audio"
        let server = StubServer()
        await server.on("GET \(route)", ranged: try m4a(seconds: 2, amplitude: 0), contentType: "audio/mp4")
        await server.on("GET /studio/books/b_off1/sections/s01/reading", json: try readingJSON("s01", "j_2"))
        let (s, store) = try offlineAppState(server)
        try store.write(try m4a(seconds: 2, amplitude: 0), "chapters/s01.m4a", bookID: "b_off1")
        s.handle(.connection(.unreachable("x")))
        await s.loadReading(bookID: "b_off1", sectionID: "s01")
        await s.playReader(try #require(s.readerDocument(bookID: "b_off1", sectionID: "s01")), at: 0, autoplay: false)
        #expect(s.player.source == .file(try #require(store.chapterAudio(bookID: "b_off1", sectionID: "s01"))))
        s.handle(.connection(.polling))
        #expect(await eventually { s.player.source == .stream(path: route) })
        #expect(s.readings["b_off1/s01"]?.audio?.jobId == "j_2" && !s.player.isPlaying)   // paused stays paused
    }
}
