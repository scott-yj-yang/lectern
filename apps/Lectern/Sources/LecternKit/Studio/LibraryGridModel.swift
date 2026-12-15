import Foundation

// The Library's cover grid: which collection maps to which query, how rows split into the two shelves, what a
// cover's badges say, how clicks select, and the view settings that are remembered. Pure, so it can be tested;
// `LibraryGrid`, `LibraryView` and `LibrarySidebar` show it.

/// A sidebar collection: a preset of the Library's filters.
public enum LibraryCollection: Hashable, Identifiable, Sendable {
    case all, toRead, reading, finished, inQueue, needsAttention, done, appleBooks, downloaded
    case tag(String)

    public var id: String {
        if case .tag(let t) = self { return "tag:\(t)" }
        return title
    }

    public var title: String {
        switch self {
        case .all: return "All Books"
        case .toRead: return "To Read"
        case .reading: return "Reading"
        case .finished: return "Finished"
        case .inQueue: return "In the Queue"
        case .needsAttention: return "Needs Attention"
        case .done: return "Done"
        case .appleBooks: return "In Apple Books"
        case .downloaded: return "Downloaded"
        case .tag(let t): return t
        }
    }

    public var systemImage: String {
        switch self {
        case .all: return "books.vertical"
        case .toRead: return "bookmark"
        case .reading: return "book"
        case .finished: return "checkmark.circle"
        case .inQueue: return "list.number"
        case .needsAttention: return "exclamationmark.triangle"
        case .done: return "headphones"   // not Rendering's waveform: both show in the sidebar
        case .appleBooks: return "apple.logo"
        case .downloaded: return "arrow.down.circle"
        case .tag: return "tag"
        }
    }

    /// The query this collection shows: `base`'s search and sort, and this collection's filters (any other
    /// filter in `base` is cleared, so a collection is always one preset).
    public func query(base: LibraryQuery) -> LibraryQuery {
        var q = LibraryQuery(search: base.search, sort: base.sort, grouped: base.grouped)
        switch self {
        case .all: break
        case .toRead: q.reading = .toRead
        case .reading: q.reading = .reading
        case .finished: q.reading = .finished
        case .inQueue: q.render = .active
        case .needsAttention: q.render = .attention
        case .done: q.render = .done
        case .appleBooks: q.source = .listed
        case .downloaded: q.downloaded = true
        case .tag(let t): q.tags = [t]
        }
        return q
    }

    /// The header's count after the collection's name: how many show ("12"), and of how many while a search narrows
    /// the collection ("3 of 12").
    public static func countText(shown: Int, total: Int) -> String {
        shown == total ? "\(total)" : "\(shown) of \(total)"
    }

    /// The Library's empty page in this collection: nothing in it, or nothing it holds matches `search`. The header
    /// above names the collection, so the words don't (a name like "In Apple Books" doesn't fit in a sentence).
    public func emptyText(search: String) -> (title: String, detail: String?) {
        let search = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if search.isEmpty { return ("Nothing in this collection", nil) }
        return ("No books match", self == .all ? "No title or author matches “\(search)”."
                                               : "Nothing in this collection matches “\(search)”.")
    }

    /// The sidebar's collections: the fixed ones, "Downloaded" when remote, then one per tag. Offline the render states
    /// are the Studio's of before (no cover shows one), so "In the Queue", "Needs Attention" and "Done" leave.
    public static func list(tags: [String], remote: Bool, offline: Bool = false) -> [LibraryCollection] {
        var fixed: [LibraryCollection] = [.all, .toRead, .reading, .finished, .inQueue, .needsAttention, .done, .appleBooks]
        if offline { fixed.removeAll { [.inQueue, .needsAttention, .done].contains($0) } }
        return fixed + (remote ? [.downloaded] : []) + tags.map { .tag($0) }
    }

    /// One of the owner's tags (the sidebar's "Tags" section), not a fixed collection.
    public var isTag: Bool {
        if case .tag = self { return true }
        return false
    }

    /// How many items each of `collections` holds: the rows its query (`query(base:)`) lets through, so a count is what
    /// the Library lists for that collection. `rows`: everything the Library has before a filter (offline, only the
    /// stored books); `downloaded`: the keys of the books stored for offline (the "Downloaded" collection).
    public static func counts(of collections: [LibraryCollection], rows: [LibraryRow], query base: LibraryQuery,
                              downloaded: Set<String> = []) -> [LibraryCollection: Int] {
        var counts: [LibraryCollection: Int] = [:]
        for collection in collections where counts[collection] == nil {
            let query = collection.query(base: base)
            counts[collection] = rows.filter { query.includes($0) && (!query.downloaded || downloaded.contains($0.id)) }.count
        }
        return counts
    }
}

