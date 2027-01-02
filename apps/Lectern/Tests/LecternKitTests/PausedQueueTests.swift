import Foundation
import Testing
@testable import LecternKit

/// Every render paused by you (Pause on each job, not "Pause Queue"): the Rendering page shows the
/// first one with its Resume button, offers Resume All instead of Pause Queue, and says so.
@Suite("Renders all paused by you")
@MainActor
struct PausedQueueTests {

    static let now = 1_796_724_000.0

    static func job(_ id: String, status: JobStatus = .queued, reason: PauseReason? = nil, kind: JobKind = .render,
                    created: Double = 0, pos: Double? = nil, progress: Double = 0) -> JobSummary {
        JobSummary(id: id, kind: kind, bookId: "b_\(id)", bookTitle: "Book \(id)", author: "A", status: status,
                   pauseReason: reason, phase: .narrate, phases: [:], progress: progress, createdAt: created, queuePos: pos)
    }

    static func queue(_ jobs: [JobSummary], held: Bool = false) -> RenderQueue {
        RenderQueue(held: held, secondsPerWord: 0.2, estFinishAt: nil,
                    jobs: jobs.enumerated().map { QueuedJob(job: $1, position: $0 + 1, words: 10_000) })
    }

    static var allPaused: RenderQueue {
        queue([job("y", status: .paused, reason: .user, progress: 0.56), job("w", status: .paused, reason: .user)])
    }

    @Test func theFirstPausedRenderShowsAsCurrent() {
        let q = Self.allPaused
        #expect(q.allPausedByUser)
        #expect(q.current?.id == "y")
        #expect(q.upNext.map(\.id) == ["w"])
        #expect(q.pausedByUser.map(\.id) == ["y", "w"])
        #expect(q.pinnedIDs.isEmpty)  // nothing is under way: both can still be reordered
    }

    @Test func oneRenderLeftToRunIsNotAllPaused() {
        let mixed = Self.queue([Self.job("p", status: .paused, reason: .user), Self.job("q")])
        #expect(!mixed.allPausedByUser)
        #expect(mixed.current?.id == "q")  // as before: the one that will run is current
        #expect(!RenderQueue().allPausedByUser)
        // Paused for Zotero is under way, not paused by you.
        #expect(!Self.queue([Self.job("z", status: .paused, reason: .zotero)]).allPausedByUser)
    }

    @Test func theQueueButtonOffersWhatWouldStartRenderingAgain() {
        #expect(Self.allPaused.control == .resumeAll)
        #expect(Self.queue([Self.job("a", status: .running), Self.job("b")]).control == .pauseQueue)
        #expect(Self.queue([Self.job("a", status: .queued, reason: .held)], held: true).control == .resumeQueue)
        // Held and paused by you: the queue first (Resume Queue alone would leave them paused, but
        // Resume All with the queue held would start nothing either).
        #expect(Self.queue([Self.job("p", status: .paused, reason: .user)], held: true).control == .resumeQueue)
        #expect(RenderQueue().control == nil)
    }

    @Test func theSummarySaysTheyAreAllPaused() {
        let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
        #expect(QueueText.summary(Self.allPaused, now: Date(timeIntervalSince1970: Self.now), calendar: utc,
                                  locale: Locale(identifier: "en_GB")) == "2 renders · all paused by you")
        let one = Self.queue([Self.job("y", status: .paused, reason: .user)])
        #expect(QueueText.summary(one, now: Date(timeIntervalSince1970: Self.now), calendar: utc,
                                  locale: Locale(identifier: "en_GB")) == "1 render · paused by you")
    }

    /// Resume All resumes the renders you paused, first in line first, and nothing else.
    @Test func resumeAllResumesEachPausedRenderInQueueOrder() async throws {
        let server = StubServer()
        for id in ["y", "w", "q"] { try await server.on("POST /studio/jobs/\(id)/resume", fixture: "job") }
        let client = APIClient(baseURL: URL(string: "http://127.0.0.1:8000")!, tokenURL: URL(fileURLWithPath: "/nonexistent"),
                               transport: { try await server.handle($0) })
        let state = AppState(client: client, readerMemory: ReaderMemory(defaults: nil))
        for j in [Self.job("w", status: .paused, reason: .user, created: 20, pos: 2),
                  Self.job("y", status: .paused, reason: .user, created: 10, pos: 1, progress: 0.56),
                  Self.job("q", status: .queued, created: 30, pos: 3),
                  Self.job("t", status: .paused, reason: .user, kind: .take, created: 40)] {
            state.jobs[j.id] = j
        }
        await state.resumeAll()
        let posts = await server.requests.filter { $0.httpMethod == "POST" }.compactMap { $0.url?.path }
        #expect(posts == ["/studio/jobs/y/resume", "/studio/jobs/w/resume"])
    }
}
