import AppKit
import Foundation
import SwiftUI
import Testing
@testable import LecternKit

/// The Library cover grid's model: collections, shelves, cover badges, click selection, remembered view settings.
@Suite("Library grid model")
struct LibraryGridModelTests {

    static func row(_ key: String, _ title: String = "T", author: String = "John Muir", listed: Bool = false,
                    status: LibraryStatus? = nil, availability: Availability? = nil) -> LibraryRow {
        let item = LibraryItem(key: key, kind: listed ? "discovered" : "book", title: title, author: author,
                               autoDiscovered: listed, availability: availability)
        return LibraryRow(item: item, book: nil, status: listed ? nil : status, lastActivity: 0)
    }

    /// While a listed book is in iCloud the Library page asks again every few seconds (the service notices a download
    /// within seconds); otherwise once a minute, as before.
    @Test func aBookInICloudMakesTheLibraryRefreshOften() {
        func info(_ availability: [Availability?]) -> LibraryInfo {
            LibraryInfo(items: availability.enumerated().map { i, a in Self.row("k\(i)", listed: true, availability: a).item })
        }
        #expect(LibraryInfo.refreshPace(nil) == (maxAge: 60, every: 30))
        #expect(LibraryInfo.refreshPace(info([.available, nil])) == (maxAge: 60, every: 30))
        #expect(LibraryInfo.refreshPace(info([.available, .inIcloud])) == (maxAge: 5, every: 5))
        // An imported book whose Apple Books copy went back to iCloud is already here: it doesn't count.
        let imported = Self.row("b_1", listed: false, availability: .inIcloud).item
        #expect(LibraryInfo.refreshPace(LibraryInfo(items: [imported])) == (maxAge: 60, every: 30))
    }

    // MARK: Collections

