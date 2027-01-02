import SwiftUI

/// A render that failed goes on at the first step it hasn't done, if there is still something for it to do.
enum FailedRender {
    /// The service says of a chapter which failed render it waits for, and no longer once a newer render has it. With every
    /// chapter made, only the audiobook of them is missing: until a newer render makes that.
    static func canResume(_ job: JobSummary, book: Book?, jobs: some Sequence<JobSummary>) -> Bool {
        guard job.kind == .render, job.status == .failed, let book, book.id == job.bookId else { return false }
        if book.sections.contains(where: { $0.renderState?.state == .failed && $0.renderState?.jobId == job.id }) { return true }
        guard !job.chapters.isEmpty, job.chapters.allSatisfy({ $0.status == .done }) else { return false }
        return !jobs.contains { $0.kind == .render && $0.bookId == book.id && $0.createdAt > job.createdAt && $0.status != .cancelled }
    }
}

extension AppState {
    func canResume(failed job: JobSummary) -> Bool { FailedRender.canResume(job, book: book(id: job.bookId), jobs: jobs.values) }
}

/// "Resume" for a render that failed; nothing where that would do nothing.
struct ResumeFailedRender: View {
    var job: JobSummary
    @Environment(AppState.self) private var state
    @State private var isAsking = false

    var body: some View {
        if state.canResume(failed: job) {
            Button {
                isAsking = true
                Task {
                    await state.resume(job)
                    await state.refreshQueue()
                    isAsking = false
                }
            } label: { Label("Resume", systemImage: "play.fill") }
                .buttonStyle(SecondaryActionStyle())
                .disabled(isAsking || !state.serviceUp)
                .help("Go on where it stopped; the chapters it finished stay")
                .accessibilityLabel("Resume the render of “\(job.displayTitle)”")
        }
    }
}
