import Foundation
import Testing
@testable import LecternKit

@MainActor @Suite("Align after download") struct AlignFollowUpTests {
    private func job(_ id: String, _ status: JobStatus) throws -> StubServer.Reply {
        var j = try decodeFixture(JobSummary.self, "job"); j.id = id; j.kind = .align; j.status = status
        return .json(String(decoding: try encoded(j), as: UTF8.self))
    }
    private func reading(_ sid: String, _ job: String, _ timing: ReadingTiming) throws -> StubServer.Reply {
        .json(try readingJSON(sid, job, timing: timing))
    }
    private func manager(_ server: StubServer, client: APIClient? = nil) -> (DownloadManager, OfflineStore) {
        let (downloads, store) = offlineDownloads(server, client: client, chunk: 100_000)
        downloads.sleep = { _ in }
        return (downloads, store)
    }

    @Test func oneAlignAtATimeThenTheBetterTimingsReplaceTheStoredOnes() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, timing: .paragraphs)
        for (sid, job) in [("s01", "a_1"), ("s02", "a_2")] {
            await server.on("POST /studio/books/b_off1/sections/\(sid)/align", sequence: [try self.job(job, .queued)])
            await server.on("GET /studio/jobs/\(job)", sequence: [try self.job(job, .running), try self.job(job, .done)])
            // the download reads the reading twice (r1, r2); the follow-up looks first (no words yet), then after the align
            await server.on("GET /studio/books/b_off1/sections/\(sid)/reading",
                            sequence: [try reading(sid, "j_1", .paragraphs), try reading(sid, "j_1", .paragraphs),
                                       try reading(sid, "j_1", .paragraphs), try reading(sid, "j_1", .words)])
        }
        let (downloads, store) = manager(server)
        downloads.downloadChapters(["s01", "s02"], bookID: "b_off1"); await downloads.idle()
        let calls = await server.requests.map { "\($0.httpMethod!) \($0.url!.path)" }
        #expect(calls.filter { $0.hasPrefix("POST") } == ["POST /studio/books/b_off1/sections/s01/align",
                                                         "POST /studio/books/b_off1/sections/s02/align"])
        let secondAlign = try #require(calls.firstIndex(of: "POST /studio/books/b_off1/sections/s02/align"))
        #expect(secondAlign > calls.lastIndex(of: "GET /studio/jobs/a_1")!)               // one at a time
        #expect(calls.lastIndex(of: "GET /studio/books/b_off1/chapters/s02/audio")!
                < calls.firstIndex(of: "POST /studio/books/b_off1/sections/s01/align")!)  // downloads first
        for sid in ["s01", "s02"] {
            #expect(store.reading(bookID: "b_off1", sectionID: sid)?.timing == .words)
            #expect(store.manifest(bookID: "b_off1")?.chapters[sid]?.timing == .words)
            #expect(store.chapterAudio(bookID: "b_off1", sectionID: sid) != nil)        // still a matching pair
        }
        #expect(downloads.aligns.isEmpty)
        #expect(try savedQueue(store).aligns.isEmpty)
    }

    @Test func timingsForAnotherRenderAreNotStored() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, rendered: ["s01": "j_1"], timing: .paragraphs)
        await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try job("a_1", .queued)])
        await server.on("GET /studio/jobs/a_1", sequence: [try job("a_1", .done)])
        await server.on("GET /studio/books/b_off1/sections/s01/reading",           // re-rendered as j_2 meanwhile
                        sequence: [try reading("s01", "j_1", .paragraphs), try reading("s01", "j_1", .paragraphs),
                                   try reading("s01", "j_1", .paragraphs), try reading("s01", "j_2", .words)])
        let (downloads, store) = manager(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.timing == .paragraphs)
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.audio?.jobId == "j_1")
        #expect(store.manifest(bookID: "b_off1")?.chapters["s01"]?.timing == .paragraphs)
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") != nil)
        #expect(downloads.aligns.isEmpty)
    }

    @Test func wordTimingOffStopsAsking() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, timing: .paragraphs)
        for sid in ["s01", "s02"] {
            await server.on("POST /studio/books/b_off1/sections/\(sid)/align", status: 409,
                            json: #"{"error":{"message":"Word timing is turned off (studio.align_words).","type":"invalid_request_error"}}"#)
        }
        let (downloads, _) = manager(server)
        downloads.downloadChapters(["s01", "s02"], bookID: "b_off1"); await downloads.idle()
        #expect(await server.requests.filter { $0.url!.path.hasSuffix("/align") }.count == 1 && downloads.aligns.isEmpty)
    }

    @Test func aFailedAlignDropsOnlyThatChapter() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, timing: .paragraphs)
        await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try job("a_1", .queued)])
        await server.on("GET /studio/jobs/a_1", sequence: [try job("a_1", .failed)])
        await server.on("POST /studio/books/b_off1/sections/s02/align", status: 404, json: #"{"error":{"message":"gone"}}"#)
        let (downloads, store) = manager(server)
        downloads.downloadChapters(["s01", "s02"], bookID: "b_off1"); await downloads.idle()
        #expect(await server.requests.filter { $0.url!.path.hasSuffix("/align") }.count == 2)
        #expect(downloads.aligns.isEmpty && store.reading(bookID: "b_off1", sectionID: "s01")?.timing == .paragraphs)
    }

    @Test func aQueueFileFromBeforeAlignsStillLoads() throws {
        let old = Data(#"{"jobs":[{"chapter":{"bookID":"b_off1","sectionID":"s01"}}]}"#.utf8)
        let queue = try DownloadQueueFile.decoded(from: old)
        #expect(queue.aligns.isEmpty)
        let withAligns = DownloadQueueFile(jobs: [], aligns: [ChapterRef(bookID: "b_off1", sectionID: "s02")])
        #expect(try DownloadQueueFile.decoded(from: withAligns.encoded()) == withAligns)
    }

    @Test func losingTheStudioMidAlignKeepsTheAlignForLater() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, rendered: ["s01": "j_1"], timing: .paragraphs)
        await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try job("a_1", .queued)])
        await server.onRequest { server, request in              // the Studio goes away while the align runs
            if request.url!.path == "/studio/jobs/a_1" { server.failAll(URLError(.notConnectedToInternet)) }
        }
        let (downloads, store) = manager(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        #expect(downloads.aligns == [ChapterRef(bookID: "b_off1", sectionID: "s01")])
        let saved = try savedQueue(store)
        #expect(saved.jobs.isEmpty && saved.aligns == downloads.aligns)
    }

    @Test func aJobThatNeverEndsIsGivenUpOnAndTheNextAlignRuns() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, timing: .paragraphs)
        await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try job("a_1", .running)])
        await server.on("GET /studio/jobs/a_1", sequence: [try job("a_1", .running)])
        await server.on("POST /studio/books/b_off1/sections/s02/align", status: 404, json: #"{"error":{"message":"gone"}}"#)
        let (downloads, _) = manager(server)
        downloads.alignPollLimit = 5
        downloads.downloadChapters(["s01", "s02"], bookID: "b_off1"); await downloads.idle()
        #expect(await server.calls("GET /studio/jobs/a_1") == 5)
        #expect(await server.calls("POST /studio/books/b_off1/sections/s02/align") == 1)   // not held up behind it
        #expect(downloads.aligns.isEmpty)
    }

    @Test func aDownloadAskedForMidAlignRunsBeforeTheAlignEnds() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, timing: .paragraphs)
        await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try job("a_1", .queued)])
        await server.on("GET /studio/jobs/a_1", sequence: [try job("a_1", .running), try job("a_1", .done)])
        await server.on("GET /studio/books/b_off1/sections/s01/reading",            // r1, r2, a look before each ask, then words
                        sequence: [try reading("s01", "j_1", .paragraphs), try reading("s01", "j_1", .paragraphs),
                                   try reading("s01", "j_1", .paragraphs), try reading("s01", "j_1", .paragraphs),
                                   try reading("s01", "j_1", .words)])
        await server.on("POST /studio/books/b_off1/sections/s02/align", status: 404, json: #"{"error":{"message":"gone"}}"#)
        let (downloads, store) = manager(server)
        let asked = Locked(false)
        downloads.sleep = { _ in
            guard asked.withLock({ let first = !$0; $0 = true; return first }) else { return }
            await MainActor.run { downloads.downloadChapters(["s02"], bookID: "b_off1") }
        }
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        let calls = await server.requests.map { "\($0.httpMethod!) \($0.url!.path)" }
        let audio = try #require(calls.firstIndex(of: "GET /studio/books/b_off1/chapters/s02/audio"))
        #expect(audio < calls.lastIndex(of: "GET /studio/jobs/a_1")!)
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.timing == .words)    // the align still finished
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s02") != nil && downloads.aligns.isEmpty)
    }

    @Test func cancellingTheBookDropsItsQueuedAndRunningAligns() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, timing: .paragraphs)
        await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try job("a_1", .queued)])
        await server.on("GET /studio/jobs/a_1", sequence: [try job("a_1", .done)])
        let (downloads, _) = manager(server)
        let changes = Locked(0), atCancel = Locked(-1)
        downloads.onChange = { _ in changes.withLock { $0 += 1 } }
        downloads.sleep = { _ in
            await MainActor.run {
                atCancel.withLock { $0 = changes.value }
                downloads.cancel(bookID: "b_off1")
            }
        }
        downloads.downloadChapters(["s01", "s02"], bookID: "b_off1"); await downloads.idle()
        #expect(downloads.aligns.isEmpty && downloads.queue.isEmpty)
        #expect(await server.calls("GET /studio/jobs/a_1") == 0)                       // the running one stopped
        #expect(await server.requests.filter { $0.url!.path.hasSuffix("/align") }.count == 1)   // the queued one never asked
        #expect(changes.value == atCancel.value)                                         // and nobody was told it finished
        #expect(try savedQueue(downloads.store).aligns.isEmpty)
    }

    @Test func nothingIsAnnouncedWhenTheTimingsWereNotTaken() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, rendered: ["s01": "j_1"], timing: .paragraphs)
        await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try job("a_1", .queued)])
        await server.on("GET /studio/jobs/a_1", sequence: [try job("a_1", .done)])
        await server.on("GET /studio/books/b_off1/sections/s01/reading",
                        sequence: [try reading("s01", "j_1", .paragraphs), try reading("s01", "j_1", .paragraphs),
                                   try reading("s01", "j_1", .paragraphs), try reading("s01", "j_2", .words)])
        let (downloads, _) = manager(server)
        let changes = Locked(0)
        downloads.onChange = { _ in changes.withLock { $0 += 1 } }
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        #expect(changes.value == 2)                  // the book and the chapter; the align took nothing, so no third
    }

    @Test func resumingAfterTheStudioWasLostRunsTheSavedAlignAgain() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, rendered: ["s01": "j_1"], timing: .paragraphs)
        await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try job("a_1", .queued)])
        await server.on("GET /studio/jobs/a_1", sequence: [try job("a_1", .done)])
        await server.on("GET /studio/books/b_off1/sections/s01/reading",            // r1, r2, a look before each ask, then words
                        sequence: [try reading("s01", "j_1", .paragraphs), try reading("s01", "j_1", .paragraphs),
                                   try reading("s01", "j_1", .paragraphs), try reading("s01", "j_1", .paragraphs),
                                   try reading("s01", "j_1", .words)])
        let away = Locked(true)
        let client = APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(remoteKeyStore()),
                               transport: { request in
                                   if request.url!.path == "/studio/jobs/a_1", away.value { throw URLError(.notConnectedToInternet) }
                                   return try await server.handle(request)
                               })
        let (downloads, store) = manager(server, client: client)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        #expect(downloads.aligns == [ChapterRef(bookID: "b_off1", sectionID: "s01")])
        away.withLock { $0 = false }
        downloads.resume(); await downloads.idle()
        #expect(downloads.aligns.isEmpty && store.reading(bookID: "b_off1", sectionID: "s01")?.timing == .words)
        #expect(store.manifest(bookID: "b_off1")?.chapters["s01"]?.timing == .words)
        #expect(await server.calls("POST /studio/books/b_off1/sections/s01/align") == 2)
    }
}