    @Test func collectionsInOrder() {
        let fixed: [LibraryCollection] = [.all, .toRead, .reading, .finished, .inQueue, .needsAttention, .done, .appleBooks]
        #expect(LibraryCollection.list(tags: ["Travel"], remote: false) == fixed + [.tag("Travel")])
        #expect(LibraryCollection.list(tags: ["Travel"], remote: true) == fixed + [.downloaded, .tag("Travel")])
        #expect(LibraryCollection.list(tags: [], remote: false).map(\.title) == [
            "All Books", "To Read", "Reading", "Finished", "In the Queue", "Needs Attention", "Done", "In Apple Books"])
        #expect(LibraryCollection.downloaded.title == "Downloaded")
        #expect(LibraryCollection.tag("Travel").title == "Travel")
    }

    /// Offline the render states are the Studio's of before (no cover shows one): the collections made of them leave.
    @Test func offlineListsNoRenderStateCollections() {
        #expect(LibraryCollection.list(tags: ["Travel"], remote: true, offline: true)
                == [.all, .toRead, .reading, .finished, .appleBooks, .downloaded, .tag("Travel")])
        #expect(LibraryCollection.list(tags: [], remote: true, offline: false).contains(.needsAttention))
    }

    @Test func collectionQueryKeepsSearchAndSort() {
        let base = LibraryQuery(search: "muir", sort: .title)
        let done = LibraryCollection.done.query(base: base)
        #expect(done.search == "muir")
        #expect(done.sort == .title)
        #expect(done.render == .done)
        #expect(LibraryCollection.all.query(base: base) == base)
        #expect(LibraryCollection.toRead.query(base: base).reading == .toRead)
        #expect(LibraryCollection.reading.query(base: base).reading == .reading)
        #expect(LibraryCollection.finished.query(base: base).reading == .finished)
        #expect(LibraryCollection.inQueue.query(base: base).render == .active)
        #expect(LibraryCollection.needsAttention.query(base: base).render == .attention)
        #expect(LibraryCollection.appleBooks.query(base: base).source == .listed)
        #expect(LibraryCollection.downloaded.query(base: base).downloaded)
        #expect(LibraryCollection.tag("Travel").query(base: base).tags == ["Travel"])
    }

    /// "In Apple Books" is the titles not imported yet (the Apple Books shelf): a book imported from Apple Books is in
    /// the Studio, so it isn't in this collection (no Studio shelf under it).
    @Test func inAppleBooksIsTheTitlesNotImported() {
        var opened = LibraryItem(key: "b_2", kind: "book", title: "Opened", autoDiscovered: true)
        opened.link = "opened"
        let items = [LibraryItem(key: "d_1", kind: "discovered", title: "Listed", autoDiscovered: true), opened,
                     LibraryItem(key: "b_1", kind: "book", title: "Imported")]
        let query = LibraryCollection.appleBooks.query(base: LibraryQuery())
        let rows = LibraryModel.rows(items: items, books: [], jobs: [], queue: nil, takes: [:], query: query)
        #expect(rows.map(\.id) == ["d_1"])
        #expect(LibraryShelves.split(rows).studio.isEmpty)
        #expect(SourceFilter.listed.includes(items[0]) && !SourceFilter.listed.includes(opened))
        #expect(!SourceFilter.listed.includes(items[2]))
    }

    /// The header's count: what shows, and of how many while a search narrows the collection.
    @Test func headerCountSaysWhatShows() {
        #expect(LibraryCollection.countText(shown: 12, total: 12) == "12")
        #expect(LibraryCollection.countText(shown: 3, total: 12) == "3 of 12")
        #expect(LibraryCollection.countText(shown: 0, total: 0) == "0")
    }

    /// A sidebar count is how many rows the Library lists for that collection (`LibraryModel.rows` with the
    /// collection's query), whatever the base query holds; offline, only the stored books count, in every collection.
    @Test func collectionCountsMatchFilters() {
        let info = PreviewData.libraryInfo
        let jobs = PreviewData.allJobs + [PreviewData.renderJob]
        let takes = [PreviewData.bookID: PreviewData.takes]
        let collections = LibraryCollection.list(tags: info.tags, remote: true)
        let stored: Set = [PreviewData.bookID, PreviewData.thirdBook.id, PreviewData.steepBook.id]
        func rows(_ query: LibraryQuery, downloaded: Set<String>?) -> [LibraryRow] {
            LibraryModel.rows(items: info.items, books: PreviewData.books, jobs: jobs, queue: PreviewData.queue,
                              takes: takes, query: query, downloaded: downloaded)
        }
        for base in [LibraryQuery(sort: .title, grouped: true), LibraryQuery(search: "muir"),
                     LibraryQuery(reading: .finished, tags: ["Short"], render: .done)] {
            // Online: every item; "Downloaded" holds the stored books.
            let online = LibraryCollection.counts(of: collections, rows: rows(LibraryQuery(), downloaded: nil), query: base,
                                                  downloaded: stored)
            #expect(Set(online.keys) == Set(collections))
            for collection in collections {
                let q = collection.query(base: base)
                #expect(online[collection] == rows(q, downloaded: q.downloaded ? stored : nil).count, "\(collection.title)")
            }
            // Offline (the page's rows are the stored books): every collection counts those only.
            let offline = LibraryCollection.counts(of: collections, rows: rows(LibraryQuery(), downloaded: stored),
                                                   query: base, downloaded: stored)
            for collection in collections {
                #expect(offline[collection] == rows(collection.query(base: base), downloaded: stored).count,
                        "offline \(collection.title)")
            }
        }
        // The demo library is varied enough that a wrong filter shows in a count.
        let counts = LibraryCollection.counts(of: collections, rows: rows(LibraryQuery(), downloaded: nil),
                                              query: LibraryQuery(), downloaded: stored)
        #expect(counts[.all] == 13 && counts[.toRead] == 3 && counts[.reading] == 1 && counts[.finished] == 2)
        #expect(counts[.appleBooks] == 5 && counts[.downloaded] == 3 && counts[.tag("Travel")] == 3)
        #expect(counts[.tag("travel")] == nil)   // only the collections asked for
        let offline = LibraryCollection.counts(of: collections, rows: rows(LibraryQuery(), downloaded: stored),
                                               query: LibraryQuery(), downloaded: stored)
        #expect(offline[.all] == 3 && offline[.appleBooks] == 0 && offline[.tag("Travel")] == 1)
    }

    /// The empty page reads well whatever the collection is called ("In Apple Books", "In the Queue"): it doesn't put
    /// the name in a sentence (the header above names the collection).
    @Test func emptyPageCopyReadsForEveryCollection() {
        let queue = LibraryCollection.inQueue.emptyText(search: "")
        #expect(queue.title == "Nothing in this collection" && queue.detail == nil)
        #expect(LibraryCollection.appleBooks.emptyText(search: "  ").title == "Nothing in this collection")
        let miss = LibraryCollection.appleBooks.emptyText(search: " walden ")
        #expect(miss.title == "No books match" && miss.detail == "Nothing in this collection matches “walden”.")
        #expect(LibraryCollection.all.emptyText(search: "walden").detail == "No title or author matches “walden”.")
    }

    @Test func tagCollectionsAreTheTags() {
        #expect(LibraryCollection.tag("Travel").isTag)
        let fixed = LibraryCollection.list(tags: [], remote: true)
        #expect(fixed.filter(\.isTag).isEmpty)
    }

    @Test func collectionQueryReplacesTheBaseFilters() {
        let base = LibraryQuery(reading: .finished, tags: ["x"], source: .imported, render: .done, downloaded: true)
        let q = LibraryCollection.reading.query(base: base)
        #expect(q.reading == .reading)
        #expect(q.tags.isEmpty && q.source == .all && q.render == .all && !q.downloaded)
    }

    // MARK: Shelves

    @Test func shelvesSplitAndOrder() {
        let rows = [Self.row("a"), Self.row("d1", listed: true), Self.row("b"), Self.row("d2", listed: true)]
        let shelves = LibraryShelves.split(rows)
        #expect(shelves.studio.map(\.id) == ["a", "b"])
        #expect(shelves.appleBooks.map(\.id) == ["d1", "d2"])
        #expect(shelves.ordered.map(\.id) == ["a", "b", "d1", "d2"])
    }

    @Test func emptyShelvesAreEmpty() {
        let shelves = LibraryShelves.split([Self.row("d1", listed: true), Self.row("d2", listed: true)])
        #expect(shelves.studio.isEmpty)
        #expect(LibraryShelves.split([]).ordered.isEmpty)
    }

    @Test func shelfTitles() {
        #expect(LibraryShelves.studioTitle == "In the Studio")
        #expect(LibraryShelves.appleBooksTitle == "In Apple Books")
    }

    @Test func collapsedAppleShelfShowsNothing() {
        let shelves = LibraryShelves.split([Self.row("a"), Self.row("d1", listed: true), Self.row("b")])
        #expect(shelves.visible(appleBooksCollapsed: false).map(\.id) == ["a", "b", "d1"])
        #expect(shelves.visible(appleBooksCollapsed: true).map(\.id) == ["a", "b"])
        #expect(shelves.isAppleBooksCollapsed(true) && !shelves.isAppleBooksCollapsed(false))
    }

    /// With nothing on the Studio shelf ("In Apple Books", a tag of listed titles, a search) the Apple Books shelf
    /// shows open whatever was remembered: collapsed, the page would be a header and nothing else.
    @Test func anAppleBooksShelfAloneNeverCollapses() {
        let shelves = LibraryShelves.split([Self.row("d1", listed: true), Self.row("d2", listed: true)])
        #expect(!shelves.isAppleBooksCollapsed(true))
        #expect(shelves.visible(appleBooksCollapsed: true).map(\.id) == ["d1", "d2"])
        let rows = shelves.ordered
        #expect(LibraryViewSettings(mode: .grid, appleShelfCollapsed: true).shown(rows).map(\.id) == ["d1", "d2"])
    }

    /// What shows: every row in the list; in the grid both shelves in display order, or the Studio shelf alone when
    /// the Apple Books shelf is collapsed.
    @Test func shownRowsFollowTheView() {
        let rows = [Self.row("a"), Self.row("d1", listed: true), Self.row("b")]
        #expect(LibraryViewSettings(mode: .list, appleShelfCollapsed: true).shown(rows).map(\.id) == ["a", "d1", "b"])
        #expect(LibraryViewSettings(mode: .grid).shown(rows).map(\.id) == ["a", "b", "d1"])
        #expect(LibraryViewSettings(mode: .grid, appleShelfCollapsed: true).shown(rows).map(\.id) == ["a", "b"])
    }

    /// When what shows changes, selected keys no longer shown leave the selection: actions never reach a hidden book.
    @Test func pruningKeepsOnlyShownKeys() {
        let shown = [Self.row("a"), Self.row("b")]
        #expect(LibraryGridSelection.pruned(["a", "d1", "x"], shown: shown) == ["a"])
        #expect(LibraryGridSelection.pruned([], shown: shown).isEmpty)
        #expect(LibraryGridSelection.pruned(["a"], shown: []).isEmpty)
    }

    // MARK: Badges

    @Test func badgesForEachStatus() {
        func badges(_ status: LibraryStatus?) -> CoverBadges { CoverBadges.of(Self.row("a", status: status), download: nil) }
        #expect(badges(.rendering(progress: 0.41, paused: false)).render == "41%")
        #expect(badges(.inQueue(position: 2)).render == "#2")
        #expect(badges(.partlyRendered(rendered: 5, of: 17)).render == "5/17")
        #expect(badges(.notStarted).render == nil)
        #expect(badges(.notStarted).renderSymbol == nil)
        #expect(badges(nil).render == nil)
        #expect(badges(.rendering(progress: 0.41, paused: false)).renderSymbol != nil)

        let listed = Self.row("d", listed: true, availability: .inIcloud)
        #expect(CoverBadges.of(listed, download: nil).availability == "In iCloud")
        #expect(CoverBadges.of(Self.row("d", listed: true, availability: .protected), download: nil).availability == "Protected")
        #expect(CoverBadges.of(Self.row("d", listed: true, availability: .missing), download: nil).availability
                == "No longer in Apple Books")
        #expect(CoverBadges.of(Self.row("d", listed: true, availability: .available), download: nil).availability == nil)
        #expect(CoverBadges.of(Self.row("d", listed: true), download: nil).availability == nil)
        // Availability is for listed items only.
        #expect(CoverBadges.of(Self.row("b", availability: .inIcloud), download: nil).availability == nil)
    }

    @Test func badgesCarryReadingAndDownload() {
        func reading(_ s: ReadingStatus?) -> ReadingStatus? {
            var r = Self.row("a"); r.item.status = s
            return CoverBadges.of(r, download: nil).reading
        }
        #expect(reading(.reading) == .reading)
        #expect(reading(nil) == nil)
        #expect(reading(.unknown) == nil)
        #expect(CoverBadges.of(Self.row("a"), download: .downloaded).download == .downloaded)
    }

    @Test func accessibilityLabelNamesTheBook() {
        let row = Self.row("a", "Walden", author: "Thoreau", status: .partlyRendered(rendered: 5, of: 17))
        let label = CoverBadges.of(row, download: .downloaded).accessibilityLabel
        #expect(label.contains("Walden") && label.contains("Thoreau") && label.contains("5 of 17"))
        #expect(label.contains("Downloaded"))
        let noAuthor = CoverBadges.of(Self.row("b", "Solo", author: ""), download: nil).accessibilityLabel
        #expect(noAuthor.contains("Solo"))
    }

    /// The render state is said once: the badge's short words never repeat the status title.
    @Test func accessibilityLabelSaysTheRenderStateOnce() {
        func label(_ status: LibraryStatus?) -> String {
            CoverBadges.of(Self.row("a", "Walden", author: "Thoreau", status: status), download: nil).accessibilityLabel
        }
        #expect(label(.attention(chapters: 2)) == "Walden, Thoreau, Needs attention (2 chapters)")
        #expect(label(.inQueue(position: nil)) == "Walden, Thoreau, In queue")
        #expect(label(.inQueue(position: 2)) == "Walden, Thoreau, In queue #2")
        #expect(label(.rendering(progress: 0.41, paused: true)) == "Walden, Thoreau, Paused 41%")
        #expect(label(.done) == "Walden, Thoreau, Done")
        #expect(label(.tuning) == "Walden, Thoreau, Tuning")
        #expect(label(.partlyRendered(rendered: 5, of: 17)) == "Walden, Thoreau, Partly rendered, 5 of 17 chapters")
        #expect(label(.notStarted) == "Walden, Thoreau")
        var finished = Self.row("b", "Walden", author: "Thoreau", status: .done)
        finished.item.status = .finished
        #expect(CoverBadges.of(finished, download: nil).accessibilityLabel == "Walden, Thoreau, Done, Finished")
    }

    /// Offline the render states are the Studio's of before: no badge says one and VoiceOver doesn't either (like the
    /// table, which drops its Status column).
    @Test func offlineHidesTheRenderState() {
        let row = Self.row("a", "Walden", author: "Thoreau", status: .attention(chapters: 1))
        let offline = CoverBadges.of(row, download: .downloaded, showsRenderState: false)
        #expect(offline.render == nil && offline.renderSymbol == nil)
        #expect(offline.accessibilityLabel == "Walden, Thoreau, Downloaded")
        #expect(CoverBadges.of(row, download: nil).render == "Attention")
    }

    // MARK: Selection

    @Test func clickSelection() {
        let order = ["a", "b", "c", "d", "e"]
        func click(_ key: String, _ m: ClickModifiers = [], _ cur: Set<String> = [], _ anchor: String? = nil)
            -> (selection: Set<String>, anchor: String?) {
            LibraryGridSelection.click(key, modifiers: m, current: cur, anchor: anchor, order: order)
        }
        let plain = click("c", [], ["a", "b"], "a")
        #expect(plain.selection == ["c"] && plain.anchor == "c")

        let add = click("d", .command, ["a"], "a")
        #expect(add.selection == ["a", "d"] && add.anchor == "d")
        let remove = click("d", .command, ["a", "d"], "d")
        #expect(remove.selection == ["a"])

        let down = click("d", .shift, ["b"], "b")
        #expect(down.selection == ["b", "c", "d"] && down.anchor == "b")
        let up = click("a", .shift, ["c"], "c")
        #expect(up.selection == ["a", "b", "c"] && up.anchor == "c")

        let none = click("c", .shift, [], nil)
        #expect(none.selection == ["c"] && none.anchor == "c")
        let gone = click("c", .shift, ["x"], "x")   // anchor no longer visible
        #expect(gone.selection == ["c"] && gone.anchor == "c")
    }

    /// ⌘⇧-click adds the range to the selection, like Finder; ⇧-click alone replaces it.
    @Test func commandShiftClickExtendsTheSelection() {
        let order = ["a", "b", "c", "d", "e"]
        let both: ClickModifiers = [.command, .shift]
        let extended = LibraryGridSelection.click("d", modifiers: both, current: ["a", "e"], anchor: "b", order: order)
        #expect(extended.selection == ["a", "b", "c", "d", "e"] && extended.anchor == "b")
        let up = LibraryGridSelection.click("a", modifiers: both, current: ["e"], anchor: "c", order: order)
        #expect(up.selection == ["a", "b", "c", "e"] && up.anchor == "c")
        let replaced = LibraryGridSelection.click("d", modifiers: .shift, current: ["a", "e"], anchor: "b",
                                                  order: order)
        #expect(replaced.selection == ["b", "c", "d"])
        // No anchor (or one no longer shown): the card is added, nothing is dropped.
        let none = LibraryGridSelection.click("c", modifiers: both, current: ["a"], anchor: nil, order: order)
        #expect(none.selection == ["a", "c"] && none.anchor == "c")
        let gone = LibraryGridSelection.click("c", modifiers: both, current: ["a"], anchor: "x", order: order)
        #expect(gone.selection == ["a", "c"] && gone.anchor == "c")
    }

    /// The second click of a double-click opens the book and leaves the selection as the first click left it: a
    /// ⌘-double-click must not toggle the card twice (and end deselected).
    @Test func secondClickOfADoubleClickChangesNothing() {
        let order = ["a", "b", "c", "d"]
        let first = LibraryGridSelection.click("c", modifiers: .command, current: ["a"], anchor: "a", order: order)
        #expect(first.selection == ["a", "c"] && first.anchor == "c")
        let second = LibraryGridSelection.click("c", modifiers: .command, clickCount: 2, current: first.selection,
                                                anchor: first.anchor, order: order)
        #expect(second.selection == ["a", "c"] && second.anchor == "c")
        let shift = LibraryGridSelection.click("d", modifiers: .shift, clickCount: 2, current: ["b", "c", "d"],
                                               anchor: "b", order: order)
        #expect(shift.selection == ["b", "c", "d"] && shift.anchor == "b")
        let plain = LibraryGridSelection.click("b", modifiers: [], clickCount: 2, current: ["b"], anchor: "b",
                                               order: order)
        #expect(plain.selection == ["b"] && plain.anchor == "b")
    }

    /// A right-click acts on the selection when the card is in it, else on that card alone; in display order, and
    /// never on a selected card that isn't shown.
    @Test func menuKeysFollowTheClickedCard() {
        let order = ["a", "b", "c", "d"]
        #expect(LibraryGridSelection.menuKeys(clicked: "c", selection: ["d", "b", "c", "hidden"], order: order)
                == ["b", "c", "d"])
        #expect(LibraryGridSelection.menuKeys(clicked: "a", selection: ["b", "c"], order: order) == ["a"])
        #expect(LibraryGridSelection.menuKeys(clicked: "a", selection: [], order: order) == ["a"])
    }

    /// The click count comes from a mouse event only: any other event has none (asking one raises), so it counts as 1.
    @Test func clickCountIsReadFromMouseEventsOnly() throws {
        func mouse(_ type: NSEvent.EventType, clicks: Int) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                            context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        }
        #expect(LibraryGridSelection.clickCount(of: try mouse(.leftMouseUp, clicks: 2)) == 2)
        #expect(LibraryGridSelection.clickCount(of: try mouse(.leftMouseDown, clicks: 1)) == 1)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: 0, context: nil, characters: " ",
                                                charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        #expect(LibraryGridSelection.clickCount(of: key) == 1)
        #expect(LibraryGridSelection.clickCount(of: nil) == 1)
    }

    @Test func modifierFlagsMapToClickModifiers() {
        #expect(ClickModifiers(flags: []) == [])
        #expect(ClickModifiers(flags: .command) == .command)
        #expect(ClickModifiers(flags: .shift) == .shift)
        #expect(ClickModifiers(flags: [.command, .shift, .capsLock]) == [.command, .shift])
        #expect(ClickModifiers(flags: [.option, .control]) == [])
    }

    // MARK: Keyboard

    /// Two shelves of cards, laid out 3 to a row (each shelf starts a row):
    ///     a b c / d e f / g      (In the Studio)
    ///     h i j / k l            (In Apple Books)
    static let shelves = [["a", "b", "c", "d", "e", "f", "g"], ["h", "i", "j", "k", "l"]]

    /// What an arrow key moves to: left and right step through the display order (across rows and shelves); up and down
    /// keep the column a row away, or take the last card of a shorter row; nothing past the first or last card.
    @Test func arrowsMoveAsTheCardsAreLaidOut() {
        func next(_ key: String, _ move: GridMove, columns: Int = 3) -> String? {
            LibraryGridSelection.neighbor(of: key, move, shelves: Self.shelves, columns: columns)
        }
        #expect(next("b", .right) == "c" && next("c", .right) == "d" && next("g", .right) == "h")
        #expect(next("d", .left) == "c" && next("h", .left) == "g")
        #expect(next("a", .left) == nil && next("l", .right) == nil)
        #expect(next("b", .down) == "e" && next("e", .down) == "g" && next("f", .down) == "g")
        #expect(next("g", .down) == "h" && next("i", .down) == "l" && next("j", .down) == "l")
        #expect(next("i", .up) == "g" && next("k", .up) == "h" && next("l", .up) == "i" && next("e", .up) == "b")
        #expect(next("b", .up) == nil && next("k", .down) == nil && next("l", .down) == nil)
        #expect(next("x", .down) == nil)   // not shown
        #expect(next("a", .down, columns: 1) == "b" && next("g", .down, columns: 1) == "h")
        #expect(next("a", .down, columns: 0) == "b")   // not laid out yet: one column
    }

    /// An arrow selects the card it moves to, alone; ⇧ selects from the anchor to it in display order, like ⇧-click.
    @Test func arrowKeysSelect() {
        func move(_ move: GridMove, shift: Bool = false, _ current: Set<String>, anchor: String? = nil,
                  cursor: String? = nil) -> (selection: Set<String>, anchor: String?, cursor: String?)? {
            LibraryGridSelection.move(move, extending: shift, current: current, anchor: anchor, cursor: cursor,
                                      shelves: Self.shelves, columns: 3)
        }
        let first = move(.down, [])   // nothing selected: the first card
        #expect(first?.selection == ["a"] && first?.anchor == "a" && first?.cursor == "a")
        #expect(move(.left, [])?.selection == ["a"])
        let down = move(.down, ["b", "x"], anchor: "b", cursor: "b")
        #expect(down?.selection == ["e"] && down?.anchor == "e" && down?.cursor == "e")
        #expect(move(.up, ["b", "c"], anchor: "b", cursor: "b")?.selection == ["b"])   // at the edge: stays, alone

        let extended = move(.down, shift: true, ["b"], anchor: "b", cursor: "b")
        #expect(extended?.selection == ["b", "c", "d", "e"] && extended?.anchor == "b" && extended?.cursor == "e")
        let back = move(.left, shift: true, ["b", "c", "d", "e"], anchor: "b", cursor: "e")
        #expect(back?.selection == ["b", "c", "d"] && back?.anchor == "b" && back?.cursor == "d")
        let before = move(.left, shift: true, ["b"], anchor: "b", cursor: "b")   // past the anchor, the other way
        #expect(before?.selection == ["a", "b"] && before?.anchor == "b" && before?.cursor == "a")
        #expect(move(.down, shift: true, ["g"], anchor: "g", cursor: "g")?.selection == ["g", "h"])   // across shelves

        // No cursor (a selection made in the list) or one no longer selected: from the selection's last card going
        // forward, its first going back.
        #expect(move(.right, ["b", "e"])?.selection == ["f"])
        #expect(move(.left, ["b", "e"])?.selection == ["a"])
        #expect(move(.right, ["e"], anchor: "a", cursor: "a")?.selection == ["f"])
        // ⇧ with an anchor not shown: from the card it starts at.
        #expect(move(.right, shift: true, ["c"], anchor: "x", cursor: "c")?.selection == ["c", "d"])
        // No cards: the key isn't the grid's.
        #expect(LibraryGridSelection.move(.down, extending: false, current: [], anchor: nil, cursor: nil, shelves: [],
                                          columns: 3) == nil)
    }

    /// ⌘A selects every card shown (⇧-arrows then shrink it from the end); Return opens the one selected card.
    @Test func selectAllAndTheCardReturnOpens() {
        let order = Self.shelves.flatMap { $0 }
        let all = LibraryGridSelection.selectAll(order)
        #expect(all.selection == Set(order) && all.anchor == "a" && all.cursor == "l")
        let fewer = LibraryGridSelection.move(.left, extending: true, current: all.selection, anchor: all.anchor,
                                              cursor: all.cursor, shelves: Self.shelves, columns: 3)
        #expect(fewer?.selection == Set(order.dropLast()))
        #expect(LibraryGridSelection.selectAll([]).selection.isEmpty)

        #expect(LibraryGridSelection.single(["c"], order: order) == "c")
        #expect(LibraryGridSelection.single(["c", "hidden"], order: order) == "c")
        #expect(LibraryGridSelection.single(["c", "d"], order: order) == nil)
        #expect(LibraryGridSelection.single([], order: order) == nil)
    }

    /// A shelf's rows on screen: its cards in order, `columns` to a row, the last row shorter.
    @Test func shelfRowsHoldColumnsCardsEach() {
        #expect(LibraryShelves.rows(Self.shelves[0], columns: 3) == [["a", "b", "c"], ["d", "e", "f"], ["g"]])
        #expect(LibraryShelves.rows(["a", "b"], columns: 5) == [["a", "b"]])
        #expect(LibraryShelves.rows(["a", "b"], columns: 0) == [["a"], ["b"]])
        #expect(LibraryShelves.rows([String](), columns: 3).isEmpty)
    }

    /// ⌘A is the grid's (⌘ alone with A, caps lock or not); other A presses and key-ups aren't.
    @Test func commandAIsSelectAll() throws {
        func key(_ characters: String, _ flags: NSEvent.ModifierFlags, _ type: NSEvent.EventType = .keyDown) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                          context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                          isARepeat: false, keyCode: 0))
        }
        #expect(LibraryGridSelection.isSelectAll(try key("a", .command)))
        #expect(LibraryGridSelection.isSelectAll(try key("A", [.command, .capsLock])))
        #expect(!LibraryGridSelection.isSelectAll(try key("a", [])))
        #expect(!LibraryGridSelection.isSelectAll(try key("A", [.command, .shift])))
        #expect(!LibraryGridSelection.isSelectAll(try key("a", [.command, .option])))
        #expect(!LibraryGridSelection.isSelectAll(try key("b", .command)))
        #expect(!LibraryGridSelection.isSelectAll(try key("a", .command, .keyUp)))
    }

    /// ⌘A goes to the covers only while they have focus, in their own window, with no text being edited there (the
    /// search field keeps ⌘A for its own text even if the covers' focus flag lags behind).
    @Test func theCoversTakeSelectAllOnlyWhenNoTextIsBeingEdited() {
        #expect(LibraryGridSelection.takesSelectAll(coversFocused: true, ownWindow: true, editingText: false))
        #expect(!LibraryGridSelection.takesSelectAll(coversFocused: true, ownWindow: true, editingText: true))
        #expect(!LibraryGridSelection.takesSelectAll(coversFocused: false, ownWindow: true, editingText: false))
        #expect(!LibraryGridSelection.takesSelectAll(coversFocused: true, ownWindow: false, editingText: false))
    }

    /// Once stopped, the ⌘A helper lets go of its action (which holds the grid), so the two don't keep each other alive.
    @MainActor @Test func aStoppedSelectAllKeyLetsGoOfItsAction() {
        final class Held {}
        weak var held: Held?
        let key = SelectAllKey()
        do {
            let object = Held()
            held = object
            key.action = { _ = object }
        }
        #expect(held != nil)
        key.stop()
        #expect(held == nil)
    }

    /// The shelves the arrows move over: the ones shown, in display order.
    @Test func visibleShelvesAreTheOnesShown() {
        let shelves = LibraryShelves.split([Self.row("a"), Self.row("d1", listed: true), Self.row("b")])
        #expect(shelves.visibleShelves(appleBooksCollapsed: false).map { $0.map(\.id) } == [["a", "b"], ["d1"]])
        #expect(shelves.visibleShelves(appleBooksCollapsed: true).map { $0.map(\.id) } == [["a", "b"]])
        let listed = LibraryShelves.split([Self.row("d1", listed: true)])
        #expect(listed.visibleShelves(appleBooksCollapsed: true).map { $0.map(\.id) } == [["d1"]])
    }

    /// The grid's columns: as many covers as fit with the spacing between them, at least one; none before it's laid out.
    @Test func columnsFitTheWidth() {
        let medium = LibraryViewSettings(coverWidth: 150)
        #expect(medium.columns(fitting: 498, spacing: 24) == 3)   // 3 × 150 + 2 × 24
        #expect(medium.columns(fitting: 497, spacing: 24) == 2)
        #expect(medium.columns(fitting: 1160, spacing: 24) == 6)
        #expect(medium.columns(fitting: 100, spacing: 24) == 1)
        #expect(medium.columns(fitting: 0, spacing: 24) == nil)
        #expect(medium.columns(fitting: .nan, spacing: 24) == nil)
        #expect(LibraryViewSettings(coverWidth: 220).columns(fitting: 1160, spacing: 24) == 4)
    }

    /// The keys the grid takes: bare arrows, ⇧-arrows (arrow keys also carry the numeric-pad flag); ⌘, ⌥ and ⌃ arrows
    /// keep their own meanings.
    @Test func arrowKeysMapToMoves() {
        func arrow(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) -> String? {
            LibraryGridSelection.arrow(key, modifiers: modifiers).map { "\($0.move)\($0.extending ? "+" : "")" }
        }
        #expect(arrow(.leftArrow) == "left" && arrow(.rightArrow) == "right")
        #expect(arrow(.upArrow, .numericPad) == "up" && arrow(.downArrow, [.shift, .numericPad]) == "down+")
        #expect(arrow(.downArrow, .command) == nil && arrow(.leftArrow, .option) == nil)
        #expect(arrow(.rightArrow, .control) == nil && arrow(.upArrow, [.shift, .command]) == nil)
        #expect(arrow("a") == nil && arrow(.return) == nil)
    }

    // MARK: Settings

    @Test func settingsRoundTripAndClamp() {
        withTestDefaults { defaults in
            #expect(LibraryViewSettings.load(defaults) == LibraryViewSettings())
            let s = LibraryViewSettings(mode: .list, sort: .author, coverWidth: 180, appleShelfCollapsed: true)
            s.save(defaults)
            #expect(LibraryViewSettings.load(defaults) == s)

            defaults.set(9999.0, forKey: "library.coverWidth")
            #expect(LibraryViewSettings.load(defaults).coverWidth == 220)
            defaults.set(10.0, forKey: "library.coverWidth")
            #expect(LibraryViewSettings.load(defaults).coverWidth == 110)
            defaults.set("nonsense", forKey: "library.coverWidth")
            #expect(LibraryViewSettings.load(defaults).coverWidth == 150)

            defaults.set("table", forKey: "library.view")
            #expect(LibraryViewSettings.load(defaults).mode == .grid)
            defaults.set("bogus", forKey: "library.sort")
            #expect(LibraryViewSettings.load(defaults).sort == .recent)
        }
        let d = LibraryViewSettings()
        #expect(d.mode == .grid && d.sort == .recent && d.coverWidth == 150 && !d.appleShelfCollapsed)
        #expect(LibraryViewSettings.load(nil) == d)
        d.save(nil)   // nothing to write to; must not crash
    }

    @Test func settingsClampOnInit() {
        #expect(LibraryViewSettings(coverWidth: 5000).coverWidth == 220)
    }

    /// The sort is remembered by a stable key, not by its menu text: rewording the menu mustn't reset it.
    @Test func sortIsRememberedByAStableKey() {
        #expect(LibrarySort.allCases.map(\.rawValue) == ["recent", "opened", "title", "author", "status"])
        #expect(LibrarySort.allCases.map(\.name) == ["Recently Added", "Recently Opened", "Title", "Author",
                                                      "Render Status"])
        withTestDefaults { defaults in
            LibraryViewSettings(sort: .author).save(defaults)
            #expect(defaults.string(forKey: "library.sort") == "author")
            defaults.set("opened", forKey: "library.sort")
            #expect(LibraryViewSettings.load(defaults).sort == .opened)
        }
    }
}

