import Foundation
import Testing
@testable import AcademicTTSKit

/// The Rendering page and the queue (render queue round): finish times, time left, speed, the
/// GPU history, reordering, where a new render lands and what the panel says.
@Suite("Render queue")
@MainActor
struct QueueModelTests {

    static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    static let gb = Locale(identifier: "en_GB")

    /// Tue 8 Dec 2026 10:00 UTC.
    static let now = 1_796_724_000.0

    static func job(_ id: String, status: JobStatus = .queued, reason: PauseReason? = nil, kind: JobKind = .render,
                    book: String? = "b", created: Double = 0, progress: Double = 0, eta: Double? = nil, etaAt: Double? = nil,
                    finished: Double? = nil, chapters: [ChapterProgress] = []) -> JobSummary {
        JobSummary(id: id, kind: kind, bookId: book, bookTitle: "Book \(id)", author: "A", status: status, pauseReason: reason,
                   phase: nil, phases: [:], progress: progress, etaS: eta, createdAt: created, finishedAt: finished,
                   chapters: chapters, etaAt: etaAt)
    }

    static func queue(_ jobs: [JobSummary], held: Bool = false, finish: Double? = nil, spw: Double? = 0.2) -> RenderQueue {
        RenderQueue(held: held, secondsPerWord: spw, estFinishAt: finish,
                    jobs: jobs.enumerated().map { QueuedJob(job: $1, position: $0 + 1, words: 10_000) })
    }

    // MARK: Times

    @Test func finishClockSaysTheWeekdayWhenNotToday() {
        func clock(_ t: Double) -> String { Format.clockTime(t, now: Date(timeIntervalSince1970: Self.now), calendar: Self.utc, locale: Self.gb) }
        #expect(clock(Self.now + 5 * 3600 + 40 * 60) == "15:40")
        #expect(clock(Self.now + 13 * 3600 + 30 * 60) == "23:30")  // still today
        #expect(clock(Self.now + 14 * 3600 + 15 * 60) == "Wed 0:15")
        #expect(clock(Self.now + 6 * 86_400) == "Mon 10:00")
        #expect(clock(Self.now + 10 * 86_400) == "18 Dec 10:00")
        #expect(clock(Self.now - 3_600) == "9:00")  // an estimate already passed: still a clock
    }

    @Test func timeLeftCountsDownFromWhenItWasEstimated() {
        let running = Self.job("j", status: .running, eta: 8_100, etaAt: Self.now - 600)
        #expect(RenderTiming.remainingS(running, now: Self.now) == 7_500)
        // Without eta_at: as reported.
        #expect(RenderTiming.remainingS(Self.job("j", status: .running, eta: 8_100), now: Self.now) == 8_100)
        // Paused: the clock doesn't run down.
        let paused = Self.job("j", status: .paused, reason: .zotero, eta: 8_100, etaAt: Self.now - 600)
        #expect(RenderTiming.remainingS(paused, now: Self.now) == 8_100)
        // Never below zero; nil without an estimate.
        #expect(RenderTiming.remainingS(Self.job("j", status: .running, eta: 100, etaAt: Self.now - 600), now: Self.now) == 0)
        #expect(RenderTiming.remainingS(Self.job("j", status: .running), now: Self.now) == nil)
    }

    @Test func finishTimePrefersTheLiveEstimate() {
        let running = Self.job("j", status: .running, eta: 3_600, etaAt: Self.now)
        let queued = QueuedJob(job: running, position: 1, words: 1, estFinishAt: Self.now + 9_999)
        #expect(RenderTiming.finishAt(running, queued: queued, now: Self.now) == Self.now + 3_600)
        let noEta = Self.job("j", status: .queued)
        #expect(RenderTiming.finishAt(noEta, queued: queued, now: Self.now) == Self.now + 9_999)
        #expect(RenderTiming.finishAt(noEta, queued: nil, now: Self.now) == nil)
    }

    // MARK: Speed

