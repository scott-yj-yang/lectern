import Foundation
import Testing
@testable import AcademicTTSKit

/// The Library page (render queue round): each book's status, search, filter and sort, and what
/// "Add to Render Queue" sends.
@Suite("Library")
struct LibraryModelTests {

    static func section(_ id: String, include: Bool = true, rendered: Bool = false, failedUnits: Int = 0,
                        state: SectionRenderState? = nil) -> BookSection {
        BookSection(id: id, index: Int(id.dropFirst())!, label: "Chapter \(id.dropFirst())", title: "T\(id)", kind: .chapter,
                    include: include, words: 1_000, estAudioS: 390,
                    rendered: rendered ? RenderedChapter(file: "/x/\(id).m4a", durationS: 400, finishedAt: 1, failedUnits: failedUnits) : nil,
                    renderState: state)
    }

    static func book(_ id: String, _ title: String, status: BookStatus = .new, sections: [BookSection] = [],
                     added: Double = 0, updated: Double? = nil, author: String = "John Muir") -> Book {
        Book(id: id, title: title, author: author, addedAt: added, status: status, sections: sections, updatedAt: updated)
    }

    static func job(_ id: String, book: String, status: JobStatus, reason: PauseReason? = nil, progress: Double = 0) -> JobSummary {
        JobSummary(id: id, kind: .render, bookId: book, bookTitle: nil, author: nil, status: status, pauseReason: reason,
                   phase: nil, phases: [:], progress: progress, createdAt: 0)
    }

    // MARK: Status

    @Test func everyBookGetsAStatus() {
        let three = [Self.section("s1"), Self.section("s2"), Self.section("s3")]
        let new = Self.book("n", "New")
        #expect(LibraryStatus.of(new, jobs: [], queue: nil, hasTakes: false) == .notStarted)
        #expect(LibraryStatus.of(new, jobs: [], queue: nil, hasTakes: true) == .tuning)
        #expect(LibraryStatus.of(Self.book("t", "T", status: .tuning), jobs: [], queue: nil, hasTakes: false) == .tuning)

        let partly = Self.book("p", "P", sections: [Self.section("s1", rendered: true), Self.section("s2")])
        #expect(LibraryStatus.of(partly, jobs: [], queue: nil, hasTakes: true) == .partlyRendered(rendered: 1, of: 2))

        let done = Self.book("d", "D", sections: [Self.section("s1", rendered: true), Self.section("s2", include: false)])
        #expect(LibraryStatus.of(done, jobs: [], queue: nil, hasTakes: false) == .done)

        let attention = Self.book("a", "A", sections: [
            Self.section("s1", rendered: true, failedUnits: 2), Self.section("s2", rendered: true),
            Self.section("s3", state: SectionRenderState(state: .failed, jobId: "j0", message: "boom"))])
        #expect(LibraryStatus.of(attention, jobs: [], queue: nil, hasTakes: false) == .attention(chapters: 2))

        let running = Self.book("r", "R", sections: three)
        let jobs = [Self.job("j1", book: "r", status: .running, progress: 0.41)]
        #expect(LibraryStatus.of(running, jobs: jobs, queue: nil, hasTakes: false) == .rendering(progress: 0.41, paused: false))
        let zotero = [Self.job("j1", book: "r", status: .paused, reason: .zotero, progress: 0.41)]
        #expect(LibraryStatus.of(running, jobs: zotero, queue: nil, hasTakes: false) == .rendering(progress: 0.41, paused: true))
    }

    @Test func queuedBooksShowTheirPlace() {
        let b = Self.book("q", "Q", sections: [Self.section("s1")])
        let queued = Self.job("j2", book: "q", status: .queued)
        let queue = RenderQueue(jobs: [QueuedJob(job: Self.job("j1", book: "other", status: .running), position: 1, words: 1),
                                       QueuedJob(job: queued, position: 2, words: 1)])
        #expect(LibraryStatus.of(b, jobs: [queued], queue: queue, hasTakes: false) == .inQueue(position: 2))
        #expect(LibraryStatus.of(b, jobs: [queued], queue: nil, hasTakes: false) == .inQueue(position: nil))
        // A render stopped by "Pause Queue" after it had started reads as paused.
        let held = Self.job("j2", book: "q", status: .queued, reason: .held, progress: 0.3)
        #expect(LibraryStatus.of(b, jobs: [held], queue: nil, hasTakes: false) == .rendering(progress: 0.3, paused: true))
        // The one under way wins over one queued behind it.
        let both = [queued, Self.job("j3", book: "q", status: .running, progress: 0.1)]
        #expect(LibraryStatus.of(b, jobs: both, queue: queue, hasTakes: false) == .rendering(progress: 0.1, paused: false))
    }

    @Test func statusTitles() {
        #expect(LibraryStatus.rendering(progress: 0.41, paused: false).title == "Rendering 41%")
        #expect(LibraryStatus.rendering(progress: 0.41, paused: true).title == "Paused 41%")
        #expect(LibraryStatus.inQueue(position: 2).title == "In queue #2")
        #expect(LibraryStatus.inQueue(position: nil).title == "In queue")
        #expect(LibraryStatus.attention(chapters: 1).title == "Needs attention (1 chapter)")
        #expect(LibraryStatus.attention(chapters: 3).title == "Needs attention (3 chapters)")
        #expect(LibraryStatus.done.title == "Done")
        #expect(LibraryStatus.partlyRendered(rendered: 1, of: 4).title == "Partly rendered")
        #expect(LibraryStatus.tuning.title == "Tuning")
        #expect(LibraryStatus.notStarted.title == "Not started")
    }