/// The Library page's state in `AppState`: the collection, what shows, the selection, and the remembered settings.
@MainActor @Suite("Library page state")
struct LibraryPageStateTests {

    /// A collection opens the Library and leaves out what it hides: selected items it hides leave the selection, so
    /// the action bar never reaches a book that isn't shown.
    @Test func selectCollectionDropsHiddenSelection() {
        let state = PreviewData.appState()
        state.goHome()
        // The Yosemite (a book, Reading), Walden (listed, To read), The Voyage of the Beagle (listed, no status).
        state.librarySelection = [PreviewData.bookID, PreviewData.waldenKey, PreviewData.beagleKey]
        state.selectCollection(.toRead)
        #expect(state.page == .library && state.libraryCollection == .toRead)
        #expect(state.libraryQuery == LibraryCollection.toRead.query(base: LibraryQuery()))
        #expect(state.librarySelection == [PreviewData.waldenKey])

        // Travels in Alaska is rendered (Done); The Yosemite is still rendering.
        let all: Set = [PreviewData.bookID, PreviewData.thirdBook.id, PreviewData.waldenKey, PreviewData.beagleKey]
        state.librarySelection = all
        state.selectCollection(.all)
        #expect(state.librarySelection == all)
        state.selectCollection(.done)   // books only: every listed title leaves, and the books not done
        #expect(state.librarySelection == [PreviewData.thirdBook.id])
        state.selectCollection(.appleBooks)
        #expect(state.libraryRows.allSatisfy { $0.item.isListed })
        #expect(!state.libraryRows.contains { $0.id == PreviewData.secondBook.id })   // imported from Apple Books
    }

