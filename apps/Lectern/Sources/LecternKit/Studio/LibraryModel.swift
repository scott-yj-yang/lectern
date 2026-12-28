import Foundation

// The Library page (render queue round; Apple Books discovery): each item's render and reading status, search,
// filters (reading status, tags, source, render status), sort and groups, what the sidebar lists, and what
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

/// The raw value is a stable key, the one the Library remembers (`library.sort`); `name` is the menu's text.
public enum LibrarySort: String, CaseIterable, Identifiable, Sendable {
    case recent, opened, title, author, status
    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .recent: return "Recently Added"
        case .opened: return "Recently Opened"
        case .title: return "Title"
        case .author: return "Author"
        case .status: return "Render Status"
        }
    }
}

/// The Library's reading-status filter.
public enum ReadingFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All", toRead = "To read", reading = "Reading", finished = "Finished", abandoned = "Abandoned"
    case noStatus = "No status"
    public var id: String { rawValue }
    public var title: String { rawValue }

    public func includes(_ status: ReadingStatus?) -> Bool {
        switch self {
        case .all: return true
        case .toRead: return status == .toRead
        case .reading: return status == .reading
        case .finished: return status == .finished
        case .abandoned: return status == .abandoned
        case .noStatus: return status == nil || status == .unknown
        }
    }
}

/// Where a library item came from: imported by hand, or found in Apple Books (auto-discovered); or only the Apple
/// Books titles not imported yet (listed: the "In Apple Books" collection, the grid's Apple Books shelf).
public enum SourceFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All", imported = "Imported", appleBooks = "Apple Books", listed = "Not imported"
    public var id: String { rawValue }
    public var title: String { rawValue }

    public func includes(_ item: LibraryItem) -> Bool {
        switch self {
        case .all: return true
        case .imported: return !item.autoDiscovered
        case .appleBooks: return item.autoDiscovered
        case .listed: return item.isListed
        }
    }
}

/// What the Library shows: search, the three filters, sort and grouping.
public struct LibraryQuery: Equatable, Sendable {
    public var search: String
    public var reading: ReadingFilter
    /// Tags an item must all carry (case-insensitive); `LibraryModel.autoDiscoveredTag` matches auto-discovered items.
    public var tags: Set<String>
    public var source: SourceFilter
    /// The render-status filter ("Show"); anything but All leaves listed (unopened) items out.
    public var render: LibraryFilter
    public var sort: LibrarySort
    public var grouped: Bool
    /// Only books stored for offline reading ("Downloaded"; shown when the app is remote).
    public var downloaded: Bool

    public init(search: String = "", reading: ReadingFilter = .all, tags: Set<String> = [], source: SourceFilter = .all,
                render: LibraryFilter = .all, sort: LibrarySort = .recent, grouped: Bool = false,
                downloaded: Bool = false) {
        self.search = search
        self.reading = reading
        self.tags = tags
        self.source = source
        self.render = render
        self.sort = sort
        self.grouped = grouped
        self.downloaded = downloaded
    }

    /// True when a filter (not the sort or grouping) hides something.
    public var isFiltered: Bool {
        !search.trimmingCharacters(in: .whitespaces).isEmpty || reading != .all || !tags.isEmpty || source != .all
            || render != .all || downloaded
    }

    /// Whether `row` passes the search (title or author) and the filters. Not `downloaded`: which books are stored
    /// is the caller's to say (`LibraryModel.rows`, `LibraryCollection.counts`).
    public func includes(_ row: LibraryRow) -> Bool {
        let item = row.item
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty, item.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) == nil,
           row.author.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) == nil { return false }
        guard reading.includes(item.status), source.includes(item) else { return false }
        if !tags.isEmpty {
            let carried = Set(item.tags.map { $0.lowercased() })
            for tag in tags.map({ $0.lowercased() }) {
                if tag == LibraryModel.autoDiscoveredTag.lowercased() ? !item.autoDiscovered : !carried.contains(tag) {
                    return false
                }
            }
        }
        if render != .all {
            guard let status = row.status, render.includes(status) else { return false }
        }
        return true
    }
}

