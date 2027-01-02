import SwiftUI
import LecternKit

/// What the panel and Home say of a job that stands still.
extension Snapshot {
    static func jobShots(suffix: String, to dir: URL) {
        func picture(_ name: String, held: Bool = false, _ change: (inout JobSummary) -> JobSummary?) {
            let state = PreviewData.appState()
            var render = PreviewData.renderJob
            let first = change(&render)
            state.jobs = [render.id: render]
            if let first { state.jobs[first.id] = first }
            state.queue = RenderQueue(held: held, jobs: [QueuedJob(job: render, position: 1, words: 0)])
            state.status?.job = first ?? render
            state.goHome()
            host(PanelView().environment(state), to: dir.appendingPathComponent("panel-\(name)-\(suffix).png"))
            host(HomeView(importAction: {}).environment(state), size: CGSize(width: name == "timing" ? 1000 : 700, height: 640),
                 to: dir.appendingPathComponent("home-\(name)-\(suffix).png"))
        }
        picture("paused") { ($0.status, $0.pauseReason) = (.paused, .user); return nil }
        picture("queue-paused", held: true) { ($0.status, $0.pauseReason) = (.queued, .held); return nil }
        picture("timing") {
            ($0.status, $0.pauseReason) = (.paused, .take)
            var timing = $0
            (timing.id, timing.kind, timing.status, timing.phase, timing.phases) = ("j_align_demo", .align, .running, .align, [:])
            (timing.current, timing.progress, timing.chapters) = ("Ch. 5 · The Trees of the Valley", 0.62, [])
            (timing.audioDoneS, timing.audioTotalS, timing.etaS) = (nil, nil, 20)
            return timing
        }
        // The service refuses, and something else went wrong before.
        let refused = PreviewData.appState(status: nil, connection: .polling)
        refused.handle(.problem("The API key isn't the service's. Restart the service."))
        refused.alert = "The chapter couldn't be played."
        host(PanelView().environment(refused), to: dir.appendingPathComponent("panel-refused-\(suffix).png"))

        // Renders that failed: the book's Render page, its report, and Rendering's history in the smallest window.
        let failed = PreviewData.appState(status: PreviewData.idleStatus, tab: .render), id = PreviewData.bookID
        let book = failed.books.first { $0.id == id } ?? PreviewData.book
        let size = CGSize(width: 700, height: 560)
        host(RenderView(book: book).environment(failed), size: size, to: dir.appendingPathComponent("render-failed-\(suffix).png"))
        if let job = failed.renderJob(bookID: id) {
            failed.setRenderPage(.progress(jobID: job.id), bookID: id)
            host(RenderView(book: book).environment(failed), size: size, to: dir.appendingPathComponent("render-failed-report-\(suffix).png"))
        }
        host(RenderingView().environment(failed), size: CGSize(width: 700, height: 1100),
             to: dir.appendingPathComponent("rendering-history-\(suffix).png"))

        // Long names in the smallest window: a render's chapters, and the line over a take.
        let long = PreviewData.appState(tab: .render)
        for i in 0..<4 {
            long.jobs[PreviewData.renderJob.id]?.chapters[i].title += " and What Nobody in the Village Would Say About It Afterwards"
        }
        long.takes[id]?[2].name = "Warm, slower, and a little further from the microphone"
        host(RenderView(book: book).environment(long), size: size, to: dir.appendingPathComponent("render-long-titles-\(suffix).png"))
        host(TuneView(book: book).environment(long), size: CGSize(width: 700, height: 400), to: dir.appendingPathComponent("tune-long-name-\(suffix).png"))
    }
}
