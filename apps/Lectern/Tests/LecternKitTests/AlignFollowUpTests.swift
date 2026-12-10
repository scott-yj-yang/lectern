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
            // the download reads the reading twice (r1, r2), and the follow-up once more after the align
            await server.on("GET /studio/books/b_off1/sections/\(sid)/reading",
                            sequence: [try reading(sid, "j_1", .paragraphs), try reading(sid, "j_1", .paragraphs),
                                       try reading(sid, "j_1", .words)])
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
                                   try reading("s01", "j_2", .words)])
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
        await server.on("GET /studio/books/b_off1/sections/s01/reading",
                        sequence: [try reading("s01", "j_1", .paragraphs), try reading("s01", "j_1", .paragraphs),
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
                                   try reading("s01", "j_2", .words)])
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
        await server.on("GET /studio/books/b_off1/sections/s01/reading",
                        sequence: [try reading("s01", "j_1", .paragraphs), try reading("s01", "j_1", .paragraphs),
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