/// One row of the Library table: a library item, with its book and render status when it is in the Studio.
public struct LibraryRow: Identifiable, Sendable, Equatable {
    public var item: LibraryItem
    public var book: Book?
    /// The render status (books only).
    public var status: LibraryStatus?
    public var lastActivity: Double
    public var id: String { item.key }

    public var title: String { book?.title ?? item.title }
    public var author: String { item.author ?? book?.author ?? "" }
    public var includedCount: Int { book?.includedSections.count ?? 0 }
    public var renderedCount: Int { book?.renderedCount ?? 0 }
    /// Length of the chapter files there are.
    public var renderedAudioS: Double { book?.sections.compactMap { $0.rendered?.durationS }.reduce(0, +) ?? 0 }
    /// Estimated length of the included chapters.
    public var estimatedAudioS: Double {
        guard let book else { return 0 }
        let sum = book.includedSections.reduce(0) { $0 + $1.estimatedAudioS }
        return sum > 0 ? sum : book.estAudioS
    }
}

extension LibraryItem {
    /// A book as a library item, for a book the library list doesn't carry yet (just imported, or an older service).
    public init(book: Book) {
        self.init(key: book.id, kind: "book", bookId: book.id, title: book.title, author: book.author,
                  hasCover: book.hasCover, coverUrl: book.hasCover ? "/studio/books/\(book.id)/cover" : nil,
                  addedAt: book.addedAt, renderStatus: book.status)
    }
}

public enum LibraryModel {
    /// The pseudo-tag for books found in Apple Books: shown and filterable, never stored or removable.
    public static let autoDiscoveredTag = "Auto-discovered"

    public static func rows(items: [LibraryItem], books: [Book], jobs: [JobSummary], queue: RenderQueue?,
                            takes: [String: [Take]], query: LibraryQuery, downloaded: Set<String>? = nil) -> [LibraryRow] {
        // The downloaded filter, or the offline library (the caller passes the stored keys): only those books.
        // Otherwise nil, and badges never hide a row.
        let stored: Set<String>? = query.downloaded ? (downloaded ?? []) : downloaded
        let booksByID = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let known = Set(items.compactMap { $0.isListed ? nil : ($0.bookId ?? $0.key) })
        let all = items + books.filter { !known.contains($0.id) }.map(LibraryItem.init(book:))
        let rows = all.compactMap { item -> LibraryRow? in
            if let stored, !stored.contains(item.key) { return nil }
            let book = item.isListed ? nil : booksByID[item.bookId ?? item.key]
            var status: LibraryStatus?
            var last = item.firstSeen ?? item.addedAt ?? 0
            if let book {
                status = LibraryStatus.of(book, jobs: jobs, queue: queue, hasTakes: !(takes[book.id] ?? []).isEmpty)
                last = book.updatedAt ?? HomeModel.lastActivity(of: book, takes: takes, jobs: jobs)
            }
            let row = LibraryRow(item: item, book: book, status: status, lastActivity: last)
            return query.includes(row) ? row : nil
        }
        return sorted(rows, by: query.sort)
    }