    @Test func speedIsAudioMadePerSecondOfNarration() {
        let x = RenderSpeed.realTime(audioDoneS: 9_600, stats: JobStats(narrateS: 5_647, narrateWords: 24_806))
        #expect(abs((x ?? 0) - 1.7) < 0.001)
        #expect(RenderSpeed.text(1.7) == "1.7× real time")
        #expect(RenderSpeed.text(0.84) == "0.8× real time")
        #expect(RenderSpeed.text(12.04) == "12× real time")
        // Too little narrated to say, or nothing known.
        #expect(RenderSpeed.realTime(audioDoneS: 40, stats: JobStats(narrateS: 20, narrateWords: 90)) == nil)
        #expect(RenderSpeed.realTime(audioDoneS: nil, stats: JobStats(narrateS: 600, narrateWords: 900)) == nil)
        #expect(RenderSpeed.realTime(audioDoneS: 900, stats: nil) == nil)
        #expect(RenderSpeed.realTime(audioDoneS: 0, stats: JobStats(narrateS: 600, narrateWords: 900)) == nil)
        #expect(RenderSpeed.wordsPerMinute(JobStats(narrateS: 600, narrateWords: 2_600)) == 260)
        #expect(RenderSpeed.wordsPerMinute(JobStats(narrateS: 10, narrateWords: 26)) == nil)
    }

    // MARK: GPU

    @Test func sampleBufferKeepsTheLastTenMinutes() {
        var b = SampleBuffer(capacity: 3)
        #expect(b.latest == nil && b.average == nil && b.peak == nil)
        for v in [10.0, 20, 30, 40] { b.append(v) }
        #expect(b.values == [20, 30, 40])
        #expect(b.latest == 40)
        #expect(b.average == 30)
        #expect(b.peak == 40)
        b.append(150)
        b.append(-5)
        #expect(b.values == [40, 100, 0])  // clamped to 0…100
        #expect(GPUMonitor.historyLength == 300)  // 10 min at one sample every 2 s
    }

    @Test func monitorRecordsWhatItsSourceReads() async {
        let monitor = GPUMonitor(source: FixedGPUSource(values: [42, 87]))
        #expect(monitor.current == nil)
        await monitor.sampleNow()
        #expect(monitor.current == 42)
        await monitor.sampleNow()
        #expect(monitor.history.values == [42, 87])
        #expect(monitor.isAvailable)
        let none = GPUMonitor(source: FixedGPUSource(values: []))
        await none.sampleNow()
        #expect(!none.isAvailable)
        #expect(none.current == nil)
        let demo = GPUMonitor(source: FixedGPUSource(values: []), history: [1, 2, 3])
        #expect(demo.history.values == [1, 2, 3])
        #expect(demo.isAvailable)
    }

    // MARK: Order

    @Test func reorderingNeverMovesAboveTheRunningRender() {
        let ids = ["run", "a", "b", "c"]
        let pinned: Set<String> = ["run"]
        #expect(QueueOrder.moveUp("b", in: ids, pinned: pinned) == ["run", "b", "a", "c"])
        #expect(QueueOrder.moveUp("a", in: ids, pinned: pinned) == ids)
        #expect(QueueOrder.moveDown("a", in: ids, pinned: pinned) == ["run", "b", "a", "c"])
        #expect(QueueOrder.moveDown("c", in: ids, pinned: pinned) == ids)
        #expect(QueueOrder.runNext("c", in: ids, pinned: pinned) == ["run", "c", "a", "b"])
        #expect(QueueOrder.moveUp("run", in: ids, pinned: pinned) == ids)
        #expect(QueueOrder.move("a", before: "c", in: ids, pinned: pinned) == ["run", "b", "a", "c"])
        #expect(QueueOrder.move("c", before: "run", in: ids, pinned: pinned) == ["run", "c", "a", "b"])
        #expect(QueueOrder.move("a", before: nil, in: ids, pinned: pinned) == ["run", "b", "c", "a"])
        #expect(QueueOrder.move("zz", before: "a", in: ids, pinned: pinned) == ids)
        #expect(!QueueOrder.canMoveUp("a", in: ids, pinned: pinned))
        #expect(QueueOrder.canMoveUp("b", in: ids, pinned: pinned))
        #expect(!QueueOrder.canMoveDown("c", in: ids, pinned: pinned))
        #expect(!QueueOrder.canMoveDown("run", in: ids, pinned: pinned))
    }

