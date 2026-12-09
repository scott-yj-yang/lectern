import Foundation

// The Library page (render queue round): each book's status, search, filter and sort, and what
// "Add to Render Queue" sends. Pure, so it can be tested; `LibraryView` shows it.

/// Where a book is, as the Library's status chip says it.
public enum LibraryStatus: Equatable, Sendable {
    /// A render of it is under way (or stopped by a pause: Zotero, you, "Pause Queue").
    case rendering(progress: Double, paused: Bool)
    case inQueue(position: Int?)
    /// Chapters whose last render failed or had paragraphs fail the speech check.
    case attention(chapters: Int)
    case done
    case partlyRendered(rendered: Int, of: Int)
    case tuning
    case notStarted

    public static func of(_ book: Book, jobs: [JobSummary], queue: RenderQueue?, hasTakes: Bool) -> LibraryStatus {
        let renders = jobs.filter { $0.kind == .render && $0.bookId == book.id && $0.status.isActive }
        if let running = renders.first(where: { $0.status == .running }) {
            return .rendering(progress: running.progress, paused: false)
        }
        // Started, then stopped: paused for Zotero or by you, waiting, or held with the queue.
        if let stopped = renders.first(where: { $0.status == .paused || $0.status == .waiting
                                                 || ($0.pauseReason == .held && $0.progress > 0) }) {
            return .rendering(progress: stopped.progress, paused: true)
        }
        if !renders.isEmpty {
            let ids = Set(renders.map(\.id))
            return .inQueue(position: queue?.jobs.filter { ids.contains($0.id) && $0.position > 0 }.map(\.position).min())
        }
        let attention = book.sections.filter { ChapterState($0).needsAttention }.count
        if attention > 0 { return .attention(chapters: attention) }
        let included = book.includedSections.count
        if included > 0 && book.renderedCount == included { return .done }
        if included == 0 && book.status == .done { return .done }
        if book.renderedCount > 0 { return .partlyRendered(rendered: book.renderedCount, of: included) }
        if book.status == .tuning || hasTakes { return .tuning }
        return .notStarted
    }

    public var title: String {
        switch self {
        case .rendering(let p, let paused): return "\(paused ? "Paused" : "Rendering") \(Format.percent(p))"
        case .inQueue(let position): return position.map { "In queue #\($0)" } ?? "In queue"
        case .attention(let n): return "Needs attention (\(n) chapter\(n == 1 ? "" : "s"))"
        case .done: return "Done"
        case .partlyRendered: return "Partly rendered"
        case .tuning: return "Tuning"
        case .notStarted: return "Not started"
        }
    }

    /// For the sidebar and Home's cards; nil when there is nothing to say (not started).
    public var shortTitle: String? {
        switch self {
        case .attention: return "Needs attention"
        case .partlyRendered(let done, let of): return "\(done) of \(of) rendered"
        case .notStarted: return nil
        default: return title
        }
    }

    /// Sort by status: what is happening first, finished books last.
    public var rank: Int {
        switch self {
        case .rendering: return 0
        case .inQueue: return 1
        case .attention: return 2
        case .partlyRendered: return 3
        case .tuning: return 4
        case .notStarted: return 5
        case .done: return 6
        }
    }
}

public enum LibraryFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All Books"
    case active = "Rendering or Queued"
    case attention = "Needs Attention"
    case partly = "Partly Rendered"
    case tuning = "Tuning"
    case notStarted = "Not Started"
    case done = "Done"
    public var id: String { rawValue }

    public func includes(_ status: LibraryStatus) -> Bool {
        switch (self, status) {
        case (.all, _): return true
        case (.active, .rendering), (.active, .inQueue): return true
        case (.attention, .attention), (.partly, .partlyRendered), (.tuning, .tuning),
             (.notStarted, .notStarted), (.done, .done): return true
        default: return false
        }
    }
}

public enum LibrarySort: String, CaseIterable, Identifiable, Sendable {
    case recent = "Recent", title = "Title", status = "Status"
    public var id: String { rawValue }
}

/// One row of the Library table.
public struct LibraryRow: Identifiable, Sendable, Equatable {
    public var book: Book
    public var status: LibraryStatus
    public var lastActivity: Double
    public var id: String { book.id }

    public var includedCount: Int { book.includedSections.count }
    public var renderedCount: Int { book.renderedCount }
    /// Length of the chapter files there are.
    public var renderedAudioS: Double { book.sections.compactMap { $0.rendered?.durationS }.reduce(0, +) }
    /// Estimated length of the included chapters.
    public var estimatedAudioS: Double {
        let sum = book.includedSections.reduce(0) { $0 + $1.estimatedAudioS }
        return sum > 0 ? sum : book.estAudioS
    }
}

public enum LibraryModel {
    public static func rows(books: [Book], jobs: [JobSummary], queue: RenderQueue?, takes: [String: [Take]],
                            search: String, filter: LibraryFilter, sort: LibrarySort) -> [LibraryRow] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = books.compactMap { book -> LibraryRow? in
            if !q.isEmpty, book.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) == nil,
               book.author.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) == nil { return nil }
            let status = LibraryStatus.of(book, jobs: jobs, queue: queue, hasTakes: !(takes[book.id] ?? []).isEmpty)
            guard filter.includes(status) else { return nil }
            let last = book.updatedAt ?? HomeModel.lastActivity(of: book, takes: takes, jobs: jobs)
            return LibraryRow(book: book, status: status, lastActivity: last)
        }
        func byTitle(_ a: LibraryRow, _ b: LibraryRow) -> Bool {
            a.book.title.localizedStandardCompare(b.book.title) == .orderedAscending
        }
        switch sort {
        case .recent:
            return rows.sorted { $0.lastActivity != $1.lastActivity ? $0.lastActivity > $1.lastActivity : byTitle($0, $1) }
        case .title:
            return rows.sorted(by: byTitle)
        case .status:
            return rows.sorted { a, b in
                if a.status.rank != b.status.rank { return a.status.rank < b.status.rank }
                if case .inQueue(let pa) = a.status, case .inQueue(let pb) = b.status, pa != pb {
                    return (pa ?? Int.max) < (pb ?? Int.max)
                }
                return a.lastActivity > b.lastActivity
            }
        }
    }
}

// MARK: - Add to Render Queue

public enum QueueScope: String, CaseIterable, Identifiable, Sendable {
    case notRendered = "Not yet rendered chapters"
    case allIncluded = "All included chapters"
    public var id: String { rawValue }
}

public enum LibraryQueuePlan {
    /// The sections a render of this book sends: included, not in an unfinished render, and
    /// (for "not yet rendered") without a chapter file.
    public static func sections(for book: Book, scope: QueueScope) -> [String] {
        switch scope {
        case .notRendered: return ChapterPickerModel(book: book).toDoIDs
        case .allIncluded:
            return book.sections.filter { $0.include && !ChapterState($0).isLocked }.map(\.id)
        }
    }

    /// Finished starred takes, newest first.
    public static func starredTakes(_ takes: [Take]) -> [Take] {
        takes.filter { $0.favorite && $0.isPlayable }.sorted { ($0.createdAt, $0.number) > ($1.createdAt, $1.number) }
    }

    /// The style a book renders with by default: its newest starred take.
    public static func defaultTake(_ takes: [Take]) -> Take? { starredTakes(takes).first }
}