    /// The search narrows the collection and keeps it; the toolbar's sort and search write into the query.
    @Test func searchNarrowsTheCollection() {
        let state = PreviewData.appState()
        state.libraryQuery.search = "Thoreau"
        state.libraryQuery.sort = .title
        state.selectCollection(.toRead)
        #expect(state.libraryQuery.search == "Thoreau" && state.libraryQuery.sort == .title)
        #expect(state.libraryRows.map(\.id) == [PreviewData.waldenKey])
        #expect(state.libraryCollectionTotal > state.libraryRows.count)
    }

    /// Changing what shows (the search, the other view, collapsing the Apple Books shelf) drops the selected items
    /// it hides; switching to the list hides nothing.
    @Test func changingWhatShowsDropsHiddenSelection() {
        let state = PreviewData.appState()
        state.selectCollection(.all)
        let both: Set = [PreviewData.bookID, PreviewData.waldenKey]

        state.librarySelection = both
        state.libraryQuery.search = "Walden"
        #expect(state.librarySelection == [PreviewData.waldenKey])
        state.libraryQuery.search = ""

        state.libraryView.mode = .list
        state.libraryView.appleShelfCollapsed = true
        state.librarySelection = both
        state.libraryView.mode = .list   // unchanged: nothing to drop
        #expect(state.librarySelection == both)
        state.libraryView.mode = .grid   // the collapsed shelf hides Walden
        #expect(state.librarySelection == [PreviewData.bookID])

        state.libraryView.appleShelfCollapsed = false
        state.librarySelection = both
        state.libraryView.appleShelfCollapsed = true
        #expect(state.librarySelection == [PreviewData.bookID])
        state.libraryView.mode = .list
        #expect(state.librarySelection == [PreviewData.bookID])
    }

