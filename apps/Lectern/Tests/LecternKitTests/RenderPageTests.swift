import AppKit
import SwiftUI
import Testing
@testable import LecternKit

/// The Render page and the style editor as one uses them.
@Suite("The Render page")
@MainActor
struct RenderPageTests {
    private let state = PreviewData.appState(tab: .render)
    private let book = PreviewData.book

    init() { state.setRenderPage(.setup, bookID: book.id) }

    private func page() -> AccessibilityTree { AccessibilityTree(RenderView(book: book).environment(state), width: 1000, height: 700) }

    private func press(_ element: NSObject) { element.perform(NSSelectorFromString("accessibilityPerformPress")) }

    @Test func aCardChoosesItsChapters() async throws {
        let page = page(), model = RenderScopeModel(book: book)
        press(try #require(await page.find("Need attention")))
        #expect(state.renderSelection(for: book).ordered == model.attentionIDs)
        let choose = try #require(await page.find("Choose chapters"))
        press(choose)
        #expect(state.renderSelection(for: book).ordered == model.attentionIDs)   // what was ticked stays to start from
        #expect(await eventually { AccessibilityTree.isSelected(choose) })
        #expect(AccessibilityTree.value(choose) == RenderScopeModel.detail(book.sections.filter { model.attentionIDs.contains($0.id) }))
    }

    /// "Still to do" is the choice, not the chapters of that moment: it follows what Chapters includes.
    @Test func stillToDoFollowsTheBook() async throws {
        let page = page()
        press(try #require(await page.find("Need attention")))
        press(try #require(await page.find("Still to do")))
        #expect(state.renderSelection(for: book).ordered == RenderScopeModel(book: book).toDoIDs)
        var changed = book
        let left = try #require(changed.sections.firstIndex { $0.id == RenderScopeModel(book: book).toDoIDs.first })
        changed.sections[left].include = false
        #expect(!state.renderSelection(for: changed).contains(changed.sections[left].id))
        #expect(state.renderSelection(for: changed).ordered == RenderScopeModel(book: changed).toDoIDs)
    }

    /// The card shows a direction that a plain read leaves out, and says so.
    @Test func aPlainReadsCardSaysTheDirectionIsNotUsed() async throws {
        var settings = state.bookStyle(book.id).settings
        settings.direction = "Calm."
        state.setBookStyle(.custom(settings), bookID: book.id)
        state.renderDetailsExpanded = true
        let page = page()
        #expect(await eventually { page.says("“Calm.”") })
        #expect(!page.says("Not used in a plain read"))
        settings.expressiveness = 0
        state.setBookStyle(.custom(settings), bookID: book.id)
        #expect(await eventually { page.says("Not used in a plain read") })
        #expect(page.says("“Calm.”") && page.says("None"))      // and Details: no cue types
        settings.direction = ""
        state.setBookStyle(.custom(settings), bookID: book.id)
        #expect(await eventually { !page.says("Not used in a plain read") })
    }

    /// Paused, an empty queue starts nothing either.
    @Test func aPausedQueueIsAddedTo() async throws {
        let state = PreviewData.appState(status: PreviewData.idleStatus, tab: .render)
        (state.queue, state.jobs) = (RenderQueue(held: true), [:])
        state.setRenderPage(.setup, bookID: book.id)
        let page = AccessibilityTree(RenderView(book: book).environment(state), width: 1000, height: 700)
        #expect(await page.find("Add to Queue") != nil)
        #expect(page.says("Starts when you resume the queue."))
        state.queue?.held = false
        #expect(await page.find("Render Now") != nil)
    }

    @Test func aRowTicksItsChapterAndPlaysIt() async throws {
        let page = page()
        let rendered = try #require(book.sections.first { ChapterState($0) == .rendered })
        let summary = ChapterStateText.summary(rendered, state: .rendered, now: state.now)
        let row = try #require(await page.find("\(rendered.displayTitle). \(summary)"))
        #expect(AccessibilityTree.value(row) == "Not ticked")
        // Out of sight, but there by name: how it was rendered, and ▶.
        #expect(page.element("About \(rendered.displayTitle)") != nil && page.element("Play \(rendered.displayTitle)") != nil)
        press(row)
        #expect(state.renderSelection(for: book).contains(rendered.id) && state.renderChoosing.contains(book.id))
        #expect(await eventually { AccessibilityTree.value(row) == "Ticked" })
        press(try #require(await page.find("Play \(rendered.displayTitle)")))
        #expect(await eventually { state.player.item == .chapter(bookID: book.id, sectionID: rendered.id) })
    }

    @Test func aChapterInARenderCantBeTicked() async throws {
        let locked = try #require(book.sections.first { ChapterState($0).isLocked })
        let page = page()
        let start = "\(locked.displayTitle). "
        let row = try #require(await page.first(where: { $0.hasPrefix(start) }))
        #expect(!AccessibilityTree.isEnabled(row) && AccessibilityTree.value(row) == "In a render")
    }

    @Test func theCardPlaysItsTakeAndOpensTheEditor() async throws {
        let take = try #require(state.takes(for: book.id).first { $0.number == 4 })
        state.useForWholeBook(take)
        let page = page()
        press(try #require(await page.find("Play \(take.displayName)")))
        #expect(await page.find("Pause \(take.displayName)") != nil)
        #expect(state.player.takeID == take.id)
        press(try #require(await page.find("Change how it will sound")))
        #expect(state.styleEdit == StyleEdit(bookID: book.id))
    }

    /// Listening changes nothing: ▶ on the card, on a take in the editor and in Add to Queue leaves Tune as it was.
    @Test func listeningLeavesTuneAlone() async throws {
        let take = try #require(state.takes(for: book.id).first { $0.number == 4 })
        state.useForWholeBook(take)
        let mine = Passage(sectionId: "s03", start: 2, end: 3, title: "My own choice", words: 40)
        state.passages[book.id] = mine
        state.selectedTakeID = nil
        let page = page()
        press(try #require(await page.find("Play \(take.displayName)")))
        #expect(await eventually { state.player.takeID == take.id })
        #expect(state.passages[book.id] == mine && state.selectedTakeID == nil)
        let other = try #require(state.takes(for: book.id).first { $0.number == 6 })
        let editor = editor(Used(), BookStyle(source: .take(id: take.id), settings: take.settings))
        press(try #require(await editor.find("Play \(other.displayName)")))
        #expect(await eventually { state.player.takeID == other.id })
        #expect(state.passages[book.id] == mine && state.selectedTakeID == nil)
        await state.toggleTake(take)   // in Tune the take one plays is the one shown
        #expect(state.passages[book.id] == take.passage && state.selectedTakeID == take.id)
    }

    /// Also with nothing ticked: the voice comes first.
    @Test func aVoiceThatIsGoneIsTheButtonsBusiness() async throws {
        var settings = state.bookStyle(book.id).settings
        settings.voice = "drama3-gone"
        state.setBookStyle(.custom(settings), bookID: book.id)
        state.changeRenderSelection(for: book) { $0.selectNone() }
        let page = page()
        let button = try #require(await page.find("Choose a voice"))
        #expect(page.element("Add to Queue", "Render Now") == nil && AccessibilityTree.isEnabled(button))
        press(button)
        #expect(state.styleEdit == StyleEdit(bookID: book.id, choosingVoice: true))
    }

    @Test func aStyleBeingReadHoldsTheButton() async throws {
        let unread = PreviewData.unreadStyleState()
        let book = try #require(unread.selectedBook)
        let page = AccessibilityTree(RenderView(book: book).environment(unread), width: 1000, height: 700)
        let button = try #require(await page.find("Add to Queue", "Render Now"))
        #expect(!AccessibilityTree.isEnabled(button))
        #expect(page.element("Change how it will sound") == nil)
    }

    /// A search belongs to its book: a short one has no field to clear another's with, and a long one doesn't show it.
    @Test(.typing) func aSearchStaysWithItsBook() async throws {
        func book(_ id: String, _ count: Int) -> Book {
            Book(id: id, title: id, author: "", sections: (1...count).map {
                RenderPlanTests.section("s\($0)", "Chapter \($0)", "Part \($0)", .chapter, words: 1_000)
            }, output: OutputInfo())
        }
        let long = book("long", 14), short = book("short", 3), other = book("other", 14)
        func list(_ book: Book) -> some View { ChapterPicker(book: book).environment(state) }
        let window = TypingWindow(list(long))
        #expect(await window.edit())
        window.type("nothing")
        window.leave()
        let none = "No chapter matches"
        let again = AccessibilityTree(list(long), height: 700)
        #expect(await eventually { again.says(none) })
        for book in [short, other] {
            let page = AccessibilityTree(list(book), height: 700)
            #expect(await eventually { page.says("Part 2") || page.says(none) })
            #expect(!page.says(none), "\(book.id)")
        }
    }

    /// The service is gone: no hour is promised beside the line that says so.
    @Test func withoutTheServiceNoTimeIsGiven() async throws {
        let books = [PreviewData.walkBook.id]
        state.setBookStyle(.custom(.defaults(voice: "drama3-narrator")), bookID: books[0])
        state.queue = RenderQueue()
        state.jobs = [:]
        state.changeRenderSelection(for: book) { $0.selectAll() }
        let pages = [page(), AccessibilityTree(AddToQueueSheet(bookIDs: books).environment(state), width: 640, height: 500)]
        for page in pages { #expect(await eventually { page.says("Ready about") }) }
        state.connection = .unreachable("gone")
        for page in pages {
            #expect(await eventually { page.says(ConnectionCopy.serviceDownTitle(remote: false)) })
            #expect(!page.says("Ready about"))
        }
    }

    /// A render of the book started elsewhere: the page you were setting one up on stays, with the way to its progress.
    @Test func aRenderStartedElsewhereLeavesTheEditorOpen() async throws {
        let book = PreviewData.secondBook
        state.jobs = [:]
        state.renderPages = [:]
        let page = AccessibilityTree(RenderView(book: book).environment(state), width: 1000, height: 700)
        #expect(await eventually { page.says("What to render") })
        state.styleEdit = StyleEdit(bookID: book.id)
        var job = PreviewData.renderJob
        (job.id, job.bookId) = ("j_elsewhere", book.id)
        state.merge(job)
        #expect(await eventually { page.says("Set Up Another…") || page.says("Show Progress") })
        #expect(state.styleEdit == StyleEdit(bookID: book.id) && page.says("What to render"))
        state.styleEdit = nil
        #expect(await page.find("Show Progress") != nil)
        #expect(page.says("What to render") && state.renderPage(bookID: book.id) == .setup)
        // Without a render meanwhile the page still turns to the next one by itself.
        (state.jobs, state.renderPages) = ([:], [:])
        state.styleEdit = StyleEdit(bookID: book.id)
        state.styleEdit = nil
        #expect(state.renderPage(bookID: book.id) == .automatic)
    }

    // MARK: The button

    /// A state of the running app on a stub, with one unrendered chapter of `book` chosen.
    private func stubbed(_ server: StubServer, holding path: String = "", at gate: RequestGate = RequestGate(), book: Book) -> AppState {
        let state = AppState(client: APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
                                               transport: { request in
                                                   if request.httpMethod == "POST", request.url?.path == path { await gate.hold() }
                                                   return try await server.handle(request)
                                               }), gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
        (state.status, state.connection) = (PreviewData.idleStatus, .live)
        (state.books, state.selectedBookID, state.page, state.tab) = ([book], book.id, .book, .render)
        (state.prefs, state.palette, state.voices, state.jobsLoaded) = (PreviewData.prefs, PreviewData.palette, PreviewData.voices, true)
        state.takes[book.id] = []
        return state
    }

    /// A job as the service answers it: queued, with no word of its chapters until it runs.
    private static func queued(_ id: String, _ book: Book, created: Double = 50) -> JobSummary {
        JobSummary(id: id, kind: .render, bookId: book.id, bookTitle: book.title, author: book.author, status: .queued, phase: .extract,
                   phases: [:], progress: 0, createdAt: created, settings: .defaults(voice: "drama3-narrator"))
    }

    /// Pressed twice before the service has answered, it starts one render, and says that it was pressed.
    @Test(arguments: [("Render Now", "Starting…"), ("Add to Queue", "Adding…")])
    func pressedTwiceItStartsOneRender(_ title: String, _ busy: String) async throws {
        let server = StubServer(), gate = RequestGate(), book = PreviewData.walkBook, path = "/studio/books/\(PreviewData.walkBook.id)/renders"
        await server.on("POST \(path)", json: String(decoding: try encoded(Self.queued("j_new", book)), as: UTF8.self))
        let state = stubbed(server, holding: path, at: gate, book: book)
        if title == "Add to Queue" { state.jobs = ["j_other": Self.queued("j_other", PreviewData.secondBook)] }
        let page = AccessibilityTree(RenderView(book: book).environment(state), width: 1000, height: 700)
        let button = try #require(await page.find(title))
        press(button)
        #expect(await eventually(within: 5) { await gate.held == 1 && page.element(busy).map { !AccessibilityTree.isEnabled($0) } == true })
        press(button)
        let second = Task { await state.startRender(book: book) }
        await gate.open()
        await second.value
        #expect(await page.find("Set Up Another…") != nil)
        #expect(await server.calls("POST \(path)") == 1)
        // The next one is free to start.
        state.setRenderPage(.setup, bookID: book.id)
        #expect(await page.find("Add to Queue").map(AccessibilityTree.isEnabled) == true)
    }

    // MARK: A render that waits

    /// It says that it waits and when it starts, and shows only the chapters it will render.
    @Test func aQueuedRenderSaysWhenItStarts() async throws {
        var book = PreviewData.walkBook
        book.sections[1].renderState = SectionRenderState(state: .queued, jobId: "j_new", position: 2)
        let job = Self.queued("j_new", book)
        state.books.append(book)
        state.jobs = ["j_new": job]
        let start = state.now.timeIntervalSince1970 + 3_600
        state.queue = RenderQueue(jobs: [QueuedJob(job: job, position: 2, words: 8_100, estStartAt: start)])
        let page = AccessibilityTree(RenderView(book: book).environment(state), width: 1000, height: 700)
        #expect(await eventually(within: 5) { page.says("Queued, #2. Starts about \(Format.time(start)).") })
        #expect(page.says(book.sections[1].title) && !page.says(book.sections[0].title) && !page.says(book.sections[2].title))
        state.queue?.held = true
        #expect(await eventually(within: 5) { page.says("Queue paused. Starts when you resume it.") })
        #expect(!page.says("Queued, #2"))
        state.queue = RenderQueue(jobs: [QueuedJob(job: job, position: 2, words: 8_100)])
        #expect(await eventually(within: 5) { page.says("Queued, #2. Starts after the render before it.") })
        var midway = job   // it stepped aside, or the service was started again
        midway.startedAt = 60
        #expect(RenderSentence.waiting(QueuedJob(job: midway, position: 1, words: 8_100), held: false) == "Queued, #1. Goes on next.")
        var running = job
        (running.status, running.startedAt) = (.running, 60)
        state.merge(running)
        #expect(await eventually(within: 5) { !page.says("Starts") })
    }

    /// More chapters of a book that is rendering: the page shows the render just added, not the one under way.
    @Test func theRenderJustAddedIsShown() async throws {
        let server = StubServer(), book = PreviewData.walkBook
        await server.on("POST /studio/books/\(book.id)/renders", json: String(decoding: try encoded(Self.queued("j_new", book)), as: UTF8.self))
        let state = stubbed(server, book: book)
        var running = Self.queued("j_run", book, created: 10)
        running.status = .running
        state.jobs = ["j_run": running]
        await state.startRender(book: book)
        #expect(state.renderProgressJob(bookID: book.id)?.id == "j_new")
        // Alone it is the book's render: the setup page comes back once it is done.
        state.jobs = [:]
        await state.startRender(book: book)
        var done = Self.queued("j_new", book)
        done.status = .done
        state.jobs["j_new"] = done
        #expect(state.renderProgressJob(bookID: book.id) == nil)
    }

    // MARK: Buttons

    /// 28 pt at least, and a name, for all that can be pressed on Rendering and on Render's progress.
    @Test func everyButtonIsBigEnoughAndHasAName() async throws {
        let paused = PreviewData.appState()
        paused.page = .rendering
        for id in Array(paused.jobs.keys) where paused.jobs[id]?.status.isActive == true {
            paused.jobs[id]?.status = .paused
            paused.jobs[id]?.pauseReason = .user
        }
        let held = PreviewData.appState()
        held.queue?.held = true
        let empty = PreviewData.appState(status: PreviewData.idleStatus)
        (empty.queue, empty.jobs) = (RenderQueue(), [:])
        state.setRenderPage(.automatic, bookID: book.id)
        let done = PreviewData.appState(tab: .render)
        done.setRenderPage(.progress(jobID: PreviewData.failedJob.id), bookID: book.id)
        let pages: [(String, AccessibilityTree, needs: String)] = [
            ("Rendering", AccessibilityTree(RenderingView().environment(PreviewData.appState()), width: 1000, height: 1600), "Pause"),
            ("Rendering, paused", AccessibilityTree(RenderingView().environment(paused), width: 1000, height: 1600), "Resume All"),
            ("Rendering, held", AccessibilityTree(RenderingView().environment(held), width: 1000, height: 1600), "Resume Queue"),
            ("Rendering, empty", AccessibilityTree(RenderingView().environment(empty), width: 1000, height: 600), "Open Library"),
            ("Progress", AccessibilityTree(RenderView(book: book).environment(state), width: 1000, height: 900), "Set Up Another…"),
            ("A failed one", AccessibilityTree(RenderView(book: book).environment(done), width: 1000, height: 900), "New Render…"),
        ]
        for (name, page, needs) in pages {
            #expect(await page.find(needs) != nil, "\(name)")
            let poor = page.controls.filter { $0.label.isEmpty || $0.size.width < 28 || $0.size.height < 28 }
            #expect(poor.isEmpty, "\(name): \(poor.map { "\"\($0.label)\" \(Int($0.size.width)) × \(Int($0.size.height))" })")
        }
        let first = try #require(PreviewData.renderJob.chapters.first)
        for page in [pages[0].1, pages[4].1] { #expect(page.element("Play \(first.listTitle)") != nil) }
    }

    /// In a small window a waiting book keeps its title: the size goes under it.
    @Test func aWaitingBooksTitleHasRoom() async throws {
        let title = try #require(state.liveQueue.upNext.map(\.job.displayTitle).max { $0.count < $1.count })
        func width(of page: CGFloat) async throws -> CGFloat {
            let tree = AccessibilityTree(RenderingView().environment(PreviewData.appState()), width: page, height: 1600)
            let element = try #require(await tree.text(title))
            #expect(AccessibilityTree.help(element) == title)
            return AccessibilityTree.frame(element).width
        }
        #expect(try await width(of: 700) == width(of: 1180))
    }

    // MARK: What closes the editor

    /// What is typed there would be gone: neither an import that ends nor a page that makes way for another closes it.
    @Test func theEditorStaysOpen() async throws {
        let server = StubServer(), book = PreviewData.walkBook
        await server.on("POST /studio/books", json: #"{"id":"b_new","title":"New","author":"","sections":[]}"#)
        let state = stubbed(server, book: book)
        struct Pages: View {
            @Environment(AppState.self) private var state
            var body: some View {
                if state.serviceUp, let book = state.selectedBook, state.tab == .render { RenderView(book: book) } else { Text("Another page") }
            }
        }
        let window = AccessibilityTree(Pages().environment(state), width: 1000, height: 700)
        #expect(await eventually(within: 5) { window.says("What to render") })
        state.styleEdit = StyleEdit(bookID: book.id)
        await state.importBook(at: URL(fileURLWithPath: "/tmp/new.epub"))
        #expect(state.book(id: "b_new") != nil && state.alert == nil)
        #expect(state.selectedBookID == book.id && state.tab == .render)
        state.connection = .unreachable("gone")
        #expect(await eventually(within: 5) { window.says("Another page") })
        #expect(state.styleEdit == StyleEdit(bookID: book.id))
        // Out of reach the library may be without the book: its editor isn't.
        let sheet = AccessibilityTree(StyleEditSheet(edit: StyleEdit(bookID: book.id)).environment(state), width: 560, height: 540)
        #expect(await eventually(within: 5) { sheet.says(book.title) })
        state.books = []
        #expect(await sheet.find("Use This Style") != nil && sheet.says(book.title))
        // With nothing open an import shows its book, as before.
        (state.connection, state.styleEdit) = (.live, nil)
        await state.importBook(at: URL(fileURLWithPath: "/tmp/new.epub"))
        #expect(state.selectedBookID == "b_new" && state.tab == .chapters)
    }

    // MARK: Add to Queue

    /// The row that holds the button back may be out of sight: the reason stands above the button.
    @Test func addToQueueSaysWhatItWaitsFor() async throws {
        let books = PreviewData.books.map(\.id), other = PreviewData.steepBook, walk = PreviewData.walkBook
        for id in books { state.setBookStyle(.custom(.defaults(voice: "drama3-narrator")), bookID: id) }
        let sheet = AccessibilityTree(AddToQueueSheet(bookIDs: books).environment(state), width: 640, height: 700)
        #expect(await sheet.find("Change how \(other.title) will sound") != nil)
        #expect(!sheet.says("Choose a voice for"))
        state.setBookStyle(.custom(.defaults(voice: "drama3-gone")), bookID: other.id)
        #expect(await eventually(within: 5) { sheet.says("Choose a voice for \(other.title).") })
        #expect(!sheet.says("Couldn't read the style of"))
        let unread = PreviewData.unreadStyleState()
        let waiting = AccessibilityTree(AddToQueueSheet(bookIDs: [walk.id]).environment(unread), width: 640, height: 500)
        #expect(await eventually(within: 5) { waiting.says("Couldn't read the style of \(walk.title).") })
    }

    /// Under way it can't be taken back: Cancel would only close the sheet.
    @Test func cancelIsOffWhileBooksAreAdded() async throws {
        let server = StubServer(), gate = RequestGate(), book = PreviewData.walkBook, path = "/studio/books/\(PreviewData.walkBook.id)/renders"
        await server.on("POST \(path)", json: String(decoding: try encoded(Self.queued("j_new", book)), as: UTF8.self))
        let state = stubbed(server, holding: path, at: gate, book: book)
        state.renderChoosing = [book.id]
        let sheet = AccessibilityTree(AddToQueueSheet(bookIDs: [book.id]).environment(state), width: 640, height: 500)
        let cancel = try #require(await sheet.find("Cancel"))
        #expect(AccessibilityTree.isEnabled(cancel))
        press(try #require(await sheet.find("Add to Queue")))
        #expect(await eventually(within: 5) { sheet.element("Adding…") != nil })
        #expect(!AccessibilityTree.isEnabled(cancel))
        await gate.open()
        #expect(await eventually(within: 5) { AccessibilityTree.isEnabled(cancel) })
        #expect(state.renderChoosing.isEmpty)       // its Render page starts anew, as after a render from there
    }

    /// The service is lost after the first of three books: the sheet says how many were added and keeps the others, also
    /// while the library is without them, and adds only those once it is back.
    @Test func whatCouldNotBeAddedStaysInTheList() async throws {
        let server = StubServer(), books = [PreviewData.walkBook, PreviewData.boyhoodBook, PreviewData.steepBook]
        func path(_ book: Book) -> String { "POST /studio/books/\(book.id)/renders" }
        for book in books {
            await server.on(path(book), json: try jsonText(Self.queued("j_\(book.id)", book)))
            await server.on("GET /studio/books/\(book.id)", json: try jsonText(book))
        }
        let second = path(books[1])
        await server.onRequest { server, request in
            if StubServer.key(of: request) == second, server.calls(second) == 1 { server.failAll(URLError(.cannotConnectToHost)) }
        }
        let state = stubbed(server, book: books[0])
        state.books = books
        for book in books {
            state.takes[book.id] = []
            state.setBookStyle(.custom(.defaults(voice: "drama3-narrator")), bookID: book.id)
        }
        let sheet = AccessibilityTree(AddToQueueSheet(bookIDs: books.map(\.id)).environment(state), width: 640, height: 700)
        try #require(await sheet.find("Change how \(books[0].title) will sound") != nil)
        press(try #require(await sheet.find("Add to Queue")))
        #expect(await eventually(within: 5) { sheet.says("1 of 3 books was added. Add the rest once the service is running.") })
        state.books = []
        #expect(await eventually(within: 5) { sheet.says("Add 2 Books to the Render Queue") })
        #expect(sheet.element("Change how \(books[0].title) will sound") == nil)
        for book in books[1...] { #expect(sheet.element("Change how \(book.title) will sound") != nil) }
        await server.recover()
        (state.books, state.status, state.connection) = (books, PreviewData.idleStatus, .live)
        let add = try #require(await sheet.find("Add to Queue"))
        #expect(await eventually(within: 5) { AccessibilityTree.isEnabled(add) })
        press(add)
        #expect(await eventually(within: 5) { await server.calls(path(books[2])) == 1 })
        let calls = (await server.calls(path(books[0])), await server.calls(second))
        #expect(calls == (1, 2))      // the first isn't added again
        #expect(await eventually(within: 5) { !sheet.says("was added") })
    }

    @Test func aBookWhoseVoiceIsGoneHoldsBackAddToQueue() async throws {
        let sheet = AccessibilityTree(AddToQueueSheet(bookIDs: [book.id, PreviewData.secondBook.id]).environment(state), width: 640, height: 500)
        let add = try #require(await sheet.find("Add to Queue"))
        #expect(await sheet.find("Change how \(book.title) will sound") != nil && AccessibilityTree.isEnabled(add))
        var settings = state.bookStyle(book.id).settings
        settings.voice = "drama3-gone"
        state.setBookStyle(.custom(settings), bookID: book.id)
        #expect(await sheet.find("Choose a voice for \(book.title)") != nil)
        #expect(await eventually { !AccessibilityTree.isEnabled(add) })
    }

    // MARK: The editor

    private final class Used { var all: [BookStyle?] = [] }

    private func editor(_ used: Used, _ style: BookStyle) -> AccessibilityTree {
        let takes = state.takes(for: book.id)
        let draft = StyleDraft(style: style, custom: .defaults(voice: "drama3-narrator"))
        return AccessibilityTree(StyleEditor(book: book, draft: draft) { draft, _ in used.all.append(draft.result(takes: takes)) }
            .environment(state), width: 560, height: 540)
    }

    @Test func theEditorHandsBackTheTakeChosen() async throws {
        let used = Used(), takes = state.takes(for: book.id)
        let four = try #require(takes.first { $0.number == 4 }), six = try #require(takes.first { $0.number == 6 })
        let editor = editor(used, BookStyle(source: .take(id: four.id), settings: four.settings))
        let use = try #require(await editor.find("Use This Style"))
        press(use)   // as it was
        press(try #require(await editor.find("\(six.displayName), take 6")))
        press(use)
        #expect(used.all == [nil, BookStyle(source: .take(id: six.id), settings: six.settings)])
    }

    /// The style is the last render's: your own settings from before are one click away, and used only then.
    @Test func yourEarlierSettingsAreOffered() async throws {
        let used = Used()
        var earlier = StyleSettings.defaults(voice: "drama3-2008")
        earlier.direction = "typed earlier"
        let style = BookStyle(source: .lastRender(jobID: "j"), settings: .defaults(voice: "drama3-narrator"))
        let editor = AccessibilityTree(StyleEditor(book: book, draft: StyleDraft(style: style, custom: style.settings, kept: earlier)) { draft, _ in
            used.all.append(draft.result(takes: []))
        }.environment(state), width: 560, height: 540)
        let use = try #require(await editor.find("Use This Style"))
        press(use)
        press(try #require(await eventually(within: 5) { editor.element("Use your own settings from before") != nil }
            ? editor.element("Use your own settings from before") : nil))
        press(use)
        #expect(used.all == [nil, .custom(earlier)])
        #expect(await eventually { editor.element("Use your own settings from before") == nil })
    }

    @Test func takesThatCouldNotBeReadAreNotWaitedFor() async throws {
        let unread = PreviewData.unreadStyleState(), book = PreviewData.walkBook
        func takes(_ state: AppState) -> AccessibilityTree {
            var draft = StyleDraft(style: BookStyle(source: .standard, settings: .defaults(voice: "drama3-narrator")),
                                   custom: .defaults(voice: "drama3-narrator"))
            draft.kind = .take
            return AccessibilityTree(StyleEditor(book: book, draft: draft) { _, _ in }.environment(state), width: 560, height: 540)
        }
        let failed = takes(unread)
        #expect(await eventually(within: 5) { failed.says("Couldn't read this book's takes.") })
        #expect(!failed.says("Reading this book's takes…"))
        unread.failedReads = [:]
        #expect(await eventually(within: 5) { failed.says("Reading this book's takes…") })
    }

    @Test func aLevelsCardSetsTheNumber() async throws {
        let used = Used()
        let style = BookStyle(source: .standard, settings: .defaults(voice: "drama3-narrator"))
        let editor = editor(used, style)
        press(try #require(await editor.find("Slightly lively")))
        press(try #require(await editor.find("Use This Style")))
        var lively = style.settings
        lively.expressiveness = 75
        #expect(used.all == [.custom(lively)])
        press(try #require(await editor.find("Cancel")))
        #expect(used.all.count == 1)
    }
}
