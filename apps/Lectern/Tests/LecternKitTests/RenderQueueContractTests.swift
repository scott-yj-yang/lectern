import Foundation
import Testing
@testable import LecternKit

private func stubClient(_ server: StubServer) -> APIClient {
    APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
              transport: { try await server.handle($0) })
}

/// Render queue round (spec 2026-12-08, "Contract additions"): the queue, section render states,
/// chapter issues and job stats. Every new field is optional: old answers keep decoding.
@Suite("Render queue contract")
struct RenderQueueContractTests {

    // MARK: Queue

    @Test func queueDecodesJobsWithTheirPlaceAndEstimates() throws {
        let q = try decodeFixture(RenderQueue.self, "queue")
        #expect(!q.held)
        #expect(q.secondsPerWord == 0.212)
        #expect(q.secondsPerWordIn == [.english: 0.25, .chinese: 0.15])   // a language it doesn't know is left out
        #expect(q.estFinishAt == 1796421000)
        #expect(q.jobs.map(\.id) == ["j_20261204_0941_ab12", "j_20261204_1002_9f31", "j_20261204_1010_cal"])
        let first = q.jobs[0]
        #expect(first.position == 1)
        #expect(first.words == 38512)
        #expect(first.estRemainingS == 7980)
        #expect(first.estStartAt == 1796391662.5)
        #expect(first.estFinishAt == 1796400840)
        #expect(first.job.status == .running)
        #expect(first.job.queuePos == 1)
        #expect(first.job.etaAt == 1796392800)
        #expect(first.job.stats == JobStats(narrateS: 5647, narrateWords: 24806))
        #expect(first.job.chapters.count == 2)
        let calibrate = q.jobs[2]
        #expect(calibrate.job.kind == .calibrate)
        #expect(calibrate.job.displayTitle == "Cue calibration")
        #expect(calibrate.job.chapters.isEmpty)
    }

    /// Held: the running render stopped after its paragraph and waits (`queued`, `held`); no
    /// estimates yet; an entry without an id is skipped, unknown fields are ignored.
    @Test func heldQueueDecodesWithoutEstimates() throws {
        let q = try decodeFixture(RenderQueue.self, "queue_held")
        #expect(q.held)
        #expect(q.secondsPerWord == nil && q.secondsPerWordIn.isEmpty)
        #expect(q.estFinishAt == nil)
        #expect(q.jobs.count == 2)
        #expect(q.jobs[0].job.status == .queued)
        #expect(q.jobs[0].job.pauseReason == .held)
        #expect(q.jobs[0].estFinishAt == nil)
        #expect(q.jobs[1].words == 0)
        #expect(q.jobs[1].estRemainingS == nil)
        #expect(q.jobs[1].position == 2)
    }

