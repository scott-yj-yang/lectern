import Foundation

// The render queue (render queue round): what runs now and next, time left, speed, where a new
// render lands, and the words the Rendering page and the panel use. Pure, so it can be tested.

extension JobSummary {
    /// The render the worker is on: running, waiting for a quiet minute, or paused for Zotero, a
    /// take or memory (not paused by you, not stopped by "Pause Queue").
    public var isUnderWay: Bool {
        switch status {
        case .running, .waiting: return true
        case .paused: return pauseReason != .user
        default: return false
        }
    }

    /// Paused by you (Pause on the job): the queue skips it until you resume it.
    public var isPausedByUser: Bool { status == .paused && pauseReason == .user }

    /// Renders and calibrations wait in the queue; takes don't.
    public var isQueueKind: Bool { kind == .render || kind == .calibrate }
}

/// The Rendering page's queue button.
public enum QueueControl: Equatable, Sendable {
    /// "Pause Queue": the running render stops after its paragraph; nothing new starts.
    case pauseQueue
    /// "Resume Queue": undoes Pause Queue.
    case resumeQueue
    /// "Resume All": every render you paused (Pause on each job) goes back in line.
    case resumeAll
}

extension RenderQueue {
    /// The jobs under way at the top of the queue (or stopped there by "Pause Queue", which go on
    /// first when you resume): nothing is moved above them.
    public var pinnedIDs: Set<String> { Set(jobs.prefix { $0.job.isUnderWay || $0.job.pauseReason == .held }.map(\.id)) }

    /// What the Rendering page shows as "now": the first job not paused by you (the running one,
    /// or the one "Pause Queue" stopped, or the next to start). When you paused every one: the
    /// first of them, so its Resume button is where you look.
    public var current: QueuedJob? { jobs.first { !$0.job.isPausedByUser } ?? jobs.first }

    /// The renders you paused, in run order.
    public var pausedByUser: [QueuedJob] { jobs.filter { $0.job.isPausedByUser } }

    /// Renders are queued and you paused every one: nothing starts until you resume one.
    public var allPausedByUser: Bool { !jobs.isEmpty && jobs.allSatisfy { $0.job.isPausedByUser } }

    /// The Rendering page's queue button: what gets renders going again, else Pause Queue.
    /// Held comes first: with the queue held, resuming the renders you paused would start nothing.
    public var control: QueueControl? {
        guard !jobs.isEmpty else { return nil }
        if held { return .resumeQueue }
        return allPausedByUser ? .resumeAll : .pauseQueue
    }

    /// Everything else, in run order.
    public var upNext: [QueuedJob] {
        guard let current else { return jobs }
        return jobs.filter { $0.id != current.id }
    }

    /// The queue with live job updates (the event stream is newer than the last `GET /studio/queue`);
    /// jobs that have finished since drop out.
    public func updating(with live: [String: JobSummary]) -> RenderQueue {
        var copy = self
        copy.jobs = jobs.compactMap { entry in
            guard let fresh = live[entry.id] else { return entry }
            guard fresh.status.isActive else { return nil }
            var updated = entry
            updated.job = fresh
            return updated
        }
        return copy
    }

    /// For a service without `/studio/queue`: unfinished renders and calibrations, the one under
    /// way first, then by queue place or creation time. No estimates.
    public static func derived(from jobs: [JobSummary]) -> RenderQueue {
        let waiting = jobs.filter { $0.isQueueKind && $0.status.isActive }.sorted { a, b in
            if a.isUnderWay != b.isUnderWay { return a.isUnderWay }
            return (a.queuePos ?? a.createdAt, a.createdAt) < (b.queuePos ?? b.createdAt, b.createdAt)
        }
        return RenderQueue(jobs: waiting.enumerated().map { i, job in
            QueuedJob(job: job, position: i + 1, words: 0)
        })
    }
}

// MARK: - Order

