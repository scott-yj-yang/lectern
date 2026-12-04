import Foundation
import Testing
@testable import AcademicTTSKit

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

    @Test func aQueuedRenderAloneIsShown() {
        let state = AppState(preview: true)
        for j in [job("old", .done, created: 1), job("next", .queued, created: 20)] { state.jobs[j.id] = j }
        #expect(state.renderJob(bookID: "b")?.id == "next")
    }

    @Test func withNothingActiveTheNewestFinishedOne() {
        let state = AppState(preview: true)
        for j in [job("a", .done, created: 1), job("b", .failed, created: 5), job("c", .running, created: 9, book: "other")] {
            state.jobs[j.id] = j
        }
        #expect(state.renderJob(bookID: "b")?.id == "b")
    }
}