    @Test func emptyOrMinimalQueueDecodes() throws {
        let q = try StudioJSON.decode(RenderQueue.self, from: Data("{}".utf8))
        #expect(!q.held)
        #expect(q.jobs.isEmpty)
        let nulls = try StudioJSON.decode(RenderQueue.self, from: Data(#"{"held": null, "jobs": null}"#.utf8))
        #expect(!nulls.held && nulls.jobs.isEmpty)
    }

    /// Jobs come in run order; `position` is used when it is there.
    @Test func queueIsSortedByPosition() throws {
        let json = #"{"held": false, "jobs": [{"id": "b", "position": 2}, {"id": "a", "position": 1}, {"id": "c"}]}"#
        let q = try StudioJSON.decode(RenderQueue.self, from: Data(json.utf8))
        #expect(q.jobs.map(\.id) == ["a", "b", "c"])
    }

    // MARK: Jobs

    @Test func chaptersReportUnitsIssuesAndWhenTheyFinished() throws {
        let job = try decodeFixture(JobSummary.self, "job_report")
        #expect(job.stats == JobStats(narrateS: 17930.5, narrateWords: 79802))
        #expect(job.queuePos == nil)
        #expect(job.etaAt == nil)
        #expect(job.chapters.count == 3)  // the unreadable one is skipped
        let clean = job.chapters[0]
        #expect(clean.units == 58)
        #expect(clean.failedUnits == 0)
        #expect(clean.wer == 0.018)
        #expect(clean.finishedAt == 1796001300)
        let flagged = job.chapters[1]
        #expect(flagged.failedUnits == 1)
        #expect(flagged.issues == [UnitIssue(unit: "s04.p032", problem: "repeated a sentence", wer: 0.22)])
        #expect(flagged.wer == nil)
        let nulls = job.chapters[2]
        #expect(nulls.units == nil)
        #expect(nulls.failedUnits == 0)
        #expect(nulls.issues.isEmpty)
        #expect(job.failedUnits == 1)
        #expect(job.events.count == 1)
    }

    /// Jobs from before this round have none of the new fields.
    @Test func oldJobsDecodeWithDefaults() throws {
        let job = try decodeFixture(JobSummary.self, "job")
        #expect(job.stats == nil)
        #expect(job.queuePos == nil)
        #expect(job.etaAt == nil)
        #expect(job.chapters.count == 7)
        #expect(job.chapters.allSatisfy { $0.units == nil && $0.failedUnits == 0 && $0.issues.isEmpty && $0.finishedAt == nil })
        let jobs = try decodeFixture(JobsResponse.self, "live_jobs")
        #expect(!jobs.jobs.isEmpty)
    }

    // MARK: The take a render was started from

    @Test func aRenderReportsTheTakeItWasStartedFrom() throws {
        let queue = try decodeFixture(RenderQueue.self, "queue")
        #expect(queue.jobs.map(\.job.fromTake) == [JobTake(id: "t_ab12cd34_004", name: "Warm, slower"), nil, nil])
        #expect(try decodeFixture(JobSummary.self, "job").fromTake == JobTake(id: "t_ab12cd34_004", name: "Take 4"))
        #expect(try decodeFixture(JobsResponse.self, "live_jobs").jobs.allSatisfy { $0.fromTake == nil })   // an older service
    }

    /// Whatever stands there, the job is not lost.
    @Test(arguments: [#"null"#, #""t_0004""#, #"4"#, #"[]"#, #"{}"#, #"{"name": "Warm"}"#, #"{"id": 4, "name": "Warm"}"#])
    func anOddTakeIsNone(_ odd: String) throws {
        let job = try StudioJSON.decode(JobSummary.self, from: Data(#"{"id": "j", "status": "queued", "from_take": \#(odd)}"#.utf8))
        #expect(job.id == "j" && job.status == .queued && job.fromTake == nil)
    }

    @Test func aTakeThatIsGoneHasNoName() throws {
        for json in [#"{"id": "t_1", "name": null}"#, #"{"id": "t_1"}"#] {
            let job = try StudioJSON.decode(JobSummary.self, from: Data(#"{"id": "j", "from_take": \#(json)}"#.utf8))
            #expect(job.fromTake == JobTake(id: "t_1", name: nil))
        }
    }

    /// `StyleSettings` has a default for what a job leaves out; the job knows which those are.
    @Test(arguments: [
        (#"{"voice": "v", "expressiveness": 0, "advanced": {"paragraph_pause_s": 1, "sentence_pause_s": 1, "read_titles": false, "allowed_kinds": null}}"#, []),
        (#"{"voice": "v", "expressiveness": 35, "advanced": {"sentence_pause_s": 0.6}}"#, [.paragraphPause, .readTitles, .cueTypes]),
        (#"{"voice": "v", "expressiveness": 35}"#, [.paragraphPause, .sentencePause, .readTitles, .cueTypes]),
        (#"{"voice": "v", "expressiveness": 35, "advanced": null}"#, [.paragraphPause, .sentencePause, .readTitles, .cueTypes]),
        (#"{"voice": null, "expressiveness": "loud", "advanced": {"allowed_kinds": 3}}"#, StyleField.allCases),
        (#"{}"#, StyleField.allCases),
        (#"null"#, []),
    ] as [(String, [StyleField])])
    func aJobKnowsWhatItWasNotTold(_ settings: String, _ unsaid: [StyleField]) throws {
        let job = try StudioJSON.decode(JobSummary.self, from: Data(#"{"id": "j", "settings": \#(settings)}"#.utf8))
        #expect(job.unsaid == Set(unsaid))
        let again = try StudioJSON.decode(JobSummary.self, from: StudioJSON.encode(job))
        #expect(again == job)
    }

    @Test func partialStatsDecode() throws {
        let s = try StudioJSON.decode(JobStats.self, from: Data(#"{"narrate_s": 12.5}"#.utf8))
        #expect(s == JobStats(narrateS: 12.5, narrateWords: 0))
    }

    @Test func heldIsAPauseReason() throws {
        let reason = try StudioJSON.decode(PauseReason.self, from: Data(#""held""#.utf8))
        #expect(reason == .held)
    }

    // MARK: Books

    @Test func sectionsReportTheirRenderState() throws {
        let b = try decodeFixture(Book.self, "book_states")
        #expect(b.updatedAt == 1796392920)
        func section(_ id: String) throws -> BookSection { try #require(b.sections.first { $0.id == id }) }

        #expect(try section("s02").renderState == nil)
        let rendering = try #require(try section("s08").renderState)
        #expect(rendering == SectionRenderState(state: .rendering, jobId: "j_20261204_0941_ab12", progress: 0.22, position: 1, message: nil))
        #expect(try section("s09").renderState?.state == .queued)
        let failed = try #require(try section("s15").renderState)
        #expect(failed.state == .failed)
        #expect(failed.message == "Drama 3 ran out of memory while reading ¶ 14")
        #expect(failed.position == nil)
        #expect(try section("s16").renderState?.state == .paused)
        #expect(try section("s16").renderState?.position == 4)
        let partial = try #require(try section("s17").renderState)
        #expect(partial.state == .queued && partial.progress == 0 && partial.position == 3 && partial.message == nil)
        #expect(try section("s18").renderState?.state == .unknown)  // a state this app doesn't know
        #expect(try section("s19").renderState == nil)  // unreadable: ignored
        #expect(try section("s19").title == "Legislation")
        let missing = try #require(try section("s20").renderState)
        #expect(missing.state == .missing && missing.position == nil && missing.progress == 1)
        #expect(missing.message == "The chapter file is gone: 17 - The South Dome.m4a")
    }

    @Test func renderedChaptersReportIssuesAndStyle() throws {
        let b = try decodeFixture(Book.self, "book_states")
        let clean = try #require(b.sections.first { $0.id == "s03" }?.rendered)
        #expect(clean.jobId == "j_20261204_0941_ab12")
        #expect(clean.failedUnits == 0)
        #expect(clean.wer == 0.021)
        #expect(clean.fromTake == "t_0004")
        #expect(clean.settings?.expressiveness == 55)
        #expect(clean.settings?.advanced.sentencePauseS == 0.8)
        let flagged = try #require(b.sections.first { $0.id == "s05" }?.rendered)
        #expect(flagged.failedUnits == 2)
        #expect(flagged.settings == nil)
        #expect(flagged.fromTake == nil)
        #expect(flagged.issues.count == 3)
        #expect(flagged.issues[0] == UnitIssue(unit: "s05.p004", problem: "words missing at the end", wer: 0.31))
        #expect(flagged.issues[2].unit == "")
    }

    @Test func oldBooksHaveNoRenderStateOrUpdateTime() throws {
        let old = try decodeFixture(Book.self, "book_rendered")
        #expect(old.updatedAt == nil)
        #expect(old.sections.allSatisfy { $0.renderState == nil })
        let r = try #require(old.sections.first { $0.id == "s03" }?.rendered)
        #expect(r.jobId == nil && r.failedUnits == 0 && r.wer == nil && r.issues.isEmpty && r.settings == nil && r.fromTake == nil)
        let live = try decodeFixture(BooksResponse.self, "live_books")
        #expect(live.books.allSatisfy { $0.updatedAt == nil })
    }

    // MARK: API

    @Test func getsTheQueue() async throws {
        let server = StubServer()
        try await server.on("GET /studio/queue", fixture: "queue")
        let q = try await stubClient(server).queue()
        #expect(q.jobs.count == 3)
        #expect(await server.last?.httpMethod == "GET")
    }

    @Test func reorderSendsTheFullOrder() async throws {
        let server = StubServer()
        try await server.on("POST /studio/queue/order", fixture: "queue")
        let q = try await stubClient(server).reorderQueue(jobIDs: ["j_1", "j_3", "j_2"])
        #expect(q.jobs.count == 3)
        let body = try #require(bodyJSON(await server.last))
        #expect(body["job_ids"] as? [String] == ["j_1", "j_3", "j_2"])
        #expect(await server.last?.httpMethod == "POST")
    }

    @Test func holdAndReleaseReturnTheQueue() async throws {
        let server = StubServer()
        try await server.on("POST /studio/queue/hold", fixture: "queue_held")
        try await server.on("POST /studio/queue/release", fixture: "queue")
        let c = stubClient(server)
        #expect(try await c.holdQueue().held)
        #expect(await server.last?.url?.path == "/studio/queue/hold")
        #expect(try await !c.releaseQueue().held)
        #expect(await server.last?.url?.path == "/studio/queue/release")
    }
}
