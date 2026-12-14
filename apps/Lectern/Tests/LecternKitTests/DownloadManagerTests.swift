import Foundation
import Testing
@testable import LecternKit

@MainActor @Suite("Downloads") struct DownloadManagerTests {
    private let readingKey = "GET /studio/books/b_off1/sections/s01/reading"
    private let audioKey = "GET /studio/books/b_off1/chapters/s01/audio"

    @Test func aBookIsStoredForReadingOffline() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadBook("b_off1"); await downloads.idle()
        let m = try #require(store.manifest(bookID: "b_off1"))
        #expect(m.pages == ["s01": "OEBPS/ch1.xhtml"] && store.book(id: "b_off1")?.id == "b_off1")
        #expect(store.sectionText(bookID: "b_off1", sectionID: "s02") != nil && store.cover(bookID: "b_off1") != nil)
        #expect(store.resource(bookID: "b_off1", epubPath: "OEBPS/css/style.css") != nil)
        #expect(store.page(bookID: "b_off1", sectionID: "s01")?.location == "/studio/books/b_off1/epub/OEBPS/ch1.xhtml")
        #expect(downloads.queue.isEmpty && downloads.lastError == nil && leftovers(store).isEmpty)
    }

    @Test func aChapterIsStoredWithItsTimings() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()     // no manifest yet
        let audio = try #require(store.chapterAudio(bookID: "b_off1", sectionID: "s01"))
        let bytes = try Data(contentsOf: audio)
        #expect(bytes == OfflineStudio.audio("j_1"))
        let stored = try #require(store.manifest(bookID: "b_off1")?.chapters["s01"])
        #expect(stored.jobId == "j_1" && stored.bytes == 300_000 && stored.timing == .words && stored.durationS == 2)
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.audio?.jobId == "j_1")
        #expect((try perms(audio)) == 0o600)
        let paths = await server.requests.map { $0.url!.path }
        #expect(paths.firstIndex(of: "/studio/books/b_off1")! < paths.firstIndex(of: "/studio/books/b_off1/chapters/s01/audio")!)
    }

    /// Review Focus 1: the Studio finishes render j_2 of s01 while j_1 is half downloaded.
    @Test(arguments: [true, false])
    func aRenderFinishingMidDownloadIsNotMixed(sameLength: Bool) async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let (audioKey, readingKey) = (self.audioKey, self.readingKey)
        let j2 = OfflineStudio.audio("j_2", size: sameLength ? 300_000 : 250_000)
        let j2Reading = try readingJSON("s01", "j_2")
        let j2Listing = try jsonText(offlineStudioBook(rendered: ["s01": "j_2", "s02": "j_1"]))
        await server.onRequest { server, request in
            // audio call 1 is info (bytes=0-1), call 2 the first chunk; just before call 3 the new render lands
            if "GET \(request.url!.path)" == audioKey && server.calls(audioKey) == 3 {
                server.replaceRanged(audioKey, bytes: j2)
                server.on(readingKey, json: j2Reading)
                server.on("GET /studio/books/b_off1", json: j2Listing)
            }
        }
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        let audio = try #require(store.chapterAudio(bookID: "b_off1", sectionID: "s01"))
        let bytes = try Data(contentsOf: audio)
        #expect(bytes == j2)                                    // never j_1's first chunk followed by j_2's rest
        #expect(store.manifest(bookID: "b_off1")?.chapters["s01"]?.jobId == "j_2")
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.audio?.jobId == "j_2")   // timings name this audio
        #expect(downloads.lastError == nil && leftovers(store).isEmpty)
    }

    /// A repackage keeps the job id but changes the file, its length and its timings: the chapter is taken again.
    @Test(arguments: [true, false])
    func aRepackageMidDownloadIsNotMixed(sameLength: Bool) async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let (audioKey, readingKey) = (self.audioKey, self.readingKey)
        let repackaged = OfflineStudio.audio("j_1 repackaged", size: sameLength ? 300_000 : 280_000)
        let newReading = try readingJSON("s01", "j_1", durationS: 2.537)
        let newListing = try jsonText(offlineStudioBook(durationS: ["s01": 2.5]))
        await server.onRequest { server, request in
            if "GET \(request.url!.path)" == audioKey && server.calls(audioKey) == 3 {
                server.replaceRanged(audioKey, bytes: repackaged)
                server.on(readingKey, json: newReading)
                server.on("GET /studio/books/b_off1", json: newListing)
            }
        }
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        let audio = try #require(store.chapterAudio(bookID: "b_off1", sectionID: "s01"))
        let bytes = try Data(contentsOf: audio)
        #expect(bytes == repackaged)
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.audio?.durationS == 2.537)
        let stored = try #require(store.manifest(bookID: "b_off1")?.chapters["s01"])
        #expect(stored.jobId == "j_1" && stored.durationS == 2.5)             // the listing's 0.1 s value, not the reading's
        #expect(store.staleChapters(bookID: "b_off1", book: offlineStudioBook(durationS: ["s01": 2.5])).isEmpty)
        #expect(downloads.lastError == nil && leftovers(store).isEmpty)
    }

    @Test func aChapterThatKeepsChangingFailsAndStoresNothing() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let readings: [StubServer.Reply] = try ["j_1", "j_2", "j_3"].map { StubServer.Reply.json(try readingJSON("s01", $0)) }
        await server.on(readingKey, sequence: readings)
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        #expect(downloads.lastError == "The chapter changed on the Studio while downloading; try again.")
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") == nil)
        #expect(store.manifest(bookID: "b_off1")?.chapters.isEmpty == true && store.reading(bookID: "b_off1", sectionID: "s01") == nil)
        #expect(downloads.queue.isEmpty && leftovers(store).isEmpty)
    }

    @Test func aChapterThatIsNotRenderedFailsAndTheNextOneStillRuns() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        await server.on("GET /studio/books/b_off1/sections/s03/reading",
                        json: #"{"section_id":"s03","rendered":false,"audio":null,"timing":"paragraphs","segments":[]}"#)
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadChapters(["s03", "s01"], bookID: "b_off1"); await downloads.idle()
        #expect(downloads.lastError == "This chapter isn't rendered on the Studio.")
        #expect(store.manifest(bookID: "b_off1")?.chapters["s03"] == nil)
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") != nil && downloads.queue.isEmpty)
    }

    @Test func aFailedUpdateKeepsTheOldCopy() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()     // j_1 stored
        let newer = offlineStudioBook(rendered: ["s01": "j_2", "s02": "j_1"])
        await server.on("GET /studio/books/b_off1", json: try jsonText(newer))
        await server.on(readingKey, json: try readingJSON("s01", "j_2"))
        await server.on(audioKey, status: 500, json: #"{"error":{"message":"boom"}}"#)
        downloads.update(newer); await downloads.idle()
        #expect(store.manifest(bookID: "b_off1")?.chapters["s01"]?.jobId == "j_1")
        let audio = try #require(store.chapterAudio(bookID: "b_off1", sectionID: "s01"))
        let bytes = try Data(contentsOf: audio)
        #expect(bytes == OfflineStudio.audio("j_1"))
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.audio?.jobId == "j_1")
        #expect(downloads.lastError == "boom")
        #expect(!FileManager.default.fileExists(atPath: store.root.appending(path: "b_off1/chapters/s01.next.m4a").path))
    }

    @Test func anUpdateReplacesAStaleChapter() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadChapters(["s01", "s02"], bookID: "b_off1"); await downloads.idle()
        let newer = offlineStudioBook(rendered: ["s01": "j_2", "s02": "j_1"])
        await server.on("GET /studio/books/b_off1", json: try jsonText(newer))
        await server.on(readingKey, json: try readingJSON("s01", "j_2"))
        await server.on(audioKey, ranged: OfflineStudio.audio("j_2"), contentType: "audio/mp4")
        downloads.update(newer)
        #expect(downloads.queue == [.chapter(bookID: "b_off1", sectionID: "s01")])          // only the stale one
        await downloads.idle()
        let audio = try #require(store.chapterAudio(bookID: "b_off1", sectionID: "s01"))
        let bytes = try Data(contentsOf: audio)
        #expect(bytes == OfflineStudio.audio("j_2") && store.staleChapters(bookID: "b_off1", book: newer).isEmpty)
        #expect(store.manifest(bookID: "b_off1")?.chapters["s02"]?.jobId == "j_1")
    }

    @Test func downloadAllRenderedSkipsChaptersStoredFromTheSameRender() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let (downloads, store) = offlineDownloads(server)
        let changed = Locked<[String]>([])
        downloads.onChange = { id in changed.withLock { $0.append(id) } }
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()     // the book, then s01 from j_1
        let before = await server.requests.count
        downloads.downloadAllRendered(offlineStudioBook())                                 // s01 and s02 rendered, s03 not
        #expect(downloads.queue == [.chapter(bookID: "b_off1", sectionID: "s02")])
        await downloads.idle()
        let after = await server.requests.dropFirst(before).map { $0.url!.path }
        let touchedS01 = after.contains { $0.contains("/s01") }
        #expect(!touchedS01 && after.contains("/studio/books/b_off1/chapters/s02/audio"))
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s02") != nil)
        #expect(changed.value == ["b_off1", "b_off1", "b_off1"])                           // book, s01, s02
    }

    @Test func downloadsRunOneAtATimeInOrder() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let (downloads, _) = offlineDownloads(server)
        downloads.downloadChapters(["s01", "s02"], bookID: "b_off1"); await downloads.idle()
        let paths = await server.requests.map { $0.url!.path }
        let lastS01 = try #require(paths.lastIndex { $0.contains("/s01/") })
        let firstS02 = try #require(paths.firstIndex { $0.contains("/s02/") })
        #expect(lastS01 < firstS02)
    }

    @Test func downloadingTheBookAgainReplacesItsSourceAndKeepsItsChapters() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        let source = store.root.appending(path: "b_off1/source")
        try Data("p{}".utf8).write(to: source.appending(path: "OEBPS/old.css"))
        downloads.downloadBook("b_off1"); await downloads.idle()
        #expect(store.resource(bookID: "b_off1", epubPath: "OEBPS/old.css") == nil)         // the old tree is gone
        #expect(store.resource(bookID: "b_off1", epubPath: "OEBPS/css/style.css") != nil)
        #expect(store.manifest(bookID: "b_off1")?.chapters["s01"]?.jobId == "j_1")
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") != nil && leftovers(store).isEmpty)
        let modes = try [source, source.appending(path: "OEBPS/css"), source.appending(path: "OEBPS/css/style.css")].map(perms)
        #expect(modes == [0o700, 0o700, 0o600])
        let staging = ["b_off1/source.epub.part", "b_off1/source.part"].map { store.root.appending(path: $0).path }
        #expect(!staging.contains { FileManager.default.fileExists(atPath: $0) })           // the zip and the extraction
    }

    @Test func aRestartSkipsFinishedChaptersAndRedoesHalfWrittenOnes() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let (first, store) = offlineDownloads(server)
        first.downloadChapters(["s01"], bookID: "b_off1"); await first.idle()             // book and s01 stored
        // As a quit mid-download leaves it: both chapters still queued, s02 half written.
        try DownloadQueueFile(jobs: [.chapter(bookID: "b_off1", sectionID: "s01"), .chapter(bookID: "b_off1", sectionID: "s02")])
            .encoded().write(to: store.root.appending(path: "queue.json"))
        let half = store.root.appending(path: "b_off1/chapters/s02.next.m4a.part")
        try Data(count: 1234).write(to: half)
        // Left by downloads no queued job redoes: only resume's clean-up can delete them.
        let strays = ["b_off1/chapters/s09.next.m4a.part", "b_off1/chapters/s09.next.m4a", "b_off1/source.part/OEBPS/x.css"]
            .map { store.root.appending(path: $0) }
        for stray in strays {
            try FileManager.default.createDirectory(at: stray.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: 10).write(to: stray)
        }
        let before = await server.requests.count
        let second = DownloadManager(store: store, client: remoteClient(server), chunk: 100_000)
        second.resume(); await second.idle()
        let after = await server.requests.dropFirst(before).map { $0.url!.path }
        #expect(!after.contains("/studio/books/b_off1/chapters/s01/audio"))               // finished: not fetched again
        #expect(after.contains("/studio/books/b_off1/chapters/s02/audio"))
        let audio = try #require(store.chapterAudio(bookID: "b_off1", sectionID: "s02"))
        let bytes = try Data(contentsOf: audio)
        #expect(bytes == OfflineStudio.audio("j_1"))
        #expect(!FileManager.default.fileExists(atPath: half.path) && second.queue.isEmpty)
        #expect(try savedQueue(store).jobs.isEmpty)
        let kept = strays.map(\.path).filter { FileManager.default.fileExists(atPath: $0) }
        #expect(kept.isEmpty && !FileManager.default.fileExists(atPath: store.root.appending(path: "b_off1/source.part").path))
    }

    /// `resume()` runs at start and on every reconnect: while a job runs it neither starts a second worker nor discards
    /// the files that job is writing.
    @Test func resumeWhileAJobRunsDoesNothing() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let gate = RequestGate()
        let held = gatedClient(server, holding: "/studio/books/b_off1/chapters/s01/audio", gate: gate)
        let (downloads, store) = offlineDownloads(server, client: held)
        downloads.downloadChapters(["s01"], bookID: "b_off1")
        #expect(await eventually { await gate.held == 1 })
        #expect(downloads.current == .chapter(bookID: "b_off1", sectionID: "s01"))
        let part = store.root.appending(path: "b_off1/chapters/s01.next.m4a.part")
        let stray = store.root.appending(path: "b_off1/chapters/s09.next.m4a.part")
        try Data(count: 10).write(to: stray)
        downloads.resume()
        #expect(FileManager.default.fileExists(atPath: part.path) && FileManager.default.fileExists(atPath: stray.path))
        await gate.open(); await downloads.idle()
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") != nil && downloads.lastError == nil)
        let readings = await server.calls(readingKey), audioCalls = await server.calls(audioKey)
        #expect(readings == 2 && audioCalls == 4)                                         // one worker: r1, r2; info + 3 chunks
    }

    /// Work Offline: the running download stops before it stores anything and stays queued, downloads asked for meanwhile
    /// wait, and `resume()` picks them all up.
    @Test func pauseKeepsTheQueueAndResumeGoesOn() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let gate = RequestGate()
        let held = gatedClient(server, holding: "/studio/books/b_off1/chapters/s01/audio", gate: gate)
        let (downloads, store) = offlineDownloads(server, client: held)
        downloads.downloadChapters(["s01"], bookID: "b_off1")
        #expect(await eventually { await gate.held == 1 })
        downloads.pause()
        await gate.open(); await downloads.idle()
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") == nil && downloads.lastError == nil)
        downloads.downloadChapters(["s02"], bookID: "b_off1")
        #expect(downloads.current == nil)                                                  // waits for resume()
        #expect(downloads.queue == [.chapter(bookID: "b_off1", sectionID: "s01"), .chapter(bookID: "b_off1", sectionID: "s02")])
        #expect(try savedQueue(store).jobs == downloads.queue)
        downloads.resume(); await downloads.idle()
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") != nil && store.chapterAudio(bookID: "b_off1", sectionID: "s02") != nil)
        #expect(downloads.queue.isEmpty && leftovers(store).isEmpty)
    }

    /// Work Offline off again at once: a resume that comes while the paused job is still stopping starts again after it.
    @Test func aResumeBeforeThePausedJobHasStoppedStillGoesOn() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let gate = RequestGate()
        let held = gatedClient(server, holding: "/studio/books/b_off1/chapters/s01/audio", gate: gate)
        let (downloads, store) = offlineDownloads(server, client: held)
        downloads.downloadChapters(["s01"], bookID: "b_off1")
        #expect(await eventually { await gate.held == 1 })
        downloads.pause()
        downloads.resume()
        await gate.open(); await downloads.idle()
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") != nil && downloads.queue.isEmpty)
        #expect(await server.calls(audioKey) > 4)                                          // stopped, then fetched again
    }

    @Test func losingTheStudioKeepsTheQueue() async throws {
        let server = StubServer(); await server.failAll(URLError(.cannotConnectToHost))
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        #expect(downloads.queue == [.book(bookID: "b_off1"), .chapter(bookID: "b_off1", sectionID: "s01")])
        #expect(downloads.lastError == nil && downloads.current == nil)
        #expect(try savedQueue(store).jobs == downloads.queue)
    }

    @Test func aRefusedKeyStopsAndKeepsTheQueue() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        await server.on("GET /studio/books/b_off1", status: 401, json: #"{"error":{"message":"Missing or invalid API key"}}"#)
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        #expect(downloads.queue == [.book(bookID: "b_off1"), .chapter(bookID: "b_off1", sectionID: "s01")])
        #expect(downloads.lastError == Refusal.badRemoteKey.message && downloads.current == nil)
        #expect(try savedQueue(store).jobs == downloads.queue)
    }

    @Test func aStudioNotSetUpForRemoteAccessStopsAndKeepsTheQueue() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        await server.on("GET /studio/books/b_off1", status: 403,
                        json: #"{"error":{"message":"The Studio has no remote key yet: run `lectern remote-key` on the Studio.","code":"remote_not_configured"}}"#)
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        #expect(downloads.queue == [.book(bookID: "b_off1"), .chapter(bookID: "b_off1", sectionID: "s01")])
        #expect(downloads.lastError == "The Studio has no remote key yet: run `lectern remote-key` on the Studio.")
        #expect(try savedQueue(store).jobs == downloads.queue)
    }

    /// I3: a lost connection stops the worker with the queue kept; `retryStalled` starts it again only once a wait has
    /// passed since the stall, doubling with each stall in a row (5 s, 10 s, … at most 5 min): no tight loop.
    @Test func aStalledQueueIsTriedAgainAfterAWaitThatGrows() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let down = Locked(true), tries = Locked(0)
        let client = APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()),
                               transport: { request in
                                   tries.withLock { $0 += 1 }
                                   if down.value { throw URLError(.networkConnectionLost) }
                                   return try await server.handle(request)
                               })
        let (downloads, store) = offlineDownloads(server, client: client)
        let clock = Locked(1000.0)
        downloads.uptime = { clock.value }
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        #expect(tries.value == 1)                                                // stalled at 1000
        downloads.retryStalled(); await downloads.idle()
        #expect(tries.value == 1)                                                // too soon
        clock.withLock { $0 = 1005 }
        downloads.retryStalled(); await downloads.idle()
        #expect(tries.value == 2)                                                // 5 s on: tried, stalled again
        clock.withLock { $0 = 1010 }
        downloads.retryStalled(); await downloads.idle()
        #expect(tries.value == 2)                                                // the wait doubled: 10 s now
        clock.withLock { $0 = 1015 }
        down.withLock { $0 = false }
        downloads.retryStalled(); await downloads.idle()
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") != nil && downloads.queue.isEmpty)
        let afterwards = tries.value
        clock.withLock { $0 = 5000 }
        downloads.retryStalled(); await downloads.idle()
        #expect(tries.value == afterwards)                                       // nothing stalled: nothing to do
    }

    @Test func aPausedOrStoppedManagerIsNotRetried() async throws {
        let server = StubServer(); await server.failAll(URLError(.networkConnectionLost))
        let (downloads, _) = offlineDownloads(server)
        let clock = Locked(0.0)
        downloads.uptime = { clock.value }
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        downloads.pause()
        clock.withLock { $0 = 1000 }
        downloads.retryStalled(); await downloads.idle()
        #expect(await server.requests.count == 1)                                // Work Offline holds it
        downloads.stop()
        downloads.retryStalled(); await downloads.idle()
        #expect(await server.requests.count == 1)
    }

    @Test func theQueueFileIsPrivate() async throws {
        let server = StubServer(); await server.failAll(URLError(.cannotConnectToHost))
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadBook("b_off1"); await downloads.idle()
        let modes = try [store.root.appending(path: "queue.json"), store.root].map(perms)
        #expect(modes == [0o600, 0o700])
    }

    /// A repackage seen half-way (the reading moves before the listing): the chapter is stored with the listing's old
    /// length. Once the listing catches up, an update fixes the length without downloading again, so the chapter
    /// doesn't stay "Update available" for ever.
    @Test func aStoredChapterTakesTheLengthTheListingCatchesUpTo() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        await server.on(readingKey, json: try readingJSON("s01", "j_1", durationS: 2.537))
        await server.on(audioKey, ranged: OfflineStudio.audio("j_1 repackaged"), contentType: "audio/mp4")
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()    // the listing still says 2 s
        #expect(store.manifest(bookID: "b_off1")?.chapters["s01"]?.durationS == 2)
        let caughtUp = offlineStudioBook(durationS: ["s01": 2.5])
        await server.on("GET /studio/books/b_off1", json: try jsonText(caughtUp))
        #expect(store.staleChapters(bookID: "b_off1", book: caughtUp) == ["s01"])
        let audioCalls = await server.calls(audioKey)
        downloads.update(caughtUp); await downloads.idle()
        #expect(store.manifest(bookID: "b_off1")?.chapters["s01"]?.durationS == 2.5)
        #expect(store.staleChapters(bookID: "b_off1", book: caughtUp).isEmpty && downloads.lastError == nil)
        let audioCallsAfter = await server.calls(audioKey)
        #expect(audioCallsAfter == audioCalls && store.chapterAudio(bookID: "b_off1", sectionID: "s01") != nil)
    }

    /// The commit fails half-way (here the staged audio vanishes before its rename): the old pair and its manifest entry
    /// are back, as for any other failure.
    @Test func aCommitThatFailsKeepsTheOldCopy() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let (downloads, store) = offlineDownloads(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()     // j_1 stored
        let newer = offlineStudioBook(rendered: ["s01": "j_2", "s02": "j_1"])
        await server.on("GET /studio/books/b_off1", json: try jsonText(newer))
        await server.on(readingKey, json: try readingJSON("s01", "j_2"))
        await server.on(audioKey, ranged: OfflineStudio.audio("j_2"), contentType: "audio/mp4")
        let (readingKey, staged) = (self.readingKey, store.root.appending(path: "b_off1/chapters/s01.next.m4a"))
        await server.onRequest { _, request in                  // r2 of the update: the staged audio is fully there
            if "GET \(request.url!.path)" == readingKey && FileManager.default.fileExists(atPath: staged.path) {
                try? FileManager.default.removeItem(at: staged)
            }
        }
        downloads.update(newer); await downloads.idle()
        #expect(downloads.lastError != nil)
        #expect(store.manifest(bookID: "b_off1")?.chapters["s01"]?.jobId == "j_1")
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.audio?.jobId == "j_1")
        let audio = try #require(store.chapterAudio(bookID: "b_off1", sectionID: "s01"))
        let bytes = try Data(contentsOf: audio)
        #expect(bytes == OfflineStudio.audio("j_1"))
    }

    /// Chapters asked for while the book itself downloads for the first time don't download the book a second time.
    @Test func chaptersAskedForWhileTheBookDownloadsDontQueueItAgain() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let gate = RequestGate()
        let held = gatedClient(server, holding: "/studio/books/b_off1/source", gate: gate)
        let (downloads, store) = offlineDownloads(server, client: held)
        downloads.downloadBook("b_off1")
        #expect(await eventually { await gate.held == 1 })
        downloads.downloadChapters(["s01"], bookID: "b_off1")
        downloads.downloadAllRendered(offlineStudioBook())
        #expect(downloads.queue == [.book(bookID: "b_off1"), .chapter(bookID: "b_off1", sectionID: "s01"),
                                    .chapter(bookID: "b_off1", sectionID: "s02")])
        await gate.open(); await downloads.idle()
        let textFetches = await server.calls("GET /studio/books/b_off1/sections/s01")
        #expect(textFetches == 1 && store.chapterAudio(bookID: "b_off1", sectionID: "s02") != nil)
    }

    @Test func removingABookWhileItsChapterDownloadsLeavesNoFolder() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let gate = RequestGate()
        let held = gatedClient(server, holding: "/studio/books/b_off1/chapters/s02/audio", gate: gate)
        let (downloads, store) = offlineDownloads(server, client: held)
        downloads.downloadChapters(["s01", "s02"], bookID: "b_off1")
        #expect(await eventually { await gate.held == 1 })
        try downloads.remove(bookID: "b_off1")
        await gate.open(); await downloads.idle()
        let book = store.root.appending(path: "b_off1")
        #expect(!FileManager.default.fileExists(atPath: book.path) && downloads.queue.isEmpty && store.bookIDs().isEmpty)
        #expect(downloads.lastError == nil && store.totalSize() == 0)
    }

    /// A first download of a book that fails or is cancelled leaves nothing: without a manifest none of it can be read,
    /// listed or removed, yet it would count in the size.
    @Test(arguments: [true, false])
    func aFirstBookDownloadThatEndsEarlyLeavesNoFolder(cancelled: Bool) async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let gate = RequestGate()
        let source = "/studio/books/b_off1/source"
        if !cancelled { await server.on("GET \(source)", status: 500, json: #"{"error":{"message":"boom"}}"#) }
        let (downloads, store) = offlineDownloads(server, client: gatedClient(server, holding: source, gate: gate))
        downloads.downloadChapters(["s01"], bookID: "b_off1")
        #expect(await eventually { await gate.held == 1 })                    // book.json, sections, cover, page written
        #expect(FileManager.default.fileExists(atPath: store.root.appending(path: "b_off1/book.json").path))
        if cancelled { downloads.cancel(bookID: "b_off1") }
        await gate.open(); await downloads.idle()
        #expect(!FileManager.default.fileExists(atPath: store.root.appending(path: "b_off1").path))
        #expect(store.totalSize() == 0 && downloads.queue.isEmpty)
        #expect((downloads.lastError != nil) == !cancelled)
    }

    @Test func cancelLeavesNoPartAndRemoveDeletes() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, audioSize: 2_000_000)   // 20 chunks a chapter
        let s02 = "GET /studio/books/b_off1/chapters/s02/audio"
        let canceller = Locked<DownloadManager?>(nil)
        let client = steppedClient(server) { request in        // cancelled before the second chunk's answer is back
            guard "GET \(request.url!.path)" == s02, await server.calls(s02) == 3, let downloads = canceller.value else { return }
            await downloads.cancel(bookID: "b_off1")
        }
        let (downloads, store) = offlineDownloads(server, client: client)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        canceller.withLock { $0 = downloads }
        downloads.downloadChapters(["s02"], bookID: "b_off1"); await downloads.idle()
        #expect(downloads.queue.isEmpty && store.chapterAudio(bookID: "b_off1", sectionID: "s02") == nil)
        #expect(await server.calls(s02) < 21)                                              // stopped mid-transfer
        #expect(leftovers(store).isEmpty && store.chapterAudio(bookID: "b_off1", sectionID: "s01") != nil)
        try downloads.remove(bookID: "b_off1")
        #expect(store.bookIDs().isEmpty && !FileManager.default.fileExists(atPath: store.root.appending(path: "b_off1").path))
    }
}
