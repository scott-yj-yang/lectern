import SwiftUI

// The one job the menu bar, the panel and Home stand for, and what Pause or Resume beside it does.

public enum CurrentJob {
    /// What is running; else what goes on by itself next; else a render you paused, which waits for its Resume. A take, a
    /// chapter's timing and new voices that you paused are never it: they would stand there as a render that has stopped.
    public static func pick(_ jobs: some Sequence<JobSummary>) -> JobSummary? {
        func rank(_ job: JobSummary) -> Int? {
            if !job.status.isActive { return nil }
            if job.isPausedByUser { return job.isQueueKind ? 2 : nil }
            return job.status == .running ? 0 : 1
        }
        // The service's order: takes, timings and voices before the render queue.
        func turn(_ job: JobSummary) -> Double {
            switch job.kind {
            case .take: 0
            case .align: 0.5
            case .voices: 0.6
            case .render, .unknown: 1
            case .calibrate: 2
            }
        }
        return jobs.compactMap { job in rank(job).map { (rank: $0, job: job) } }.min {
            ($0.rank, turn($0.job), $0.job.queuePos ?? $0.job.createdAt, $0.job.createdAt)
                < ($1.rank, turn($1.job), $1.job.queuePos ?? $1.job.createdAt, $1.job.createdAt)
        }?.job
    }

    /// `reported`: the service's word for it, every two seconds. `jobs` is newer, and the service may be from before the rule.
    public static func pick(reported: JobSummary?, jobs: [String: JobSummary]) -> JobSummary? {
        guard let reported else { return pick(jobs.values) }
        let job = jobs[reported.id] ?? reported
        if job.status.isActive, !job.isPausedByUser { return job }
        return pick(jobs.merging([job.id: job]) { now, _ in now }.values) ?? (job.status.isActive ? nil : job)
    }
}

/// Pause or Resume beside the current job, and what it is for.
struct JobControl: Equatable {
    enum Act { case pause, resume, resumeQueue }

    var act: Act
    var job: JobSummary
    /// The job is not the one shown, but the render that goes on after it.
    var isBehind = false

    /// The panel's. A take or a chapter's timing steps in front of a render for a moment: who presses Pause then means the
    /// render. On its own it has no Pause, as nothing would say where to resume it.
    static func of(_ shown: JobSummary, queue: RenderQueue) -> JobControl? {
        guard shown.status.isActive else { return nil }
        if let resume = resume(shown, held: queue.held) { return resume }
        guard shown.kind == .take || shown.kind == .align else {
            return JobControl(act: shown.status == .paused ? .resume : .pause, job: shown)
        }
        guard let render = queue.current?.job else { return nil }
        return resume(render, held: queue.held, isBehind: true) ?? JobControl(act: .pause, job: render, isBehind: true)
    }

    /// What gets a render going that stands still because you said so.
    static func resume(_ job: JobSummary, held: Bool, isBehind: Bool = false) -> JobControl? {
        if job.isPausedByUser { return JobControl(act: .resume, job: job, isBehind: isBehind) }
        return held && job.isQueueKind && job.status == .queued ? JobControl(act: .resumeQueue, job: job, isBehind: isBehind) : nil
    }

    var title: String {
        switch act {
        case .pause: isBehind ? "Pause render" : "Pause"
        case .resume: isBehind ? "Resume render" : "Resume"
        case .resumeQueue: "Resume queue"
        }
    }

    var symbol: String { act == .pause ? "❚❚" : "▶" }

    /// Which one, for VoiceOver and the tooltip.
    var spoken: String {
        switch act {
        case .pause: "Pause \(job.pausedName)"
        case .resume: "Resume \(job.pausedName)"
        case .resumeQueue: "Resume the render queue"
        }
    }

    @MainActor func perform(_ state: AppState) async {
        switch act {
        case .pause: await state.pause(job)
        case .resume: await state.resume(job)
        case .resumeQueue: await state.setQueueHeld(false)
        }
    }
}

extension JobSummary {
    /// "the render of “The Yosemite”"
    fileprivate var pausedName: String {
        switch kind {
        case .voices: "making voices"
        case .calibrate: "the cue calibration"
        default: "the render of “\(displayTitle)”"
        }
    }
}

enum JobText {
    /// The current job in a few words: the panel's line under the progress bar, when nothing more exact is known.
    static func stands(_ job: JobSummary, held: Bool) -> String? {
        if job.isPausedByUser { return "Paused by you" }
        return held && job.isQueueKind && job.status == .queued ? "Queue paused" : nil
    }

    /// Of a render behind a take or a chapter's timing.
    static func after(_ control: JobControl?) -> String? {
        guard let control, control.isBehind else { return nil }
        switch control.act {
        case .pause: return "“\(control.job.displayTitle)” goes on after it"
        case .resume: return "“\(control.job.displayTitle)” is paused by you"
        case .resumeQueue: return "The render queue is paused"
        }
    }
}

/// "Resume" beside a render that stands still because you said so.
struct ResumeButton: View {
    var control: JobControl
    @Environment(AppState.self) private var state

    var body: some View {
        Button { Task { await control.perform(state) } } label: { Label(control.title, systemImage: "play.fill") }
            .buttonStyle(SecondaryActionStyle())
            .help(control.spoken)
            .accessibilityLabel(control.spoken)
    }
}
