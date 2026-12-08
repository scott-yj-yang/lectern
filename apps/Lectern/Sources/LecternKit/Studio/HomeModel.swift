import Foundation

// Home (round 2): the book to continue, the activity lists, and where a book opens. Pure, so
// it can be tested; `HomeView` shows it.

public enum HomeModel {
    /// The book you used last: the newest take, job or import of each book.
    public static func recentBook(books: [Book], takes: [String: [Take]], jobs: [JobSummary]) -> Book? {
        books.max { lastActivity(of: $0, takes: takes, jobs: jobs) < lastActivity(of: $1, takes: takes, jobs: jobs) }
    }

    public static func lastActivity(of book: Book, takes: [String: [Take]], jobs: [JobSummary]) -> Double {
        let takeTimes = (takes[book.id] ?? []).map(\.createdAt)
        let jobTimes = jobs.filter { $0.bookId == book.id }.map { max($0.createdAt, $0.finishedAt ?? 0, $0.startedAt ?? 0) }
        return ([book.addedAt] + takeTimes + jobTimes).max() ?? 0
    }

    /// The newest takes of every book.
    public static func recentTakes(_ takes: [String: [Take]], limit: Int = 4) -> [Take] {
        Array(takes.values.joined().sorted { ($0.createdAt, $0.number) > ($1.createdAt, $1.number) }.prefix(limit))
    }

    /// The newest renders (running or finished).
    public static func recentRenders(_ jobs: [JobSummary], limit: Int = 3) -> [JobSummary] {
        Array(jobs.filter { $0.kind == .render }.sorted { $0.createdAt > $1.createdAt }.prefix(limit))
    }
}

extension Book {
    /// Included sections with a rendered chapter file.
    public var renderedCount: Int { includedSections.filter { $0.rendered != nil }.count }

    public var renderedFraction: Double {
        let included = includedSections.count
        return included > 0 ? Double(renderedCount) / Double(included) : 0
    }

    /// Where a book opens from Home: Chapters while new, Tune while tuning, Render once rendering.
    public var suggestedTab: StudioTab {
        switch status {
        case .tuning: return .tune
        case .rendering, .done: return .render
        default: return .chapters
        }
    }

    /// The section the Chapters tab shows first: the first included chapter, else the first
    /// included section, else the first section.
    public var firstReadableSection: BookSection? {
        sections.first { $0.include && $0.kind == .chapter } ?? sections.first(where: \.include) ?? sections.first
    }
}