    /// "Show All Books" (the no-match page): the whole library, the search cleared.
    @Test func showAllBooksResetsTheCollectionAndSearch() {
        let state = PreviewData.appState()
        state.libraryQuery.sort = .author
        state.libraryQuery.search = "nothing like this"
        state.selectCollection(.needsAttention)
        state.showAllLibraryBooks()
        #expect(state.libraryCollection == .all)
        #expect(state.libraryQuery == LibraryQuery(sort: .author))
    }

    /// The view, sort, cover size and shelf are loaded once from the app's defaults and saved when they change; the
    /// toolbar's sort (the query's) is the remembered one.
    @Test func settingsChangesPersist() {
        withTestDefaults { defaults in
            let state = AppState(preview: true, defaults: defaults)
            #expect(state.libraryView == LibraryViewSettings())
            #expect(defaults.object(forKey: "library.view") == nil)   // nothing written until something changes
            state.libraryView.mode = .list
            state.libraryView.coverWidth = 180
            state.libraryView.appleShelfCollapsed = true
            state.libraryQuery.sort = .author
            #expect(state.libraryView.sort == .author)
            let saved = LibraryViewSettings(mode: .list, sort: .author, coverWidth: 180, appleShelfCollapsed: true)
            #expect(LibraryViewSettings.load(defaults) == saved)

            let again = AppState(preview: true, defaults: defaults)
            #expect(again.libraryView == saved)
            #expect(again.libraryQuery.sort == .author)
            again.libraryView.sort = .title
            #expect(again.libraryQuery.sort == .title)
            #expect(LibraryViewSettings.load(defaults).sort == .title)

            defaults.set(9999.0, forKey: "library.coverWidth")
            defaults.set("table", forKey: "library.view")
            let corrupt = AppState(preview: true, defaults: defaults)
            #expect(corrupt.libraryView.coverWidth == 220 && corrupt.libraryView.mode == .grid)
        }
        // Previews and the demo remember nothing.
        let preview = AppState(preview: true)
        preview.libraryView.mode = .list
        #expect(AppState(preview: true).libraryView.mode == .grid)
    }

