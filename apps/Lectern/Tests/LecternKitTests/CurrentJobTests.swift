import SwiftUI
import Testing
@testable import LecternKit

/// Which job the menu bar, the panel and Home stand for, and what their Pause does. A chapter's timing that somebody paused
/// by hand stood there for six days after every render had finished, and looked like a render that had stopped for good.
@MainActor @Suite("The current job") struct CurrentJobTests {
    private func job(_ id: String, _ kind: JobKind = .render, _ status: JobStatus = .queued, _ reason: PauseReason? = nil,
                     created: Double = 0, place: Double? = nil, progress: Double = 0.62) -> JobSummary {
        JobSummary(id: id, kind: kind, bookId: "b_\(id)", bookTitle: "Book \(id)", author: "A", status: status, pauseReason: reason,
                   phase: kind == .align ? .align : .narrate, phases: [:], progress: progress, createdAt: created,
                   startedAt: status == .queued ? nil : created, queuePos: place)
    }

    /// `reported`: what the service says is its job now.
    private func state(_ jobs: [JobSummary], reported: JobSummary? = nil, held: Bool = false, client: APIClient? = nil) -> AppState {
        let state = client.map { AppState(client: $0, gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil)) }
            ?? AppState(preview: true)
        var status = PreviewData.idleStatus
        status.job = reported
        (state.status, state.connection) = (status, .live)
        for job in jobs { state.jobs[job.id] = job }
        if held { state.queue = RenderQueue(held: true, jobs: RenderQueue.derived(from: jobs).jobs) }
        return state
    }

    private func press(_ element: NSObject?) { _ = element?.perform(NSSelectorFromString("accessibilityPerformPress")) }

    // MARK: Which one

    @Test(arguments: [JobKind.align, .take, .voices]) func aShortJobYouPausedIsNotTheCurrentOne(_ kind: JobKind) {
        let paused = job("p", kind, .paused, .user, created: 50)
        #expect(state([paused, job("r", .render, .done)]).currentJob == nil)
        #expect(state([paused], reported: paused).currentJob == nil)     // a service from before the rule
        #expect(state([paused, job("q", created: 60)], reported: paused).currentJob?.id == "q")
        var status = PreviewData.idleStatus
        status.job = paused
        #expect(MenuBarLabelModel(status: status, connection: .live) == MenuBarLabelModel(status: PreviewData.idleStatus, connection: .live))
    }

    @Test func runningThenWhatGoesOnByItselfThenARenderYouPaused() {
        let paused = job("paused", .render, .paused, .user, created: 1, place: 1)
        let queued = job("queued", created: 9, place: 2), later = job("later", created: 2, place: 3)
        let aside = job("aside", .render, .paused, .take, created: 5, place: 0.5), running = job("running", .render, .running, created: 3, place: 4)
        #expect(state([paused, later, queued, aside, running]).currentJob?.id == "running")
        #expect(state([paused, later, queued, aside]).currentJob?.id == "aside")
        #expect(state([paused, later, queued]).currentJob?.id == "queued")
        #expect(state([paused, later, queued, job("take", .take, created: 99)]).currentJob?.id == "take")   // it goes first
        #expect(state([paused, job("second", .render, .paused, .user, created: 0, place: 2)]).currentJob?.id == "paused")
        #expect(state([paused], reported: paused).currentJob?.id == "paused")
        #expect(state([job("done", .render, .done), job("failed", .render, .failed)]).currentJob == nil)
    }

    /// The service says every two seconds what its job is, and a job's change at once.
    @Test func aChangeCountsBeforeTheServiceSaysItsNextJob() {
        let timing = job("a", .align, .running, created: 9), render = job("r", .render, .paused, .take, created: 1)
        let state = state([timing, render], reported: timing)
        #expect(state.currentJob?.id == "a")
        state.merge(job("a", .align, .paused, .user, created: 9))
        #expect(state.currentJob?.id == "r")
        state.merge(job("r", .render, .paused, .user, created: 1))
        #expect(state.currentJob?.id == "r")
    }

    // MARK: Pause

    /// A chapter being timed steps in front of a render for seconds: who presses Pause means the render.
    @Test(arguments: [JobKind.align, .take]) func pauseOnAShortJobPausesTheRenderBehindIt(_ kind: JobKind) async throws {
        let server = StubServer()
        let short = job("short", kind, .running, created: 9), render = job("r", .render, .paused, .take, created: 1)
        await server.on("POST /studio/jobs/r/pause", json: try jsonText(job("r", .render, .paused, .user, created: 1)))
        await server.on("POST /studio/jobs/r/resume", json: try jsonText(job("r", created: 1)))
        let state = state([short, render], reported: short, client: localClient(server))
        let card = AccessibilityTree(AudiobookCard {}.environment(state), width: 348, height: 300)
        let pause = await card.find("Pause the render of “Book r”")
        #expect(card.says("“Book r” goes on after it") && !card.controls.contains { $0.label.contains("Play") })
        press(pause)
        #expect(await eventually { await server.calls("POST /studio/jobs/r/pause") == 1 })
        #expect(await server.calls("POST /studio/jobs/short/pause") == 0)
        let resume = await card.find("Resume the render of “Book r”")
        #expect(card.says("“Book r” is paused by you") && state.currentJob?.id == "short")
        press(resume)
        #expect(await eventually { await server.calls("POST /studio/jobs/r/resume") == 1 })
    }

    @Test func aShortJobOnItsOwnHasNoPause() async {
        for kind in [JobKind.align, .take] {
            let short = job("short", kind, .running)
            let card = AccessibilityTree(AudiobookCard {}.environment(state([short], reported: short)), width: 348, height: 300)
            #expect(await card.find("Open Studio") != nil)
            #expect(card.controls.map(\.label) == ["Open Studio"])
        }
    }

    /// Voices take their time, and the Voices page shows them paused, with Resume.
    @Test func makingVoicesIsPausedItself() {
        let voices = job("v", .voices, .running), queue = RenderQueue.derived(from: [job("r")])
        #expect(JobControl.of(voices, queue: queue) == JobControl(act: .pause, job: voices))
    }

    @Test func aPausedQueueIsWhatIsResumed() {
        let render = job("r", .render, .queued, .held), take = job("t", .take, .running)
        let queue = RenderQueue(held: true, jobs: [QueuedJob(job: render, position: 1, words: 0)])
        #expect(JobControl.of(render, queue: queue)?.act == .resumeQueue)
        #expect(JobControl.of(take, queue: queue) == JobControl(act: .resumeQueue, job: render, isBehind: true))
        #expect(JobControl.of(job("r", .render, .running), queue: queue)?.act == .pause)     // still at its paragraph
        #expect(JobControl.of(job("d", .render, .done), queue: queue) == nil)
    }

    // MARK: Paused by you, in words

    @Test func aRenderYouPausedSaysSoWithResumeBesideIt() async throws {
        let server = StubServer()
        try await server.on("POST /studio/jobs/r/resume", fixture: "job")
        var render = job("r", .render, .paused, .user)
        render.current = "Ch. 6 · The Forest Trees in General"
        let state = state([render], reported: render, client: localClient(server))
        state.books = [Book(id: "b_r", title: "Book r", author: "A", addedAt: 0, status: .rendering, sections: PreviewData.sections)]
        let card = AccessibilityTree(AudiobookCard {}.environment(state), width: 348, height: 300)
        let home = AccessibilityTree(HomeView(importAction: {}).environment(state), height: 800)
        for tree in [card, home] {
            #expect(await tree.find("Resume the render of “Book r”") != nil)
            #expect(tree.says("Paused by you"))
        }
        #expect(home.says("Render 62% · Paused by you") && home.says("Paused by you at 62% · "))
        #expect(home.controls.filter { $0.label.hasPrefix("Resume") }.count == 2)   // the book to continue, and Activity
        for control in home.controls where control.label.hasPrefix("Resume") { #expect(control.size.height >= 28) }
        press(card.element("Resume the render of “Book r”"))
        #expect(await eventually { await server.calls("POST /studio/jobs/r/resume") == 1 })
        let label = MenuBarLabelModel(status: state.status, connection: .live, job: render)
        #expect(label.text == "Paused" && label.accessibilityLabel == "Lectern, render paused by you at 62%")
    }

    /// Stopped by hand or by a restart of the service: no other page shows it.
    @Test func aPausedTakeIsResumedInTune() async throws {
        let server = StubServer()
        var take = job("t", .take, .paused, .user)
        (take.bookId, take.message) = (PreviewData.bookID, "Interrupted by a restart")
        await server.on("POST /studio/jobs/t/resume", json: try jsonText(job("t", .take)))
        let state = state([take], client: localClient(server))
        state.books = [PreviewData.book]
        let inspector = AccessibilityTree(InspectorView(book: PreviewData.book).environment(state), width: 320, height: 800)
        let resume = await inspector.find("Resume the take")
        #expect(inspector.says("Interrupted by a restart") && inspector.element("Cancel the take") != nil)
        press(resume)
        #expect(await eventually { await server.calls("POST /studio/jobs/t/resume") == 1 })
    }

    @Test func aPausedQueueSaysSoToo() async {
        let render = job("r", .render, .queued, .held)
        let state = state([render], reported: render, held: true)
        state.books = [Book(id: "b_r", title: "Book r", author: "A", addedAt: 0, status: .rendering, sections: PreviewData.sections)]
        let card = AccessibilityTree(AudiobookCard {}.environment(state), width: 348, height: 300)
        let home = AccessibilityTree(HomeView(importAction: {}).environment(state), height: 800)
        for tree in [card, home] {
            #expect(await tree.find("Resume the render queue") != nil)
            #expect(tree.says("Queue paused"))
        }
        #expect(MenuBarLabelModel(status: state.status, connection: .live, job: render).accessibilityLabel == "Lectern, render queue paused")
    }

    /// A book that waits behind another one isn't paused.
    @Test func aRenderThatWaitsItsTurnSaysSo() {
        func line(_ job: JobSummary, _ entry: QueuedJob?, held: Bool = false) -> String {
            HomeModel.renderLine(job, entry: entry, held: held, rendered: 5, of: 12, now: Date(timeIntervalSince1970: 0),
                                 calendar: { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }(),
                                 locale: Locale(identifier: "en_US")).replacing("\u{202F}", with: " ")
        }
        let waiting = job("q")
        #expect(line(waiting, QueuedJob(job: waiting, position: 2, words: 0, estStartAt: 7_200)) == "Queued, #2. Starts about 2:00 AM. 5 of 12 chapters rendered.")
        #expect(line(waiting, nil) == "Queued. 5 of 12 chapters rendered.")
        #expect(line(waiting, nil, held: true) == "Queue paused. Starts when you resume it. 5 of 12 chapters rendered.")
        #expect(PauseText.describe(waiting) == "Queued")
        #expect(line(job("z", .render, .paused, .zotero), nil) == "Narrate 62% · Paused: you're reading in Zotero · 5 of 12 chapters rendered")
    }
}