/// Reordering the queue: jobs under way stay on top; the result is the full new order
/// (`POST /studio/queue/order`).
public enum QueueOrder {
    private static func split(_ ids: [String], _ pinned: Set<String>) -> (top: [String], rest: [String]) {
        let top = Array(ids.prefix { pinned.contains($0) })
        return (top, Array(ids.dropFirst(top.count)))
    }

    public static func canMoveUp(_ id: String, in ids: [String], pinned: Set<String>) -> Bool {
        let (_, rest) = split(ids, pinned)
        return (rest.firstIndex(of: id) ?? 0) > 0
    }

    public static func canMoveDown(_ id: String, in ids: [String], pinned: Set<String>) -> Bool {
        let (_, rest) = split(ids, pinned)
        guard let i = rest.firstIndex(of: id) else { return false }
        return i < rest.count - 1
    }

    public static func moveUp(_ id: String, in ids: [String], pinned: Set<String>) -> [String] {
        var (top, rest) = split(ids, pinned)
        guard let i = rest.firstIndex(of: id), i > 0 else { return ids }
        rest.swapAt(i, i - 1)
        top += rest
        return top
    }

    public static func moveDown(_ id: String, in ids: [String], pinned: Set<String>) -> [String] {
        var (top, rest) = split(ids, pinned)
        guard let i = rest.firstIndex(of: id), i < rest.count - 1 else { return ids }
        rest.swapAt(i, i + 1)
        top += rest
        return top
    }

    /// Right after the render under way.
    public static func runNext(_ id: String, in ids: [String], pinned: Set<String>) -> [String] {
        move(id, before: split(ids, pinned).rest.first, in: ids, pinned: pinned)
    }

    /// Drag and drop: `id` goes before `target` (to the end when nil; right after the pinned
    /// jobs when the target is one of them).
    public static func move(_ id: String, before target: String?, in ids: [String], pinned: Set<String>) -> [String] {
        var (top, rest) = split(ids, pinned)
        guard let from = rest.firstIndex(of: id), id != target else { return ids }
        rest.remove(at: from)
        let to: Int
        if let target, top.contains(target) { to = 0 } else if let target, let i = rest.firstIndex(of: target) { to = i } else { to = rest.count }
        rest.insert(id, at: to)
        top += rest
        return top
    }
}

// MARK: - Time and speed

public enum RenderTiming {
    /// Seconds left: the service's `eta_s` less the time since it was computed (`eta_at`) while the
    /// job runs; as reported while it waits. Never below zero.
    public static func remainingS(_ job: JobSummary, now: Double) -> Double? {
        guard let eta = job.etaS, eta.isFinite else { return nil }
        guard job.status == .running, let at = job.etaAt else { return max(0, eta) }
        return max(0, eta - max(0, now - at))
    }

    /// When a job should finish: from its own (live) estimate, else the queue's.
    public static func finishAt(_ job: JobSummary, queued: QueuedJob?, now: Double) -> Double? {
        if let left = remainingS(job, now: now) { return now + left }
        return queued?.estFinishAt
    }
}

public enum RenderSpeed {
    /// Less narration than this says little about the speed.
    public static let minimumNarrateS = 60.0

    /// Audio made per second Drama 3 spent narrating (× real time): `audio_done_s / stats.narrate_s`.
    public static func realTime(audioDoneS: Double?, stats: JobStats?) -> Double? {
        guard let audio = audioDoneS, audio > 0, let s = stats, s.narrateS >= minimumNarrateS else { return nil }
        return audio / s.narrateS
    }

    /// "1.7× real time" (whole numbers from 10×).
    public static func text(_ factor: Double) -> String {
        factor >= 10 ? "\(Int(factor.rounded()))× real time" : String(format: "%.1f× real time", factor)
    }

    /// Words narrated a minute.
    public static func wordsPerMinute(_ stats: JobStats?) -> Double? {
        guard let s = stats, s.narrateS >= minimumNarrateS, s.narrateWords > 0 else { return nil }
        return (Double(s.narrateWords) / s.narrateS * 60).rounded()
    }
}