/// The grid's two shelves: Studio books, then Apple Books titles that have not been opened yet.
public struct LibraryShelves: Equatable {
    public static let studioTitle = "In the Studio"
    public static let appleBooksTitle = "In Apple Books"

    public var studio: [LibraryRow]
    public var appleBooks: [LibraryRow]

    public init(studio: [LibraryRow], appleBooks: [LibraryRow]) {
        self.studio = studio
        self.appleBooks = appleBooks
    }

    /// A listed item goes to the Apple Books shelf; both shelves keep the rows' order.
    public static func split(_ rows: [LibraryRow]) -> LibraryShelves {
        LibraryShelves(studio: rows.filter { !$0.item.isListed }, appleBooks: rows.filter { $0.item.isListed })
    }

    /// Display order: the Studio shelf, then the Apple Books shelf.
    public var ordered: [LibraryRow] { studio + appleBooks }

    /// Whether the Apple Books shelf shows collapsed, given the remembered choice: never while the Studio shelf is empty
    /// ("In Apple Books", a tag of listed titles, a search), where it would leave a header and nothing else.
    public func isAppleBooksCollapsed(_ remembered: Bool) -> Bool { remembered && !studio.isEmpty }

    /// The cards shown, in display order: a collapsed Apple Books shelf shows none (and so is out of a ⇧-click range).
    public func visible(appleBooksCollapsed: Bool) -> [LibraryRow] {
        isAppleBooksCollapsed(appleBooksCollapsed) ? studio : ordered
    }

    /// A shelf's rows on screen: its cards in order, `columns` to a row (below 1 counts as 1), the last row shorter.
    public static func rows<Card>(_ shelf: [Card], columns: Int) -> [[Card]] {
        let columns = max(1, columns)
        return stride(from: 0, to: shelf.count, by: columns).map { Array(shelf[$0..<min($0 + columns, shelf.count)]) }
    }

    /// The shelves shown, in display order, each with its cards (each starts a row of the grid): a shelf with none, or
    /// the collapsed Apple Books shelf, is left out.
    public func visibleShelves(appleBooksCollapsed: Bool) -> [[LibraryRow]] {
        [studio, isAppleBooksCollapsed(appleBooksCollapsed) ? [] : appleBooks].filter { !$0.isEmpty }
    }
}

/// What a cover card shows over the cover and says to VoiceOver.
public struct CoverBadges: Equatable {
    /// "41%", "#2", "5/17"; nil for not started (and for a listed item).
    public var render: String?
    public var renderSymbol: String?
    /// nil for no status or `.unknown`.
    public var reading: ReadingStatus?
    /// "In iCloud", "Protected", ... for a listed item; nil when available or unknown.
    public var availability: String?
    public var download: DownloadBadge?
    public var accessibilityLabel: String

    /// `showsRenderState` false: offline, where the render states are the Studio's of before (the table drops its
    /// Status column too).
    public static func of(_ row: LibraryRow, download: DownloadBadge?, showsRenderState: Bool = true) -> CoverBadges {
        var text: String?
        var symbol: String?
        // What VoiceOver says for the render state: the status title alone (the badge's short words would repeat it),
        // with the counts for a partly rendered book.
        let status = showsRenderState ? row.status : nil
        var spoken = status?.title
        switch status {
        case .rendering(let progress, let paused)?:
            text = Format.percent(progress)
            symbol = paused ? "pause.circle.fill" : "waveform.circle.fill"
        case .inQueue(let position)?:
            text = position.map { "#\($0)" } ?? "Queued"
            symbol = "list.number"
        case .attention?:
            text = "Attention"
            symbol = "exclamationmark.triangle.fill"
        case .done?:
            text = "Done"
            symbol = "checkmark.circle.fill"
        case .partlyRendered(let rendered, let of)?:
            text = "\(rendered)/\(of)"
            symbol = "waveform.circle"
            spoken = "Partly rendered, \(rendered) of \(of) chapters"
        case .tuning?:
            text = "Tuning"
            symbol = "slider.horizontal.3"
        case .notStarted?, nil:
            spoken = nil
        }
        let reading = row.item.status.flatMap { $0 == .unknown ? nil : $0 }
        let availability = row.item.isListed ? row.item.availability?.note : nil

        var parts = [row.title]
        if !row.author.isEmpty { parts.append(row.author) }
        if let spoken { parts.append(spoken) }
        if let reading { parts.append(reading.title) }
        if let availability { parts.append(availability) }
        if let download { parts.append(download.title) }
        return CoverBadges(render: text, renderSymbol: symbol, reading: reading, availability: availability,
                           download: download, accessibilityLabel: parts.joined(separator: ", "))
    }
}

