import Foundation
import Testing
@testable import LecternKit

/// The Rendering page's state (render queue round): where the Studio opens, the sidebar badge,
/// reordering and pausing the queue, an older service without the queue, queueing several books.
@Suite("Rendering page state")
@MainActor
struct RenderingStateTests {

    private func stubState(_ server: StubServer) -> AppState {
        let client = APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
                               transport: { try await server.handle($0) })
        let state = AppState(client: client, gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        state.status = PreviewData.status
        state.connection = .live
        return state
    }

    @Test func studioOpensOnRenderingWhileARenderRuns() {
        let state = PreviewData.appState()
        state.openLandingPage()
        #expect(state.page == .rendering)
        let idle = PreviewData.appState(status: PreviewData.idleStatus)
        idle.openLandingPage()
        #expect(idle.page == .home)
    }

    /// The window opened before the jobs were known: once a render shows up, Rendering.
    @Test func landingWaitsForTheJobs() {
        let state = PreviewData.appState(status: PreviewData.idleStatus)
        state.openLandingPage()
        #expect(state.page == .home)
        state.merge(PreviewData.renderJob)
        #expect(state.page == .rendering)
    }

    @Test func movingOnCancelsTheLanding() {
        let state = PreviewData.appState(status: PreviewData.idleStatus)
        state.openLandingPage()
        state.goLibrary()
        state.merge(PreviewData.renderJob)
        #expect(state.page == .library)
    }

    @Test func badgeShowsProgressOrHowManyWait() {
        let state = PreviewData.appState()
        #expect(state.renderingBadge == "41%")
        var queued = PreviewData.queue
        queued.jobs.removeFirst()
        state.queue = queued
        state.jobs[PreviewData.renderJob.id] = nil
        state.status?.job = nil
        #expect(state.renderingBadge == "3")
        state.queue = RenderQueue()
        for id in Array(state.jobs.keys) where state.jobs[id]?.status.isActive == true { state.jobs[id] = nil }
        #expect(state.renderingBadge == nil)
    }

    /// First in line while the queue is paused: one that never ran can't run "again".
    @Test func whenARenderThatWaitsWillFinish() async throws {
        let state = PreviewData.appState()
        var job = PreviewData.renderJob
        (job.status, job.pauseReason, job.startedAt) = (.queued, .held, nil)
        state.queue?.held = true
        state.jobs[job.id] = job
        let page = AccessibilityTree(RenderingView().environment(state), width: 1000, height: 1400)
        #expect(await eventually { page.says("once it runs") } && !page.says("once it runs again"))
        job.startedAt = job.createdAt + 1
        state.jobs[job.id] = job
        #expect(await eventually { page.says("once it runs again") })
    }

    @Test func runNextAndPauseQueueInTheDemo() async {
        let state = PreviewData.appState()
        let ids = state.liveQueue.jobs.map(\.id)
        await state.move(ids[2], .runNext)
        #expect(state.liveQueue.jobs.map(\.id) == [ids[0], ids[2], ids[1], ids[3]])
        #expect(state.liveQueue.jobs.map(\.position) == [1, 2, 3, 4])
        await state.move(ids[0], .down)  // the running render stays first
        #expect(state.liveQueue.jobs.first?.id == ids[0])
        await state.setQueueHeld(true)
        #expect(state.liveQueue.held)
    }

    @Test func reorderSendsTheFullOrderAndTakesTheAnswer() async throws {
        let server = StubServer()
        try await server.on("GET /studio/queue", fixture: "queue")
        try await server.on("POST /studio/queue/order", fixture: "queue_held")
        let state = stubState(server)
        await state.refreshQueue()
        #expect(state.queueSupported)
        await state.move("j_20261204_1010_cal", .runNext)
        let body = try #require(await server.last?.httpBody)
        let sent = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["job_ids"] as? [String]
        #expect(sent == ["j_20261204_0941_ab12", "j_20261204_1010_cal", "j_20261204_1002_9f31"])
        #expect(state.queue?.held == true)  // the service's answer replaced the guess
    }

