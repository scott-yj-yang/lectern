import SwiftUI
import Testing
@testable import LecternKit

/// A render that failed is taken up where it stopped, as long as that is still worth something.
@MainActor @Suite("Resuming a failed render") struct FailedRenderTests {
    private func job(_ id: String, _ status: JobStatus = .failed, created: Double = 10, chapters: [ChapterStatus] = [.done, .running],
                     message: String? = "Drama 3 ran out of memory.") -> JobSummary {
        JobSummary(id: id, kind: .render, bookId: "b", bookTitle: "Steep Trails", author: "A", status: status, message: message, phase: .narrate,
                   phases: [:], progress: 0.35, createdAt: created, startedAt: created, finishedAt: status.isActive ? nil : created + 5,
                   chapters: chapters.enumerated().map {
                       ChapterProgress(sectionId: "s\($0)", title: "Chapter \($0 + 1). T", status: $1, progress: 0, durationS: nil)
                   })
    }

    /// `failed`: the render that the service says chapter 2 is waiting for.
    private func book(failed: String?, state: SectionRenderKind = .failed) -> Book {
        let sections = (0..<2).map { i in
            BookSection(id: "s\(i)", index: i, label: "Chapter \(i + 1)", title: "T", kind: .chapter, include: true, words: 100, estAudioS: 40,
                        renderState: i == 1 ? failed.map { SectionRenderState(state: state, jobId: $0) } : nil)
        }
        return Book(id: "b", title: "Steep Trails", author: "A", addedAt: 0, status: .tuning, sections: sections)
    }

    @Test func onlyWhileAChapterStillWaitsForIt() {
        let failed = job("f")
        #expect(FailedRender.canResume(failed, book: book(failed: "f"), jobs: [failed]))
        #expect(!FailedRender.canResume(failed, book: nil, jobs: [failed]))                                    // its book was deleted
        #expect(!FailedRender.canResume(failed, book: book(failed: nil), jobs: [failed]))                      // rendered since
        #expect(!FailedRender.canResume(failed, book: book(failed: "later"), jobs: [failed]))                  // failed again since
        #expect(!FailedRender.canResume(failed, book: book(failed: "f", state: .queued), jobs: [failed]))
        for status in [JobStatus.done, .cancelled, .running, .paused] {
            #expect(!FailedRender.canResume(job("f", status), book: book(failed: "f"), jobs: []))
        }
    }

    /// Every chapter was made, the audiobook of them wasn't.
    @Test func whenOnlyTheAudiobookIsMissing() {
        let failed = job("f", chapters: [.done, .done]), book = book(failed: nil)
        #expect(FailedRender.canResume(failed, book: book, jobs: [failed, job("older", .done, created: 1)]))
        #expect(!FailedRender.canResume(failed, book: book, jobs: [failed, job("newer", .done, created: 20)]))
        #expect(!FailedRender.canResume(failed, book: book, jobs: [failed, job("newer", .queued, created: 20)]))
        #expect(FailedRender.canResume(failed, book: book, jobs: [failed, job("newer", .cancelled, created: 20)]))
    }

    private func press(_ element: NSObject?) { _ = element?.perform(NSSelectorFromString("accessibilityPerformPress")) }

    /// On the book's Render page, in its setup and its report, and in Rendering's history: with why it failed.
    @Test func itIsOfferedWhereTheFailureIsShown() async throws {
        for place in ["setup", "report", "history"] {
            let server = StubServer()
            await server.on("POST /studio/jobs/f/resume", json: try jsonText(job("f", .queued, message: nil)))
            await server.on("GET /studio/queue", json: #"{"held": false, "jobs": []}"#)
            let state = AppState(client: localClient(server), gpuSource: FixedGPUSource(values: []), readerMemory: ReaderMemory(defaults: nil))
            (state.status, state.connection) = (PreviewData.idleStatus, .live)
            (state.books, state.jobs, state.jobsLoaded) = ([book(failed: "f")], ["f": job("f"), "old": job("old", created: 1)], true)
            if place == "report" { state.setRenderPage(.progress(jobID: "f"), bookID: "b") }
            let tree = place == "history" ? AccessibilityTree(RenderingView().environment(state), width: 900, height: 900)
                : AccessibilityTree(RenderView(book: state.books[0]).environment(state), width: 900, height: 600)
            let resume = await tree.find("Resume the render of “Steep Trails”")
            #expect(resume != nil && tree.says("Drama 3 ran out of memory."), "\(place)")
            let buttons = tree.controls.filter { $0.label.hasPrefix("Resume") }
            #expect(buttons.count == 1 && buttons.allSatisfy { $0.size.height >= 28 }, "\(place)")
            press(resume)
            #expect(await eventually { await server.calls("POST /studio/jobs/f/resume") == 1 }, "\(place)")
            #expect(await eventually { state.jobs["f"]?.status == .queued && tree.element("Resume the render of “Steep Trails”") == nil }, "\(place)")
        }
    }
}