public struct ClickModifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let command = ClickModifiers(rawValue: 1)
    public static let shift = ClickModifiers(rawValue: 2)
}

/// Click selection over the cards in display order.
public enum LibraryGridSelection {
    /// A plain click selects only `key`; ⌘ toggles it; ⇧ selects the range from the anchor to `key` in `order`
    /// (either direction, anchor kept) and ⌘⇧ adds that range to the selection, like Finder. ⇧ with no anchor, or
    /// one that is not in `order`, acts as a plain click (⌘⇧: adds `key`). The second click of a double-click
    /// (`clickCount` 2 or more) changes nothing: the double-click opens the book, and a ⌘-double-click doesn't toggle
    /// the card back out.
    public static func click(_ key: String, modifiers: ClickModifiers, clickCount: Int = 1, current: Set<String>,
                             anchor: String?, order: [String]) -> (selection: Set<String>, anchor: String?) {
        if clickCount > 1 { return (current, anchor) }
        if modifiers.contains(.shift) {
            let kept = modifiers.contains(.command) ? current : []
            if let anchor, let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: key) {
                return (kept.union(order[min(a, b)...max(a, b)]), anchor)
            }
            return (kept.union([key]), key)
        }
        if modifiers.contains(.command) {
            var selection = current
            if !selection.insert(key).inserted { selection.remove(key) }
            return (selection, key)
        }
        return ([key], key)
    }

    /// The selection once what shows changes (another collection or search, the other view, the Apple Books shelf
    /// collapsed): keys no longer shown leave it, so no action reaches a hidden book.
    public static func pruned(_ selection: Set<String>, shown: [LibraryRow]) -> Set<String> {
        selection.intersection(shown.map(\.id))
    }

    /// What a right-click acts on, in display order: the selection when the clicked card is in it (cards not shown
    /// left out), else the clicked card alone.
    public static func menuKeys(clicked key: String, selection: Set<String>, order: [String]) -> [String] {
        selection.contains(key) ? order.filter(selection.contains) : [key]
    }

    // MARK: Keyboard

    /// The card an arrow key moves to from `key`, as the cards are laid out: `shelves` are the cards shown, shelf by
    /// shelf in display order, each shelf in rows of `columns` from its first card. Left and right step through the
    /// display order (to the row before or after, and across shelves); up and down keep the column one row up or down
    /// (into the other shelf too), or take the last card of a shorter row. Nil when no card lies that way, or `key`
    /// isn't shown. `columns` below 1 counts as 1.
    public static func neighbor(of key: String, _ move: GridMove, shelves: [[String]], columns: Int) -> String? {
        let rows = shelves.flatMap { LibraryShelves.rows($0, columns: columns) }
        guard let r = rows.firstIndex(where: { $0.contains(key) }), let c = rows[r].firstIndex(of: key) else { return nil }
        switch move {
        case .left: return c > 0 ? rows[r][c - 1] : (r > 0 ? rows[r - 1].last : nil)
        case .right: return c + 1 < rows[r].count ? rows[r][c + 1] : (r + 1 < rows.count ? rows[r + 1].first : nil)
        case .up: return r > 0 ? rows[r - 1][min(c, rows[r - 1].count - 1)] : nil
        case .down: return r + 1 < rows.count ? rows[r + 1][min(c, rows[r + 1].count - 1)] : nil
        }
    }

    /// An arrow key over the cards (`neighbor`), from `cursor` (the card moved to or clicked last) while it is selected,
    /// else from the selection's last card shown going right or down, its first going left or up; with nothing
    /// selected, the first card. Plain, it selects the card it moves to, alone (at an edge, the card it starts from);
    /// with ⇧ (`extending`) it selects from the anchor to that card in display order, like ⇧-click, and keeps the
    /// anchor (one not shown: the card it starts from). Nil with no cards shown.
    public static func move(_ move: GridMove, extending: Bool, current: Set<String>, anchor: String?, cursor: String?,
                            shelves: [[String]], columns: Int) -> (selection: Set<String>, anchor: String?, cursor: String?)? {
        let order = shelves.flatMap { $0 }
        guard let first = order.first else { return nil }
        let selected = order.filter(current.contains)
        let from: String?
        if let cursor, current.contains(cursor), order.contains(cursor) {
            from = cursor
        } else {
            from = move == .left || move == .up ? selected.first : selected.last
        }
        guard let from else { return ([first], first, first) }
        let to = neighbor(of: from, move, shelves: shelves, columns: columns) ?? from
        guard extending else { return ([to], to, to) }
        let start = anchor.flatMap { order.contains($0) ? $0 : nil } ?? from
        guard let a = order.firstIndex(of: start), let b = order.firstIndex(of: to) else { return ([to], to, to) }
        return (Set(order[min(a, b)...max(a, b)]), start, to)
    }

    /// ⌘A: every card shown, anchored at the first and moving from the last (so ⇧-arrows shrink it from the end).
    public static func selectAll(_ order: [String]) -> (selection: Set<String>, anchor: String?, cursor: String?) {
        (Set(order), order.first, order.last)
    }

    /// The card Return opens: the one card shown that is selected, when exactly one is.
    public static func single(_ selection: Set<String>, order: [String]) -> String? {
        let selected = order.filter(selection.contains)
        return selected.count == 1 ? selected[0] : nil
    }
}