    /// A waiting render sends no events: a read of the queue brings the name its take has now. The rest of a job is newer
    /// where the events left it.
    @Test func aRenamedOrDeletedTakeShowsInTheQueue() async throws {
        let server = StubServer()
        func answer(_ name: String) async {
            await server.on("GET /studio/queue", json: #"{"held":false,"jobs":[{"id":"j_1","kind":"render","status":"queued","position":1,"settings":{"voice":"v","expressiveness":35},"from_take":{"id":"t_1","name":\#(name)}}]}"#)
        }
        await answer(#""Warm, slower""#)
        let state = stubState(server)
        await state.refreshQueue()
        func strip() throws -> String {
            let job = try #require(state.liveQueue.jobs.first?.job)
            return StyleStripModel.parts(job, voiceName: { $0 }, compact: false).last?.text ?? ""
        }
        state.jobs["j_1"]?.current = "Said by an event"
        #expect(try strip() == "From “Warm, slower”")
        await answer(#""Cool, faster""#)
        await state.refreshQueue()
        #expect(try strip() == "From “Cool, faster”")
        await answer("null")
        await state.refreshQueue()
        #expect(try strip() == "From a deleted take")
        #expect(state.jobs["j_1"]?.current == "Said by an event")
    }

    /// A service from before the queue answers 404: the queue is derived from the jobs and
    /// queue controls say why they can't work.
    @Test func olderServiceWithoutTheQueue() async {
        let server = StubServer()
        let state = stubState(server)
        state.merge(PreviewData.renderJob)
        await state.refreshQueue()
        #expect(!state.queueSupported)
        #expect(state.liveQueue.jobs.map(\.id) == [PreviewData.renderJob.id])
        await state.setQueueHeld(true)
        #expect(state.alert?.contains("render queue update") == true)
    }

    /// Another Studio connected meanwhile doesn't get the rest of a list that was made for the first.
    @Test(arguments: ["queue", "import", "delete"])
    func aListStopsWhenTheConnectionIsSwitched(_ what: String) async throws {
        let (first, second, gate) = (StubServer(), StubServer(), RequestGate())
        func client(_ server: StubServer, holds: Bool = false) -> APIClient {
            APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"), transport: { request in
                if holds, request.httpMethod != "GET" { await gate.hold() }
                return try await server.handle(request)
            })
        }
        let state = AppState(client: client(first, holds: true), gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        (state.status, state.connection) = (PreviewData.status, .live)
        let list = Task {
            switch what {
            case "queue":
                await state.queueRenders(["b1", "b2"].map { RenderRequest(bookID: $0, sections: ["s1"], settings: .defaults(), fromTake: nil) })
            case "import": await state.importBooks(at: ["a", "b"].map { URL(fileURLWithPath: "/tmp/\($0).epub") })
            default: await state.deleteBooks(["b1", "b2"])
            }
        }
        #expect(await eventually { await gate.held == 1 })
        state.adopt(client(second))
        await gate.open()
        _ = await list.value
        #expect(await first.requests.filter { $0.httpMethod != "GET" }.count == 1)
        #expect(await second.requests.filter { $0.httpMethod != "GET" }.isEmpty)
    }

    @Test func queueingSeveralBooksSendsOneRenderEach() async throws {
        let server = StubServer()
        try await server.on("POST /studio/books/b1/renders", fixture: "job")
        try await server.on("POST /studio/books/b2/renders", fixture: "job_report")
        let state = stubState(server)
        let done = await state.queueRenders([
            RenderRequest(bookID: "b1", sections: ["s03", "s04"], settings: nil, fromTake: "t_0006"),
            RenderRequest(bookID: "b2", sections: ["s02"], settings: .defaults(), fromTake: nil),
            RenderRequest(bookID: "b3", sections: [], settings: .defaults(), fromTake: nil),  // nothing to render: skipped
        ])
        #expect(done.queued == ["b1", "b2"] && !done.isCutShort)
        let posts = await server.requests.filter { $0.httpMethod == "POST" }
        #expect(posts.map { $0.url?.path } == ["/studio/books/b1/renders", "/studio/books/b2/renders"])
        let first = try #require(posts[0].httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(first["sections"] as? [String] == ["s03", "s04"])
        #expect(first["from_take"] as? String == "t_0006")
    }

    /// The Studio is lost on the way, with a render's request or with what is read after one: no other render is asked for.
    @Test(arguments: [("POST /studio/books/b2/renders", 2, ["b1"]), ("GET /studio/books/b1", 1, ["b1"]),
                      ("GET /studio/books/b3", 3, ["b1", "b2", "b3"])])
    func aListStopsAtTheFirstRequestWithoutAnAnswer(_ lost: String, asked: Int, queued: [String]) async throws {
        let server = StubServer(), ids = ["b1", "b2", "b3"]
        for id in ids {
            try await server.on("POST /studio/books/\(id)/renders", fixture: "job")
            await server.on("GET /studio/books/\(id)", json: try jsonText(offlineBook(id: id, rendered: [:])))
        }
        await server.onRequest { server, request in if StubServer.key(of: request) == lost { server.failAll(URLError(.cannotConnectToHost)) } }
        let state = stubState(server)
        let done = await state.queueRenders(ids.map { RenderRequest(bookID: $0, sections: ["s01"], settings: .defaults(), fromTake: nil) })
        #expect(done.queued == queued && done.isCutShort == (queued != ids))
        #expect(await server.requests.filter { $0.httpMethod == "POST" }.count == asked)
    }

    /// The Studio's Mac answers in place of its stopped service: that is no answer either.
    @Test func aListStopsWhenTheStudiosServiceIsStopped() async throws {
        let server = StubServer(), ids = ["b1", "b2", "b3"]
        for id in ids {
            try await server.on("POST /studio/books/\(id)/renders", fixture: "job")
            await server.on("GET /studio/books/\(id)", json: try jsonText(offlineBook(id: id, rendered: [:])))
        }
        await server.on("POST /studio/books/b2/renders", status: 502, json: "")
        let state = AppState(client: remoteClient(server), gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        (state.status, state.connection) = (PreviewData.status, .live)
        let done = await state.queueRenders(ids.map { RenderRequest(bookID: $0, sections: ["s01"], settings: .defaults(), fromTake: nil) })
        #expect(done.queued == ["b1"] && done.isCutShort)
        #expect(await server.calls("POST /studio/books/b3/renders") == 0)
        #expect(state.alert == ConnectionCopy.studioStopped)
    }

    /// A book the service refuses is no reason to stop.
    @Test func aListGoesOnAfterARefusal() async throws {
        let server = StubServer()
        await server.on("POST /studio/books/b1/renders", status: 409, json: #"{"error": {"message": "It is in the queue."}}"#)
        try await server.on("POST /studio/books/b2/renders", fixture: "job")
        let state = stubState(server)
        let done = await state.queueRenders(["b1", "b2"].map { RenderRequest(bookID: $0, sections: ["s01"], settings: .defaults(), fromTake: nil) })
        #expect(done.queued == ["b2"] && !done.isCutShort && state.alert != nil)
    }

    @Test func demoHasEveryChapterState() {
        let states = Set(PreviewData.book.sections.map { ChapterState($0).title.split(separator: " ").first.map(String.init) ?? "" })
        for word in ["Rendered", "Rendering", "Queued", "Paused", "Last", "2", "Not", "Excluded"] {
            #expect(states.contains(word), "\(word)")
        }
    }
}