    @Test func theRenderUnderWayIsPinned() {
        let q = Self.queue([Self.job("run", status: .running), Self.job("p", status: .paused, reason: .user), Self.job("q")])
        #expect(q.pinnedIDs == ["run"])
        #expect(q.current?.id == "run")
        #expect(q.upNext.map(\.id) == ["p", "q"])
        // Held: the stopped render is not running; nothing is pinned, it still shows as current.
        // Held: the stopped render stays first (it goes on when you resume); still current.
        let held = Self.queue([Self.job("run", status: .queued, reason: .held, progress: 0.4), Self.job("q"), Self.job("r")], held: true)
        #expect(held.pinnedIDs == ["run"])
        #expect(held.current?.id == "run")
        #expect(QueueOrder.runNext("r", in: held.jobs.map(\.id), pinned: held.pinnedIDs) == ["run", "r", "q"])
        // Paused by you is skipped: the next one is current.
        let skipped = Self.queue([Self.job("p", status: .paused, reason: .user), Self.job("q")])
        #expect(skipped.current?.id == "q")
        #expect(skipped.upNext.map(\.id) == ["p"])
        // Zotero pauses the job that is under way: still pinned.
        let zotero = Self.queue([Self.job("z", status: .paused, reason: .zotero), Self.job("q")])
        #expect(zotero.pinnedIDs == ["z"])
    }

    /// An older service without `/studio/queue`: the unfinished jobs in the order they run.
    @Test func queueCanBeDerivedFromJobs() {
        let jobs = [Self.job("late", created: 30), Self.job("done", status: .done, created: 5),
                    Self.job("take", status: .queued, kind: .take, created: 1), Self.job("early", created: 20),
                    Self.job("run", status: .running, created: 40), Self.job("cal", kind: .calibrate, book: nil, created: 25)]
        let q = RenderQueue.derived(from: jobs)
        #expect(q.jobs.map(\.id) == ["run", "early", "cal", "late"])
        #expect(q.jobs.map(\.position) == [1, 2, 3, 4])
        #expect(!q.held && q.estFinishAt == nil)
    }

    /// The queue as it is now: live job updates win, finished jobs drop out.
    @Test func liveJobsUpdateTheQueue() {
        let q = Self.queue([Self.job("run", status: .running, progress: 0.4), Self.job("q")])
        var live = Self.job("run", status: .running, progress: 0.43)
        let updated = q.updating(with: ["run": live])
        #expect(updated.jobs[0].job.progress == 0.43)
        live.status = .done
        #expect(q.updating(with: ["run": live]).jobs.map(\.id) == ["q"])
    }

    // MARK: Where a new render lands

    @Test func newRenderStartsAfterTheQueue() {
        let q = Self.queue([Self.job("run", status: .running), Self.job("q")], finish: Self.now + 7_200, spw: 0.25)
        let p = QueuePlacement.estimate(queue: q, words: 4_000, extraS: 60, now: Self.now)
        #expect(p == QueuePlacement(ahead: 2, startAt: Self.now + 7_200, finishAt: Self.now + 7_200 + 1_000 + 60, held: false))
        let text = p.text(now: Date(timeIntervalSince1970: Self.now), calendar: Self.utc, locale: Self.gb)
        #expect(text == "Starts after 2 renders, ≈ 12:00; finishes ≈ 12:17")
    }

