import Foundation
import Testing
@testable import LecternKit

/// A book's style isn't guessed from half-loaded data: nothing renders until jobs (and takes) have been read.
@Suite("A style waits for what it is worked out from")
@MainActor
struct BookStyleLoadingTests {

    /// Holds requests back until `open()`.
    actor Gate {
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        }
        func open() {
            isOpen = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    static let renderJobs = #"{"jobs":[{"id":"j_1","kind":"render","book_id":"b_1","status":"done","created_at":1,"settings":{"voice":"drama3-narrator","expressiveness":50,"direction":"rendered"}}]}"#
    static let starredTake = #"{"takes":[{"id":"t_1","book_id":"b_1","number":1,"created_at":1,"status":"done","favorite":true,"settings":{"voice":"drama3-narrator","expressiveness":35,"direction":"starred"},"passage":{"section_id":"s01","start":0,"end":1,"title":"Ch. 1","words":10},"audio_url":"/studio/takes/t_1/audio"}]}"#
    static let books = #"{"books":[{"id":"b_1","title":"Snow","sections":[{"id":"s01","index":1,"label":"Chapter 1","title":"One","kind":"chapter","include":true,"words":100,"est_audio_s":40}]}]}"#
    static let passage = Passage(sectionId: "s01", start: 0, end: 1, title: "Ch. 1", words: 10)

    private func server() async -> StubServer {
        let server = StubServer()
        await server.on("GET /studio/books", json: Self.books)
        await server.on("GET /studio/books/b_1/takes", json: Self.starredTake)
        await server.on("GET /studio/jobs", json: Self.renderJobs)
        await server.on("GET /studio/settings", json: #"{"batch_holdoff_s":60,"enrich_holdoff_s":300,"output_dir":"~/A","asr_check":true,"llm_model":"m","default_voice":"here-voice"}"#)
        return server
    }

    private func app(_ server: StubServer, holding path: String? = nil, at gate: Gate = Gate()) -> AppState {
        let client = APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
                               transport: { request in
                                   if request.url?.path == path { await gate.wait() }
                                   return try await server.handle(request)
                               })
        let state = AppState(client: client)
        state.status = PreviewData.status
        state.connection = .live
        return state
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    private func posts(_ server: StubServer) async -> [String] {
        await server.requests.filter { $0.httpMethod == "POST" }.compactMap { $0.url?.path }
    }

    /// Both ways a render or a take could start.
    private func tryToStart(_ state: AppState) async {
        guard let book = state.books.first else { return }
        state.changeRenderSelection(for: book) { $0.selectAll() }
        state.passages["b_1"] = Self.passage
        await state.startRender(book: book)
        await state.generateTake()
    }

    @Test func slowJobsHoldTheStyleAndTheStartButtons() async throws {
        let server = await server(), gate = Gate()
        let state = app(server, holding: "/studio/jobs", at: gate)
        let load = Task { await state.loadStudioData() }
        try await until { state.takes["b_1"] != nil }
        #expect(!state.jobsLoaded && !state.styleIsKnown("b_1") && !state.tuneDraftIsKnown("b_1"))
        await tryToStart(state)
        #expect(await posts(server).isEmpty)
        await gate.open()
        #expect(await load.value)
        #expect(state.jobsLoaded && state.styleIsKnown("b_1") && state.tuneDraftIsKnown("b_1"))
        #expect(state.bookStyle("b_1").source == .lastRender(jobID: "j_1"))
        await tryToStart(state)
        #expect(await posts(server) == ["/studio/books/b_1/renders", "/studio/books/b_1/takes"])
    }

    @Test func jobsAreStoredBeforeTheLibraryHasLoaded() async throws {
        let server = await server(), gate = Gate()
        let state = app(server, holding: "/studio/library", at: gate)
        let load = Task { await state.loadStudioData() }
        try await until { state.jobs["j_1"] != nil }
        #expect(state.jobsLoaded && state.styleIsKnown("b_1"))
        #expect(state.bookStyle("b_1").source == .lastRender(jobID: "j_1"))
        await gate.open()
        _ = await load.value
    }

    @Test func aFailedJobsReadIsNotLoadedAndIsRetried() async throws {
        let server = await server()
        await server.on("GET /studio/jobs", status: 500, json: #"{"detail":"boom"}"#)
        let state = app(server)
        #expect(await state.loadStudioData() == false)
        #expect(!state.jobsLoaded && !state.styleIsKnown("b_1") && state.alert != nil)
        await tryToStart(state)
        #expect(await posts(server).isEmpty)
        // The usual retry: the next status reads everything again.
        await server.on("GET /studio/jobs", json: Self.renderJobs)
        state.handle(.event(.status(PreviewData.status)))
        await state.studioDataTask?.value
        #expect(state.jobsLoaded && state.styleIsKnown("b_1") && state.loadedStudioData)
    }

    /// Takes that can't be read are tried again, and after three tries the book goes by what there is.
    @Test func takesThatNeverComeDoNotLockTheBook() async throws {
        let server = await server()
        await server.on("GET /studio/jobs", json: #"{"jobs":[]}"#)
        await server.on("GET /studio/books/b_1/takes", status: 500, json: #"{"detail":"boom"}"#)
        let state = app(server)
        _ = await state.loadStudioData()
        state.loadedStudioData = true   // as the status path records it: no whole reload below
        #expect(state.jobsLoaded && !state.styleIsKnown("b_1"))
        for expected in [2, 3] {
            state.handle(.event(.status(PreviewData.status)))
            await state.takesRetryTask?.value
            #expect(await server.calls("GET /studio/books/b_1/takes") == expected)
        }
        #expect(state.styleIsKnown("b_1") && state.bookStyle("b_1").source == .standard)
        state.handle(.event(.status(PreviewData.status)))
        await state.takesRetryTask?.value
        #expect(await server.calls("GET /studio/books/b_1/takes") == 3)
        // They come after all: the starred take counts again.
        await server.on("GET /studio/books/b_1/takes", json: Self.starredTake)
        await state.loadTakes(bookID: "b_1")
        #expect(state.bookStyle("b_1").source == .take(id: "t_1"))
    }

    /// What needs no loading: a style you set, and a render's settings (whatever the takes).
    @Test func aStoredStyleOrARenderIsEnough() {
        let state = AppState(preview: true)
        #expect(!state.styleIsKnown("b") && !state.tuneDraftIsKnown("b"))
        state.editBookSettings(BookStyleTests.settings("mine"), bookID: "b")
        #expect(state.styleIsKnown("b") && !state.tuneDraftIsKnown("b"))
        state.setTuneDraft(BookStyleTests.settings("tune"), bookID: "b")
        #expect(state.tuneDraftIsKnown("b"))
        state.jobs["j"] = BookStyleTests.job("j", book: "r", created: 1, settings: BookStyleTests.settings("r"))
        #expect(!state.styleIsKnown("r"))
        state.jobsLoaded = true
        #expect(state.styleIsKnown("r") && !state.styleIsKnown("none"))
        state.takes["none"] = []
        #expect(state.styleIsKnown("none"))
        state.adopt(APIClient(baseURL: URL(string: "http://127.0.0.1:9")!))
        #expect(!state.jobsLoaded && !state.styleIsKnown("b") && !state.styleIsKnown("r"))
    }
}