extension Format {
    /// A time ahead on the clock: "3:40 PM" today, "Tue 9:40 PM" within the week, "18 Dec 9:40 PM"
    /// later (in the locale's order and clock). Times already past today are a plain clock too.
    public static func clockTime(_ epoch: Double, now: Date = Date(), calendar: Calendar = .current,
                                 locale: Locale = .current) -> String {
        let date = Date(timeIntervalSince1970: epoch)
        let time = Self.time(epoch, calendar: calendar, locale: locale)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        switch days {
        case ..<0: return when(epoch, now: now, calendar: calendar, locale: locale)
        case 0: return time
        case 1..<7: return "\(date.formatted(style.weekday(.abbreviated))) \(time)"
        default: return "\(date.formatted(style.month(.abbreviated).day())) \(time)"
        }
    }
}

// MARK: - Where a new render lands

/// A render you are about to add: how many renders are ahead of it, and roughly when it starts
/// and finishes (the queue's finish, then its words × the measured seconds per word).
public struct QueuePlacement: Equatable, Sendable {
    public var ahead: Int
    public var startAt: Double
    public var finishAt: Double
    public var held: Bool
    /// False when renders are ahead but nothing about them is estimated (an older service, or
    /// before the queue was read): then no times are given.
    public var estimated: Bool

    public init(ahead: Int, startAt: Double, finishAt: Double, held: Bool, estimated: Bool = true) {
        self.ahead = ahead
        self.startAt = startAt
        self.finishAt = finishAt
        self.held = held
        self.estimated = estimated
    }

    /// Seconds it takes to narrate these words, each at the speed of its language: as the service measured it, else (an older
    /// one) as it measured all, else the usual one.
    public static func narrateS(_ words: [(language: VoiceLanguage, words: Int)], in queue: RenderQueue?) -> Double {
        words.reduce(0) { sum, text in
            let measured = [queue?.secondsPerWordIn[text.language], queue?.secondsPerWord].compactMap { $0 }.first { $0 > 0 }
            return sum + (measured.map { Double(text.words) * $0 } ?? RenderEstimate(words: text.words, language: text.language).narrateS)
        }
    }

    /// `extraS`: time on top of narration (the LLM adding cues). Renders paused by you don't run
    /// until you resume them, so they are not ahead of it.
    public static func estimate(queue: RenderQueue?, narrateS: Double, extraS: Double, now: Double) -> QueuePlacement {
        let jobs = (queue?.jobs ?? []).filter { !$0.job.isPausedByUser }
        var start = now
        var estimated = true
        if !jobs.isEmpty {
            estimated = queue?.estFinishAt != nil || jobs.contains { $0.estRemainingS != nil }
            start = max(now, queue?.estFinishAt ?? (now + jobs.reduce(0) { $0 + ($1.estRemainingS ?? 0) }))
        }
        return QueuePlacement(ahead: jobs.count, startAt: start, finishAt: start + narrateS + extraS,
                              held: queue?.held ?? false, estimated: estimated)
    }
}

// MARK: - Words

public enum QueueText {
    /// The panel's line under the job it shows (`after`: that job's id, which may be a take or a
    /// render you paused): "Then 2 more · all done ≈ 9:40 PM". Renders you paused wait for you,
    /// not in line.
    public static func panelLine(_ queue: RenderQueue?, after shown: String?, now: Date = Date(),
                                 calendar: Calendar = .current, locale: Locale = .current) -> String? {
        guard let queue, !queue.jobs.isEmpty else { return nil }
        let others = queue.jobs.filter { $0.id != shown }
        if queue.held { return others.isEmpty ? "Queue paused" : "Queue paused · \(others.count) more waiting" }
        let paused = others.filter { $0.job.isPausedByUser }.count
        let more = others.count - paused
        let finish = queue.estFinishAt.map { Format.clockTime($0, now: now, calendar: calendar, locale: locale) }
        if others.isEmpty {
            // Only the job shown: when it is done (unless you paused it).
            guard queue.jobs.first?.job.isPausedByUser == false else { return nil }
            return finish.map { "Nothing after it · done ≈ \($0)" }
        }
        if more == 0 {
            let head = paused > 0 ? "\(paused) paused after it" : "Nothing after it"
            return finish.map { "\(head) · done ≈ \($0)" } ?? (paused > 0 ? head : nil)
        }
        var parts = ["Then \(more) more"]
        if paused > 0 { parts.append("\(paused) paused") }
        if let finish { parts.append("all done ≈ \(finish)") }
        return parts.joined(separator: " · ")
    }