    /// The sidebar and Home cards say the same thing, shorter.
    @Test func shortTitles() {
        #expect(LibraryStatus.rendering(progress: 0.41, paused: false).shortTitle == "Rendering 41%")
        #expect(LibraryStatus.inQueue(position: 2).shortTitle == "In queue #2")
        #expect(LibraryStatus.attention(chapters: 3).shortTitle == "Needs attention")
        #expect(LibraryStatus.partlyRendered(rendered: 3, of: 7).shortTitle == "3 of 7 rendered")
        #expect(LibraryStatus.notStarted.shortTitle == nil)  // nothing to say
        #expect(LibraryStatus.done.shortTitle == "Done")
    }

    // MARK: Rows

    static let books = [
        book("b1", "The Yosemite", sections: [section("s1", rendered: true), section("s2")], added: 10, updated: 500),
        book("b2", "My First Summer in the Sierra", sections: [section("s1")], added: 20, updated: 300),
        book("b3", "Travels in Alaska", sections: [section("s1", rendered: true)], added: 5, updated: nil),
        book("b4", "Steep Trails", added: 30, updated: 100, author: "Edited by W. F. Badè"),
    ]

    static let jobs = [job("j1", book: "b1", status: .running, progress: 0.4), job("j2", book: "b2", status: .queued)]

    @Test func rowsSortByRecentTitleOrStatus() {
        func ids(_ sort: LibrarySort) -> [String] {
            LibraryModel.rows(books: Self.books, jobs: Self.jobs, queue: nil, takes: [:], search: "", filter: .all, sort: sort).map(\.id)
        }
        #expect(ids(.recent) == ["b1", "b2", "b4", "b3"])  // b3 falls back to when it was added
        #expect(ids(.title) == ["b2", "b4", "b1", "b3"])  // "The" is not skipped; plain title order
        #expect(ids(.status) == ["b1", "b2", "b4", "b3"])  // rendering, queued, not started, done
    }

    @Test func rowsFilterAndSearch() {
        func ids(_ filter: LibraryFilter, _ search: String = "") -> [String] {
            LibraryModel.rows(books: Self.books, jobs: Self.jobs, queue: nil, takes: [:], search: search, filter: filter, sort: .title).map(\.id)
        }
        #expect(ids(.active) == ["b2", "b1"])
        #expect(ids(.done) == ["b3"])
        #expect(ids(.notStarted) == ["b4"])
        #expect(ids(.all, "alaska") == ["b3"])
        #expect(ids(.all, "bade") == ["b4"])  // author, diacritics ignored
        #expect(ids(.done, "yosemite").isEmpty)
    }

    @Test func rowFacts() {
        let row = LibraryModel.rows(books: Self.books, jobs: [], queue: nil, takes: [:], search: "", filter: .all, sort: .title)
            .first { $0.id == "b1" }!
        #expect(row.renderedCount == 1)
        #expect(row.includedCount == 2)
        #expect(row.renderedAudioS == 400)
        #expect(row.estimatedAudioS == 780)
        #expect(row.lastActivity == 500)
    }

    // MARK: Add to Render Queue

    @Test func queueingSendsTheChaptersStillToDo() {
        let b = Self.book("b", "B", sections: [
            Self.section("s1", rendered: true), Self.section("s2"), Self.section("s3", include: false),
            Self.section("s4", state: SectionRenderState(state: .queued, jobId: "j", position: 2)),
            Self.section("s5", rendered: true, failedUnits: 1), Self.section("s6")])
        #expect(LibraryQueuePlan.sections(for: b, scope: .notRendered) == ["s2", "s6"])
        #expect(LibraryQueuePlan.sections(for: b, scope: .allIncluded) == ["s1", "s2", "s5", "s6"])
    }

    @Test func styleComesFromTheNewestStarredTake() {
        let passage = Passage(sectionId: "s1", start: 0, end: 1, title: "Ch. 1", words: 10)
        func take(_ n: Int, favorite: Bool, created: Double, status: String = "done") -> Take {
            Take(id: "t\(n)", bookId: "b", number: n, createdAt: created, status: status, favorite: favorite,
                 settings: .defaults(), passage: passage, durationS: 9, audioUrl: status == "done" ? "/a" : nil, segments: [], checks: nil)
        }
        let takes = [take(1, favorite: true, created: 10), take(2, favorite: false, created: 50), take(3, favorite: true, created: 30),
                     take(4, favorite: true, created: 60, status: "failed")]
        #expect(LibraryQueuePlan.starredTakes(takes).map(\.id) == ["t3", "t1"])
        #expect(LibraryQueuePlan.defaultTake(takes)?.id == "t3")
        #expect(LibraryQueuePlan.defaultTake([take(2, favorite: false, created: 50)]) == nil)
    }
}