/// An arrow key, in the grid.
public enum GridMove: Sendable {
    case left, right, up, down
}

public enum LibraryViewMode: String, Sendable {
    case grid, list
}

/// What the Library remembers between launches.
public struct LibraryViewSettings: Equatable {
    public static let coverWidthRange: ClosedRange<Double> = 110...220
    public static let defaultCoverWidth = 150.0

    public var mode: LibraryViewMode
    public var sort: LibrarySort
    public var coverWidth: Double { didSet { coverWidth = Self.clamped(coverWidth) } }
    public var appleShelfCollapsed: Bool

    public init(mode: LibraryViewMode = .grid, sort: LibrarySort = .recent, coverWidth: Double = defaultCoverWidth,
                appleShelfCollapsed: Bool = false) {
        self.mode = mode
        self.sort = sort
        self.coverWidth = Self.clamped(coverWidth)
        self.appleShelfCollapsed = appleShelfCollapsed
    }

    /// What shows of `rows`: every row in the list; in the grid both shelves in display order, or the Studio shelf
    /// alone while the Apple Books shelf is collapsed (`LibraryShelves.isAppleBooksCollapsed`).
    public func shown(_ rows: [LibraryRow]) -> [LibraryRow] {
        mode == .list ? rows : LibraryShelves.split(rows).visible(appleBooksCollapsed: appleShelfCollapsed)
    }

    /// How many covers a row of the grid holds in `width` points with `spacing` between them: as many as fit, at least
    /// one (the grid is laid out with this count, so the arrow keys' rows are the ones on screen). Nil before the grid
    /// has a width.
    public func columns(fitting width: Double, spacing: Double) -> Int? {
        guard width.isFinite, width > 0 else { return nil }
        return max(1, Int(((width + spacing) / (coverWidth + spacing)).rounded(.down)))
    }

    private static func clamped(_ width: Double) -> Double {
        guard width.isFinite else { return defaultCoverWidth }
        return min(coverWidthRange.upperBound, max(coverWidthRange.lowerBound, width))
    }

    private enum Key {
        static let view = "library.view", sort = "library.sort", coverWidth = "library.coverWidth"
        static let collapsed = "library.appleShelfCollapsed"
    }

    /// A missing or corrupt value falls back to its default.
    public static func load(_ defaults: UserDefaults?) -> LibraryViewSettings {
        guard let defaults else { return LibraryViewSettings() }
        return LibraryViewSettings(
            mode: defaults.string(forKey: Key.view).flatMap(LibraryViewMode.init(rawValue:)) ?? .grid,
            sort: defaults.string(forKey: Key.sort).flatMap(LibrarySort.init(rawValue:)) ?? .recent,
            coverWidth: (defaults.object(forKey: Key.coverWidth) as? NSNumber)?.doubleValue ?? defaultCoverWidth,
            appleShelfCollapsed: defaults.bool(forKey: Key.collapsed))
    }

    public func save(_ defaults: UserDefaults?) {
        guard let defaults else { return }
        defaults.set(mode.rawValue, forKey: Key.view)
        defaults.set(sort.rawValue, forKey: Key.sort)
        defaults.set(coverWidth, forKey: Key.coverWidth)
        defaults.set(appleShelfCollapsed, forKey: Key.collapsed)
    }
}