    static func sorted(_ rows: [LibraryRow], by sort: LibrarySort) -> [LibraryRow] {
        func byTitle(_ a: LibraryRow, _ b: LibraryRow) -> Bool {
            a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
        switch sort {
        case .recent:
            return rows.sorted { $0.lastActivity != $1.lastActivity ? $0.lastActivity > $1.lastActivity : byTitle($0, $1) }
        case .title:
            return rows.sorted(by: byTitle)
        case .author:
            return rows.sorted { a, b in
                switch (a.author.isEmpty, b.author.isEmpty) {
                case (false, true): return true
                case (true, false): return false
                default:
                    let order = a.author.localizedStandardCompare(b.author)
                    return order != .orderedSame ? order == .orderedAscending : byTitle(a, b)
                }
            }
        case .opened:
            return rows.sorted { a, b in
                switch (a.item.lastOpenedAt, b.item.lastOpenedAt) {
                case let (x?, y?) where x != y: return x > y
                case (.some, nil): return true
                case (nil, .some): return false
                default: return byTitle(a, b)
                }
            }
        case .status:
            return rows.sorted { a, b in
                let ra = a.status?.rank ?? 7, rb = b.status?.rank ?? 7   // listed items after every book
                if ra != rb { return ra < rb }
                if case .inQueue(let pa)? = a.status, case .inQueue(let pb)? = b.status, pa != pb {
                    return (pa ?? Int.max) < (pb ?? Int.max)
                }
                if a.status == nil { return byTitle(a, b) }
                return a.lastActivity > b.lastActivity
            }
        }
    }

    /// The reading-status groups, in reading order (Reading, To read, No status, Finished, Abandoned), each in the
    /// rows' order. Empty groups are left out.
    public static func groups(_ rows: [LibraryRow]) -> [(status: ReadingStatus?, rows: [LibraryRow])] {
        let order: [ReadingStatus?] = [.reading, .toRead, nil, .finished, .abandoned]
        return order.compactMap { status in
            let members = rows.filter { ($0.item.status == .unknown ? nil : $0.item.status) == status }
            return members.isEmpty ? nil : (status: status, rows: members)
        }
    }

    public static func groupTitle(_ status: ReadingStatus?) -> String {
        status.map(\.title) ?? ReadingFilter.noStatus.title
    }

    /// The sidebar's books: every book in the Studio except Finished and Abandoned ones, unless a render of it
    /// is running or queued. Listed (unopened) Apple Books books never fill the sidebar.
    public static func sidebarBooks(books: [Book], items: [LibraryItem], busyBookIDs: Set<String>) -> [Book] {
        var status: [String: ReadingStatus] = [:]
        for item in items where !item.isListed {
            if let s = item.status { status[item.bookId ?? item.key] = s }
        }
        return books.filter { book in
            busyBookIDs.contains(book.id) || !(status[book.id] == .finished || status[book.id] == .abandoned)
        }
    }

    /// How many of some items carry a tag (for a menu's checkmark).
    public enum TagState: Equatable, Sendable { case everyItem, someItems, noItem }

    public static func tagState(_ tag: String, in items: [LibraryItem]) -> TagState {
        let n = items.filter { $0.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } }.count
        return n == 0 ? .noItem : (n == items.count ? .everyItem : .someItems)
    }

    /// The status every one of `items` has (`.some(nil)`: all "No status"); `.none` when they differ.
    public static func commonStatus(_ items: [LibraryItem]) -> ReadingStatus?? {
        guard let first = items.first else { return .none }
        let status = first.status == .unknown ? nil : first.status
        return items.allSatisfy { ($0.status == .unknown ? nil : $0.status) == status } ? .some(status) : .none
    }

    /// Items per tag, case-insensitively; a tag is named by the first spelling met.
    public static func tagCounts(_ items: [LibraryItem]) -> [String: Int] {
        var names: [String: String] = [:]
        var counts: [String: Int] = [:]
        for item in items {
            for tag in item.tags {
                let name = names[tag.lowercased()] ?? tag
                names[tag.lowercased()] = name
                counts[name, default: 0] += 1
            }
        }
        return counts
    }

    /// The only automatic status change: playback starting in the Read tab moves an item with no status, or
    /// To read, to Reading. nil: leave it.
    public static func statusOnPlay(_ current: ReadingStatus?) -> ReadingStatus? {
        current == nil || current == .toRead ? .reading : nil
    }
}

// MARK: - Add to Render Queue

public enum QueueScope: String, CaseIterable, Identifiable, Sendable {
    case notRendered, allIncluded
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .notRendered: "Still to do"
        case .allIncluded: "Every chapter"
        }
    }

    public var help: String {
        switch self {
        case .notRendered: "The included chapters that have no file and are in no render yet"
        case .allIncluded: "Every chapter the Chapters tab includes, except those in a render already"
        }
    }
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
