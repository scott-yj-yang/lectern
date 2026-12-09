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

    @Test func offlineLiveReadingNeedsTheStudioAtOnce() async throws {
        let server = StubServer()
        let (s, store) = try offlineAppState(server); s.setWorkOffline(true)
        try store.write(Data(#"{"id":"s02","title":"s02","paragraphs":[{"id":"s02.p001","kind":"text","text":"One. Two."}]}"#.utf8),
                        "sections/s02.json", bookID: "b_off1")
        await s.loadReader(bookID: "b_off1", sectionID: "s02")
        let doc = try #require(s.readerDocument(bookID: "b_off1", sectionID: "s02"))
        #expect(doc.isLive)
        await s.playReader(doc, segment: 0, target: nil)
        #expect(s.live?.failure == "Needs the Studio")
        #expect(await server.requests.filter { $0.url?.path.hasSuffix("/live") == true }.isEmpty)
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

/// A 1×1 PNG (a cover's bytes; NSImage reads it).
private func coverPNG() throws -> Data {
    try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
}
