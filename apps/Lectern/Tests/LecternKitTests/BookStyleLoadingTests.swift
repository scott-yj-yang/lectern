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
        let state = AppState(client: client, readerMemory: ReaderMemory(defaults: nil))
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
        #expect(await state.loadStudioData())   // the library; the jobs are read again on their own
        #expect(!state.jobsLoaded && !state.styleIsKnown("b_1") && state.alert != nil)
        await tryToStart(state)
        #expect(await posts(server).isEmpty)
        // The usual retry.
        await server.on("GET /studio/jobs", json: Self.renderJobs)
        state.handle(.event(.status(PreviewData.status)))
        await state.studioDataTask?.value
        #expect(state.jobsLoaded && state.styleIsKnown("b_1") && state.loadedStudioData)
    }

    private static let settings = #"{"batch_holdoff_s":60,"enrich_holdoff_s":300,"output_dir":"~/A","asr_check":true,"llm_model":"m","default_voice":"here-voice"}"#
    private static let failure = #"{"detail":"boom"}"#

    /// One status, and what it set off.
    private func status(_ state: AppState) async {
        state.handle(.event(.status(PreviewData.status)))
        await state.studioDataTask?.value
        await state.takesRetryTask?.value
    }

    @Test func aServiceThatWasAwayNeverMakesTheStyleStandard() async throws {
        let server = await server()
        await server.on("GET /studio/jobs", json: #"{"jobs":[]}"#)
        await server.on("GET /studio/books/b_1/takes", status: 500, json: Self.failure)   // not read yet
        let state = app(server)
        await state.refreshBooks()
        await server.failAll(URLError(.cannotConnectToHost))
        for _ in 0..<3 { await state.loadTakes(bookID: "b_1") }
        await server.recover()
        state.handle(.connection(.polling))
        state.status = PreviewData.status
        await state.loadStudioData()   // the jobs; the takes are not read yet
        #expect(state.jobsLoaded && !state.styleIsKnown("b_1") && !state.tuneDraftIsKnown("b_1"))
        await tryToStart(state)
        #expect(await posts(server).isEmpty)
    }

    @Test func takesThatNeverComeStayUnknownUntilYouChoose() async throws {
        let server = await server()
        await server.on("GET /studio/jobs", json: #"{"jobs":[]}"#)
        await server.on("GET /studio/books/b_1/takes", status: 500, json: Self.failure)
        let state = app(server)
        #expect(state.styleFailure("b_1") == nil)
        await status(state)
        await state.takesRetryTask?.value
        #expect(state.styleFailure("b_1") == .style && state.alert != nil)
        state.alert = nil
        for _ in 0..<5 { await status(state) }
        #expect(await server.calls("GET /studio/books/b_1/takes") == 6)   // still tried with each status
        #expect(state.alert == nil)                                          // but said once
        #expect(!state.styleIsKnown("b_1") && !state.tuneDraftIsKnown("b_1") && state.styleFailure("b_1") == .style)
        // Each line's button is for its own style.
        state.useDefaultStyle("b_1")
        #expect(state.styleIsKnown("b_1") && !state.tuneDraftIsKnown("b_1"))
        #expect(state.bookStyle("b_1").source == .standard && state.bookStyle("b_1").settings.voice == "here-voice")
        state.useDefaultTuneDraft("b_1")
        #expect(state.tuneDraftIsKnown("b_1"))
        #expect(state.tuneDraft("b_1").voice == "here-voice")
        // The takes come after all: the choice stays yours.
        await server.on("GET /studio/books/b_1/takes", json: Self.starredTake)
        await status(state)
        #expect(state.styleFailure("b_1") == nil && state.bookStyle("b_1").source == .standard)
        await tryToStart(state)
        #expect(await posts(server) == ["/studio/books/b_1/renders", "/studio/books/b_1/takes"])
    }

    /// Without the settings the default voice isn't known, so neither is the default style.
    @Test func theDefaultStyleWaitsForTheSettings() async throws {
        let server = await server()
        await server.on("GET /studio/jobs", json: #"{"jobs":[]}"#)
        await server.on("GET /studio/books/b_1/takes", json: #"{"takes":[]}"#)
        await server.on("GET /studio/settings", status: 500, json: Self.failure)
        let state = app(server)
        await status(state)
        await state.loadTakes(bookID: "b_1")
        #expect(state.jobsLoaded && !state.styleIsKnown("b_1") && !state.tuneDraftIsKnown("b_1"))
        #expect(state.styleFailure("b_1") == .settings)
        state.useDefaultStyle("b_1")
        state.useDefaultTuneDraft("b_1")
        #expect(!state.styleIsKnown("b_1") && !state.tuneDraftIsKnown("b_1"))
        await server.on("GET /studio/settings", json: Self.settings)
        await status(state)
        #expect(state.styleIsKnown("b_1") && state.bookStyle("b_1").settings.voice == "here-voice")
        #expect(await server.calls("GET /studio/books") == 1)
    }

    @Test func aFailedMarkIsDroppedWhenTheConnectionComesBack() async throws {
        let server = await server()
        await server.on("GET /studio/jobs", status: 500, json: Self.failure)
        await server.on("GET /studio/books/b_1/takes", status: 500, json: Self.failure)
        let state = app(server)
        await state.refreshBooks()
        await state.loadTakes(bookID: "b_1")
        #expect(state.styleFailure("b_1") == .style)
        await server.on("GET /studio/books/b_1/takes", json: Self.starredTake)
        state.handle(.connection(.unreachable("gone")))
        state.handle(.connection(.polling))
        #expect(state.styleFailure("b_1") == nil)
        await status(state)   // still read again, the mark gone or not
        #expect(state.takes["b_1"]?.count == 1)
    }

    @Test func aFailedJobsReadRetriesTheJobsAlone() async throws {
        let server = await server()
        await server.on("GET /studio/jobs", status: 500, json: Self.failure)
        let state = app(server)
        for _ in 0..<5 { await status(state) }
        #expect(await server.calls("GET /studio/jobs") == 5)
        #expect(await server.calls("GET /studio/books") == 1)
        #expect(await server.calls("GET /studio/library") == 1)
        #expect(!state.styleIsKnown("b_1") && state.styleFailure("b_1") == .style)
        await server.on("GET /studio/jobs", json: Self.renderJobs)
        await status(state)
        #expect(state.styleIsKnown("b_1") && state.styleFailure("b_1") == nil)
        await status(state)
        #expect(await server.calls("GET /studio/jobs") == 6)
    }

    /// Only this list gets no answer, time and again, while the statuses come: the library isn't read again with each of them.
    @Test(arguments: [ConnectionState.live, .polling])
    func oneListWithoutAnAnswerIsNotTheWholeConnection(_ connection: ConnectionState) async throws {
        let server = await server(), isLost = Locked(true)
        let state = AppState(client: APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
                                               transport: { request in
                                                   if request.url?.path == "/studio/jobs", isLost.value {
                                                       _ = try await server.handle(request)
                                                       throw URLError(.timedOut)
                                                   }
                                                   return try await server.handle(request)
                                               }), readerMemory: ReaderMemory(defaults: nil))
        (state.status, state.connection) = (PreviewData.status, connection)
        for _ in 0..<5 { await status(state) }
        #expect(await server.calls("GET /studio/books") == 1)
        #expect(await server.calls("GET /studio/library") == 1)
        #expect(await server.calls("GET /studio/jobs") == 5)
        #expect(state.connection == connection && state.styleFailure("b_1") == .style && !state.styleIsKnown("b_1"))
        isLost.withLock { $0 = false }
        await status(state)
        #expect(state.styleIsKnown("b_1") && state.jobsLoaded)
        #expect(await server.calls("GET /studio/books") == 1)
    }

    @Test func aJobsReadThatFailsAfterAReconnectIsRetried() async throws {
        let server = await server()
        await server.on("GET /studio/jobs", json: #"{"jobs":[]}"#)
        let state = app(server)
        await status(state)
        state.handle(.connection(.unreachable("gone")))
        await server.on("GET /studio/jobs", status: 500, json: Self.failure)
        await status(state)
        await server.on("GET /studio/jobs", json: Self.renderJobs)   // rendered while we were away
        await status(state)
        #expect(state.jobs["j_1"] != nil)
    }

    /// The connection drops while the first load still waits for the palette. Back again, or back before that load is over:
    /// what it didn't get is read then.
    @Test(arguments: [false, true])
    func aLoadCutShortIsDoneAgain(_ backBeforeItEnds: Bool) async throws {
        let server = await server(), gate = Gate()
        try await server.on("GET /studio/palette", fixture: "palette")
        try await server.on("GET /v1/audio/voices", fixture: "offered_voices")
        let state = app(server, holding: "/studio/palette", at: gate)
        state.handle(.event(.status(PreviewData.status)))
        let load = try #require(state.studioDataTask)
        try await until { state.jobsLoaded && !state.books.isEmpty }
        state.handle(.connection(.unreachable("gone")))
        await server.failAll(URLError(.networkConnectionLost))
        if backBeforeItEnds { state.handle(.event(.status(PreviewData.status))) }
        await gate.open()
        await load.value
        #expect(state.palette == nil)
        await server.recover()
        for _ in 0..<3 { await status(state) }
        #expect(state.palette != nil && !state.voices.isEmpty)
        #expect(await server.calls("GET /studio/books") == 2)
    }

    /// The palette or the voices fail once: they alone are asked for again. A service without the route is not.
    @Test(arguments: ["GET /studio/palette", "GET /v1/audio/voices"])
    func aPaletteOrVoicesThatFailedAreReadAgain(_ route: String) async throws {
        let server = await server(), fixtures = ["GET /studio/palette": "palette", "GET /v1/audio/voices": "offered_voices"]
        for (route, name) in fixtures { try await server.on(route, fixture: name) }
        await server.on(route, status: 500, json: Self.failure)
        let state = app(server)
        func isThere() -> Bool { state.palette != nil && !state.voices.isEmpty }
        for _ in 0..<2 { await status(state) }
        #expect(!isThere())
        try await server.on(route, fixture: fixtures[route]!)
        for _ in 0..<3 { await status(state) }
        #expect(isThere())
        #expect(await server.calls(route) == 3)
        for other in ["GET /studio/books", "GET /studio/jobs", "GET /studio/settings"] + fixtures.keys.filter({ $0 != route }) {
            #expect(await server.calls(other) == 1, "\(other)")
        }
        await server.on(route, status: 404, json: Self.failure)
        let older = app(server)
        for _ in 0..<3 { await status(older) }
        #expect(await server.calls(route) == 4)
    }

    /// The service restarts while the first load is under way: what was read before counts for nothing.
    @Test func aRestartDuringALoadReadsItAllAgain() async throws {
        let server = await server(), gate = Gate()
        let state = app(server, holding: "/studio/palette", at: gate)
        state.handle(.event(.status(PreviewData.status)))
        let load = try #require(state.studioDataTask)
        try await until { state.jobsLoaded && !state.books.isEmpty }
        var restarted = PreviewData.status
        restarted.service.uptimeS = 0
        state.handle(.event(.status(restarted)))
        await gate.open()
        await load.value
        #expect(!state.loadedStudioData)
        state.handle(.event(.status(restarted)))
        await state.studioDataTask?.value
        #expect(state.loadedStudioData)
        #expect(await server.calls("GET /studio/books") == 2)
    }

    /// What is wrong is said once while the read is tried again, and again when it is something else.
    @Test func anotherErrorIsSaidToo() async throws {
        let server = await server()
        await server.on("GET /studio/books/b_1", json: String(Self.books.dropFirst(#"{"books":["#.count).dropLast(2)))
        let state = app(server)
        await state.refreshBooks()
        let reads: [(String, () async -> Void)] = [
            ("GET /studio/books/b_1/takes", { await state.loadTakes(bookID: "b_1") }),
            ("GET /studio/jobs", { await state.loadStudioData() }),
        ]
        for (route, read) in reads {
            var said: [String?] = []
            for (code, why) in [(500, "first"), (500, "first"), (507, "disk full"), (507, "disk full"), (500, "first")] {
                await server.on(route, status: code, json: #"{"detail":"\#(why)"}"#)
                state.alert = nil
                await read()
                said.append(state.alert.map { $0.contains("first") ? "first" : $0.contains("disk full") ? "disk full" : $0 })
            }
            #expect(said == ["first", nil, "disk full", nil, "first"], "\(route)")
            // It works, then fails as before: that is news again.
            let works = route.hasSuffix("jobs") ? Self.renderJobs : Self.starredTake
            await server.on(route, json: works)
            await read()
            await server.on(route, status: 500, json: #"{"detail":"first"}"#)
            state.alert = nil
            await read()
            #expect(state.alert?.contains("first") == true, "\(route)")
            await server.on(route, json: works)
            await read()
        }
    }

    /// The last event of a deleted book's render can arrive after the delete's answer.
    @Test func aDeletedBooksJobsStayGone() async throws {
        let server = await server()
        await server.on("DELETE /studio/books/b_1", json: #"{"deleted":"b_1"}"#)
        let state = app(server)
        _ = await state.loadStudioData()
        let job = try #require(state.jobs["j_1"])
        state.renderChoosing = ["b_1"]
        state.setRenderPage(.progress(jobID: "j_1"), bookID: "b_1")
        await state.deleteBook("b_1")
        #expect(state.renderChoosing.isEmpty && state.renderPages.isEmpty)      // the same file imported again starts anew
        state.merge(job)
        #expect(state.jobs["j_1"] == nil)
        _ = await state.loadStudioData()   // a list read before the delete
        #expect(state.jobs["j_1"] == nil)
    }

    /// Tune's middle button is off while a click on it would be ignored.
    @Test func tunesGenerateButtonWaitsForTheStyle() async throws {
        let state = AppState(preview: true)
        let book = PreviewData.book
        state.books = [book]
        state.selectedBookID = book.id
        state.status = PreviewData.status
        state.connection = .live
        state.prefs = PreviewData.prefs
        state.jobsLoaded = true
        state.takes[book.id] = []
        state.passages[book.id] = Self.passage
        let tree = AccessibilityTree(TuneView(book: book).environment(state), width: 1100, height: 700)
        let button = try #require(await tree.find("Generate Take \(state.nextTakeNumber)"))
        #expect(AccessibilityTree.isEnabled(button))
        state.jobsLoaded = false
        #expect(await eventually { !AccessibilityTree.isEnabled(button) })
    }

    /// What needs no loading: a style you set, and a render's settings (whatever the takes).
    @Test func aStoredStyleOrARenderIsEnough() {
        let state = AppState(preview: true)
        #expect(!state.styleIsKnown("b") && !state.tuneDraftIsKnown("b"))
        state.setBookStyle(.custom(BookStyleTests.settings("mine")), bookID: "b")
        #expect(state.styleIsKnown("b") && !state.tuneDraftIsKnown("b"))
        state.setTuneDraft(BookStyleTests.settings("tune"), bookID: "b")
        #expect(state.tuneDraftIsKnown("b"))
        state.jobs["j"] = BookStyleTests.job("j", book: "r", created: 1, settings: BookStyleTests.settings("r"))
        #expect(!state.styleIsKnown("r"))
        state.jobsLoaded = true
        #expect(state.styleIsKnown("r") && !state.styleIsKnown("none"))
        state.takes["none"] = []
        #expect(!state.styleIsKnown("none"))
        state.prefs = PreviewData.prefs
        #expect(state.styleIsKnown("none"))
        state.adopt(APIClient(baseURL: URL(string: "http://127.0.0.1:9")!))
        #expect(!state.jobsLoaded && !state.styleIsKnown("b") && !state.styleIsKnown("r"))
    }
}
