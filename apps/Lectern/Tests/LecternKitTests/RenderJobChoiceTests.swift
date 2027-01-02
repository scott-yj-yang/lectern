import Foundation
import Testing
@testable import LecternKit

/// With a second render queued behind a running one, Render keeps showing the running one.
@Suite("Which render the Render tab follows")
@MainActor
struct RenderJobChoiceTests {

    private func job(_ id: String, _ status: JobStatus, created: Double, book: String = "b") -> JobSummary {
        JobSummary(id: id, kind: .render, bookId: book, bookTitle: "B", author: nil, status: status, phase: .narrate,
                   phases: [:], progress: 0.3, createdAt: created)
    }

    @Test func theRunningRenderWinsOverANewerQueuedOne() {
        let state = AppState(preview: true)
        for j in [job("old", .done, created: 1), job("run", .running, created: 10), job("next", .queued, created: 20)] {
            state.jobs[j.id] = j
        }
        #expect(state.renderJob(bookID: "b")?.id == "run")
    }

    /// A newer render of the same book that you paused waits; the one under way is shown.
    @Test func theRunningRenderWinsOverANewerOnePausedByYou() {
        let state = AppState(preview: true)
        var paused = job("paused", .paused, created: 30)
        paused.pauseReason = .user
        for j in [job("run", .running, created: 10), paused, job("next", .queued, created: 20)] { state.jobs[j.id] = j }
        #expect(state.renderJob(bookID: "b")?.id == "run")
        state.jobs["run"] = nil
        #expect(state.renderJob(bookID: "b")?.id == "paused")  // then the paused one (it has a place to resume)
    }

    @Test func aQueuedRenderAloneIsShown() {
        let state = AppState(preview: true)
        for j in [job("old", .done, created: 1), job("next", .queued, created: 20)] { state.jobs[j.id] = j }
        #expect(state.renderJob(bookID: "b")?.id == "next")
    }

    /// What the Render tab shows is kept per book, and "Show Details" shows the render you chose.
    @Test func theRenderPageIsPerBookAndNamesItsJob() {
        let state = AppState(preview: true)
        for j in [job("old", .done, created: 1), job("new", .done, created: 5), job("other", .running, created: 9, book: "c")] {
            state.jobs[j.id] = j
        }
        #expect(state.renderProgressJob(bookID: "b") == nil)          // nothing running: the setup page
        #expect(state.renderProgressJob(bookID: "c")?.id == "other")  // running: its progress
        state.setRenderPage(.progress(jobID: "old"), bookID: "b")
        #expect(state.renderProgressJob(bookID: "b")?.id == "old")
        state.setRenderPage(.setup, bookID: "c")
        #expect(state.renderProgressJob(bookID: "c") == nil)
        #expect(state.renderProgressJob(bookID: "b")?.id == "old")    // b is untouched
        state.setRenderPage(.progress(jobID: "gone"), bookID: "b")
        #expect(state.renderProgressJob(bookID: "b")?.id == "new")    // a job that no longer exists: the newest
    }

    /// Starting a render consumes the selection (the next setup offers what is still not rendered);
    /// a render finishing never touches a selection you are editing.
    @Test func startingARenderResetsTheSelection() async throws {
        let server = StubServer()
        try await server.on("POST /studio/books/b_ab12cd34/renders", fixture: "job")
        let client = APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
                               transport: { try await server.handle($0) })
        let state = AppState(client: client, readerMemory: ReaderMemory(defaults: nil))
        state.status = PreviewData.status
        state.connection = .live
        let book = PreviewData.book
        state.books = [book]
        state.jobsLoaded = true
        state.prefs = PreviewData.prefs
        state.takes[book.id] = []
        state.changeRenderSelection(for: book) { $0.selectNone(); $0.click("s05", .plain) }
        #expect(state.renderSelection(for: book).ordered == ["s05"])
        await state.startRender(book: book)
        let requests = await server.requests
        let body = try #require(requests.first { $0.httpMethod == "POST" }?.httpBody)
        let sent = try #require((try JSONSerialization.jsonObject(with: body) as? [String: Any])?["sections"] as? [String])
        #expect(sent == ["s05"])
        // Then the book (its sections now queued) and the queue are read again.
        let reads = requests.filter { $0.httpMethod == "GET" }.compactMap { $0.url?.path }
        #expect(reads.contains("/studio/books/b_ab12cd34"))
        #expect(reads.contains("/studio/queue"))
        #expect(state.renderSelections[book.id] == nil)
        #expect(state.renderSelection(for: book) == SectionSelection.defaults(for: book))
    }

    @Test func withNothingActiveTheNewestFinishedOne() {
        let state = AppState(preview: true)
        for j in [job("a", .done, created: 1), job("b", .failed, created: 5), job("c", .running, created: 9, book: "other")] {
            state.jobs[j.id] = j
        }
        #expect(state.renderJob(bookID: "b")?.id == "b")
    }
}