    /// Under a render that waits its turn, begun or not: what it comes after. `now`: the job the Studio is at. nil: it is
    /// under way, or Pause or Pause Queue stopped it midway, and where it is says more. Its phase doesn't tell: the
    /// service has a new render at its first one from the start.
    static func starts(_ job: JobSummary, after now: JobSummary?, held: Bool) -> String? {
        let begun = job.startedAt != nil
        guard job.status == .queued || (job.isPausedByUser && !begun) else { return nil }
        if held || job.isPausedByUser { return begun ? nil : "Not started yet" }
        let starts = begun ? "Goes on" : "Starts"
        guard let now, now.id != job.id, now.isUnderWay else { return "\(starts) in a moment" }
        switch now.kind {
        case .voices: return "\(starts) once the new voices are made"
        case .take: return "\(starts) after the sample take"
        case .align: return "\(starts) once a chapter is timed for the reader"
        default: return "\(starts) when the render before it finishes"
        }
    }

    /// The Rendering page's subtitle: "3 renders · queue finishes ≈ Tue 9:40 PM".
    public static func summary(_ queue: RenderQueue?, now: Date = Date(), calendar: Calendar = .current,
                               locale: Locale = .current) -> String {
        guard let queue, !queue.jobs.isEmpty else { return "Nothing is rendering" }
        var text = "\(queue.jobs.count) render\(queue.jobs.count == 1 ? "" : "s")"
        if queue.held { return text + " · queue paused" }
        if queue.allPausedByUser { return text + (queue.jobs.count == 1 ? " · paused by you" : " · all paused by you") }
        if let finish = queue.estFinishAt { text += " · queue finishes ≈ \(Format.clockTime(finish, now: now, calendar: calendar, locale: locale))" }
        return text
    }
}

/// Which page the Studio opens on.
public enum StudioLanding {
    /// Rendering while a render (or calibration) runs or waits; Home otherwise.
    public static func opensOnRendering(jobs: [JobSummary], queue: RenderQueue?) -> Bool {
        if let queue, !queue.jobs.isEmpty { return true }
        return jobs.contains { $0.isQueueKind && $0.status.isActive }
    }
}

/// Finished, failed and cancelled renders (the Rendering page's history).
public enum RenderHistory {
    public static func entries(_ jobs: [JobSummary], limit: Int = 12) -> [JobSummary] {
        Array(jobs.filter { $0.kind == .render && !$0.status.isActive && $0.status != .unknown }
            .sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
            .prefix(limit))
    }

    /// Audio made: its chapters' lengths, else what it reported.
    public static func audioS(_ job: JobSummary) -> Double {
        let chapters = job.chapters.compactMap(\.durationS).reduce(0, +)
        return chapters > 0 ? chapters : (job.audioDoneS ?? 0)
    }

    /// The speech check ran on its chapters (they report units or an error rate).
    public static func wasChecked(_ job: JobSummary) -> Bool {
        job.chapters.contains { $0.units != nil || $0.wer != nil }
    }

    /// "3 paragraphs failed the check"; nil when none did.
    public static func issueText(_ job: JobSummary) -> String? {
        let n = job.failedUnits
        return n > 0 ? "\(n) paragraph\(n == 1 ? "" : "s") failed the check" : nil
    }
}