// MARK: - Final review: a stored chapter gets better timings (C6)

extension AlignFollowUpTests {
    /// b_off1 with `sections` stored from render j_1 with `timing`, as a finished download leaves them.
    private func stored(_ store: OfflineStore, timing: ReadingTiming, sections: [String] = ["s01"]) throws {
        try store.write(encoded(offlineBook(rendered: ["s01": "j_1"])), "book.json", bookID: "b_off1")
        var chapters: [String: OfflineChapter] = [:]
        for sid in sections {
            try store.write(OfflineStudio.audio("j_1"), "chapters/\(sid).m4a", bookID: "b_off1")
            try store.write(encoded(offlineReading(sid, jobID: "j_1", timing: timing)), "chapters/\(sid).reading.json", bookID: "b_off1")
            chapters[sid] = OfflineChapter(jobId: "j_1", bytes: 300_000, durationS: 2, timing: timing, downloadedAt: 1)
        }
        try store.saveManifest(OfflineManifest(bookId: "b_off1", source: "epub", downloadedAt: 1, pages: [:], chapters: chapters))
    }

    private var listed: Book { offlineBook(rendered: ["s01": "j_1"]) }

    @Test func aStoredChapterWithParagraphTimingsGetsTheWordsOfItsRender() async throws {
        let server = StubServer()
        await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try job("a_1", .queued)])
        await server.on("GET /studio/jobs/a_1", sequence: [try job("a_1", .running), try job("a_1", .done)])
        await server.on("GET /studio/books/b_off1/sections/s01/reading",
                        sequence: [try reading("s01", "j_1", .paragraphs), try reading("s01", "j_1", .words)])
        let (downloads, store) = manager(server)
        try stored(store, timing: .paragraphs)
        downloads.improveTimings(listed); await downloads.idle()
        #expect(await server.calls("POST /studio/books/b_off1/sections/s01/align") == 1)
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.timing == .words)
        #expect(store.manifest(bookID: "b_off1")?.chapters["s01"]?.timing == .words)
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") != nil && downloads.aligns.isEmpty)
        downloads.improveTimings(listed); await downloads.idle()                  // words now: nothing more to ask
        #expect(await server.calls("POST /studio/books/b_off1/sections/s01/align") == 1)
    }

    @Test func wordsTheStudioAlreadyHasAreTakenWithoutAnAlign() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_off1/sections/s01/reading", json: try readingJSON("s01", "j_1", timing: .words))
        let (downloads, store) = manager(server)
        try stored(store, timing: .paragraphs)
        downloads.improveTimings(listed); await downloads.idle()
        #expect(await server.requests.allSatisfy { $0.httpMethod == "GET" })     // no align: no Studio GPU time
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.timing == .words)
        #expect(store.manifest(bookID: "b_off1")?.chapters["s01"]?.timing == .words)
    }

    /// A reading as the service before 27 December 2026 answered for Chinese: "words", with no word in it.
    private func chinese(timed: Bool, timing: ReadingTiming = .words) -> SectionReading {
        var reading = offlineReading("s01", jobID: "j_1", timing: timing)
        reading.segments = [TakeSegment(paragraphId: "p1", startS: 0, endS: 2, text: "月亮。", cues: [],
                                        words: timed ? [TextTiming(start: 0, end: 1, t0: 0, t1: 1)] : [])]
        return reading
    }

    /// A download from before the upgrade: stored as words, none in it.
    private func storedWithoutWords(_ store: OfflineStore) throws {
        try stored(store, timing: .words)
        try store.write(encoded(chinese(timed: false)), "chapters/s01.reading.json", bookID: "b_off1")
    }

    @Test func aChapterStoredAsWordsWithNoneGetsTheStudiosWords() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_off1/sections/s01/reading", json: try jsonText(chinese(timed: true)))
        let (downloads, store) = manager(server)
        try storedWithoutWords(store)
        downloads.improveTimings(listed); await downloads.idle()
        #expect(await server.requests.map { $0.url!.path } == ["/studio/books/b_off1/sections/s01/reading"])
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.segments.first?.words.count == 1)
        #expect(store.manifest(bookID: "b_off1")?.chapters["s01"]?.timing == .words)
    }

    @Test func aStudioStillWithoutWordsIsAskedOncePerLaunch() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_off1/sections/s01/reading", json: try jsonText(chinese(timed: false)))
        let (downloads, store) = manager(server)
        try storedWithoutWords(store)
        for _ in 1...3 { downloads.improveTimings(listed); await downloads.idle() }
        #expect(await server.requests.count == 1 && downloads.aligns.isEmpty)
    }

    @Test func aStoredChapterWithoutWordsAskedForAgainGetsThem() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, rendered: ["s01": "j_1"])
        await server.on("GET /studio/books/b_off1/sections/s01/reading",        // the download's look, then the follow-up's
                        sequence: [.json(try jsonText(chinese(timed: false))), .json(try jsonText(chinese(timed: true)))])
        let (downloads, store) = manager(server)
        try storedWithoutWords(store)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.segments.first?.words.count == 1)
    }

    /// Work Offline since before the upgrade: the align saved in the queue still runs for a chapter labelled words.
    @Test func aSavedAlignForAChapterStoredWithoutWordsRuns() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_off1/sections/s01/reading", json: try jsonText(chinese(timed: true)))
        let (downloads, store) = manager(server)
        try storedWithoutWords(store)
        try store.writeRootFile(DownloadQueueFile(jobs: [], aligns: [ChapterRef(bookID: "b_off1", sectionID: "s01")]).encoded(),
                                name: "queue.json")
        downloads.resume(); await downloads.idle()
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.segments.first?.words.count == 1)
        #expect(downloads.aligns.isEmpty)
    }

    @Test func onlyChaptersStoredFromTheRenderTheStudioListsAreTimed() async throws {
        let server = StubServer()
        let (downloads, store) = manager(server)
        try stored(store, timing: .paragraphs, sections: ["s01", "s02"])
        downloads.improveTimings(offlineBook(rendered: ["s01": "j_2"]))          // s01 re-rendered, s02 no longer rendered
        await downloads.idle()
        #expect(await server.requests.isEmpty && downloads.aligns.isEmpty)
    }

    @Test func aStoredChapterAskedForAgainGetsItsWordsTimed() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, rendered: ["s01": "j_1"], timing: .paragraphs)
        await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try job("a_1", .done)])
        let (downloads, store) = manager(server)
        try stored(store, timing: .paragraphs)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        #expect(await server.calls("GET /studio/books/b_off1/chapters/s01/audio") == 0)   // the same render: not fetched
        #expect(await server.calls("POST /studio/books/b_off1/sections/s01/align") == 1)
    }

    @Test func aGivenUpAlignIsAskedForAgainAtTheNextRefresh() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_off1/sections/s01/reading", json: try readingJSON("s01", "j_1", timing: .paragraphs))
        await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try job("a_1", .running)])
        await server.on("GET /studio/jobs/a_1", sequence: [try job("a_1", .running)])
        let (downloads, store) = manager(server)
        downloads.alignPollLimit = 2
        try stored(store, timing: .paragraphs)
        downloads.improveTimings(listed); await downloads.idle()
        #expect(downloads.aligns.isEmpty)                                          // given up behind the renders
        downloads.improveTimings(listed); await downloads.idle()
        #expect(await server.calls("POST /studio/books/b_off1/sections/s01/align") == 2)   // the Studio hands back its job
    }

    /// Word timing turned off on the Studio, or an align that failed: refreshing doesn't ask again (the next one would
    /// only meet the same answer); the manager remembers it while it lives.
    @Test(arguments: [true, false])
    func aRefusedOrFailedAlignIsNotAskedForAgainByARefresh(turnedOff: Bool) async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_off1/sections/s01/reading", json: try readingJSON("s01", "j_1", timing: .paragraphs))
        if turnedOff {
            await server.on("POST /studio/books/b_off1/sections/s01/align", status: 409,
                            json: #"{"error":{"message":"Word timing is turned off (studio.align_words).","type":"invalid_request_error"}}"#)
        } else {
            await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try job("a_1", .queued)])
            await server.on("GET /studio/jobs/a_1", sequence: [try job("a_1", .failed)])
        }
        let (downloads, store) = manager(server)
        try stored(store, timing: .paragraphs)
        downloads.improveTimings(listed); await downloads.idle()
        downloads.improveTimings(listed); await downloads.idle()
        #expect(await server.calls("POST /studio/books/b_off1/sections/s01/align") == 1 && downloads.aligns.isEmpty)
    }
}