    @Test func rendersPausedByYouAreNotAhead() {
        let q = Self.queue([Self.job("run", status: .running), Self.job("p", status: .paused, reason: .user)], finish: Self.now + 600)
        #expect(QueuePlacement.estimate(queue: q, words: 0, extraS: 0, now: Self.now).ahead == 1)
    }

    @Test func emptyQueueStartsNow() {
        let p = QueuePlacement.estimate(queue: RenderQueue(), words: 4_000, extraS: 0, now: Self.now)
        #expect(p.ahead == 0)
        #expect(p.startAt == Self.now)
        // No measured speed yet: the default estimate (0.39 s of audio a word at 0.58× real time).
        #expect(abs(p.finishAt - (Self.now + 4_000 * 0.39 * 0.58)) < 0.001)
        #expect(p.text(now: Date(timeIntervalSince1970: Self.now), calendar: Self.utc, locale: Self.gb) == "Starts now; finishes ≈ 10:15")
        #expect(QueuePlacement.estimate(queue: nil, words: 1, extraS: 0, now: Self.now).ahead == 0)
    }

    @Test func heldQueueSaysItWaits() {
        let q = Self.queue([Self.job("run", status: .queued, reason: .held)], held: true)
        let p = QueuePlacement.estimate(queue: q, words: 100, extraS: 0, now: Self.now)
        #expect(p.held)
        #expect(p.text(now: Date(timeIntervalSince1970: Self.now), calendar: Self.utc, locale: Self.gb)
                == "The queue is paused: starts after 1 render once you resume it")
        let empty = QueuePlacement.estimate(queue: RenderQueue(held: true), words: 100, extraS: 0, now: Self.now)
        #expect(empty.text(now: Date(timeIntervalSince1970: Self.now), calendar: Self.utc, locale: Self.gb)
                == "The queue is paused: starts when you resume it")
    }

    /// Nothing estimated (an older service, or before the queue was read): no made-up times.
    @Test func noEstimatesNoTimes() {
        let q = RenderQueue.derived(from: [Self.job("run", status: .running), Self.job("q")])
        let p = QueuePlacement.estimate(queue: q, words: 1_000, extraS: 0, now: Self.now)
        #expect(!p.estimated)
        #expect(p.text(now: Date(timeIntervalSince1970: Self.now), calendar: Self.utc, locale: Self.gb) == "Starts after 2 renders")
        #expect(QueuePlacement.estimate(queue: RenderQueue(), words: 1_000, extraS: 0, now: Self.now).estimated)
    }

    /// Without a finish estimate for the queue, the jobs' remaining time is added up.
    @Test func startFallsBackToRemainingTimes() {
        var q = Self.queue([Self.job("run", status: .running), Self.job("q")], finish: nil)
        q.jobs[0].estRemainingS = 600
        q.jobs[1].estRemainingS = 900
        #expect(QueuePlacement.estimate(queue: q, words: 0, extraS: 0, now: Self.now).startAt == Self.now + 1_500)
    }

    // MARK: Panel

    @Test func panelLineSaysWhatComesNext() {
        func line(_ q: RenderQueue?, shown: String? = "run") -> String? {
            QueueText.panelLine(q, after: shown, now: Date(timeIntervalSince1970: Self.now), calendar: Self.utc, locale: Self.gb)
        }
        let three = Self.queue([Self.job("run", status: .running), Self.job("a"), Self.job("b")], finish: Self.now + 14 * 3_600)
        #expect(line(three) == "Then 2 more · all done ≈ Wed 0:00")
        #expect(line(Self.queue([Self.job("run", status: .running)], finish: Self.now + 3_600)) == "Nothing after it · done ≈ 11:00")
        #expect(line(Self.queue([Self.job("run", status: .running), Self.job("a")], finish: nil)) == "Then 1 more")
        #expect(line(Self.queue([Self.job("run", status: .queued, reason: .held), Self.job("a")], held: true)) == "Queue paused · 1 more waiting")
        #expect(line(RenderQueue()) == nil)
        #expect(line(nil) == nil)
        // Renders you paused wait for you, not in line.
        let paused = Self.queue([Self.job("run", status: .running), Self.job("a"), Self.job("p", status: .paused, reason: .user)],
                                finish: Self.now + 3_600)
        #expect(line(paused) == "Then 1 more · 1 paused · all done ≈ 11:00")
        let onlyPaused = Self.queue([Self.job("run", status: .running), Self.job("p", status: .paused, reason: .user)],
                                    finish: Self.now + 3_600)
        #expect(line(onlyPaused) == "1 paused after it · done ≈ 11:00")
        // The panel shows a render you paused: it isn't "after" itself.
        let mine = Self.queue([Self.job("p", status: .paused, reason: .user)], finish: nil)
        #expect(line(mine, shown: "p") == nil)
        // The panel shows a take: every render in the queue comes after it.
        let behindTake = Self.queue([Self.job("a", status: .paused, reason: .take), Self.job("b")], finish: Self.now + 3_600)
        #expect(line(behindTake, shown: "take") == "Then 2 more · all done ≈ 11:00")
    }

    @Test func queueSummaryForThePage() {
        let q = Self.queue([Self.job("run", status: .running), Self.job("a"), Self.job("b")], finish: Self.now + 3_600)
        #expect(QueueText.summary(q, now: Date(timeIntervalSince1970: Self.now), calendar: Self.utc, locale: Self.gb)
                == "3 renders · queue finishes ≈ 11:00")
        #expect(QueueText.summary(RenderQueue(), now: Date(timeIntervalSince1970: Self.now), calendar: Self.utc, locale: Self.gb)
                == "Nothing is rendering")
    }

    // MARK: Landing and history

    @Test func studioOpensOnRenderingWhileOneRunsOrWaits() {
        #expect(StudioLanding.opensOnRendering(jobs: [Self.job("r", status: .running)], queue: nil))
        #expect(StudioLanding.opensOnRendering(jobs: [], queue: Self.queue([Self.job("q")])))
        #expect(StudioLanding.opensOnRendering(jobs: [Self.job("c", kind: .calibrate, book: nil)], queue: nil))
        #expect(!StudioLanding.opensOnRendering(jobs: [Self.job("t", status: .running, kind: .take)], queue: RenderQueue()))
        #expect(!StudioLanding.opensOnRendering(jobs: [Self.job("d", status: .done)], queue: nil))
    }

    @Test func historyListsFinishedRendersNewestFirst() {
        let jobs = [Self.job("old", status: .done, finished: 10), Self.job("run", status: .running),
                    Self.job("fail", status: .failed, finished: 30), Self.job("take", status: .done, kind: .take, finished: 40),
                    Self.job("cxl", status: .cancelled, created: 20)]
        #expect(RenderHistory.entries(jobs).map(\.id) == ["fail", "cxl", "old"])
        #expect(RenderHistory.entries(jobs, limit: 1).map(\.id) == ["fail"])
        let chapters = [ChapterProgress(sectionId: "s1", title: "1", status: .done, progress: 1, durationS: 100, failedUnits: 1),
                        ChapterProgress(sectionId: "s2", title: "2", status: .done, progress: 1, durationS: 50, failedUnits: 2)]
        let done = Self.job("d", status: .done, chapters: chapters)
        #expect(RenderHistory.audioS(done) == 150)
        #expect(RenderHistory.issueText(done) == "3 paragraphs failed the check")
        #expect(RenderHistory.issueText(Self.job("x", status: .done)) == nil)
        // "No problems" only when the speech check ran.
        #expect(RenderHistory.wasChecked(done) == false)
        let checked = Self.job("c", status: .done, chapters: [ChapterProgress(sectionId: "s1", title: "1", status: .done, progress: 1,
                                                                                durationS: 9, units: 30, wer: 0.02)])
        #expect(RenderHistory.wasChecked(checked))
    }
}