    /// The sidebar's collections and their counts: each count is what the Library lists for that collection before a
    /// search (the header's total), on this Mac, from another Mac ("Downloaded" too) and offline (stored books only).
    @Test(arguments: ["local", "remote", "offline"])
    func sidebarCountsMatchThePage(_ mode: String) {
        let state = switch mode {
        case "local": PreviewData.appState()
        case "remote": PreviewData.appState(remote: true)
        default: PreviewData.appState(status: nil, connection: .unreachable("offline"), remote: true)
        }
        #expect(state.isOffline == (mode == "offline"))
        let tags = state.libraryInfo?.tags ?? []
        #expect(state.libraryCollections == LibraryCollection.list(tags: tags, remote: mode != "local",
                                                                   offline: mode == "offline"))
        let counts = state.libraryCollectionCounts
        state.libraryQuery.search = "Steep"   // the sidebar counts the collection, not the search
        #expect(state.libraryCollectionCounts == counts)
        for collection in state.libraryCollections {
            state.selectCollection(collection)
            #expect(counts[collection] == state.libraryCollectionTotal, "\(mode) \(collection.title)")
        }
        if mode == "offline" { #expect(counts[.all] == state.downloadBadges.count) }
    }

    /// The sidebar highlights the collection showing (All Books is the Library row) and opens the one picked; the
    /// other rows are the pages and the selected book.
    @Test func sidebarFollowsTheCollection() {
        let state = PreviewData.appState()
        state.goHome()
        #expect(state.sidebarSelection == .home)
        state.sidebarSelection = .collection(.toRead)
        #expect(state.page == .library && state.libraryCollection == .toRead)
        #expect(state.sidebarSelection == .collection(.toRead))
        state.sidebarSelection = .library
        #expect(state.page == .library && state.libraryCollection == .all && state.sidebarSelection == .library)
        state.selectCollection(.tag("Travel"))
        #expect(state.sidebarSelection == .collection(.tag("Travel")))
        state.sidebarSelection = .collection(.all)   // the Library row's own collection
        #expect(state.libraryCollection == .all && state.sidebarSelection == .library)
        state.selectCollection(.done)
        state.sidebarSelection = .rendering
        #expect(state.page == .rendering && state.sidebarSelection == .rendering)
        state.goLibrary()   // Go › Library: the collection last shown
        #expect(state.sidebarSelection == .collection(.done))
        state.page = .book
        #expect(state.sidebarSelection == .book(PreviewData.bookID))
        state.sidebarSelection = nil   // nothing chosen: what shows stays
        #expect(state.page == .book)
        #expect(SidebarItem.of(.all) == .library && SidebarItem.of(.done) == .collection(.done))
    }

    /// Another Studio has other books and tags: its Library opens on All Books with nothing selected.
    @Test func connectingElsewhereOpensAllBooks() {
        let state = PreviewData.appState()
        state.selectCollection(.tag("Travel"))
        state.librarySelection = [PreviewData.thirdBook.id]
        state.adopt(localClient(StubServer()))
        #expect(state.libraryCollection == .all)
        #expect(state.libraryQuery == LibraryCollection.all.query(base: state.libraryQuery))
        #expect(state.libraryQuery.tags.isEmpty && state.librarySelection.isEmpty)
    }

    /// Only the app remembers the Library's view (it passes the standard defaults): any other AppState given none keeps
    /// it in memory, preview or not, so no test can write to ~/Library/Preferences.
    @Test func memoryOnlyUnlessDefaultsAreGiven() {
        #expect(AppState(client: localClient(StubServer()), readerMemory: ReaderMemory(defaults: nil)).libraryDefaults == nil)
        #expect(AppState(preview: true).libraryDefaults == nil)
        withTestDefaults { defaults in
            let state = AppState(client: localClient(StubServer()), readerMemory: ReaderMemory(defaults: nil),
                                 defaults: defaults)
            #expect(state.libraryDefaults === defaults)
        }
    }

    /// Dragging the cover-size slider resizes the covers at each step and saves once, when the drag ends; anything
    /// else is saved at once.
    @Test func coverSizeIsSavedWhenTheDragEnds() {
        withTestDefaults { defaults in
            let state = AppState(preview: true, defaults: defaults)
            state.libraryCoverSizeEditing(true)
            state.libraryView.coverWidth = 170
            state.libraryView.coverWidth = 190
            #expect(state.libraryView.coverWidth == 190)
            #expect(defaults.object(forKey: "library.coverWidth") == nil)
            state.libraryCoverSizeEditing(false)
            #expect(LibraryViewSettings.load(defaults).coverWidth == 190)

            state.libraryCoverSizeEditing(true)   // a click that moves nothing writes nothing
            defaults.removeObject(forKey: "library.coverWidth")
            state.libraryCoverSizeEditing(false)
            #expect(defaults.object(forKey: "library.coverWidth") == nil)

            state.libraryView.mode = .list
            #expect(LibraryViewSettings.load(defaults).mode == .list)
        }
    }

    /// A snapshot run draws the list, the grid and the collapsed shelf with the app's own state: those changes stay in
    /// memory, so the view you chose is still the one remembered.
    @Test func aSnapshotRunLeavesTheRememberedViewAlone() {
        withTestDefaults { defaults in
            let state = AppState(preview: true, defaults: defaults)
            state.libraryView.mode = .list
            state.keepLibraryViewInMemory()
            state.libraryView.mode = .grid
            state.libraryView.appleShelfCollapsed = true
            state.libraryQuery.sort = .title
            state.libraryCoverSizeEditing(true)
            state.libraryView.coverWidth = 210
            state.libraryCoverSizeEditing(false)
            #expect(LibraryViewSettings.load(defaults) == LibraryViewSettings(mode: .list))
            #expect(state.libraryView == LibraryViewSettings(mode: .grid, sort: .title, coverWidth: 210,
                                                             appleShelfCollapsed: true))
        }
    }

    /// A drag whose end never comes (the slider went away mid-drag, after ⇧⌘H or a page change) doesn't hold later
    /// changes unsaved: any change but the width ends it and saves the width with it.
    @Test func aDragWithoutAnEndHoldsNothingBack() {
        withTestDefaults { defaults in
            let state = AppState(preview: true, defaults: defaults)
            state.libraryCoverSizeEditing(true)
            state.libraryView.coverWidth = 190
            #expect(defaults.object(forKey: "library.coverWidth") == nil)
            state.libraryView.mode = .list   // no end of the drag came
            #expect(LibraryViewSettings.load(defaults) == LibraryViewSettings(mode: .list, coverWidth: 190))
            state.libraryView.coverWidth = 200   // the drag is over: saved at once
            #expect(LibraryViewSettings.load(defaults).coverWidth == 200)
            state.libraryQuery.sort = .title
            #expect(LibraryViewSettings.load(defaults).sort == .title)
        }
    }

    /// "In Apple Books" with the shelf collapsed shows its covers (the shelf alone never collapses), and a selected
    /// title stays selected.
    @Test func inAppleBooksShowsItsShelfEvenCollapsed() {
        let state = PreviewData.appState()
        state.libraryView.appleShelfCollapsed = true
        state.librarySelection = [PreviewData.waldenKey]
        state.selectCollection(.appleBooks)
        #expect(state.librarySelection == [PreviewData.waldenKey])
        #expect(state.libraryView.shown(state.libraryRows).count == state.libraryRows.count)
        #expect(state.libraryView.appleShelfCollapsed)   // remembered as chosen: All Books shows it collapsed again
        state.selectCollection(.all)
        #expect(state.librarySelection.isEmpty)
    }

    /// Offline (remote, Studio unreachable) every collection holds only the stored books, and none is made of render
    /// states (the Studio's of before, which no cover shows).
    @Test func offlineCollectionsCountStoredOnly() {
        let state = PreviewData.appState(status: nil, connection: .unreachable("offline"), remote: true)
        #expect(state.isOffline)
        let stored = Set(state.downloadBadges.keys)
        #expect(!stored.isEmpty)
        #expect(state.libraryCollections.allSatisfy { ![.inQueue, .needsAttention, .done].contains($0) })
        #expect(state.libraryCollections.contains(.downloaded) && state.libraryCollections.contains(.toRead))
        for collection in state.libraryCollections {
            state.selectCollection(collection)
            #expect(Set(state.libraryRows.map(\.id)).isSubset(of: stored), "\(collection.title)")
            #expect(state.libraryCollectionTotal <= stored.count, "\(collection.title)")
        }
        state.selectCollection(.all)
        #expect(Set(state.libraryRows.map(\.id)) == stored)
    }

    /// Losing the Studio (or Work Offline) while a collection made of render states shows: the Library falls back to All
    /// Books, on the same page; a collection still listed offline stays.
    @Test func goingOfflineLeavesARenderStateCollection() throws {
        let (dropped, _) = try offlineAppState()
        dropped.selectCollection(.needsAttention)
        dropped.handle(.connection(.unreachable("x")))
        #expect(dropped.isOffline && dropped.page == .library)
        #expect(dropped.libraryCollection == .all && dropped.libraryQuery == LibraryCollection.all.query(base: LibraryQuery()))
        #expect(dropped.sidebarSelection == .library)

        let (working, _) = try offlineAppState()
        working.selectCollection(.done)
        working.setWorkOffline(true)
        #expect(working.libraryCollection == .all && working.libraryQuery.render == .all)

        let (kept, _) = try offlineAppState()
        kept.selectCollection(.toRead)
        kept.handle(.connection(.unreachable("x")))
        #expect(kept.libraryCollection == .toRead && kept.libraryQuery.reading == .toRead)
    }
}
