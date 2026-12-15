import Foundation
import Testing
@testable import LecternKit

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

    static func item(_ key: String, _ title: String, status: ReadingStatus? = nil, tags: [String] = [], auto: Bool = false,
                     book: Bool = false, author: String? = nil, firstSeen: Double? = nil, opened: Double? = nil) -> LibraryItem {
        LibraryItem(key: key, kind: book ? "book" : "discovered", title: title, author: author, status: status, tags: tags,
                    autoDiscovered: auto || !book, firstSeen: book ? nil : firstSeen, lastOpenedAt: opened)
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
            LibraryModel.rows(items: [], books: Self.books, jobs: Self.jobs, queue: nil, takes: [:], query: LibraryQuery(sort: sort)).map(\.id)
        }
        #expect(ids(.recent) == ["b1", "b2", "b4", "b3"])  // b3 falls back to when it was added
        #expect(ids(.title) == ["b2", "b4", "b1", "b3"])  // "The" is not skipped; plain title order
        #expect(ids(.status) == ["b1", "b2", "b4", "b3"])  // rendering, queued, not started, done
    }

    @Test func rowsFilterAndSearch() {
        func ids(_ filter: LibraryFilter, _ search: String = "") -> [String] {
            LibraryModel.rows(items: [], books: Self.books, jobs: Self.jobs, queue: nil, takes: [:],
                              query: LibraryQuery(search: search, render: filter, sort: .title)).map(\.id)
        }
        #expect(ids(.active) == ["b2", "b1"])
        #expect(ids(.done) == ["b3"])
        #expect(ids(.notStarted) == ["b4"])
        #expect(ids(.all, "alaska") == ["b3"])
        #expect(ids(.all, "bade") == ["b4"])  // author, diacritics ignored
        #expect(ids(.done, "yosemite").isEmpty)
    }

    @Test func rowFacts() {
        let row = LibraryModel.rows(items: [], books: Self.books, jobs: [], queue: nil, takes: [:], query: LibraryQuery(sort: .title))
            .first { $0.id == "b1" }!
        #expect(row.renderedCount == 1)
        #expect(row.includedCount == 2)
        #expect(row.renderedAudioS == 400)
        #expect(row.estimatedAudioS == 780)
        #expect(row.lastActivity == 500)
    }

    // MARK: Reading status, tags, source (Apple Books discovery)

    @Test func filtersByStatusTagsAndSource() {
        let items = [Self.item("d_1", "Snow", status: .toRead, tags: ["Winter"], auto: true),
                     Self.item("b_1", "Rain", status: .finished, tags: ["winter", "Gift"], auto: false, book: true),
                     Self.item("b_2", "Sun", status: nil, tags: [], auto: true, book: true)]
        func keys(_ q: LibraryQuery) -> [String] {
            LibraryModel.rows(items: items, books: [], jobs: [], queue: nil, takes: [:], query: q).map(\.id).sorted()
        }
        #expect(keys(LibraryQuery(reading: .toRead)) == ["d_1"])
        #expect(keys(LibraryQuery(reading: .noStatus)) == ["b_2"])
        #expect(keys(LibraryQuery(tags: ["Winter"])) == ["b_1", "d_1"])
        #expect(keys(LibraryQuery(tags: ["Winter", "gift"])) == ["b_1"])
        #expect(keys(LibraryQuery(tags: [LibraryModel.autoDiscoveredTag])) == ["b_2", "d_1"])
        #expect(keys(LibraryQuery(source: .imported)) == ["b_1"])
        #expect(keys(LibraryQuery(source: .appleBooks)) == ["b_2", "d_1"])
        #expect(keys(LibraryQuery(render: .done)).allSatisfy { $0.hasPrefix("b_") })
        #expect(keys(LibraryQuery(search: "sno")) == ["d_1"])
    }

    @Test func listedItemsAndBooksShareOneList() {
        // A book the library list doesn't know yet (just imported) still shows, as a book.
        let items = [Self.item("d_9", "Listed", firstSeen: 400), Self.item("b1", "The Yosemite", status: .reading, book: true)]
        let rows = LibraryModel.rows(items: items, books: Self.books, jobs: [], queue: nil, takes: [:], query: LibraryQuery())
        #expect(rows.map(\.id) == ["b1", "d_9", "b2", "b4", "b3"])   // recently added: listed by first seen, books by activity
        #expect(rows.first?.book?.id == "b1" && rows.first?.item.status == .reading && rows.first?.status != nil)
        let listed = rows[1]
        #expect(listed.book == nil && listed.status == nil && listed.item.isListed)
        #expect(LibraryModel.rows(items: items, books: Self.books, jobs: [], queue: nil, takes: [:],
                                  query: LibraryQuery(render: .notStarted)).map(\.id) == ["b2", "b4"])   // render filters leave listed out
    }

    @Test func sortsByAuthorAndRecentlyOpened() {
        let items = [Self.item("d_1", "Snow", author: "Zed", opened: 100),
                     Self.item("b_1", "Rain", book: true, author: "Abe"),
                     Self.item("b_2", "Sun", book: true, author: nil, opened: 300),
                     Self.item("d_2", "Apple", author: "abe")]
        func keys(_ sort: LibrarySort) -> [String] {
            LibraryModel.rows(items: items, books: [], jobs: [], queue: nil, takes: [:], query: LibraryQuery(sort: sort)).map(\.id)
        }
        #expect(keys(.author) == ["d_2", "b_1", "d_1", "b_2"])   // by author then title; no author last
        #expect(keys(.opened) == ["b_2", "d_1", "d_2", "b_1"])   // newest first; never opened last, by title
        #expect(keys(.title) == ["d_2", "b_1", "d_1", "b_2"])
    }

    @Test func groupsByStatusInReadingOrder() {
        let items = [Self.item("a", "A", status: .finished), Self.item("b", "B", status: .reading),
                     Self.item("c", "C"), Self.item("d", "D", status: .toRead), Self.item("e", "E", status: .reading)]
        let rows = LibraryModel.rows(items: items, books: [], jobs: [], queue: nil, takes: [:], query: LibraryQuery(sort: .title))
        let groups = LibraryModel.groups(rows)
        #expect(groups.map(\.status) == [.reading, .toRead, nil, .finished])   // no Abandoned: left out
        #expect(groups.map { $0.rows.map(\.id) } == [["b", "e"], ["d"], ["c"], ["a"]])
        #expect(LibraryModel.groupTitle(nil) == "No status" && LibraryModel.groupTitle(.toRead) == "To read")
    }

    @Test func sidebarHidesFinishedAndAbandonedUnlessBusy() {
        let books = [Self.book("b_1", "A"), Self.book("b_2", "B"), Self.book("b_3", "C")]
        let items = [Self.item("b_1", "A", status: .finished, book: true), Self.item("b_2", "B", status: .abandoned, book: true)]
        #expect(LibraryModel.sidebarBooks(books: books, items: items, busyBookIDs: ["b_2"]).map(\.id) == ["b_2", "b_3"])
        #expect(LibraryModel.sidebarBooks(books: books, items: [], busyBookIDs: []).map(\.id) == ["b_1", "b_2", "b_3"])
    }

    @Test func playbackMovesOnlyUnstartedBooksToReading() {
        #expect(LibraryModel.statusOnPlay(nil) == .reading)
        #expect(LibraryModel.statusOnPlay(.toRead) == .reading)
        #expect(LibraryModel.statusOnPlay(.finished) == nil && LibraryModel.statusOnPlay(.reading) == nil)
        #expect(LibraryModel.statusOnPlay(.abandoned) == nil)
    }

    @Test func menusShowWhatTheSelectionShares() {
        let items = [Self.item("a", "A", status: .reading, tags: ["Gift", "Later"]), Self.item("b", "B", status: .reading, tags: ["gift"])]
        #expect(LibraryModel.commonStatus(items) == .some(.reading))
        #expect(LibraryModel.commonStatus(items + [Self.item("c", "C")]) == .none)   // mixed: no checkmark
        #expect(LibraryModel.commonStatus([Self.item("c", "C")]) == .some(nil))      // all "No status"
        #expect(LibraryModel.tagState("GIFT", in: items) == .everyItem)
        #expect(LibraryModel.tagState("Later", in: items) == .someItems)
        #expect(LibraryModel.tagState("Other", in: items) == .noItem)
        #expect(LibraryModel.tagCounts(items) == ["Gift": 2, "Later": 1])          // the first spelling names it
    }

    @Test func filterTitlesUseTheFixedCopy() {
        #expect(ReadingFilter.allCases.map(\.title) == ["All", "To read", "Reading", "Finished", "Abandoned", "No status"])
        #expect(SourceFilter.allCases.map(\.title) == ["All", "Imported", "Apple Books", "Not imported"])
        #expect(LibraryModel.autoDiscoveredTag == "Auto-discovered")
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
